"""Install bundled management scripts atomically on an existing NextGen guest."""
import base64
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import socket
import stat
import subprocess
import sys


SCRIPTS = {"control-root", "status-root", "ssh-control"}
REQUIRED = SCRIPTS | {"control.py", "world.py", "native-game.sh", "storage.py"}
MAX_PACKAGE = 16 * 1024 * 1024
MAP_DEMAND_UNIT = "dst-nextgen-map-demand.service"


def exchange(first, second):
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
    if rename(-100, os.fsencode(first), -100, os.fsencode(second), 2):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def sync_directory(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def unpack(entries):
    files = {}
    for entry in entries:
        name, expected = entry["name"], entry["sha256"]
        if ((name not in SCRIPTS and name not in {"regis-update-recipe.json", "cross_map_restore.sql"} and not re.fullmatch(r"[a-z][a-z0-9_]*(?:-[a-z0-9_]+)*\.(py|sh)", name))
                or name in files):
            raise ValueError("The installed DST management bundle contains an unexpected filename.")
        data = base64.b64decode(entry["data"], validate=True)
        if hashlib.sha256(data).hexdigest() != expected:
            raise ValueError("A bundled management file did not match its checksum.")
        if name.endswith(".py"):
            compile(data, name, "exec")
        files[name] = data
    if not REQUIRED <= files.keys():
        raise ValueError("The installed DST management bundle is incomplete.")
    return files


def install(runtime, state, request):
    if (state / "world-id").read_text().strip() != request["world"]:
        raise ValueError("The SSH guest does not match the selected NextGen world.")
    if runtime.resolve(strict=True) != runtime or runtime.stat().st_uid != os.geteuid():
        raise ValueError("The guest management directory could not be verified.")
    files = unpack(request["files"])
    with (state / "control.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"worldId": request["world"], "busy": True}
        changed = []
        for name, data in files.items():
            path = runtime / name
            if path.is_symlink() or (path.exists() and
                    (not stat.S_ISREG(path.stat().st_mode) or path.stat().st_uid != os.geteuid())):
                raise ValueError("A guest management file could not be verified.")
            if not path.exists() or path.read_bytes() != data:
                changed.append(name)
        if changed:
            reload_adapter = any(name in changed for name in ("map_demand.py", "world_template.py")) and subprocess.run(
                ["systemctl", "is-active", "--quiet", MAP_DEMAND_UNIT], check=False, timeout=5,
            ).returncode == 0
            stage = runtime.with_name(".dst-nextgen-ssh-update")
            if stage.is_symlink() or (stage.exists() and
                    (not stage.is_dir() or stage.stat().st_uid != os.geteuid())):
                raise ValueError("The guest management staging directory could not be verified.")
            if stage.exists():
                shutil.rmtree(stage)
            try:
                shutil.copytree(runtime, stage, symlinks=True, ignore=shutil.ignore_patterns("__pycache__"))
                for name in changed:
                    path = stage / name
                    with path.open("wb") as stream:
                        os.fchmod(stream.fileno(), 0o755 if name in SCRIPTS or name.endswith(".sh") else 0o644)
                        stream.write(files[name])
                        stream.flush()
                        os.fsync(stream.fileno())
                for folder, _, names in os.walk(stage, topdown=False):
                    for name in names:
                        path = Path(folder) / name
                        if not path.is_symlink() and path.is_file():
                            with path.open("rb") as stream:
                                os.fsync(stream.fileno())
                    sync_directory(folder)
                sync_directory(runtime.parent)
                exchange(runtime, stage)
                try:
                    sync_directory(runtime.parent)
                    if any((runtime / name).read_bytes() != data for name, data in files.items()):
                        raise OSError("The installed guest management files did not pass readback.")
                    if reload_adapter:
                        subprocess.run(["systemctl", "restart", MAP_DEMAND_UNIT], check=True, timeout=25)
                except Exception:
                    exchange(runtime, stage)
                    sync_directory(runtime.parent)
                    if reload_adapter:
                        subprocess.run(["systemctl", "start", MAP_DEMAND_UNIT], check=False, timeout=15)
                    raise
            finally:
                if stage.is_dir():
                    shutil.rmtree(stage)
                sync_directory(runtime.parent)
        return {"worldId": request["world"], "files": len(files), "changed": changed}


def main():
    if os.geteuid() != 0 or socket.gethostname() != "dst-nextgen-lab":
        raise SystemExit("Use the paired NextGen guest operator.")
    try:
        payload = bundle
        if len(payload) > MAX_PACKAGE:
            raise ValueError("The DST management bundle exceeds the update limit.")
        result = install(Path("/opt/dst-nextgen-preview"), Path("/home/dstlab/nextgen-world/state"),
                         json.loads(base64.b64decode(payload, validate=True)))
    except (OSError, ValueError, KeyError, TypeError, SyntaxError, subprocess.SubprocessError) as error:
        raise SystemExit(str(error))
    print(json.dumps(result, separators=(",", ":")))


if __name__ == "__main__":
    main()
