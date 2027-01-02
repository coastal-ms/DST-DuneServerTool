"""Host the existing, verified Atlas bundle privately on the selected guest."""
import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import tempfile
import time
from urllib.parse import urlsplit
from zipfile import BadZipFile, ZipFile

import world

# Trust the same manifest as the bundled Windows Atlas. An upload cannot
# introduce an executable or change a single installed byte.
MANIFEST_SHA = "f446db6e8d2875cd7d54d810c3f44c4219fc4b34eac2f36bedbf5cce3aab1b2c"
PREVIOUS_RUNTIMES = ("runtime-54763607f4b779b8", "runtime-9237c52f1b094e36", "runtime-7936ca7d537ad863", "runtime-6bd22ba79bbd71de", "runtime-f9fe4eb572a31af1", "runtime-ba5856c21fff3522", "runtime-baea3d3ffec48985")
UNIT = "dst-nextgen-atlas.service"
TEMP_DIRECTORY = "dst-nextgen-atlas"
BUNDLE_LIMIT = 64 * 1024 * 1024
RESOURCE_LIMIT = 20 * 1024 * 1024
POST_PATHS = {"/preferences", "/refresh", "/live/start", "/live/stop", "/viewer"}
GET_PATHS = {"/", "/state", "/positions", "/tracks", "/preferences", "/marker-icons", "/pois", "/collection-status",
             "/gathering", "/gathering/HaggaBasin", "/gathering/PolarCap_1"}


def data():
    return world.PRIVATE / "atlas"


def runtime():
    return data() / ("runtime-" + MANIFEST_SHA[:16])

def available_runtime():
    current = runtime()
    if (current / "verified").is_file():
        return current
    for name in PREVIOUS_RUNTIMES:
        previous = data() / name
        if (previous / "verified").is_file():
            return previous
    return None


def stop():
    subprocess.run(["systemctl", "stop", UNIT], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8)


def installed():
    return available_runtime() is not None


def enabled():
    return (data() / "enabled").is_file()


def ready():
    current = available_runtime()
    if current is None:
        return None
    root = current / "atlas"
    try:
        status = json.loads((root / "ready.json").read_text())
        endpoint = urlsplit(status["url"])
        if (endpoint.scheme != "http" or endpoint.hostname != "127.0.0.1" or endpoint.path != "/"
                or not endpoint.port or not re.fullmatch(r"key=[A-Za-z0-9_-]{24,128}", endpoint.query)):
            return None
        main = subprocess.run(["systemctl", "show", "-p", "MainPID", "--value", UNIT],
                              check=True, capture_output=True, text=True, timeout=4).stdout.strip()
        if main != str(status["pid"]):
            return None
        return endpoint
    except (OSError, KeyError, ValueError, subprocess.SubprocessError):
        return None


def start(project):
    endpoint = ready()
    if endpoint:
        return endpoint
    root = available_runtime()
    if not enabled() or root is None:
        raise ValueError("Enable the VM-hosted Live Map in Settings first.")
    if subprocess.run(["systemctl", "is-active", "--quiet", UNIT], timeout=4).returncode != 0:
        (root / "atlas" / "ready.json").unlink(missing_ok=True)
        options = {
            "DST_MAP_ROOT": root / "atlas", "DST_ATLAS_APP_ROOT": root,
            "DST_ATLAS_PORT": "0", "DST_ATLAS_PREFERENCES_ROOT": data() / "settings",
            "DST_ATLAS_SNAPSHOT_ROOT": data() / "snapshots", "DST_ATLAS_PROFILE_ROOT": data() / "profiles",
            "DST_ATLAS_GAME_PREFIX": "dst-" + project, "DST_ATLAS_READERS": root / "readers",
            "PATH": str(root / "bin") + ":/usr/sbin:/usr/bin:/sbin:/bin",
            "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1",
            "TMPDIR": "/run/" + TEMP_DIRECTORY,
        }
        # Podman exec needs the host storage mounts after a database restart.
        # PrivateTmp creates a separate mount namespace that loses those mounts.
        command = ["systemd-run", "--quiet", "--collect", "--unit", UNIT,
                   "--property=NoNewPrivileges=yes", "--property=UMask=0077", "--property=MemoryMax=256M",
                   f"--property=CPUQuota={5 * len(os.sched_getaffinity(0))}%", "--property=Nice=10",
                   "--property=RuntimeDirectory=" + TEMP_DIRECTORY, "--property=RuntimeDirectoryMode=0700"]
        for key, value in options.items():
            command += ["--setenv", f"{key}={value}"]
        subprocess.run(command + ["/usr/bin/python3", str(root / "atlas/server.py")], check=True, timeout=8)
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        if endpoint := ready():
            return endpoint
        time.sleep(.25)
    raise ValueError("The selected VM map collector did not become ready.")


