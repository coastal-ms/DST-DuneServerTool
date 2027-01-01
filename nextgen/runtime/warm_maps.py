"""Persist optional map preferences and start them after the primary maps."""
import json
from pathlib import Path
import re
import subprocess
import sys
import time
from uuid import uuid4

import world
from user_ini import atomic_write


def attempt_is_current(queue, partition, attempted_at, gateway_started):
    if partition not in queue.get("partitions", []):
        return True
    # Queues saved before this timestamp was recorded belong to the current
    # gateway run. Do not treat an earlier optional-map exit as this attempt.
    queued_at = queue.get("queuedAt", gateway_started)
    return not queued_at or attempted_at >= queued_at


def optional_partitions(maps_by_partition=None):
    maps = world.lifecycle_partitions() if maps_by_partition is None else maps_by_partition
    return tuple(partition for partition in maps if maps[partition] not in world.MAPS)


def saved_preferences(maps_by_partition=None):
    path = world.PRIVATE / "warm-maps.json"
    values = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else []
    allowed = optional_partitions(maps_by_partition)
    disabled = world.sietches.settings(world.PRIVATE).get("disabledDeserts", [])
    if not isinstance(values, list) or any(type(value) is not int or (value not in allowed and value not in disabled)
                                           for value in values):
        raise ValueError("The saved map preferences are invalid.")
    return set(values)


def preferences(maps_by_partition=None):
    return saved_preferences(maps_by_partition).intersection(optional_partitions(maps_by_partition))


def save(partition, enabled, maps_by_partition=None):
    current = saved_preferences(maps_by_partition)
    if enabled:
        current.add(partition)
    else:
        current.discard(partition)
    atomic_write(world.PRIVATE / "warm-maps.json", json.dumps(sorted(current)))


def sequencing(request=None):
    path = world.PRIVATE / "warm-sequence.json"
    if request is not None:
        if not isinstance(request, dict) or set(request) != {"enabled"} or type(request["enabled"]) is not bool:
            raise ValueError("Choose whether to sequence Keep Warm maps.")
        atomic_write(path, json.dumps(request))
    settings = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {"enabled": False}
    if not isinstance(settings, dict) or set(settings) != {"enabled"} or type(settings["enabled"]) is not bool:
        raise ValueError("The saved Keep Warm sequencing preference is invalid.")
    return settings


def queue_path():
    return world.PRIVATE / "warm-queue.json"


def queue_state():
    path = queue_path()
    return json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}


def reset_queue():
    queue_path().unlink(missing_ok=True)


def queue(expected, maps_by_partition=None):
    maps = world.lifecycle_partitions() if maps_by_partition is None else maps_by_partition
    warm = preferences(maps)
    selected = sorted(warm, key=lambda partition: (maps[partition] == "DeepDesert_1", partition))
    if not selected:
        reset_queue()
        return
    identifier = uuid4().hex
    state = {"id": identifier, "phase": "waiting", "partitions": selected, "world": expected,
             "sequence": sequencing()["enabled"], "queuedAt": int(time.time())}
    atomic_write(queue_path(), json.dumps(state))
    try:
        subprocess.run(
            ["/usr/bin/systemd-run", "--quiet", "--service-type=exec", f"--unit=dst-nextgen-warm-{identifier}.service",
             f"--setenv=DST_NEXTGEN_WORLD_ROOT={world.ROOT}",
             "--property=KillMode=process", "--property=Delegate=yes",
             "/usr/bin/python3", str(Path(__file__).resolve()), identifier],
            capture_output=True, timeout=8, check=True,
        )
    except (OSError, subprocess.SubprocessError):
        atomic_write(queue_path(), json.dumps({**state, "phase": "held",
                     "message": "The Keep Warm queue could not start."}))


def control(command, payload=None):
    import base64

    request = command + "\n"
    if payload is not None:
        request += base64.b64encode(json.dumps(payload).encode()).decode("ascii") + "\n"
    result = subprocess.run(
        [str(world.SCRIPTS / "control-root")], input=request, capture_output=True, text=True,
        check=True, timeout=160,
    )
    return json.loads(result.stdout)


def wait_ready(expected, identifier, partitions):
    while queue_state().get("id") == identifier:
        if len(partitions) == 1 and partitions[0] not in preferences():
            return ""
        try:
            snapshot = control(f"status {expected}")
        except (OSError, subprocess.SubprocessError, ValueError):
            time.sleep(3)
            continue
        maps = {row["partition"]: row for row in snapshot.get("maps", [])}
        if all(maps.get(partition, {}).get("gameReady") is True for partition in partitions):
            return ""
        for partition in partitions:
            failure = maps.get(partition, {}).get("startupError")
            if failure:
                return failure
        time.sleep(3)
    return None


def start_queued(expected, identifier, partition):
    command = f"warm-cascade-start {expected} {partition}"
    while queue_state().get("id") == identifier and partition in preferences():
        try:
            failure = control(command, {"id": identifier}).get("error")
        except (OSError, subprocess.SubprocessError, ValueError):
            time.sleep(3)
            continue
        if failure not in ("A NextGen operation is already in progress.",
                            "The NextGen operation could not complete. Refresh status before retrying."):
            return failure
        time.sleep(3)
    return None


def main():
    identifier = sys.argv[1]
    if not re.fullmatch(r"[a-f0-9]{32}", identifier):
        raise SystemExit("Invalid Keep Warm queue.")
    state = queue_state()
    if state.get("id") != identifier or state.get("phase") != "waiting":
        return
    expected = state["world"]
    reason = ""
    failures = []
    pending_readiness = []
    try:
        if state.get("sequence", True):
            reason = wait_ready(expected, identifier, (1, 2))
            if reason is None:
                return
        if not reason:
            for partition in state["partitions"]:
                if queue_state().get("id") != identifier:
                    return
                if partition not in preferences():
                    continue
                failure = start_queued(expected, identifier, partition)
                if partition not in preferences():
                    continue
                if not failure and state.get("sequence", True):
                    failure = wait_ready(expected, identifier, (partition,))
                    if failure is None:
                        return
                if failure:
                    failures.append(failure)
                elif not state.get("sequence", True):
                    pending_readiness.append(partition)
            # All parallel launches have been issued. Keep startup visible until they are ready.
            for partition in pending_readiness:
                failure = wait_ready(expected, identifier, (partition,))
                if failure is None:
                    return
                if failure:
                    failures.append(failure)
    except (OSError, subprocess.SubprocessError, ValueError):
        reason = "Keep Warm could not verify a map start. Check the map status before retrying."
    if queue_state().get("id") == identifier:
        control(f"warm-cascade-finish {expected}", {
            "id": identifier, "message": (reason or " ".join(failures))[:400], "held": bool(reason),
        })


if __name__ == "__main__":
    main()
