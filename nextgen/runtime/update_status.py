"""Read the installed and public Funcom game-server build for NextGen."""
from datetime import datetime, timezone
import json
import re
import subprocess

import world
from user_ini import atomic_write

APP_ID = "4754530"


def version(assets=None):
    manifest = (assets if assets is not None else world.ASSETS) / "steamapps" / f"appmanifest_{APP_ID}.acf"
    if manifest.is_symlink() or not manifest.is_file() or manifest.stat().st_size > 1024 * 1024:
        raise ValueError("The installed game server version could not be verified.")
    content = manifest.read_text(encoding="utf-8-sig")
    if not re.search(r'^\s*"appid"\s+"' + APP_ID + r'"\s*$', content, re.M):
        raise ValueError("The manifest does not identify the Funcom self-hosted server.")
    builds = re.findall(r'^\s*"buildid"\s+"([1-9][0-9]{0,17})"\s*$', content, re.M)
    if len(builds) != 1:
        raise ValueError("The installed game server build is missing or ambiguous.")
    return builds[0]


def read(force=False):
    installed = version()
    cache = world.PRIVATE / "nextgen-update-check.json"
    state = {}
    if force:
        steam = world.ROOT / "steam" / "steamcmd.sh"
        if not steam.is_file():
            raise ValueError("SteamCMD is unavailable on the NextGen guest.")
        check = subprocess.run(
            ["/usr/sbin/runuser", "-u", "dstlab", "--", str(steam),
             "+login", "anonymous", "+app_info_update", "1", "+app_info_print", APP_ID, "+quit"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True, text=True,
            cwd=world.ROOT, timeout=35,
        )
        branch = re.search(r'"branches"\s*\{\s*"public"\s*\{([^{}]*)\}', check.stdout, re.S)
        match = re.search(r'"buildid"\s+"([1-9][0-9]{0,17})"', branch.group(1)) if branch else None
        if not match:
            raise ValueError("Steam did not report a public game server build.")
        state = {"latestBuild": match.group(1), "checkedAt": datetime.now(timezone.utc).isoformat()}
        atomic_write(cache, json.dumps(state))
    elif cache.is_file():
        state = json.loads(cache.read_text(encoding="utf-8"))
    latest = state.get("latestBuild", "")
    return {
        "ok": True, "installedBuild": installed, "latestBuild": latest,
        "updateAvailable": bool(latest and int(latest) > int(installed)),
        "checkedAt": state.get("checkedAt", ""),
    }
