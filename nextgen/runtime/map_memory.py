"""Read guest memory and manage explicit per-map RAM limits."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import NamedTemporaryFile

from user_ini import atomic_write
from game_plan import memory_bytes

MIB = 1024**2
GIB = 1024**3
RESERVE = 2 * GIB
MAX_LIMIT = 128 * GIB
SWAP_POOL = 4 * GIB
SWAP_PER_MAP = 2 * GIB


def policy(private):
    path = private / "map-memory-policy.json"
    if not path.is_file():
        return {"shared": False, "swap": False}
    return validate_policy(json.loads(path.read_text(encoding="utf-8")))


def validate_policy(value):
    if not isinstance(value, dict) or set(value) != {"shared", "swap"} or any(type(flag) is not bool for flag in value.values()):
        raise ValueError("Choose the shared RAM and experimental swap settings.")
    return value


def save_policy(private, value):
    atomic_write(private / "map-memory-policy.json", json.dumps(validate_policy(value)))


def admission_bytes(limit, shared):
    # Shared mode uses a smaller startup estimate. The map's hard limit is
    # unchanged and the guest reserve still applies to the entire launch.
    return min(limit, max(2 * GIB, limit // 2)) if shared else limit


def ensure_swap(private):
    # Linux reserves the first page of a swap file for its header.
    if host_memory().get("SwapTotal", 0) >= SWAP_POOL - os.sysconf("SC_PAGE_SIZE"):
        return
    path = private / "dst-map.swap"
    if path.is_symlink():
        raise ValueError("The managed NextGen swap path is invalid.")
    if not path.exists():
        if shutil.disk_usage(private).free < 2 * SWAP_POOL:
            raise ValueError("The guest needs 8 GiB free to enable its 4 GiB NextGen swap file.")
        temp = None
        try:
            with NamedTemporaryFile(dir=private, prefix=".dst-map-swap-", delete=False) as handle:
                temp = Path(handle.name)
            subprocess.run(["fallocate", "-l", str(SWAP_POOL), str(temp)], check=True, capture_output=True, timeout=30)
            subprocess.run(["mkswap", str(temp)], check=True, capture_output=True, timeout=10)
            temp.replace(path)
        except (OSError, subprocess.SubprocessError):
            raise ValueError("Could not prepare the NextGen swap file on this guest filesystem.") from None
        finally:
            if temp is not None:
                temp.unlink(missing_ok=True)
    if not path.is_file() or path.stat().st_size != SWAP_POOL or path.stat().st_uid != 0 or path.stat().st_mode & 0o077:
        raise ValueError("The managed NextGen swap file could not be verified.")
    try:
        subprocess.run(["swapon", str(path)], check=True, capture_output=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        raise ValueError("Could not enable the managed NextGen swap file.") from None


def host_memory():
    values = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        name, _, field = line.partition(":")
        if name in {"MemTotal", "MemAvailable", "SwapTotal", "SwapFree"}:
            values[name] = int(field.split()[0]) * 1024
    return values


def stock_limits(template):
    sets = template["world"]["spec"]["serverGroup"]["template"]["spec"]["sets"]
    return {row["map"]: memory_bytes(row["resources"]["limits"]["memory"]) for row in sets}


def overrides(private, template, supported):
    path = private / "map-memory.json"
    saved = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    if not isinstance(saved, dict) or set(saved) - set(supported):
        raise ValueError("The saved map memory limits do not match the installed maps.")
    if any(type(amount) is not int or not 512 * MIB <= amount <= MAX_LIMIT for amount in saved.values()):
        raise ValueError("A saved map memory limit is outside the installed map's supported range.")
    return saved


def persist(private, template, supported, request):
    if not isinstance(request, dict) or set(request) != {"map", "limitMiB"}:
        raise ValueError("Choose a map and a RAM limit.")
    name, amount = request["map"], request["limitMiB"]
    if not isinstance(name, str) or name not in supported:
        raise ValueError("Choose a supported map.")
    saved = overrides(private, template, supported)
    if amount is None:
        saved.pop(name, None)
    else:
        stock = stock_limits(template)[name] // MIB
        if type(amount) is not int or not 512 <= amount <= MAX_LIMIT // MIB:
            raise ValueError("Enter a RAM limit from 0.5 to 128 GiB.")
        if amount == stock:
            saved.pop(name, None)
        else:
            saved[name] = amount * MIB
    atomic_write(private / "map-memory.json", json.dumps(saved))


def usage(container):
    state = container["State"] if container else {}
    pid = state.get("Pid")
    if not state.get("Running") or type(pid) is not int or pid <= 0:
        return None
    try:
        group = next(line.removeprefix("0::") for line in Path(f"/proc/{pid}/cgroup").read_text().splitlines()
                     if line.startswith("0::/"))
        if not re.fullmatch(r"/[A-Za-z0-9_.@/\-]+", group) or ".." in group.split("/"):
            return None
        return int((Path("/sys/fs/cgroup") / group.lstrip("/") / "memory.current").read_text())
    except (OSError, ValueError, StopIteration):
        return None
