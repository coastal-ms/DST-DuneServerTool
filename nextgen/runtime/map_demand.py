"""Private stock Director scaling protocol for the owned Podman battlegroup."""
import copy
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import socket
import ssl
import subprocess
import sys
import threading
import time
from urllib.parse import urlsplit

from connection_services import ensure_tls
from user_ini import atomic_write

UNIT = "dst-nextgen-map-demand.service"
PORT = 8443
SCALES = "serversetscales/"
PRIMARY = {"Overmap", "Survival_1"}
VERSION = "igw.funcom.com/v1"
BUSY = "A NextGen operation is already in progress."
# Maps report occupancy roughly every 15 seconds. Allow for heartbeat jitter.
IDLE_HEARTBEAT_MAX_AGE = 20
IDLE_STOP_RECHECK = "Waiting for an empty map heartbeat after closing admission."
IDLE_SHUTDOWN_GRACE = 60
OPTIONAL_SCALE_INTERVAL = 5
DIRECTOR_RECOVERY_INTERVAL = 15
DIRECTOR_RECOVERY_ATTEMPTS = 3
DIRECTOR_STABLE_SECONDS = 120
INACTIVE = {"not-created", "created", "configured", "exited", "stopped"}


def map_is_empty(row, now):
    observed = row.get("observedAt")
    return (row.get("state") == "running" and row.get("heartbeatEmpty") is True
            and row.get("databaseEmpty") is True and row.get("players") == 0
            and observed is not None and -5 <= now - observed <= IDLE_HEARTBEAT_MAX_AGE)


def can_stop_idle_map(row, now):
    return row.get("gameReady") is True and not row.get("keepWarm") and map_is_empty(row, now)


def require_idle_stop(row, closing, now):
    if closing.get("phase") != "Stopping" or type(closing.get("at")) not in (int, float):
        raise ValueError("Map admission must be closed before idle shutdown.")
    if row.get("keepWarm") or row.get("databaseEmpty") is not True or (row.get("players") or 0) > 0:
        raise ValueError("The map is warm, occupied or its population could not be verified.")
    if not can_stop_idle_map(row, now) or row["observedAt"] <= closing["at"]:
        raise ValueError(IDLE_STOP_RECHECK)


def resource_name(identity, name):
    return identity + "-" + re.sub("[^a-z0-9-]", "-", name.lower()).strip("-")


def uses_fixed_deep_desert(template):
    return sum(row["map"] == "DeepDesert_1" and not row.get("blocked")
               for row in template.get("partitions", ())) > 1


def restores_stock_deep_desert(template):
    return (not uses_fixed_deep_desert(template)
            and any(row["map"] == "DeepDesert_1" and row.get("blocked")
                    for row in template.get("partitions", ())))


def director_config(source, maps, *, fixed_deep_desert=False, stock_deep_desert=False):
    """Keep stock section settings and enable scaling for the installed maps."""
    headers = list(re.finditer(r"(?m)^[ \t]*\[[ \t]*([^\]\r\n]+?)[ \t]*\][ \t]*\r?$", source))
    parts = [source[:headers[0].start()] if headers else source]
    pending = set(maps)
    dimensions = [name for name in ("Survival_1", "DeepDesert_1")
                  if name in maps and (name == "Survival_1" or fixed_deep_desert or stock_deep_desert)]
    dimension_lines = "".join(
        f"{name}={'ClassicalInstancing' if name == 'DeepDesert_1' and stock_deep_desert else 'Dimension'}\n"
        for name in dimensions)
    for i, header in enumerate(headers):
        name = header[1]
        section = source[header.start():headers[i + 1].start() if i + 1 < len(headers) else len(source)]
        if name.casefold() == "instancingmodes" and dimensions:
            # The Director reserves incoming transfers through DimensionMaps.
            keys = "|".join(dimensions)
            body = re.sub(rf"(?mi)^[ \t]*(?:{keys})[ \t]*=.*(?:\r?\n|$)", "", section)
            parts.append(body.rstrip() + "\n" + dimension_lines)
            continue
        if name not in maps:
            parts.append(section)
            continue
        pending.discard(name)
        body = re.sub(r"(?mi)^[ \t]*(?:EnableAutomaticInstanceScaling|MinServers|NumExtraServers)[ \t]*=.*(?:\r?\n|$)", "", section)
        if name not in PRIMARY:
            body = re.sub(r"(?mi)^[ \t]*InstanceScalingThrottlingSeconds[ \t]*=.*(?:\r?\n|$)", "", body)
        if name == "DeepDesert_1" and (fixed_deep_desert or stock_deep_desert):
            body = re.sub(r"(?mi)^[ \t]*EnforceSameHomeDimensionForAll[ \t]*=.*(?:\r?\n|$)", "", body)
        parts.append(body.rstrip() + "\n" + scale_config(name, fixed_deep_desert, stock_deep_desert))
    for name in sorted(pending):
        parts.append(f"\n[ {name} ]\n" + scale_config(name, fixed_deep_desert, stock_deep_desert))
    if dimensions and not any(header[1].casefold() == "instancingmodes" for header in headers):
        parts.append("\n[ InstancingModes ]\n" + dimension_lines)
    return "".join(parts)