def extract(file, stage):
    with ZipFile(file) as bundle:
        manifest_info = bundle.getinfo("manifest.json")
        if manifest_info.file_size > 65536:
            raise ValueError("The map manifest is invalid.")
        manifest_bytes = bundle.read(manifest_info)
        if hashlib.sha256(manifest_bytes).hexdigest() != MANIFEST_SHA:
            raise ValueError("The Windows map bundle does not match the installed NextGen runtime.")
        manifest = json.loads(manifest_bytes)
        records = {entry.filename: entry for entry in bundle.infolist()}
        if len(records) != len(bundle.infolist()) or set(records) != set(manifest["files"]) | {"manifest.json"}:
            raise ValueError("The map bundle contains missing or unexpected files.")
        if sum(item.file_size for item in records.values()) > BUNDLE_LIMIT:
            raise ValueError("The map bundle exceeds its extraction limit.")
        atlas = stage / "atlas"
        for name, expected in manifest["files"].items():
            entry = records[name]
            if (not re.fullmatch(r"[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*", name)
                    or set(Path(name).parts).intersection({".", ".."})
                    or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError("Invalid shipped Atlas path.")
            contents = bundle.read(entry)
            if hashlib.sha256(contents).hexdigest() != expected:
                raise ValueError("A shipped Atlas file did not match its manifest.")
            target = atlas / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(contents)
        for source, target in manifest["bootstrapContexts"].items():
            shutil.copyfile(atlas / source, atlas / target)
        readers = stage / "readers"
        readers.mkdir()
        for name in ("scan", "bulk"):
            payload = base64.b64decode((atlas / ("reader-" + name + ".b64")).read_text().strip(), validate=True)
            (readers / name).write_bytes(payload)
            (readers / name).chmod(0o700)
        bin_dir = stage / "bin"
        bin_dir.mkdir()
        for name, command in (("sudo", 'exec "$@"'),
                              ("pwsh", 'exec /usr/bin/python3 /opt/dst-nextgen-preview/atlas_adapter.py "$@"')):
            entry = bin_dir / name
            entry.write_text("#!/bin/sh\n" + command + "\n")
            entry.chmod(0o700)
        (stage / "verified").touch()


def install(project, request, source):
    if (not isinstance(request, dict) or request.keys() != {"sizeBytes", "sha256"}
            or type(request["sizeBytes"]) is not int or not 1 <= request["sizeBytes"] <= BUNDLE_LIMIT
            or not isinstance(request["sha256"], str) or not re.fullmatch(r"[a-f0-9]{64}", request["sha256"])):
        raise ValueError("Choose a valid shipped map bundle.")
    directory = data()
    directory.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryFile(dir=directory) as bundle:
        remaining = request["sizeBytes"]
        digest = hashlib.sha256()
        while remaining:
            chunk = source.read(min(65536, remaining))
            if not chunk:
                raise ValueError("The map upload ended early.")
            bundle.write(chunk)
            digest.update(chunk)
            remaining -= len(chunk)
        if digest.hexdigest() != request["sha256"]:
            raise ValueError("The map upload checksum differs.")
        bundle.seek(0)
        with tempfile.TemporaryDirectory(prefix="install-", dir=directory) as temp:
            stage = Path(temp) / "verified"
            stage.mkdir(mode=0o700)
            try:
                extract(bundle, stage)
            except (BadZipFile, KeyError) as exc:
                raise ValueError("The map archive is invalid.") from exc
            target = runtime()
            previous = Path(temp) / "previous"
            was_enabled = enabled()
            active = available_runtime()
            # The service can outlive its verified bundle. Stop the owned
            # unit before switching the bundle even when no runtime resolves.
            stop()
            if subprocess.run(["systemctl", "is-active", "--quiet", UNIT], timeout=4).returncode == 0:
                raise ValueError("The current map collector did not stop for repair.")
            if target.exists():
                target.rename(previous)
            stage.rename(target)
            (directory / "enabled").touch(mode=0o600)
            try:
                return state(project)
            except (ValueError, OSError, subprocess.SubprocessError):
                stop()
                target.rename(stage)
                if previous.exists():
                    previous.rename(target)
                if not was_enabled:
                    (directory / "enabled").unlink(missing_ok=True)
                elif active is not None:
                    try:
                        start(project)
                    except (ValueError, OSError, subprocess.SubprocessError):
                        pass
                raise


def state(project, remove=False):
    if remove:
        (data() / "enabled").unlink(missing_ok=True)
        stop()
    if not enabled():
        return {"available": False, "enabled": False, "phase": "not-installed", "reasonCode": "helper-not-enabled"}
    if not installed():
        return {"available": False, "enabled": True, "phase": "error", "reasonCode": "package-unavailable",
                "error": "Repair the VM-hosted Live Map to install its current bundle."}
    # An obsolete service may no longer start on this guest. Let the
    # paired management client replace it without requiring a healthy old API.
    try:
        endpoint = start(project)
        status, _, body = forward(endpoint, "GET", "/collection-status", {}, None)
        if status != 200:
            raise ValueError("The map collector status could not be read.")
        collection = json.loads(body)
        if not isinstance(collection, dict) or 'live' not in collection:
            raise ValueError('Invalid map collector status.')
    except (ValueError, OSError, subprocess.SubprocessError, http.client.HTTPException):
        if available_runtime() == runtime():
            raise
        return {"available": False, "enabled": True, "updateAvailable": True, "phase": "error"}
    return {**collection, "updateAvailable": available_runtime() != runtime(), "available": True, "enabled": True, "phase": "ready",
            "mode": "live" if collection["live"] else "snapshot", "url": "/api/v1/maps/atlas/view"}


def forward(endpoint, method, path, headers, packet):
    connection = http.client.HTTPConnection("127.0.0.1", endpoint.port, timeout=12)
    try:
        connection.request(method, path + "?" + endpoint.query, body=packet, headers=headers)
        response = connection.getresponse()
        if response.length is not None and response.length > RESOURCE_LIMIT:
            raise ValueError("The map resource is too large.")
        body = response.read(RESOURCE_LIMIT + 1)
        if len(body) > RESOURCE_LIMIT:
            raise ValueError("The map resource is too large.")
        return response.status, {key: response.getheader(key) for key in
                                ("Content-Type", "Content-Encoding", "ETag")}, body
    finally:
        connection.close()


def resource(project, request):
    if not isinstance(request, dict) or request.keys() != {"method", "path", "viewer", "etag", "gzip", "body", "scope"}:
        raise ValueError("Choose a valid map resource.")
    method, path = request["method"], request["path"]
    if not isinstance(path, str) or not (
            method == "POST" and path in POST_PATHS or method == "GET" and (
                path in GET_PATHS or re.fullmatch(r"/(gathering/(DeepDesert|HaggaBasin|PolarCap_1)/[A-Za-z]+|"
                                                  r"bases/[0-9]{1,20}[.](svg|json)|icons/[a-z0-9-]+[.](svg|png|webp))", path))):
        raise ValueError("Unknown map resource.")
    viewer, etag, scope = request["viewer"], request["etag"], request["scope"]
    if (not isinstance(viewer, str) or viewer and not re.fullmatch(r"[A-Za-z0-9_-]{16,80}", viewer)
            or not isinstance(etag, str) or etag and not re.fullmatch(r'"[a-f0-9]{64}"', etag)
            or not isinstance(scope, str)
            or not re.fullmatch(r"local-host|remote-viewer|player-viewer|(?:user|player)-[a-f0-9]{64}", scope)
            or type(request["gzip"]) is not bool):
        raise ValueError("Invalid map request identity.")
    if scope != "local-host" and method == "POST" and path not in ("/preferences", "/viewer"):
        raise ValueError("Open DST on the host to manage live map collection.")
    preference_user = scope.replace("player-", "user-", 1) if scope.startswith("player-") and scope != "player-viewer" else scope
    headers = {"X-DST-Atlas-Timing": "local" if scope == "local-host" else "remote",
               "X-DST-Atlas-Players": "denied" if scope.startswith("player-") else "allowed",
               "X-DST-Atlas-User": preference_user}
    if viewer:
        headers["X-DST-Atlas-Viewer"] = viewer
    if etag:
        headers["If-None-Match"] = etag
    if request["gzip"]:
        headers["Accept-Encoding"] = "gzip"
    packet = None
    if method == "POST":
        packet = json.dumps(request["body"] if request["body"] is not None else {}).encode()
        if len(packet) > 40960:
            raise ValueError("The map request is too large.")
        headers["Content-Type"] = "application/json"
    endpoint = ready() or start(project)
    status, result_headers, body = forward(endpoint, method, path, headers, packet)
    return {"status": status, "headers": result_headers, "data": base64.b64encode(body).decode()}
