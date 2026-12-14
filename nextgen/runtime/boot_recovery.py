"""Restore the previously running NextGen battlegroup when its VM boots."""
import json
import os
from pathlib import Path
import subprocess
import sys


UNIT = "dst-nextgen-boot-recovery.service"
STOP_UNIT = "dst-nextgen-host-shutdown.service"
UNIT_DIR = Path("/etc/systemd/system")
INSTALLATION = Path("/opt/dst-nextgen-preview")
START_ACTIONS = {"Nothing", "StartIfRunning", "Start"}
STOP_ACTIONS = {"TurnOff", "Save", "ShutDown"}
UNIT_CONTENTS = """[Unit]
Description=Restore the DST NextGen battlegroup at guest boot
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
Environment=DST_NEXTGEN_WORLD_ROOT=/home/dstlab/nextgen-world
ExecStart=/usr/bin/python3 /opt/dst-nextgen-preview/boot_recovery.py
TimeoutStartSec=240

[Install]
WantedBy=multi-user.target
"""
STOP_CONTENTS = """[Unit]
Description=Stop the DST NextGen battlegroup before guest shutdown
After=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=DST_NEXTGEN_WORLD_ROOT=/home/dstlab/nextgen-world
ExecStart=/bin/true
ExecStop=/usr/bin/python3 /opt/dst-nextgen-preview/boot_recovery.py --stop
TimeoutStopSec=180

[Install]
WantedBy=multi-user.target
"""


def state_path(world):
    return world.PRIVATE / "boot-recovery.json"


def state(world):
    path = state_path(world)
    try:
        saved = json.loads(path.read_text(encoding="utf-8"))
        resume, host_start, host_stop = saved["resume"], saved["hostStart"], saved["hostStop"]
        if type(resume) is bool and host_start in START_ACTIONS and host_stop in STOP_ACTIONS:
            return {"enabled": True, "resume": resume, "hostStart": host_start, "hostStop": host_stop}
    except (OSError, ValueError, TypeError, KeyError):
        pass
    return {"enabled": False, "resume": False}


def remember(world, resume):
    current = state(world)
    if current["enabled"] and current["resume"] != resume:
        world.save(state_path(world), json.dumps({"resume": resume, "hostStart": current["hostStart"],
                                                  "hostStop": current["hostStop"]}))


def configure(world, enabled, running, host_start=None, host_stop=None):
    current = state(world)
    if enabled:
        if not current["enabled"] and (host_start not in START_ACTIONS or host_stop not in STOP_ACTIONS):
            raise ValueError("The existing Hyper-V startup and shutdown actions could not be verified.")
        changed = False
        for unit, contents in ((UNIT, UNIT_CONTENTS), (STOP_UNIT, STOP_CONTENTS)):
            path = UNIT_DIR / unit
            if not path.is_file() or path.read_text(encoding="utf-8") != contents:
                world.save(path, contents)
                changed = True
        if changed:
            subprocess.run(["systemctl", "daemon-reload"], check=True, timeout=16)
        subprocess.run(["systemctl", "enable", UNIT, STOP_UNIT], check=True, timeout=16)
        subprocess.run(["systemctl", "start", STOP_UNIT], check=True, timeout=16)
        if not current["enabled"]:
            world.save(state_path(world), json.dumps({"resume": running, "hostStart": host_start,
                                                      "hostStop": host_stop}))
    elif current["enabled"]:
        subprocess.run(["systemctl", "disable", UNIT, STOP_UNIT], check=True, timeout=16)
        state_path(world).unlink(missing_ok=True)
    return state(world)


def main():
    import world

    args = sys.argv[1:]
    if args not in ([], ["--resume"], ["--stop"]):
        raise SystemExit("Invalid NextGen boot recovery action.")
    shutdown = args == ["--stop"]
    saved = state(world)
    if os.geteuid() != 0 or not (saved["enabled"] if shutdown else saved["resume"]):
        return
    if not args:
        # Existing guests boot through a oneshot unit with KillMode=control-group.
        # Give Podman its own delegated worker so that unit can finish without
        # signalling the service containers it just restored.
        subprocess.run(
            ["/usr/bin/systemd-run", "--quiet", "--wait", "--collect",
             "--unit=dst-nextgen-boot-resume.service", "--service-type=oneshot",
             "--property=Delegate=yes", "--property=KillMode=process",
             f"--setenv=DST_NEXTGEN_WORLD_ROOT={world.ROOT}",
             sys.executable, str(Path(__file__).resolve()), "--resume"],
            check=True, timeout=230,
        )
        return

    import control

    identity = (world.PRIVATE / "world-id").read_text(encoding="ascii").strip()
    address = (INSTALLATION / "endpoint").read_text(encoding="ascii").strip()
    control.invoke("host-shutdown" if shutdown else "start", identity, None, address)


if __name__ == "__main__":
    main()