def scale_config(name, fixed_deep_desert=False, stock_deep_desert=False):
    primary = name in PRIMARY
    config = f"EnableAutomaticInstanceScaling={str(not primary).lower()}\nMinServers={int(primary)}\nNumExtraServers=0\n"
    if not primary:
        config += f"InstanceScalingThrottlingSeconds={OPTIONAL_SCALE_INTERVAL}\n"
    if name == "DeepDesert_1" and (fixed_deep_desert or stock_deep_desert):
        config += f"EnforceSameHomeDimensionForAll={str(stock_deep_desert).lower()}\n"
    return config


def read_activity(private):
    try:
        snapshot = json.loads((private / "map-demand.json").read_text(encoding="utf-8"))
        return {int(partition): state for partition, state in snapshot.items()}
    except (OSError, ValueError, TypeError, AttributeError):
        return {}


def stop_adapter(private):
    subprocess.run(["systemctl", "stop", UNIT], stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, timeout=15, check=False)
    (private / "map-demand.json").unlink(missing_ok=True)


def recover_director(world, prefix, attempts):
    import fcntl

    director = f"{prefix}-director"
    # Share the lifecycle lock so a check cannot race shutdown or maintenance.
    with (world.PRIVATE / "control.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return attempts
        states = world.container_states()
        state, started = states.get(director, ("not-created", 0))
        if state == "running" and 0 < started <= time.time() - DIRECTOR_STABLE_SECONDS:
            return 0
        if (state not in ("exited", "stopped") or attempts >= DIRECTOR_RECOVERY_ATTEMPTS
                or any(states.get(f"{prefix}-{role}", ("", 0))[0] != "running"
                       for role in ("gateway", "postgres", "rmq-game", "rmq-admin"))):
            return attempts

        attempts += 1
        try:
            world.podman("start", director, timeout=10)
            print(f"Started the exited NextGen Director (attempt {attempts}).", flush=True)
        except (OSError, RuntimeError, subprocess.SubprocessError):
            print(f"NextGen Director recovery attempt {attempts} failed.", file=sys.stderr, flush=True)
        if attempts == DIRECTOR_RECOVERY_ATTEMPTS:
            print("NextGen Director recovery reached its retry limit. Check Director status in DST.",
                  file=sys.stderr, flush=True)
        return attempts


def monitor_director(world, prefix):
    attempts = 0
    while True:
        time.sleep(DIRECTOR_RECOVERY_INTERVAL)
        try:
            attempts = recover_director(world, prefix, attempts)
        except (OSError, ValueError, subprocess.SubprocessError):
            print("Could not read container state for NextGen Director recovery.", file=sys.stderr, flush=True)


def prepare(world, project, bridge):
    host = str(ipaddress.IPv4Address(bridge))
    tls_dir = world.PRIVATE / "map-demand-tls"
    tls = ensure_tls(tls_dir, f"dst-{project}-scaler", host)
    token = world.secret("map-demand-token", lambda: secrets.token_urlsafe(48))
    if not re.fullmatch(r"[A-Za-z0-9_-]{64}", token):
        raise ValueError("The NextGen map scaling identity is invalid.")
    if subprocess.run(["systemctl", "is-active", "--quiet", UNIT], check=False).returncode:
        subprocess.run(["systemd-run", "--quiet", "--collect", "--unit", UNIT, "--service-type=exec",
                        "--property=Restart=on-failure", "--property=RestartSec=2s",
                        "--property=TimeoutStopSec=10s", "--property=KillMode=process", "--property=Delegate=yes",
                        f"--setenv=DST_NEXTGEN_WORLD_ROOT={world.ROOT}",
                        sys.executable, str(Path(__file__).resolve()), host],
                       check=True, capture_output=True, timeout=12)
        deadline = time.monotonic() + 5
        while True:
            try:
                with socket.create_connection((host, PORT), timeout=0.3):
                    break
            except OSError:
                if time.monotonic() >= deadline:
                    raise ValueError("The NextGen map scaling adapter did not open its private listener.") from None
                time.sleep(0.1)
    return {"hostname": host, "port": PORT, "ca": tls["ca.pem"], "token": token}


class Demand:
    def __init__(self, private, identity, blueprint, partitions, status, invoke, read_status=None, *, read_warm=None):
        self.private = private
        self.identity = identity
        self.blueprint = blueprint
        self.status = status
        self.read_status = read_status or status
        self.read_warm = read_warm
        self.invoke = invoke
        self.maps = {}
        for partition, name in partitions.items():
            self.maps.setdefault(name, []).append(partition)
        self.resources = {resource_name(identity, name): name for name in self.maps}
        self.activity = {}
        self.revision = 0
        self.changed = threading.Condition()
        self.persist()

    def persist(self):
        atomic_write(self.private / "map-demand.json", json.dumps(self.activity))

    def scale(self, name, rows):
        identifiers = []
        for partition in self.maps[name]:
            phase = self.activity.get(partition, {}).get("phase")
            if phase in ("Queued", "Starting") or (phase != "Stopping" and rows.get(partition, {}).get("state") == "running"):
                identifiers.append(partition)
        return {"apiVersion": VERSION, "kind": "ServerSetScale",
                "metadata": {"namespace": self.identity, "name": resource_name(self.identity, name),
                             "resourceVersion": str(self.revision), "annotations": {"igw.funcom.com/map-name": name}},
                "spec": {"replicas": len(identifiers), "partitions": identifiers, "additionalArguments": []}}

    def read(self, resource):
        status = self.read_status()
        rows = {row["partition"]: row for row in status["maps"]}
        with self.changed:
            if resource == "battlegroups/" + self.identity:
                document = copy.deepcopy(self.blueprint)
                document["metadata"].update(name=self.identity, namespace=self.identity, resourceVersion=str(self.revision))
                document["spec"]["stop"] = False
                document["status"] = {"phase": "Ready" if status["gatewayRunning"] else "Stopped",
                                      "size": sum(row["state"] == "running" for row in rows.values()),
                                      "database": {"address": document["spec"]["database"]["template"]["spec"]["deployment"]["spec"]["address"],
                                                   "phase": "Ready" if status["postgresRunning"] else "Stopped"},
                                      "servers": []}
                return document
            if resource == "serversetscales":
                return {"apiVersion": VERSION, "kind": "ServerSetScaleList", "metadata": {},
                        "items": [self.scale(name, rows) for name in self.maps]}
            if resource.startswith(SCALES) and resource[len(SCALES):] in self.resources:
                return self.scale(self.resources[resource[len(SCALES):]], rows)
            raise KeyError(resource)

    def scale_changes(self, name, current, overrides):
        desired = {**current, **overrides}
        wanted, count = desired["partitions"], desired["replicas"]
        if (not isinstance(wanted, list) or type(count) is not int or count != len(wanted)
                or any(type(partition) is not int or partition not in self.maps[name] for partition in wanted)
                or count != len(set(wanted))):
            raise ValueError("The requested partitions do not match this map.")
        additions = set(wanted) - set(current["partitions"])
        removals = set(current["partitions"]) - set(wanted)
        return additions, removals

    def update(self, resource, patch):
        if resource == "battlegroupdirectorstats/" + self.identity:
            return {"apiVersion": VERSION, "kind": "BattleGroupDirectorStats", "metadata": {"name": self.identity}, "spec": {}}
        if not resource.startswith(SCALES) or resource[len(SCALES):] not in self.resources:
            raise KeyError(resource)
        if not isinstance(patch, list) or not 1 <= len(patch) <= 2:
            raise ValueError("Choose the map replica and partition fields.")
        overrides = {}
        for change in patch:
            if (not isinstance(change, dict) or set(change) != {"op", "path", "value"}
                    or change["op"] != "replace" or not isinstance(change["path"], str)):
                raise ValueError("Unsupported map scaling operation.")
            field = {"/spec/replicas": "replicas", "/spec/partitions": "partitions"}.get(change["path"])
            if not field or field in overrides:
                raise ValueError("Unsupported map scaling field.")
            overrides[field] = change["value"]
        name = self.resources[resource[len(SCALES):]]
        # The Director can ask every second to retire an empty Keep Warm map.
        # Return the actual scale for a no-op. Never queue work from the summary.
        if self.read_status is not self.status:
            summary = self.read_status()
            if summary["gatewayRunning"]:
                rows = {row["partition"]: row for row in summary["maps"]}
                with self.changed:
                    scale = self.scale(name, rows)
                    current = scale["spec"]
                    if all(type(value) is type(current[field]) and value == current[field]
                           for field, value in overrides.items()) and all(
                               type(partition) is int for partition in overrides.get("partitions", [])):
                        return scale
                    # Only a complete patch can remove partitions without
                    # relying on a cached replica count or partition list.
                    if (self.read_warm is not None and name not in PRIMARY
                            and overrides.keys() == {"replicas", "partitions"}):
                        additions, removals = self.scale_changes(name, current, overrides)
                        if (removals and not additions
                                and all(rows.get(p, {}).get("state") == "running" and p not in self.activity
                                        for p in removals)
                                and removals <= self.read_warm()):
                            return scale
        # A real change still requires fresh occupancy and health checks.
        status = self.status()
        if not status["gatewayRunning"]:
            raise ValueError("This battlegroup is not accepting map demand.")
        rows = {row["partition"]: row for row in status["maps"]}
        now = time.time()
        with self.changed:
            current = self.scale(name, rows)["spec"]
            additions, removals = self.scale_changes(name, current, overrides)
            if (additions or removals) and name in PRIMARY:
                raise ValueError("Primary maps are managed with the battlegroup controls.")
            for partition in removals:
                row = rows.get(partition, {})
                if row.get("keepWarm") or self.activity.get(partition, {}).get("phase") in ("Queued", "Starting"):
                    raise ValueError("This map must stay available.")
                if row.get("state") == "running" and not can_stop_idle_map(row, now):
                    raise ValueError("The map is occupied or its occupancy is unknown.")
            for partition in additions:
                previous = self.activity.get(partition, {})
                if previous.get("phase") == "Stopping":
                    raise ValueError("Wait for the pending scale-down to finish before reserving this map.")
                if previous.get("phase") == "Failed" and now - previous["at"] < 10:
                    raise ValueError("The last map start failed. Wait for the Director to retry.")
            for partition in additions:
                self.activity[partition] = {"phase": "Queued", "at": now}
            for partition in removals:
                self.activity[partition] = {"phase": "Stopping", "at": now}
            if additions or removals:
                self.revision += 1
                self.persist()
                self.changed.notify()
            return self.scale(name, rows)

    def run_pending(self):
        with self.changed:
            item = next(((partition, state) for phase in ("Queued", "Stopping")
                         for partition, state in self.activity.items() if state["phase"] == phase), None)
            if not item:
                self.changed.wait(2)
                return
            partition, state = item
            phase = state["phase"]
            if phase == "Queued":
                state = {"phase": "Starting", "at": state["at"]}
                self.activity[partition] = state
                self.persist()
        action = "demand-start" if phase == "Queued" else "demand-stop"
        try:
            result = self.invoke(action, partition)
        except (OSError, ValueError, subprocess.SubprocessError):
            result = {"error": "The map lifecycle request could not complete."}
        with self.changed:
            if self.activity.get(partition) is not state:
                return
            error = result.get("error")
            age = time.time() - state["at"]
            if (error == BUSY and age < 120) or (error == IDLE_STOP_RECHECK and phase == "Stopping"
                                                and age < 2 * IDLE_HEARTBEAT_MAX_AGE):
                self.activity[partition] = {"phase": phase, "at": state["at"]}
                self.changed.wait(2 if error == IDLE_STOP_RECHECK else 0.5)
            elif error and phase == "Queued":
                self.activity[partition] = {"phase": "Failed", "at": time.time(), "error": error}
                self.revision += 1
            else:
                # Actual Podman state is authoritative once the request finishes.
                self.activity.pop(partition)
                self.revision += 1
            self.persist()

    def worker(self):
        while True:
            self.run_pending()


def handler(demand, token):
    root = "/apis/" + VERSION + "/namespaces/" + demand.identity + "/"

    class DirectorHandler(BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def reply(self, status, body):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def route(self, patch=False):
            self.connection.settimeout(10)
            if not hmac.compare_digest(self.headers.get("Authorization", "").encode(), b"Bearer " + token):
                return self.reply(401, {"kind": "Status", "status": "Failure", "code": 401})
            path = urlsplit(self.path).path
            if not path.startswith(root):
                return self.reply(404, {"kind": "Status", "status": "Failure", "code": 404})
            try:
                resource = path.removeprefix(root)
                if patch:
                    size = int(self.headers.get("Content-Length", "0"))
                    if not 0 < size <= 65536:
                        raise ValueError("Invalid Director request size.")
                    if resource.startswith(SCALES) and self.headers.get("Content-Type", "").split(";", 1)[0] != "application/json-patch+json":
                        raise ValueError("Unsupported scale request format.")
                    result = demand.update(resource, json.loads(self.rfile.read(size)))
                else:
                    result = demand.read(resource)
            except KeyError:
                return self.reply(404, {"kind": "Status", "status": "Failure", "code": 404})
            except ValueError:
                return self.reply(409, {"kind": "Status", "status": "Failure", "code": 409})
            except (OSError, RuntimeError, subprocess.SubprocessError):
                return self.reply(503, {"kind": "Status", "status": "Failure", "code": 503})
            return self.reply(200, result)

        def do_GET(self):
            return self.route()

        def do_PATCH(self):
            return self.route(patch=True)

    return DirectorHandler


def main():
    import control
    import warm_maps
    import world

    os.umask(0o077)
    if socket.gethostname() != world.OWNER or os.geteuid() != 0:
        raise SystemExit("Run the scaling adapter inside the owned NextGen guest.")
    project = (world.PRIVATE / "project-id").read_text().strip()
    if not re.fullmatch(r"[a-f0-9]{32}", project):
        raise ValueError("Invalid NextGen project.")
    network = world.owned("network", f"dst-{project}-network")
    host = str(ipaddress.IPv4Address(sys.argv[1]))
    if host != network["subnets"][0]["gateway"]:
        raise ValueError("The scaling endpoint must bind to the owned Podman bridge.")
    world_id = (world.PRIVATE / "world-id").read_text().strip()
    address = Path(__file__).with_name("endpoint").read_text().strip()
    template = world.installed_template()
    partitions = world.lifecycle_partitions(template)
    blueprint = template["world"]
    database = blueprint["spec"]["database"]["template"]["spec"]["deployment"]["spec"]
    database.update(gameDatabaseName="dune", user="dune", address=f"dst-{project}-postgres:5432",
                    password=(world.PRIVATE / "dune-app.password").read_text().strip())
    database.pop("superPassword", None)
    database.pop("superUser", None)
    files = blueprint["spec"]["utilities"]["director"]["spec"]["configFiles"]["files"]
    files["director.ini"] = director_config(
        files["director.ini"], set(partitions.values()), fixed_deep_desert=uses_fixed_deep_desert(template),
        stock_deep_desert=restores_stock_deep_desert(template),
    )
    def invoke(action, partition=None):
        return control.invoke(action, world_id, partition, address)
    def guarded(action, partition):
        try:
            return invoke(action, partition)
        except ValueError as exc:
            return {"error": str(exc)}
    # Collapse a burst of Director GETs into one Podman listing. Changes use
    # invoke("status") and the lifecycle worker rechecks under its own lock.
    last_listing = None
    listing_lock = threading.Lock()

    def read_status():
        nonlocal last_listing
        with listing_lock:
            if last_listing is None or time.monotonic() - last_listing[0] >= 0.25:
                listing = world.container_states()
                last_listing = time.monotonic(), listing
            containers = last_listing[1]
        # The Director polls the scale list every second. Only an actual scale
        # request needs full game heartbeats and occupancy validation.
        def state(role):
            return containers.get(f"dst-{project}-{role}", ("not-created", 0))[0]
        return {"gatewayRunning": state("gateway") == "running", "postgresRunning": state("postgres") == "running",
                "maps": [{"partition": partition, "state": state(f"game-{partition}")} for partition in partitions]}
    # Keep Warm may change while the adapter stays up. Read the saved policy
    # only for a potential stop, independently of the cached container listing.
    demand = Demand(world.PRIVATE, world_id, blueprint, partitions, lambda: invoke("status"), guarded,
                    read_status, read_warm=lambda: warm_maps.preferences(partitions))
    token = (world.PRIVATE / "map-demand-token").read_bytes().strip()
    tls = world.PRIVATE / "map-demand-tls" / "addresses" / host
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(tls / "cert.pem", tls / "key.pem")
    with ThreadingHTTPServer((host, PORT), handler(demand, token)) as server:
        server.socket = context.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=demand.worker, daemon=True).start()
        threading.Thread(target=monitor_director, args=(world, f"dst-{project}"), daemon=True).start()
        server.serve_forever()


if __name__ == "__main__":
    main()
