"""Allowlisted lifecycle operations for an already paired NextGen world."""
import base64
import binascii
import fcntl
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import world
import chat_commands
import director_settings
import atlas_control
import base_backup_guard
import cross_map_restore
import boot_recovery
import vehicle_deletion
import game_broadcast
import player_inventory
import player_population
import map_demand
import local_loopback
import map_memory
import operator_access
import regis_tanks
import restart_schedule
import sietches
import token_rotation
import storage_control
import user_ini
import update_status
import update_install
import vm_health
import warm_maps
import web_tools
import world_backup
import world_restart
from world_template import validate_profile

INACTIVE_STATES = {"not-created", "created", "configured", "exited", "stopped"}


def stop_running_container(name):
    container = world.owned("container", name)
    if container and container["State"]["Running"]:
        world.podman("stop", "--time", "15", name)


def stop_map_for_shutdown(name):
    stop_time = None
    container = world.owned("container", name)
    if container and container["State"]["Running"]:
        # Match the existing final-save window used for idle map shutdown.
        grace = map_demand.IDLE_SHUTDOWN_GRACE
        started = time.monotonic()
        world.podman("stop", "--time", str(grace), name, timeout=grace + 15)
        stop_time = time.monotonic() - started
    container = world.owned("container", name)
    state = container["State"] if container else {}
    if not state:
        return "container status unavailable"
    if state.get("Running"):
        return "still running"
    if state.get("OOMKilled"):
        return "out of memory"
    if state.get("Status") not in ("exited", "stopped"):
        return "stop not confirmed"
    code = state.get("ExitCode")
    if type(code) is not int:
        return "exit code unavailable"
    if code in (0, 143):
        return None
    timing = f" after {stop_time:.1f}s (grace period {grace}s)" if stop_time is not None else ""
    return f"exit code {code}{timing}"


class MapShutdownError(ValueError):
    """The gateway stopped, but at least one map did not exit cleanly."""


def stop_battlegroup_containers(services, maps):
    stop_running_container(services[0])
    failed = {}
    if maps:
        with ThreadPoolExecutor(max_workers=len(maps)) as executor:
            jobs = {name: executor.submit(stop_map_for_shutdown, name) for name in maps}
            for name, job in jobs.items():
                try:
                    reason = job.result()
                except subprocess.TimeoutExpired:
                    reason = "timed out"
                except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
                    reason = "stop command failed or status unavailable"
                if reason:
                    failed[name.rsplit("-", 1)[-1]] = reason
    if failed:
        details = "; ".join(f"{partition}: {reason}" for partition, reason in failed.items())
        raise MapShutdownError(f"Maps did not stop cleanly (partitions: {', '.join(failed)}). "
                               f"Shared services were left running. {details}.")

    for name in services[1:]:
        stop_running_container(name)


def director_diagnostic_log(log):
    # Full IGWO snapshots can take over 60 KB each. Keep the timestamp and
    # make the omission visible without copying config into the support ZIP.
    lines = []
    for line in log.splitlines():
        stamp, _, message = line.partition(" ")
        if message.startswith('{') and '"BattleGroup"' in message[:160]:
            try:
                snapshot = json.loads(message)
            except ValueError:
                pass
            else:
                if snapshot.get("kind") == "BattleGroup":
                    line = f"{stamp} [Battlegroup snapshot omitted]"
        lines.append(line)
    return "\n".join(lines)


def export_logs(names):
    sections = []
    private_values = []
    for filename in ("funcom-lab-token", "server-commands.auth", "dune-app.password",
                     "postgres-admin.password", "gateway-api.key", "rmq-auth.secret", "director-login.secret"):
        try:
            value = (world.PRIVATE / filename).read_text().strip()
        except FileNotFoundError:
            continue
        if value:
            private_values.append(value)
    for name in names:
        if not world.owned("container", name):
            continue
        try:
            result = subprocess.run(
                ["podman", "logs", "--tail", "2000" if name.endswith("-director") else "250",
                 "--timestamps", name],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=3,
            )
        except subprocess.TimeoutExpired:
            sections.append(f"=== {name} ===\nLog collection timed out.")
            continue
        if result.returncode:
            sections.append(f"=== {name} ===\nLogs unavailable.")
            continue
        log = result.stdout.decode("utf-8", errors="replace")
        if name.endswith("-director"):
            log = director_diagnostic_log(log)
        for value in private_values:
            log = log.replace(value, "[redacted]")
        sections.append(f"=== {name} ===\n{log[-128 * 1024:]}")
    if not sections:
        raise ValueError("The selected NextGen world has no containers to export.")
    return "\n\n".join(sections)


def invoke(action, expected, partition, address, payload=None):
    if os.geteuid() != 0 or socket.gethostname() != world.OWNER:
        raise ValueError("Control requires the local NextGen guest.")
    # Serialize timer jobs with each other and with on-demand backups. Take
    # this lock before reading the world or acquiring control.lock, so a
    # waiting job holds no resources needed by the job already in progress.
    # Other administrative actions keep their normal fail-fast behavior.
    if action in ("backup-create", "backup-tick", "restart-tick", "restart-notice"):
        queued_at = time.monotonic()
        with (world.PRIVATE / "backup-restart.lock").open("a") as queue:
            mode = fcntl.LOCK_EX
            if action == "backup-create":
                mode |= fcntl.LOCK_NB
            try:
                fcntl.flock(queue, mode)
            except BlockingIOError:
                raise ValueError("A NextGen operation is already in progress.") from None
            return _invoke(action, expected, partition, address, payload, queued_at)
    return _invoke(action, expected, partition, address, payload)


