"""Linux invocations of the bundled Atlas observers on the owned game guest."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


def list_owned_games(prefix):
    result = subprocess.run(
        ["podman", "ps", "--no-trunc", "--filter", "label=io.dst.nextgen.owner=" + os.uname().nodename,
         "--format", "{{.ID}}|{{.Names}}"], text=True, capture_output=True, timeout=4, check=True)
    containers = {line.split("|", 1)[0] for line in result.stdout.splitlines()
                  if re.fullmatch(r"[a-f0-9]{64}[|]" + re.escape(prefix) + r"-game-[1-9][0-9]*", line)}
    return containers


def owned_games(prefix):
    # Each adapter is a separate process. Share only immutable container IDs
    # in this unit's private RuntimeDirectory, never PIDs or observations.
    runtime = Path('/run/dst-nextgen-atlas')
    if not runtime.is_dir():
        return list_owned_games(prefix)
    with (runtime / 'game-ids.json').open('a+') as index:
        fcntl.flock(index, fcntl.LOCK_EX)
        index.seek(0)
        try:
            saved = json.load(index)
            if (saved['prefix'] == prefix and 0 <= time.monotonic() - saved['time'] < 1
                    and saved['ids'] and all(re.fullmatch('[a-f0-9]{64}', item) for item in saved['ids'])):
                return set(saved['ids'])
        except (ValueError, KeyError, TypeError):
            pass
        ids = list_owned_games(prefix)
        index.seek(0)
        index.truncate()
        json.dump(dict(prefix=prefix, time=time.monotonic(), ids=sorted(ids)), index)
        return ids


def partition_names():
    """Return optional names for the configured partition IDs."""
    selection = Path("/home/dstlab/nextgen-world/state/sietches.json")
    try:
        saved = json.loads(selection.read_text(encoding="utf-8"))
        names = dict(zip(map(str, saved["ids"]), saved["names"]))
        names.update(saved.get("desertNames", {}))
        return {key: value for key, value in names.items()
                if re.fullmatch(r"[1-9][0-9]*", key) and isinstance(value, str)
                and re.fullmatch(r"[\w .()&-]{1,50}", value)}
    except (OSError, ValueError, KeyError, TypeError):
        return {}


def game_processes():
    containers = owned_games(os.environ["DST_ATLAS_GAME_PREFIX"])
    owned = set()
    for process in Path("/proc").iterdir():
        if not process.name.isdecimal():
            continue
        try:
            executable = os.readlink(process / "exe")
            if "DuneSandboxServer" not in executable:
                continue
            group = (process / "cgroup").read_text()
            if containers.intersection(re.findall(r"libpod-([a-f0-9]{64})(?:[.]scope)?", group)):
                owned.add(process.name)
        except OSError:
            continue
    return owned


def observe(command, source, timeout):
    owned = game_processes()
    if not owned:
        raise ValueError("No running NextGen map process is available.")
    if set(re.findall(r"/proc/([0-9]+)(?:/|\b)", command)) - owned:
        raise ValueError("The map process changed.")
    command = command.replace("for d in /proc/[0-9]*; do",
                              "for d in " + " ".join("/proc/" + pid for pid in sorted(owned)) + "; do")
    command = command.replace("/var/lib/dst-atlas/readers/", os.environ["DST_ATLAS_READERS"] + "/")
    return subprocess.run(["/bin/bash", "-c", command], input=source, capture_output=True, timeout=timeout)


def query_command():
    database = os.environ["DST_ATLAS_GAME_PREFIX"] + "-postgres"
    health = subprocess.run(
        ["podman", "inspect", "--format", '{{.State.Running}}|{{index .Config.Labels "io.dst.nextgen.owner"}}', database],
        text=True, capture_output=True, check=True, timeout=4)
    if health.stdout.strip() != "true|" + os.uname().nodename:
        raise ValueError("The selected game database is unavailable.")
    return ["podman", "exec", "-i", "--user", "postgres", database,
         "psql", "-X", "-q", "-t", "-A", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", "dune"]


def query(sql):
    return subprocess.run(query_command(), input="BEGIN READ ONLY;\nSET LOCAL statement_timeout=20000;\n" + sql + "\nROLLBACK;\n",
        text=True, capture_output=True, timeout=30)


def main(args):
    options = {args[i].lower(): args[i + 1] for i in range(len(args) - 1) if args[i].startswith("-")}
    root = Path(os.environ["DST_MAP_ROOT"]).resolve()
    script = Path(options["-file"]).resolve()
    output = Path(options["-outputfile"]).resolve()
    if not script.is_relative_to(root) or not output.is_relative_to(root):
        raise ValueError("The Atlas invocation has an invalid workspace.")
    started = time.monotonic()
    if script.name == "remote.ps1":
        command = Path(options["-commandfile"]).resolve()
        source = Path(options["-inputfile"]).resolve() if "-inputfile" in options else None
        if not command.is_relative_to(root) or (source and not source.is_relative_to(root)):
            raise ValueError("Invalid bundled map observer input.")
        result = observe(command.read_text(encoding="utf-8"), source.read_bytes() if source else None,
                         min(300, int(options.get("-timeout", "60"))))
        if result.returncode:
            sys.stderr.buffer.write(result.stderr[-1024:])
            return result.returncode
        output.write_bytes(result.stdout)
    elif script.name == "query.ps1":
        path = Path(options["-sqlfile"]).resolve()
        if path not in (root / "collect.sql", root / "base-models.sql"):
            raise ValueError("Invalid bundled map query.")
        result = query(path.read_text(encoding="utf-8"))
        if result.returncode:
            sys.stderr.write("Selected map read failed.\n")
            return result.returncode
        rows = [[line] for line in result.stdout.splitlines() if line.strip()]
        output.write_text(json.dumps({"ok": True, "rows": rows, "rowCount": len(rows),
                                      "durationMs": round((time.monotonic() - started) * 1000)}))
    else:
        raise ValueError("Unsupported bundled map observer.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))


# Process-local, immutable ownership binding. The cgroup, executable and
# start tick must still match on every invocation, including after a restart.
_verified = {}


def position_batch(pid, started, source, timeout):
    process = Path("/proc") / pid
    prefix = os.environ["DST_ATLAS_GAME_PREFIX"]
    group = (process / "cgroup").read_text()
    identity = (prefix, group, started)
    if "DuneSandboxServer" not in os.readlink(process / "exe"):
        raise ValueError("The map process changed.")
    if _verified.get(pid) != identity:
        if not owned_games(prefix).intersection(re.findall(r"libpod-([a-f0-9]{64})(?:[.]scope)?", group)):
            raise ValueError("The map process changed.")
        if len(_verified) >= 64:
            _verified.clear()
        _verified[pid] = identity
    if (process / "stat").read_text().rsplit(")", 1)[1].split()[19] != started:
        raise ValueError("The map process changed.")
    return subprocess.run([os.path.join(os.environ["DST_ATLAS_READERS"], "bulk"), str(process / "mem")],
                          input=source, capture_output=True, timeout=timeout)