def _invoke(action, expected, partition, address, payload, queued_at=None):
    if (world.PRIVATE / "world-id").read_text().strip() != expected:
        raise ValueError("The requested world does not match this guest.")
    project = (world.PRIVATE / "project-id").read_text().strip()
    if not re.fullmatch(r"[0-9a-f]{32}", project):
        raise ValueError("Invalid NextGen project identity.")
    prefix = f"dst-{project}"
    template = world.installed_template()
    maps_by_partition = world.lifecycle_partitions(template)
    if partition is not None and partition not in maps_by_partition:
        raise ValueError("The requested partition is not installed in this world.")
    profile = world.profile(address)
    address = profile["address"]
    game_broker = f"{prefix}-rmq-game"
    services = [f"{prefix}-{role}" for role in ("gateway", "director", "text-router", "rmq-game", "rmq-admin", "postgres")]

    def scheduled_status():
        # Scheduled maintenance disconnects all players. Only lifecycle state
        # is needed here, even if the roster or heartbeat is unavailable.
        containers = world.container_states()
        return {
            "gatewayRunning": containers.get(services[0], ("", 0))[0] == "running",
            "maps": [{"partition": part,
                      "state": containers.get(f"{prefix}-game-{part}", ("not-created", 0))[0]}
                     for part in maps_by_partition],
        }

    def report():
        containers = world.container_states()
        names = sietches.settings(world.PRIVATE)
        director = services[1]
        warm = warm_maps.preferences(maps_by_partition)
        queue = warm_maps.queue_state()
        gateway_started = containers.get(services[0], ("", 0))[1]
        demand = map_demand.read_activity(world.PRIVATE)
        beats = world.recent_heartbeats(director) if containers.get(director, ("", 0))[0] == "running" else {}
        running_since = {}
        for partition in maps_by_partition:
            state, started = containers.get(f"{prefix}-game-{partition}", ("", 0))
            if state == "running":
                running_since[partition] = started
        arrivals = player_population.confirmed_arrivals(beats, running_since, time.time())
        database_running = containers.get(services[-1], ("", 0))[0] == "running"
        population = player_population.read(
            lambda sql: world.psql(services[-1], sql, quiet=True, timeout=2.5), maps_by_partition, arrivals,
        ) if database_running else None
        maps = []
        for partition, name in maps_by_partition.items():
            state, started = containers.get(f"{prefix}-game-{partition}", ("not-created", 0))
            row = {"map": name, "partition": partition, "state": state, "gameReady": None,
                   "keepWarm": partition in warm if partition in warm_maps.optional_partitions(maps_by_partition) else state == "running"}
            if name in ("Survival_1", "DeepDesert_1"):
                row["displayName"] = sietches.name_for(names, partition, name)
            activity = demand.get(partition, {})
            if activity.get("phase") == "Failed" and not warm_maps.attempt_is_current(
                    queue, partition, activity.get("at", 0), gateway_started):
                activity = {}
            if activity.get("phase") != "Failed" or state != "running":
                row["demandPhase"] = activity.get("phase")
                if activity.get("error"):
                    row["startupError"] = activity["error"]
            if state == "running" and started > 0:
                row["ageSeconds"] = max(0, int(time.time()) - started)
            if (partition in warm and state in ("exited", "stopped") and started > 0
                    and warm_maps.attempt_is_current(queue, partition, started, gateway_started)):
                container = world.owned("container", f"{prefix}-game-{partition}")
                details = container["State"] if container else {}
                if details.get("OOMKilled"):
                    row["startupError"] = f"{name} exceeded its memory limit."
                elif details.get("ExitCode") not in (None, 0, 143):
                    row["startupError"] = f"{name} exited with code {details['ExitCode']}."
            beat = beats.get(partition)
            if state == "running":
                if beat and beat["observedAt"] < started + 1:
                    beat = None
                row.update(player_population.for_map(partition, beat, population))
            maps.append(row)
        try:
            build = update_status.read()
            game_update = {"available": build["updateAvailable"], "installedBuild": build["installedBuild"],
                           "latestBuild": build["latestBuild"], "checkedAt": build["checkedAt"]}
        except (OSError, ValueError):
            game_update = None
        try:
            update_progress = update_install.progress()
        except (OSError, ValueError):
            update_progress = {}
        return {
            "name": profile["name"], "backend": "podman", "worldId": expected, "maps": maps,
            "funcomUpdate": game_update,
            "updateProgress": update_progress,
            "warmQueue": queue.get("message", "") if any(row["keepWarm"] and row["gameReady"] is not True
                                                           for row in maps if row["partition"] in warm) else "",
            "warmQueuePhase": queue.get("phase", ""),
            "warmQueueSequenced": queue.get("sequence") is True,
            "warmQueuePartitions": queue.get("partitions", []),
            "guestUptime": int(float(Path("/proc/uptime").read_text().split()[0])),
            "postgresRunning": database_running,
            "directorRunning": containers.get(director, ("", 0))[0] == "running",
            "gatewayRunning": containers.get(services[0], ("", 0))[0] == "running",
            "publicAddress": profile.get("publicAddress", ""),
            "datacenterId": profile.get("datacenterId", "dune-testing"),
            "bootRecovery": boot_recovery.state(world),
            "gatewayStartedAt": gateway_started,
            "worldRunning": any(containers.get(name, ("not-created", 0))[0] not in INACTIVE_STATES for name in services)
            or any(row["state"] not in INACTIVE_STATES for row in maps),
        }

    def deep_desert_pvp(status, request=None):
        current = user_ini.snapshot(world.PRIVATE, world.ASSETS, project)
        template = world.installed_template()
        definitions = {row["id"]: row for row in template["partitions"] if row["map"] == "DeepDesert_1"}
        instances = [
            {"partitionId": row["partition"], "map": row["map"], "phase": "Running",
             "dimension": definitions[row["partition"]]["dimension"], "ready": row["gameReady"] is True,
             "gamePort": profile["gamePortBase"] + row["partition"] - 1,
             "serverDisplayName": row.get("displayName") or profile["name"]}
            for row in status["maps"] if row["map"] == "DeepDesert_1" and row["state"] == "running"
            and row["partition"] in definitions
        ]
        if request is not None:
            if not user_ini.preference(world.PRIVATE)["enabled"]:
                raise ValueError("Enable DST configuration management before saving Deep Desert PvP.")
            current = user_ini.stage_deep_desert_pvp(
                world.PRIVATE, world.ASSETS, project, current, set(definitions),
                {row["partitionId"] for row in instances}, request,
            )
        return {**identity, "gameIni": current["files"]["game"], "revision": current["revision"],
                "configuredPartitionIds": sorted(definitions), "instances": instances}

    def stop_targets(running):
        targets = [f"{prefix}-game-{row['partition']}" for row in running]
        if partition is None:
            stop_battlegroup_containers(services, targets)
            map_demand.stop_adapter(world.PRIVATE)
        else:
            for name in targets:
                stop_running_container(name)

    def start_targets():
        args = [sys.executable, str(Path(world.__file__)), "start", "--address", address]
        if partition is not None:
            args += ["--partition", str(partition)]
        result = subprocess.run(args, capture_output=True, text=True, timeout=145)
        if result.returncode:
            if "Insufficient guest memory" in result.stderr:
                raise ValueError("There is insufficient guest RAM for the requested maps and the safety reserve.")
            swap_error = next((line.partition("NextGen swap: ")[2] for line in result.stderr.splitlines()
                               if line.startswith("RuntimeError: NextGen swap: ")), "")
            if swap_error:
                raise ValueError(swap_error)
            raise ValueError("NextGen startup failed. Check the guest runtime before retrying.")
        if partition is None:
            warm_maps.queue(expected)

    def stop_for_scheduled_update():
        # Staging can take minutes. Refresh the map list before stopping.
        current = scheduled_status()
        if not current["gatewayRunning"] or any(
                row["state"] not in INACTIVE_STATES and row["state"] != "running" for row in current["maps"]):
            raise ValueError("The battlegroup changed state while staging the scheduled update.")
        warm_maps.reset_queue()
        stop_targets([row for row in current["maps"] if row["state"] == "running"])

    def stop_for_maintenance(database, *, require_empty=True):
        current = report()
        running = [row for row in current["maps"] if row["state"] == "running"]
        if require_empty:
            now = time.time()
            waiting = [row for row in current["maps"] if row["state"] not in INACTIVE_STATES
                       and not map_demand.map_is_empty(row, now)]
            if waiting:
                maps = ", ".join(f"{row.get('displayName') or row['map']} (partition {row['partition']})"
                                 for row in waiting)
                raise ValueError(f"Still waiting for a fresh zero-player report from {maps}. "
                                 "In Server Overview, wait until the listed maps are ready and empty, then retry.")
            if current["postgresRunning"] and world.psql(
                    database, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline');",
                    user="postgres") != "t":
                raise ValueError("Every player must be fully logged out of the selected battlegroup.")
        elif any(row["state"] not in INACTIVE_STATES and row["state"] != "running" for row in current["maps"]):
            raise ValueError("Wait for the maps to finish their current transition before restarting.")
        warm_maps.reset_queue()
        stop_targets(running)

    def stop_before_world_change(recover_running, *, require_empty=True):
        # No world settings have been written yet. Only recover the running world
        # after every map has exited, never while a stop may still be in flight.
        try:
            stop_for_maintenance(services[-1], require_empty=require_empty)
        except MapShutdownError as error:
            message = f"{error} No settings were changed."
            try:
                current = report()
                if (not recover_running or current["gatewayRunning"]
                        or any(row["state"] not in INACTIVE_STATES for row in current["maps"])):
                    raise ValueError("Shutdown incomplete")
                start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                raise ValueError(f"{message} Check Server Overview. If the gateway is stopped and no maps "
                                 "are running, use Start Battlegroup in Server Settings > Management & Recovery.") from error
            raise ValueError(f"{message} The battlegroup is starting with its previous settings. "
                             "To retry, stop the battlegroup first and wait for Stopped in Server Overview.") from error

    def director_snapshot(request=None):
        names = sorted(set(maps_by_partition.values()))
        memory = {**map_memory.stock_limits(template),
                  **map_memory.overrides(world.PRIVATE, template, names)}
        keep_warm = warm_maps.preferences(maps_by_partition)
        sets = []
        for name in names:
            partitions = sorted(partition for partition, map_name in maps_by_partition.items() if name == map_name)
            sets.append({
                "map": name,
                "partitions": partitions,
                "keepWarm": [partition for partition in partitions if partition in keep_warm],
                "resources": {"limits": {"memory": f"{memory[name] // map_memory.MIB}Mi"}},
            })
        context = {
            "blueprint": director_settings.review_blueprint(template["world"]),
            "address": profile["address"],
            "publicAddress": profile.get("publicAddress", ""),
            "gamePortBase": profile["gamePortBase"],
            "datacenterId": profile.get("datacenterId", "dune-testing"),
            "region": profile["region"],
            "maps": names,
            "serverSets": sets,
        }
        return {**identity, **director_settings.snapshot(world, template, services[1], request, context)}

    if action == "status":
        return report()
    identity = {"backend": "podman", "worldId": expected}
    if action == "director-settings-read":
        return director_snapshot()
    if action == "public-address":
        public = world.detect_public_address(profile)
        advertised = {}
        for name, service, field, key in (
            ("director", services[1], "Env", "HOST_DATACENTER_IP_ADDRESS="),
            ("gateway", services[0], "Cmd", "--RMQGameHostname="),
        ):
            container = world.owned("container", service)
            if container and container["State"]["Running"]:
                values = container.get("Config", {}).get(field) or []
                advertised[name] = next((value[len(key):] for value in values if value.startswith(key)), "")
        return {**identity, "publicAddress": public, "advertised": advertised}
    if action == "base-backup-guard-read":
        database = services[-1]
        container = world.owned("container", database)
        query = (lambda sql: world.psql(database, sql, user="postgres")) if container and container["State"]["Running"] else None
        return {**base_backup_guard.state(world.PRIVATE, query), **identity}
    if action == "cross-map-restore-read":
        database = services[-1]
        container = world.owned("container", database)
        if not container or not container["State"]["Running"]:
            return {**identity, "ok": True, "available": False, "message": "Start the battlegroup to read this setting."}
        state = cross_map_restore.change(lambda sql: world.psql(database, sql, quiet=True, timeout=18))
        return {**identity, **state}
    if action == "deep-desert-pvp-read":
        return deep_desert_pvp(report())
    if action == "warm-sequence-read":
        return {**identity, **warm_maps.sequencing()}
    if action in ("ini-backups", "ini-backup-download"):
        return {**identity, **user_ini.ini_backups(world.PRIVATE, action, payload)}
    if action == "map-ini-read":
        return {**identity, **user_ini.map_snapshot(world.PRIVATE, world.ASSETS, project, partition)}
    if action == "map-memory-read":
        return {**identity, **memory_snapshot(prefix, template, maps_by_partition)}
    if action in ("services-list", "service-details"):
        status = report()
        return {**identity, **service_inspection(prefix, expected, services, status, payload)}
    if action == "atlas-resource":
        return {**identity, **atlas_control.resource(project, payload)}
    if action == "atlas-status":
        return {**identity, **atlas_control.state(project)}
    if action == "chat-queue":
        # The bounded observer can poll while unrelated save operations run.
        return {**identity, **chat_commands.queue(game_broker, payload)}
    if action == "vm-health":
        return {**identity, **vm_health.health(world)}
    if action == "storage-inspect":
        return {**identity, "data": storage_control.inspect()}
    if action == "storage-status":
        return {**identity, "data": storage_control.status()}
    if action == "storage-metadata":
        storage_control.metadata(payload)
        return None
    if action == "fls-status":
        return {**identity, "state": token_rotation.status(world.PRIVATE)}
    if action == "sietches-read":
        live = {row["partition"]: row["state"] == "running" for row in report()["maps"]}
        return {**identity, **sietches.overview(world.PRIVATE, world.world_template(), expected, live)}
    if action in ("regis-status", "regis-support"):
        build = regis_tanks.game_build(regis_tanks.stock_image(world))
        result = regis_tanks.status(world.PRIVATE, build)
        if action == "regis-support":
            if result["compatible"]:
                hagga = next((row for row in report()["maps"] if row["partition"] == 1), {})
                result["enabled"] = regis_tanks.ready(world, build, f"{prefix}-game-1", hagga.get("gameReady") is True)
                if not result["enabled"]:
                    result["message"] = "Regis Tank grants require a ready Hagga server with verified compatibility files."
            else:
                result["enabled"] = False
        return {**identity, **result}
    if action == "world-restart-status":
        return {**identity, "state": world_restart.read()}
    if action == "world-research-snapshot":
        return {**identity, "snapshot": world_restart.research_snapshot(expected)}
    if action == "db-info":
        return {**identity, **world_backup.database_info(services[-1])}
    if action == "db-query" and isinstance(payload, dict) and payload.get("readOnly") is True:
        return {**identity, "query": world_backup.database_query(services[-1], payload)}
    if action == "players-list":
        return {**identity, "players": world.player_list(services[-1])}
    if action == "repair-info":
        return {**identity, **world.repair_info(services[-1], payload)}
    if action == "player-stats":
        return {**identity, "stats": world.player_stats(services[-1], payload)}
    if action == "player-specs":
        return {**identity, "specs": world.player_specs(services[-1], payload)}
    if action == "player-export":
        return {**identity, "query": world_backup.player_export(services[-1], payload)}
    if action == "player-detail":
        return {**identity, **world.player_detail(services[-1], payload)}
    if action == "players-online":
        return {**identity, "players": world.player_roster(services[-1])}
    if action == "backup-download":
        world_backup.download(payload)
        return None
    if action == "update-status":
        return {**identity, **update_status.read(), "operation": update_install.journal()}
    if action == "restart-schedule-read":
        return {**restart_schedule.report(), **identity, **update_status.read()}
    if action == "backup-list":
        return {**identity, **world_backup.inventory()}
    if action == "backup-schedule":
        return {**identity, **world_backup.backup_schedule(expected)}
    if action == "logs-export":
        names = services + [f"{prefix}-game-{partition}" for partition in maps_by_partition]
        return {**identity, "logs": export_logs(names)}
    if action == "ini-read":
        status = report()
        return {**identity, **user_ini.snapshot(world.PRIVATE, world.ASSETS, project),
                **user_ini.preference(world.PRIVATE), "stopped": not status["worldRunning"],
                "serverPodCount": sum(row["state"] == "running" for row in status["maps"])}
    if action == "ini-defaults":
        container = f"{prefix}-game-1"
        if not world.owned("container", container):
            raise ValueError("Start Hagga Basin once to make the installed game defaults available.")
        defaults = {}
        with tempfile.TemporaryDirectory(prefix="dst-defaults-") as temporary:
            for file, name in (("game", "DefaultGame.ini"), ("engine", "DefaultEngine.ini")):
                output = Path(temporary) / name
                subprocess.run(
                    ["podman", "cp", f"{container}:/home/dune/server/DuneSandbox/Config/{name}", str(output)],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=True,
                )
                if output.is_symlink() or not output.is_file() or output.stat().st_size > 4 * 1024 * 1024:
                    raise ValueError("The installed game defaults could not be read.")
                defaults[file] = output.read_text(encoding="utf-8-sig")
        return {**identity, **user_ini.snapshot(world.PRIVATE, world.ASSETS, project),
                "defaults": defaults, "source": "Hagga Basin"}
    # Browser relays share a dedicated lock. They never start or stop a game.
    if action == "web-link":
        with (world.PRIVATE / "web-link.lock").open("a") as relay_lock:
            fcntl.flock(relay_lock, fcntl.LOCK_EX)
            if not isinstance(payload, dict) or payload.keys() != {"tool", "client"} or payload.get("tool") not in ("fileBrowser", "director") or not isinstance(payload.get("client"), str):
                raise ValueError("Select a NextGen web interface.")
            if payload["tool"] == "director":
                if not report()["directorRunning"]:
                    raise ValueError("Start the NextGen battlegroup before opening Director.")
                port = profile["gamePortBase"] + 1000
            else:
                port = web_tools.start_file_browser(world, project, template)
            return {**identity, **web_tools.create_link(payload["tool"], address, payload["client"], port)}
    with (world.PRIVATE / "control.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("A NextGen operation is already in progress.") from None
        enable_management = False
        # Only the guest systemd shutdown unit calls this action. The SSH
        # allowlist and request parser never expose it.
        if action == "host-shutdown":
            current = report()
            if current["worldRunning"]:
                warm_maps.reset_queue()
                stop_targets([row for row in current["maps"] if row["state"] == "running"])
            return identity
        if action == "boot-recovery-save":
            if (not isinstance(payload, dict) or payload.keys() not in ({"enabled"}, {"enabled", "hostStart", "hostStop"})
                    or type(payload["enabled"]) is not bool
                    or any(not isinstance(payload.get(key, ""), str) for key in ("hostStart", "hostStop"))):
                raise ValueError("Choose whether DST should resume the battlegroup when its VM starts.")
            current = report()
            return {**identity, "bootRecovery": boot_recovery.configure(
                world, payload["enabled"], current["gatewayRunning"], payload.get("hostStart"), payload.get("hostStop"))}
        if action in ("regis-prepare", "regis-finish", "regis-disable"):
            if report()["worldRunning"]:
                raise ValueError("Stop the selected battlegroup fully before changing Regis Tank compatibility.")
            build = regis_tanks.game_build(regis_tanks.stock_image(world))
            if action == "regis-prepare":
                return {**identity, **regis_tanks.prepare(world, build, payload, sys.stdin.buffer)}
            if action == "regis-finish":
                return {**identity, **regis_tanks.finish(world, build, payload)}
            current = regis_tanks.status(world.PRIVATE, build)
            if current["enabled"] and (not isinstance(payload, dict) or payload.get("acknowledgeStoredTanks") is not True):
                raise ValueError("Acknowledge that saved Tanks require compatibility before disabling it.")
            regis_tanks.write_state(world.PRIVATE, {"enabled": False, "build": build})
            return {**identity, "ok": True, "enabled": False, "message": "Stock server files will be used at the next startup."}
        if action == "atlas-install":
            return {**identity, **atlas_control.install(project, payload, sys.stdin.buffer)}
        if action == "atlas-remove":
            return {**identity, **atlas_control.state(project, remove=True)}
        if action == "director-settings-save":
            if not isinstance(payload, dict):
                raise ValueError("Director settings are required.")
            return director_snapshot(payload)
        if action == "operator-access":
            operator_access.activate()
            return {**identity, "ok": True}
        if action == "db-query":
            return {**identity, "query": world_backup.database_query(services[-1], payload)}
        if action == "player-give-item":
            return {**identity, **player_inventory.give(services[-1], game_broker, payload)}
        if action == "player-give-items":
            return {**identity, **player_inventory.give_many(services[-1], game_broker, payload)}
        if action == "player-kick":
            return {**identity, **player_inventory.kick(services[-1], game_broker, payload)}
        if action == "chat-player-command":
            return {**identity, **chat_commands.player_command(services[-1], game_broker, payload)}
        if action == "player-admin-action":
            if isinstance(payload, dict) and payload.get("action") == "spawn-vehicle" and payload.get("vehicle") == "Tank":
                hagga = next((row for row in report()["maps"] if row["partition"] == 1), {})
                build = regis_tanks.game_build(regis_tanks.stock_image(world))
                if payload.get("partition") != 1 or not regis_tanks.ready(
                        world, build, f"{prefix}-game-1", hagga.get("gameReady") is True):
                    raise ValueError("Regis Tank grants require verified compatibility on a ready Hagga server.")
            return {**identity, **chat_commands.admin_player_action(services[-1], game_broker, payload, expected)}
        if action == "player-award-xp":
            return {**identity, **chat_commands.award_xp(services[-1], game_broker, payload)}
        if action == "player-teleport":
            return {**identity, **player_inventory.teleport_to_player(services[-1], game_broker, payload)}
        if action == "repair-items":
            return {**identity, **world.repair_items(services[-1], payload)}
        if action == "player-delete-item":
            return {**identity, **player_inventory.delete_item(services[-1], payload)}
        if action in ("player-solari", "player-scrip"):
            return {**identity, **world.adjust_wallet(services[-1], payload, scrip=action == "player-scrip")}
        if action == "player-set-spec":
            world.set_spec_level(services[-1], payload)
            return identity
        if action == "player-rename":
            world.rename_player(services[-1], payload)
            return identity
        if action == "ini-preference":
            if (not isinstance(payload, dict) or payload.keys() != {"enabled", "restartConfirmed"}
                    or payload["enabled"] is not True or payload["restartConfirmed"] is not True):
                return {**identity, **user_ini.preference(world.PRIVATE, payload)}
            if user_ini.preference(world.PRIVATE)["enabled"]:
                return {**identity, "enabled": True, "restartStarted": False}
            current = report()
            if not (current["gatewayRunning"] or current["directorRunning"] or
                    any(row["state"] not in INACTIVE_STATES for row in current["maps"])):
                return {**identity, **user_ini.preference(world.PRIVATE, {"enabled": True}), "restartStarted": False}
            update = update_install.journal()
            restart = world_restart.read(check_running=False)
            if any(item.get("running") or item.get("recoveryRequired") for item in (update, restart)):
                raise ValueError("Finish battlegroup recovery before enabling DST management.")
            enable_management = True
            action, payload = "restart", {"operator": True}
        if action == "warm-sequence-save":
            return {**identity, **warm_maps.sequencing(payload)}
        if action == "base-backup-guard-save":
            if not isinstance(payload, dict) or payload.keys() != {"enabled"} or type(payload["enabled"]) is not bool:
                raise ValueError("Choose whether to protect stored bases.")
            database = services[-1]
            world.require_player_database(database)
            if world.psql(database, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline');",
                          user="postgres") != "t":
                raise ValueError("Every player must be fully logged out of the selected battlegroup.")
            return {**base_backup_guard.change(world.PRIVATE, lambda sql: world.psql(database, sql, user="postgres"),
                                                 payload["enabled"]), **identity}
        if action == "cross-map-restore-save":
            if not isinstance(payload, dict) or payload.keys() != {"enabled"} or type(payload["enabled"]) is not bool:
                raise ValueError("Choose whether to allow cross-map base restoration.")
            database = services[-1]
            world.require_player_database(database)
            if world.psql(database, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text IS DISTINCT FROM 'Offline');",
                          quiet=True, timeout=5) != "t":
                raise ValueError("All players must log out before changing cross-map base restoration.")
            state = cross_map_restore.change(lambda sql: world.psql(database, sql, quiet=True, timeout=18),
                                             payload["enabled"])
            return {**identity, **state}
        if action == "local-loopback":
            if not isinstance(payload, dict) or payload.keys() != {"clientAddress"}:
                raise ValueError("Provide the Windows LAN address for local loopback.")
            if not profile.get("publicAddress") or not report()["gatewayRunning"]:
                raise ValueError("Start the NextGen battlegroup in Public mode before routing this PC to it.")
            local_loopback.enable(world.PRIVATE, profile, payload["clientAddress"], set(maps_by_partition))
            return {**identity, "ok": True}
        if action == "player-access-save":
            if (not isinstance(payload, dict) or payload.keys() not in (
                    {"publicAddress"}, {"publicAddress", "datacenterId"}, {"region"})
                    or not all(isinstance(value, str) for value in payload.values())):
                raise ValueError("Choose Private or enter a public IPv4 address.")
            validated = validate_profile({**profile, **{key: value.strip() for key, value in payload.items()}})
            public_address = validated.get("publicAddress", "")
            datacenter = validated.get("datacenterId", "dune-testing")
            region = validated["region"]
            receipt = {**identity, "ok": True, "publicAddress": public_address, "datacenterId": datacenter, "region": region}
            if ("datacenterId" not in payload and public_address == profile.get("publicAddress", "")
                    and region == profile["region"]):
                return {**receipt, "restarted": False}
            if any(state.get("running") or state.get("recoveryRequired") for state in
                   (update_install.journal(), world_restart.read(check_running=False))):
                raise ValueError("Resolve the previous world maintenance before changing player access.")
            current = report()
            running = current["gatewayRunning"]
            if current["worldRunning"] and not running:
                raise ValueError("Wait for the battlegroup to finish starting or stopping before saving player access.")
            profile_file = world.PRIVATE / "setup-profile.json"
            previous = profile_file.read_text(encoding="utf-8") if profile_file.is_file() else None
            settings = json.loads(previous) if previous is not None else {}
            if public_address:
                settings["publicAddress"] = public_address
            else:
                settings.pop("publicAddress", None)
            if "datacenterId" in payload:
                if datacenter == "dune-testing":
                    settings.pop("datacenterId", None)
                else:
                    settings["datacenterId"] = datacenter
            if "region" in payload:
                settings["region"] = region
            if running:
                stop_before_world_change(recover_running=True)
            try:
                world.save(profile_file, json.dumps(settings, ensure_ascii=False))
                if running:
                    start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                try:
                    if previous is None:
                        profile_file.unlink(missing_ok=True)
                    else:
                        world.save(profile_file, previous)
                    if running:
                        partial = [row for row in report()["maps"] if row["state"] == "running"]
                        stop_targets(partial)
                        warm_maps.reset_queue()
                        start_targets()
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    raise ValueError("DST could not finish changing player access or recover the battlegroup. Refresh its status.") from None
                raise ValueError("DST could not apply player access. The previous settings were restored.") from None
            return {**receipt, "restarted": running}
        if action == "server-rename":
            if (not isinstance(payload, dict) or payload.keys() not in ({"name"}, {"name", "stoppedOnly"})
                    or payload.get("stoppedOnly", True) is not True or not isinstance(payload["name"], str)):
                raise ValueError("Enter a server name.")
            name = payload["name"].strip()
            validate_profile({**profile, "name": name})
            old_name = profile["name"]
            if name == old_name:
                return {**identity, "ok": True, "oldName": old_name, "newName": name,
                        "message": "The server already has this name."}
            if any(state.get("running") or state.get("recoveryRequired") for state in
                   (update_install.journal(), world_restart.read(check_running=False))):
                raise ValueError("Resolve the previous world maintenance before changing the server name.")
            profile_file = world.PRIVATE / "setup-profile.json"
            previous = profile_file.read_text(encoding="utf-8") if profile_file.is_file() else None
            settings = json.loads(previous) if previous is not None else {"region": profile["region"], "tokenIndex": 1}
            current = report()
            running = current["gatewayRunning"]
            if payload.get("stoppedOnly") and current["worldRunning"]:
                raise ValueError("The battlegroup is no longer stopped. Refresh Server Overview before renaming.")
            if current["worldRunning"] and not running:
                raise ValueError("Wait for the battlegroup to start or stop fully before changing its name.")
            if running:
                stop_before_world_change(recover_running=True)
            try:
                world.save(profile_file, json.dumps({**settings, "name": name}, ensure_ascii=False))
                if running:
                    start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                try:
                    if running:
                        stop_for_maintenance(services[-1])
                    if previous is None:
                        profile_file.unlink(missing_ok=True)
                    else:
                        world.save(profile_file, previous)
                    if running:
                        start_targets()
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    raise ValueError("The server could not finish renaming or restart automatically. Refresh the selected battlegroup status.") from None
                raise ValueError("The server could not finish renaming. The previous name was restored.") from None
            message = "The battlegroup is starting with the new name." if running else "The new name will appear at the next start."
            return {**identity, "ok": True, "oldName": old_name, "newName": name, "message": message}
        if action == "ini-backup-delete":
            return {**identity, **user_ini.ini_backups(world.PRIVATE, action, payload)}
        if action == "map-ini-write":
            return {**identity, **user_ini.map_update(world.PRIVATE, world.ASSETS, project, partition, payload)}
        if action == "map-memory-save":
            template = world.world_template()
            if isinstance(payload, dict) and set(payload) == {"policy"}:
                map_memory.save_policy(world.PRIVATE, payload["policy"])
            else:
                map_memory.persist(world.PRIVATE, template, maps_by_partition.values(), payload)
            return {**identity, **memory_snapshot(prefix, template, maps_by_partition)}
        if action in ("broadcast-generic", "broadcast-shutdown"):
            return {**identity, **game_broadcast.publish(game_broker, action.removeprefix("broadcast-"), payload)}
        if action == "restart-schedule-save":
            return {**restart_schedule.save(expected, payload), **identity, **update_status.read()}
        if action == "restart-discord-test":
            return {**identity, **restart_schedule.test_discord(profile["name"])}
        if action == "backup-upload":
            return {**identity, **world_backup.upload(services[-1], payload, sys.stdin.buffer)}
        if action == "backup-delete":
            return {**identity, **world_backup.delete(payload)}
        if action == "backup-create":
            return {**identity, **world_backup.create(services[-1])}
        if action == "backup-schedule-save":
            return {**identity, **world_backup.backup_schedule(expected, payload)}
        if action == "backup-lane":
            if not isinstance(payload, dict) or payload.keys() != {"active"} or type(payload["active"]) is not bool:
                raise ValueError("Choose whether NextGen is the active backup backend.")
            return {**identity, **world_backup.backup_schedule(expected, lane_active=payload["active"])}
        if action == "backup-tick":
            return {**identity, **world_backup.scheduled_backup(expected, services[-1])}
        if action == "update-check":
            checked = update_status.read(force=True)
            restart_schedule.notify_update(restart_schedule.settings(), profile["name"], checked)
            return {**identity, **checked}
        parallel_warm_start = False
        if action in ("warm-cascade-start", "warm-cascade-finish"):
            state = warm_maps.queue_state()
            if not isinstance(payload, dict) or state.get("phase") != "waiting" or state.get("id") != payload.get("id"):
                raise ValueError("The Keep Warm queue has been replaced or cancelled.")
            if action == "warm-cascade-finish":
                reason = payload.get("message")
                held = payload.get("held", bool(reason))
                if not isinstance(reason, str) or len(reason) > 400 or type(held) is not bool:
                    raise ValueError("Invalid Keep Warm outcome.")
                user_ini.atomic_write(warm_maps.queue_path(), json.dumps({**state,
                                      "phase": "held" if held else "ready", "message": reason}))
                return identity
            if partition not in state["partitions"] or partition not in warm_maps.preferences(maps_by_partition):
                raise ValueError("This map is no longer selected for Keep Warm.")
            parallel_warm_start = not state.get("sequence", True)
            action = "start"
        status = scheduled_status() if action in ("restart-notice", "restart-tick") else report()
        if parallel_warm_start:
            target = next(row for row in status["maps"] if row["partition"] == partition)
            if target["state"] != "running":
                memory = memory_snapshot(prefix, template, maps_by_partition)
                loading = {row["map"] for row in status["maps"]
                           if row["state"] == "running" and row["gameReady"] is not True}
                shared = memory["policy"]["shared"]
                reserved = sum(max(0, map_memory.admission_bytes(row["activeMiB"] * map_memory.MIB, shared) - (row["usageBytes"] or 0))
                               for row in memory["maps"] if row["map"] in loading and row["activeMiB"])
                budget = next(row["limitMiB"] or row["stockMiB"] for row in memory["maps"]
                              if row["map"] == target["map"]) * map_memory.MIB
                if memory["availableBytes"] < reserved + map_memory.admission_bytes(budget, shared) + memory["reserveBytes"]:
                    raise ValueError(f"{target['map']} needs more guest RAM while other maps are loading.")
        if action == "sietches-save":
            before = sietches.settings(world.PRIVATE)
            stock = world.world_template()
            desired = sietches.change(stock, before, payload)
            layout_changed = any(before.get(key, []) != desired.get(key, [])
                                 for key in ("count", "ids", "desertIds", "disabledDeserts"))
            if layout_changed:
                previous = sietches.overview(world.PRIVATE, stock, expected)
                if previous["baseInfraGB"] + previous["ramPerSietchGB"] * desired["count"] > previous["vmRamGB"]:
                    raise ValueError("The selected VM needs more RAM for this many Hagga sietches.")
            if desired == before:
                return {**identity, "ok": True, "count": before["count"], "message": "The selected sietches are already configured."}
            update = update_install.journal()
            restart = world_restart.read(check_running=False)
            if any(item.get("running") or item.get("recoveryRequired") for item in (update, restart)):
                raise ValueError("Resolve the previous world maintenance before reconfiguring sietches.")
            database = services[-1]
            if not world.owned("container", database):
                raise ValueError("Start the battlegroup once before reconfiguring sietches.")
            stop_before_world_change(recover_running=status["gatewayRunning"], require_empty=layout_changed)
            changed = False
            try:
                world.start(database)
                world.ready("PostgreSQL", lambda: world.podman(
                    "exec", database, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                backup = world_backup.create(database)
                if layout_changed:
                    sietches.sync_database(world, database, stock, desired)
                changed = True
                sietches.save(world.PRIVATE, desired)
                start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as error:
                try:
                    if changed:
                        stop_for_maintenance(database, require_empty=layout_changed)
                        world.start(database)
                        world.ready("PostgreSQL", lambda: world.podman(
                            "exec", database, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                        recovered = {**before, "ids": desired["ids"]}
                        if layout_changed:
                            sietches.sync_database(world, database, stock, recovered)
                        sietches.save(world.PRIVATE, recovered)
                    if status["gatewayRunning"]:
                        start_targets()
                    else:
                        world.podman("stop", "--time", "15", database)
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    raise ValueError("Sietch configuration could not finish. The safety backup was retained.") from None
                raise ValueError(str(error) if isinstance(error, ValueError) else "Sietch configuration could not finish.") from None
            return {**identity, "ok": True, "count": desired["count"], "named": bool(desired["names"]),
                    "backup": backup["path"], "message": "Map instances are configured and the battlegroup is starting."}
        if action == "images-clean":
            update = update_install.journal()
            if update.get("running") or update.get("recoveryRequired"):
                raise ValueError("Resolve the previous server update before cleaning build images.")
            return {**identity, **vm_health.clean_images(world)}
        if action in ("storage-prepare", "storage-apply"):
            update = update_install.journal()
            restart = world_restart.read(check_running=False)
            if any(item.get("running") or item.get("recoveryRequired") for item in (update, restart)):
                raise ValueError("Resolve the previous world maintenance before expanding storage.")
            return {**identity, "data": (storage_control.prepare(payload) if action == "storage-prepare"
                                          else storage_control.apply(payload))}
        if action == "fls-rotate":
            update = update_install.journal()
            restart = world_restart.read(check_running=False)
            if any(item.get("running") or item.get("recoveryRequired") for item in (update, restart)):
                raise ValueError("Resolve the previous world maintenance before rotating authorization.")

            def stop_partial_start():
                current = report()
                running = [row for row in current["maps"] if row["state"] == "running"]
                stop_targets(running)
                warm_maps.reset_queue()

            return {**identity, **token_rotation.rotate(
                world, expected, payload, lambda: stop_for_maintenance(services[-1]),
                start_targets, stop_partial_start)}
        if action == "update-apply":
            if not isinstance(payload, dict) or payload.keys() != {"tanks"} or type(payload["tanks"]) is not bool:
                raise ValueError("Choose the desired server update.")
            current_world_restart = world_restart.read(check_running=False)
            if current_world_restart.get("running") or current_world_restart.get("recoveryRequired"):
                raise ValueError("Recover the previous World Restart before updating the server.")
            database = services[-1]
            if not world.owned("container", database):
                raise ValueError("Start the selected battlegroup once before applying server updates.")
            if payload["tanks"]:
                current = regis_tanks.status(world.PRIVATE, regis_tanks.game_build(regis_tanks.stock_image(world)))
                if not current["compatible"]:
                    raise ValueError("Enable verified Regis Tank compatibility before choosing this update.")
            return {**identity, **update_install.apply(expected, database, f"{prefix}-network",
                lambda: stop_for_maintenance(database), start_targets, status["gatewayRunning"])}
        if action in ("world-restart", "world-rollback", "world-research-recover", "world-research-rollback"):
            required_fields = {"confirm", "researchSql"} if action == "world-restart" else {"confirm"}
            if (not isinstance(payload, dict) or (action != "world-research-recover" and payload.keys() != required_fields)
                    or (action == "world-restart" and not isinstance(payload["researchSql"], str))):
                raise ValueError("Confirmation and the research snapshot are required.")
            action_state = world_restart.read(check_running=False)
            if (action_state.get("running") or
                    (action_state.get("recoveryRequired") and action != "world-research-rollback")):
                raise ValueError("Resolve the previous World Restart before continuing.")
            database = services[-1]
            if not world.owned("container", database):
                raise ValueError("Start the selected battlegroup once before using World Restart.")

            required = {"world-rollback": "ROLL BACK WORLD", "world-restart": "RESTART WORLD",
                        "world-research-recover": "RESET RESEARCH",
                        "world-research-rollback": "ROLL BACK RESEARCH RECOVERY"}[action]
            if payload.get("confirm") != required:
                raise ValueError(f"Type {required} to confirm.")
            if action == "world-rollback" and (not action_state.get("rollbackAvailable") or action_state.get("world") != expected):
                raise ValueError("No verified World Restart backup is available for this battlegroup.")
            if action == "world-research-recover":
                if action_state.get("phase") != "done" or action_state.get("world") != expected:
                    raise ValueError("Complete the selected world's research audit first.")
                stop_for_maintenance(database)
                backup, changed = None, False
                try:
                    world_restart.save(action_state, researchRecoveryRunning=True)
                    world.start(database)
                    world.ready("PostgreSQL", lambda: world.podman(
                        "exec", database, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                    backup = world_backup.create(database)
                    world_restart.save(action_state, researchRecoveryBackupPath=backup["path"],
                                       researchRecoveryRequired=True, recoveryRequired=True)
                    changed_result = world_restart.recover_research(database, action_state, payload)
                    changed = True
                    start_targets()
                    world_restart.save(action_state, researchRecoveryRunning=False, researchRecoveryRequired=False,
                                       recoveryRequired=False)
                    return {**identity, "ok": True, **changed_result, "backupPath": backup["path"],
                            "backupSizeBytes": backup["sizeBytes"], "message": "Selected research was reset and verified."}
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as error:
                    world_restart.save(action_state, researchRecoveryRunning=False, researchRecoveryRequired=changed,
                                       recoveryRequired=changed)
                    if not changed:
                        try:
                            start_targets()
                        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                            raise ValueError("Research recovery could not complete. Start the selected battlegroup when ready.") from None
                    raise ValueError(str(error) if isinstance(error, ValueError)
                                     else "Use the recorded research recovery backup before starting the world.") from None
            if action == "world-research-rollback":
                if not action_state.get("researchRecoveryRequired") or action_state.get("world") != expected:
                    raise ValueError("No research recovery rollback is pending for this battlegroup.")
                archive = action_state["researchRecoveryBackupPath"]
                world_backup.archive_path(archive)
                stop_for_maintenance(database)
                result = world_backup.restore(database, {"path": archive, "confirm": "RESTORE"})
                start_targets()
                _, (restored_id,) = world_restart.database_identity(database, ("dune",))
                world_restart.save(action_state, researchRecoveryRunning=False, researchRecoveryRequired=False,
                                   recoveryRequired=False, newDatabaseId=restored_id)
                return {**identity, "ok": True, **result, "message": "Research recovery backup restored."}
            stop_for_maintenance(database)
            try:
                return {**identity, "ok": True, **world_restart.replace(
                    database, expected, address, payload["confirm"], action == "world-rollback", start_targets,
                    lambda: stop_for_maintenance(database), research_sql=payload.get("researchSql"))}
            except ValueError as error:
                latest = world_restart.read(check_running=False)
                if status["gatewayRunning"] and not latest.get("recoveryRequired") and not report()["gatewayRunning"]:
                    try:
                        start_targets()
                    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                        raise ValueError(f"{error} Start the selected battlegroup when ready.") from None
                raise
        scheduled_restart = action == "restart-tick"
        if action in ("restart-notice", "restart-tick"):
            schedule = restart_schedule.settings()
            if not schedule["enabled"] or not status["gatewayRunning"]:
                return {**identity, "skipped": True}
            lead = schedule["broadcastLeadMinutes"]
            if action == "restart-notice":
                # Use plain text rather than starting a client shutdown timer.
                minutes = lead - int((time.monotonic() - queued_at) // 60)
                if minutes <= 0:
                    return {**identity, "skipped": True}
                unit = "minute" if minutes == 1 else "minutes"
                message = f"Server restart scheduled in {minutes} {unit}. All players will be disconnected."
                restart_schedule.notify(schedule, "notice", profile["name"], message)
                return {**identity, **game_broadcast.publish(game_broker, "generic", {
                    "title": "Game Server Restart", "body": message, "durationSec": 10,
                })}
            if any(row["state"] not in INACTIVE_STATES and row["state"] != "running"
                   for row in status["maps"]):
                restart_schedule.write_result("Skipped because a map was changing state.")
                if lead:
                    game_broadcast.publish(game_broker, "generic", {
                        "title": "Game Server Restart Cancelled",
                        "body": "The scheduled restart was cancelled. The server will stay online.",
                        "durationSec": 10,
                    })
                return {**identity, "skipped": True}
            checked = restart_schedule.pending_update(schedule)
            if checked:
                restart_schedule.notify_update(schedule, profile["name"], checked)
                recovery = world_restart.read(check_running=False)
                if recovery.get("running") or recovery.get("recoveryRequired"):
                    raise ValueError("Recover the previous World Restart before updating the server.")
                database = services[-1]
                try:
                    restart_schedule.notify(schedule, "restarting", profile["name"], "Applying the scheduled server update.")
                    result = update_install.apply(expected, database, f"{prefix}-network",
                        stop_for_scheduled_update, start_targets, True, check=lambda: checked)
                except (OSError, ValueError, RuntimeError, subprocess.SubprocessError):
                    restart_schedule.write_result("Scheduled server update did not complete. Review the server update status.")
                    restart_schedule.notify(schedule, "failed", profile["name"], "Review the server update status in DST.")
                    raise
                restart_schedule.write_result(result["message"])
                if result.get("ok"):
                    restart_schedule.notify(schedule, "online", profile["name"], "Gateway is running. Maps may still be loading.")
                return {**identity, **result}
            if not lead:
                restart_schedule.notify(schedule, "notice", profile["name"], "The scheduled restart is starting.")
            action = "restart"
        if action in ("vehicle-delete", "base-water", "destroy-claim"):
            deleting = action == "vehicle-delete"
            releasing = action == "destroy-claim"
            label = {"vehicle-delete": "Vehicle deletion", "base-water": "Base cistern fill",
                     "destroy-claim": "Base claim release"}[action]
            database = services[-1]
            if not status["gatewayRunning"] or not status["postgresRunning"]:
                raise ValueError(f"Start the selected battlegroup before {label.lower()}.")
            running = [row for row in status["maps"] if row["state"] not in INACTIVE_STATES]
            if not running or any(row["state"] != "running" or type(row.get("players")) is not int
                                  or row["players"] != 0 for row in running):
                raise ValueError(f"{label} requires a fresh zero-player report from every running map.")
            fill_count = None
            receipt = None
            if deleting:
                sql = vehicle_deletion.prepare(database, expected, payload)
            elif releasing:
                if not isinstance(payload, dict) or payload.keys() != {"totemId", "scope"}:
                    raise ValueError("Choose a base claim to release.")
                totem, scope = payload["totemId"], payload["scope"]
                if type(totem) is not int or not 0 < totem < 2**63:
                    raise ValueError("Choose a valid base claim.")
                if not isinstance(scope, str) or not re.fullmatch(r"[a-f0-9]{64}", scope):
                    raise ValueError("Review the selected base claim again.")
                sql = f"""DELETE FROM dune.actors
                          WHERE id={totem}::bigint AND id IN (SELECT id FROM dune.totems)
                          RETURNING id::text AS totem_id;"""
            else:
                if not isinstance(payload, dict) or payload.keys() != {"sql", "count", "scope"}:
                    raise ValueError("Review the selected base cisterns first.")
                sql, fill_count, scope = (payload[name] for name in ("sql", "count", "scope"))
                if (not isinstance(sql, str) or len(sql.encode()) > 24 * 1024 or not sql.startswith("WITH player_totems AS (")
                        or "UPDATE dune.fgl_entities fe" not in sql or "AS verified_n" not in sql
                        or type(fill_count) is not int or not 1 <= fill_count < 2**31
                        or not isinstance(scope, str) or not re.fullmatch(r"[a-f0-9]{64}", scope)):
                    raise ValueError("The reviewed base cistern selection is invalid.")
            if not deleting:
                scope_sql = f"""SELECT encode(sha256(convert_to('nextgen|{expected}|' ||
                    system_identifier::text || '|' || d.oid::text, 'UTF8')), 'hex')
                    FROM pg_control_system() CROSS JOIN pg_database d WHERE d.datname=current_database();"""
                if world.psql(database, scope_sql, user="postgres") != scope:
                    raise ValueError("The selected database changed. Refresh the maintenance preview.")
            backup, changed, restarted = None, False, False
            message = ""
            try:
                warm_maps.reset_queue()
                stop_targets(running)
                if report()["worldRunning"]:
                    raise ValueError("The selected battlegroup is not fully stopped. No saved data changed.")
                world.start(database)
                world.ready("PostgreSQL", lambda: world.podman(
                    "exec", database, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                if not deleting and world.psql(database, scope_sql, user="postgres") != scope:
                    raise ValueError("The selected database changed after shutdown. Refresh the maintenance preview.")
                backup = world_backup.create(database)["path"]
                result = world_backup.database_query(database, {"sql": sql, "readOnly": False,
                                                      "maxRows": 1, "timeoutSec": 90},
                                                     maintenance_limit=2 * 1024 * 1024, verified_fill_count=fill_count)
                if not result["ok"]:
                    raise ValueError(result["error"])
                if releasing and result["rowCount"] != 1:
                    raise ValueError("The selected base claim did not exist when the battlegroup stopped.")
                changed = True
                receipt = result
                message = {"vehicle-delete": "Vehicles and dependent records deleted and verified.",
                           "base-water": "Selected base cisterns filled and verified. A backup was retained.",
                           "destroy-claim": "Selected base claim released and verified. A backup was retained."}[action]
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
                message = str(exc) if isinstance(exc, ValueError) else f"{label} failed. Check the selected guest."
            finally:
                try:
                    start_targets()
                    restarted = True
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    message += " The battlegroup could not restart automatically."
            if deleting:
                return {**identity, "ok": changed and restarted, "deleted": changed, "backup": backup,
                        "message": message, "restarted": restarted}
            return {**identity, "ok": changed and restarted, "released" if releasing else "filled": changed,
                    "backup": backup, "message": message, "restarted": restarted, "query": receipt}
        if action == "backup-restore-names":
            if not isinstance(payload, dict) or payload.keys() != {"path", "confirm"} or payload["confirm"] != "RESTORE NAMES":
                raise ValueError("Confirm restoration of the saved names.")
            names = world_backup.backup_names(world_backup.archive_path(payload["path"]))
            if names is None:
                raise ValueError("This backup was created without saved server and sietch names.")
            if any(state.get("running") or state.get("recoveryRequired") for state in
                   (update_install.journal(), world_restart.read(check_running=False))):
                raise ValueError("Resolve the previous world maintenance before restoring saved names.")
            before = sietches.settings(world.PRIVATE)
            if before["count"] != names["count"]:
                raise ValueError("Choose a backup with the same number of Hagga sietches.")
            profile_file = world.PRIVATE / "setup-profile.json"
            previous = profile_file.read_text(encoding="utf-8")
            current = report()
            running = current["gatewayRunning"]
            if current["worldRunning"] and not running:
                raise ValueError("Wait for the battlegroup to finish starting or stopping.")
            if running:
                stop_for_maintenance(services[-1])
            try:
                world.save(profile_file, json.dumps({**json.loads(previous), "name": names["server"]}, ensure_ascii=False))
                sietches.save(world.PRIVATE, {**before, "names": names["sietches"]})
                if running:
                    start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                try:
                    if running:
                        stop_for_maintenance(services[-1])
                    world.save(profile_file, previous)
                    sietches.save(world.PRIVATE, before)
                    if running:
                        start_targets()
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    raise ValueError("DST could not restore the names or recover the battlegroup. Check Server Overview.") from None
                raise ValueError("DST could not restore the saved names. The previous names were kept.") from None
            return {**identity, "ok": True, "message": ("Saved names restored. The battlegroup is starting."
                                                        if running else "Saved server and sietch names restored.")}
        if action == "backup-restore":
            if partition is not None or not isinstance(payload, dict) or payload.get("confirm") != "RESTORE":
                raise ValueError("Type RESTORE to confirm restoring this database.")
            archive = world_backup.archive_path(payload.get("path"))
            update = update_install.journal()
            recovering_update = bool(update.get("running") or update.get("recoveryRequired"))
            journal = world_restart.read(check_running=False)
            recovering_world = bool(journal.get("running") or journal.get("recoveryRequired"))
            if recovering_world and archive.name not in (journal.get("backupPath"), journal.get("safetyBackup")):
                raise ValueError("Choose the recovery backup recorded for World Restart.")
            if recovering_update and (update.get("world") != expected or archive.name != update.get("backup")):
                raise ValueError("Choose the recovery backup recorded for the interrupted server update.")
            database = services[-1]
            if not world.owned("container", database):
                raise ValueError("Start this battlegroup once before restoring a backup.")
            was_running = status["worldRunning"]
            if was_running:
                stop_for_maintenance(database)
            try:
                if recovering_update:
                    update_install.restore_assets_if_needed(update, archive.name, expected)
                if recovering_update or recovering_world:
                    restored = world_backup.restore(database, payload)
                else:
                    restored = world_backup.restore(database, payload, partitions=template["partitions"],
                                                    network=f"{prefix}-network")
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
                if was_running and not (recovering_update or recovering_world):
                    try:
                        start_targets()
                    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                        raise ValueError("Restore failed, and the battlegroup could not restart. Check Server Overview.") from exc
                raise
            if recovering_update:
                update_install.save(update, phase="rolled-back", running=False, recoveryRequired=False)
            if recovering_world:
                world_restart.save(journal, phase="rolled-back", running=False, recoveryRequired=False,
                                   rollbackAvailable=False, error=None)
            restart_failed = False
            if was_running:
                try:
                    start_targets()
                except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                    restart_failed = True
            return {**identity, **restored, "restarted": was_running and not restart_failed,
                    "restartFailed": restart_failed}
        if action == "deep-desert-pvp-write":
            if not isinstance(payload, dict):
                raise ValueError("A reviewed Deep Desert PvP selection is required.")
            return deep_desert_pvp(status, payload)
        if action == "ini-write":
            # All server INIs are staged here and deployed when each map starts.
            return {**identity, **user_ini.update(world.PRIVATE, world.ASSETS, project, payload)}
        if action == "apply-settings":
            if status["worldRunning"]:
                raise ValueError("Stop the battlegroup fully before applying the saved server settings.")
            if not user_ini.preference(world.PRIVATE)["enabled"]:
                raise ValueError("Enable DST configuration management before applying the saved server settings.")
        if action in ("demand-start", "demand-stop"):
            if not status["gatewayRunning"] or partition not in warm_maps.optional_partitions(maps_by_partition):
                raise ValueError("This map is not managed by on-demand scaling.")
            row = next(row for row in status["maps"] if row["partition"] == partition)
            if action == "demand-start":
                journal = world_restart.read(check_running=False)
                update = update_install.journal()
                if any(entry.get("running") or entry.get("recoveryRequired") for entry in (journal, update)):
                    raise ValueError("Finish battlegroup recovery before starting an on-demand map.")
                if row["state"] in INACTIVE_STATES:
                    start_targets()
                elif row["state"] != "running":
                    raise ValueError("The map is already changing state.")
            elif row["state"] not in INACTIVE_STATES:
                closing = map_demand.read_activity(world.PRIVATE).get(partition, {})
                map_demand.require_idle_stop(row, closing, time.time())
                name = f"{prefix}-game-{partition}"
                if world.owned("container", name):
                    # Begin immediately. Allow the game to finish saving before Podman forces exit.
                    grace = map_demand.IDLE_SHUTDOWN_GRACE
                    world.podman("stop", "--time", str(grace), name, timeout=grace + 15)
            return {**identity, "ok": True}
        manual_map = action == "map-control"
        force_map_stop = False
        if manual_map:
            if (partition == 2 or not isinstance(payload, dict)
                    or payload.keys() != {"operation", "force"} or payload["operation"] not in ("start", "stop", "restart")
                    or type(payload["force"]) is not bool):
                raise ValueError("Choose a supported map and an operation.")
            action = payload["operation"]
            force_map_stop = action in ("stop", "restart") and payload["force"]
            row = next(row for row in status["maps"] if row["partition"] == partition)
            if action == "start" and row["state"] == "running":
                return {**identity, "ok": True, "noop": True, "message": "The map is already running."}
            if action in ("stop", "restart") and row["state"] in INACTIVE_STATES:
                return {**identity, "ok": True, "noop": True, "message": "The map is already stopped."}
        change_warm = None
        if action == "map-warm":
            if (partition not in warm_maps.optional_partitions(maps_by_partition) or not isinstance(payload, dict)
                    or set(payload) != {"enabled"} or type(payload["enabled"]) is not bool):
                raise ValueError("Choose a supported optional map and its Keep Warm setting.")
            change_warm = payload["enabled"]
            if not status["worldRunning"]:
                warm_maps.save(partition, change_warm, maps_by_partition)
                return report()
            action = "start" if change_warm else "stop"
        rows = [row for row in status["maps"] if partition is None or row["partition"] == partition]
        shutdown_warning = None
        if action in ("stop", "restart"):
            if any(row["state"] not in INACTIVE_STATES and row["state"] != "running" for row in rows):
                raise ValueError("Wait for each affected map to finish its current transition before stopping.")
            running = [row for row in rows if row["state"] == "running"]
            if manual_map and running and type(running[0].get("players")) is int and running[0]["players"] > 0 and not force_map_stop:
                return {**identity, "ok": False, "playersOnline": running[0]["players"],
                        "requiresConfirmation": True, "message": "Players are connected to the map."}
            operator_stop = partition is None and (scheduled_restart or payload == {"operator": True})
            if not operator_stop and not force_map_stop and any(
                    not map_demand.map_is_empty(row, time.time()) for row in running):
                raise ValueError("Stop requires a fresh zero-player report and an empty roster for each affected map.")
            if force_map_stop and any(type(row.get("players")) is not int for row in running):
                raise ValueError("The number of players could not be verified.")
            if partition is None:
                warm_maps.reset_queue()
                if action == "restart" and status["gatewayRunning"]:
                    restart_schedule.notify(restart_schedule.settings(), "restarting", profile["name"], "Battlegroup restart is starting.")
            try:
                stop_targets(running)
            except MapShutdownError as error:
                if not scheduled_restart:
                    raise
                states = world.container_states()
                if any(state not in INACTIVE_STATES for name, (state, _) in states.items()
                       if name == services[0] or name.startswith(f"{prefix}-game-")):
                    raise
                # This restart replaces no saves or settings. Proceed only
                # once the gateway and every owned map have actually exited.
                shutdown_warning = str(error)
            if partition is None and action == "stop":
                boot_recovery.remember(world, False)
            if partition is None and action == "stop" and status["gatewayRunning"]:
                restart_schedule.notify(restart_schedule.settings(), "offline", profile["name"], "Battlegroup stopped.")
        if action in ("start", "restart", "apply-settings"):
            journal = world_restart.read(check_running=False)
            if journal.get("running") or journal.get("recoveryRequired"):
                raise ValueError("Restore the recorded World Restart backup before starting this battlegroup.")
            update = update_install.journal()
            if update.get("running") or update.get("recoveryRequired"):
                raise ValueError("Restore the recorded server update backup before starting this battlegroup.")
            if partition is not None and not status["gatewayRunning"]:
                raise ValueError("Start the NextGen world before starting an individual map.")
            if enable_management:
                user_ini.preference(world.PRIVATE, {"enabled": True})
            try:
                start_targets()
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as error:
                if shutdown_warning:
                    raise ValueError(f"{shutdown_warning} The recovery start did not complete. Check Server Overview.") from error
                raise
            if partition is None:
                boot_recovery.remember(world, True)
            if partition is None and (action == "restart" or not status["gatewayRunning"]):
                restart_schedule.notify(restart_schedule.settings(), "online", profile["name"], "Gateway is running. Maps may still be loading.")
        if change_warm is not None:
            warm_maps.save(partition, change_warm, maps_by_partition)
        if scheduled_restart:
            if shutdown_warning:
                restart_schedule.write_result(f"{shutdown_warning} Battlegroup restarted after all maps exited. Maps are loading.")
                return {**identity, "ok": True, "restarted": True, "shutdownWarning": shutdown_warning}
            restart_schedule.write_result("Battlegroup restarted. Maps are loading.")
            return {**identity, "ok": True, "restarted": True}
        if enable_management:
            return {**identity, "enabled": True, "restartStarted": True}
        if manual_map:
            message = {"start": "The map is starting.", "stop": "The map stopped.", "restart": "The map is restarting."}
            return {**identity, "ok": True, "message": message[action]}
        return report()


def memory_snapshot(prefix, template, maps_by_partition):
    defaults = map_memory.stock_limits(template)
    selected = map_memory.overrides(world.PRIVATE, template, maps_by_partition.values())
    rows = []
    for name in dict.fromkeys(maps_by_partition.values()):
        partition = next(partition for partition, map_name in maps_by_partition.items() if map_name == name)
        container = world.owned("container", f"{prefix}-game-{partition}")
        rows.append({"map": name, "stockMiB": defaults[name] // map_memory.MIB,
                     "limitMiB": selected[name] // map_memory.MIB if name in selected else None,
                     "running": bool(container and container["State"]["Running"]),
                     "activeMiB": container["HostConfig"]["Memory"] // map_memory.MIB if container else None,
                     "usageBytes": map_memory.usage(container)})
    memory = map_memory.host_memory()
    return {"totalBytes": memory["MemTotal"], "availableBytes": memory["MemAvailable"],
            "reserveBytes": map_memory.RESERVE, "maximumLimitMiB": map_memory.MAX_LIMIT // map_memory.MIB,
            "policy": map_memory.policy(world.PRIVATE), "swapTotalBytes": memory.get("SwapTotal", 0),
            "swapFreeBytes": memory.get("SwapFree", 0), "maps": rows}


def service_inspection(prefix, expected, services, status, request):
    roles = {
        "gateway": "Player gateway", "director": "Battlegroup director", "text-router": "Battlegroup text router",
        "rmq-game": "Game message broker", "rmq-admin": "Admin message broker", "postgres": "Database",
    }
    maps = {f"{prefix}-game-{row['partition']}": row for row in status["maps"]}
    allowed = set(services) | set(maps)
    if request is not None:
        if not isinstance(request, dict) or request.get("namespace") != expected or not isinstance(request.get("name"), str) or request["name"] not in allowed:
            raise ValueError("Choose a service from the selected NextGen battlegroup.")
        name = request["name"]
        container = world.owned("container", name)
        if not container:
            raise ValueError("The selected service is no longer present.")
        state = container["State"]
        events = []
        if state.get("OOMKilled"):
            events.append({"type": "Warning", "reason": "OutOfMemory", "message": "The service exceeded its memory limit.",
                           "count": 1, "time": state.get("FinishedAt", ""), "source": "Podman"})
        elif state.get("ExitCode") and not state.get("Running"):
            events.append({"type": "Warning", "reason": "ServiceExited", "message": f"Exit code {state['ExitCode']}.",
                           "count": 1, "time": state.get("FinishedAt", ""), "source": "Podman"})
        return {"ok": True, "namespace": expected, "name": name, "events": events,
                "describe": f"State: {state['Status']}\nExit code: {state.get('ExitCode', 0)}\nImage: {container['ImageName']}"}
    rows = []
    for name in sorted(allowed):
        container = world.owned("container", name)
        if not container:
            continue
        current = container["State"]
        if current["Status"] in INACTIVE_STATES and not (current.get("OOMKilled") or current.get("ExitCode") not in (None, 0, 143)):
            continue
        node = socket.gethostname()
        partition = maps.get(name)
        label = roles.get(name.removeprefix(prefix + "-")) if not partition else None
        service_ready = bool(current["Running"] and (not partition or partition["gameReady"] is True))
        started = current.get("StartedAt", "")
        rows.append({"namespace": expected, "name": name, "ready": "1/1" if service_ready else "0/1",
                     "status": "OOMKilled" if current.get("OOMKilled") else current["Status"].title(),
                     "phase": "Running" if current["Running"] else "Failed",
                     "restarts": container.get("RestartCount", 0), "node": node, "ip": "",
                     "startTime": started if started and not started.startswith("0001") else "",
                     "displayName": label, "map": partition["map"] if partition else None,
                     "partition": partition["partition"] if partition else None})
    return {"ok": True, "pods": rows, "count": len(rows)}


def main():
    os.umask(0o077)
    fields = sys.stdin.buffer.readline(16386).decode('ascii', errors='replace').strip()
    request = re.fullmatch(r"(status|start|stop|restart|ini-read|ini-write|ini-preference|public-address|local-loopback|player-access-save|server-rename|base-backup-guard-read|base-backup-guard-save|cross-map-restore-read|cross-map-restore-save|ini-backups|ini-backup-download|ini-backup-delete|ini-defaults|deep-desert-pvp-read|deep-desert-pvp-write|map-ini-read|map-ini-write|apply-settings|db-info|db-query|players-list|players-online|player-detail|player-export|player-rename|player-solari|player-scrip|player-stats|player-specs|player-set-spec|repair-info|repair-items|player-delete-item|player-give-item|player-give-items|player-kick|player-admin-action|player-award-xp|player-teleport|chat-queue|chat-player-command|atlas-install|atlas-remove|atlas-status|atlas-resource|vehicle-delete|base-water|destroy-claim|world-restart-status|world-research-snapshot|sietches-read|sietches-save|fls-status|fls-rotate|vm-health|images-clean|storage-inspect|storage-status|storage-prepare|storage-metadata|storage-apply|regis-status|regis-support|regis-prepare|regis-finish|regis-disable|world-research-recover|world-research-rollback|world-restart|world-rollback|backup-list|backup-create|backup-restore|backup-restore-names|backup-download|backup-upload|backup-delete|backup-schedule|backup-schedule-save|backup-lane|backup-tick|update-status|update-check|update-apply|map-memory-read|map-memory-save|map-warm|map-control|warm-sequence-read|warm-sequence-save|warm-cascade-start|warm-cascade-finish|broadcast-generic|broadcast-shutdown|restart-schedule-read|restart-schedule-save|restart-discord-test|restart-notice|restart-tick|services-list|service-details|logs-export|boot-recovery-save|director-settings-read|director-settings-save|operator-access|web-link) (sh-[a-f0-9]+-[a-z]{6})(?: ([1-9][0-9]{0,8}))?", fields)
    if not request:
        raise SystemExit("Invalid NextGen request.")
    action, expected, partition = request.groups()
    if (partition and action not in ("start", "stop", "restart", "map-ini-read", "map-ini-write", "map-warm", "map-control", "warm-cascade-start")) or (
        action in ("map-ini-read", "map-ini-write", "map-warm", "map-control", "warm-cascade-start") and not partition
    ):
        raise SystemExit("Invalid NextGen request.")
    try:
        address = Path(__file__).with_name("endpoint").read_text().strip()
        payload = None
        if action in ("db-query", "player-detail", "player-export", "player-rename", "player-solari", "player-scrip", "player-stats", "player-specs", "player-set-spec",
                      "repair-info", "repair-items", "player-delete-item", "player-give-item", "player-give-items", "player-kick", "player-admin-action", "player-award-xp", "player-teleport", "chat-queue", "chat-player-command", "atlas-install", "atlas-resource", "vehicle-delete", "base-water", "destroy-claim", "world-restart", "world-rollback", "world-research-recover", "world-research-rollback", "regis-prepare", "regis-finish", "regis-disable", "update-apply", "sietches-save", "fls-rotate", "storage-prepare", "storage-metadata", "storage-apply", "ini-write", "ini-preference", "ini-backup-download", "ini-backup-delete", "deep-desert-pvp-write",
                      "map-ini-write", "backup-restore", "backup-restore-names", "backup-download", "backup-upload", "backup-delete", "backup-schedule-save", "backup-lane",
                      "map-memory-save", "map-warm", "map-control", "warm-sequence-save", "warm-cascade-start", "warm-cascade-finish",
                      "broadcast-generic", "broadcast-shutdown", "restart-schedule-save", "local-loopback", "player-access-save", "boot-recovery-save", "server-rename", "base-backup-guard-save", "cross-map-restore-save", "service-details", "director-settings-save", "web-link"):
            encoded = sys.stdin.buffer.readline(8 * 1024 * 1024 + 1)
            if not encoded.endswith(b"\n") or len(encoded) > 8 * 1024 * 1024:
                raise ValueError("Invalid NextGen INI request size.")
            try:
                payload = json.loads(base64.b64decode(encoded.strip(), validate=True))
            except (binascii.Error, UnicodeError, json.JSONDecodeError):
                raise ValueError("Invalid NextGen INI request.") from None
        if action in ("stop", "restart"):
            encoded = sys.stdin.buffer.readline(1025)
            if encoded:
                if not encoded.endswith(b"\n") or len(encoded) > 1024:
                    raise ValueError("Invalid battlegroup stop confirmation.")
                payload = json.loads(base64.b64decode(encoded.strip(), validate=True))
                if not isinstance(payload, dict) or payload.keys() != {"operator"} or payload["operator"] is not True or partition:
                    raise ValueError("Invalid battlegroup stop confirmation.")
        result = invoke(action, expected, int(partition) if partition else None, address, payload)
    except ValueError as exc:
        result = {"error": str(exc)}
    except (OSError, RuntimeError, subprocess.SubprocessError):
        result = {"error": "The NextGen operation could not complete. Refresh status before retrying."}
    if result is not None:
        print(json.dumps(result))
        if action in ("backup-tick", "restart-notice", "restart-tick") and "error" in result:
            if action == "restart-tick":
                restart_schedule.write_result(result["error"])
            raise SystemExit(1)


if __name__ == "__main__":
    main()
