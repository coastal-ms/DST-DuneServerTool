"""Authoritative INIs staged for the next start of an isolated NextGen world."""
import base64
import hashlib
import io
import json
import os
import re
import stat
from pathlib import Path
from tempfile import NamedTemporaryFile
from uuid import uuid4
from zipfile import ZIP_DEFLATED, ZipFile

FILENAMES = {
    "game": "UserGame.ini",
    "engine": "UserEngine.ini",
    "server": "UserServerCustomSettings.ini",
}
MAX_FILE_BYTES = 512 * 1024
SETTINGS_PATH = Path("home/dune/server/DuneSandbox/Saved/UserSettings")
BACKUP_PATTERN = re.compile(r"user-ini-(?:[a-f0-9]{64}\.backup\.json|map-[1-9][0-9]{0,8}-[a-f0-9]{64}\.backup\.ini)")


def atomic_write(path, text, owner=None):
    temp = None
    try:
        with NamedTemporaryFile(mode="w", encoding="utf-8", newline="", dir=path.parent,
                                prefix=".dst-", delete=False) as handle:
            temp = Path(handle.name)
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
            if owner:
                os.fchown(handle.fileno(), *owner)
        temp.replace(path)
    finally:
        if temp is not None:
            temp.unlink(missing_ok=True)


def open_saved_settings(volume):
    mount = volume.get("Mountpoint") if volume else None
    if not isinstance(mount, str) or not Path(mount).is_absolute():
        raise ValueError("The selected world has no owned settings volume.")
    root = os.open(mount, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        return os.open("UserSettings", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=root)
    finally:
        os.close(root)


def read_saved_setting(directory, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
    except FileNotFoundError:
        return "", None
    with os.fdopen(fd, "rb") as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > MAX_FILE_BYTES:
            raise ValueError("The File Browser INI must be a regular settings file of at most 512 KiB.")
        raw = handle.read(MAX_FILE_BYTES + 1)
        if len(raw) > MAX_FILE_BYTES or b"\0" in raw:
            raise ValueError("The File Browser INI is too large or contains invalid text.")
        return raw.decode("utf-8"), info


def write_saved_setting(directory, name, text):
    temporary = ".dst-ini-" + uuid4().hex
    fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(text.encode("utf-8"))
            handle.flush()
            os.fchown(handle.fileno(), 1000, 65534)
            os.fsync(handle.fileno())
        os.replace(temporary, name, src_dir_fd=directory, dst_dir_fd=directory)
    finally:
        try:
            os.unlink(temporary, dir_fd=directory)
        except FileNotFoundError:
            pass


def file_browser_settings_enabled(private):
    return (private / "file-browser-ini-ready").is_file()


def saved_settings_volume(project):
    import world
    return world.owned("volume", f"dst-{project}-game-1-saved")


def enable_file_browser_settings(private, assets, project, volume):
    if file_browser_settings_enabled(private):
        return
    # Existing root-owned empty files are placeholders created for the old bind mounts.
    staged = read_files(private, assets, project)
    directory = open_saved_settings(volume)
    try:
        existing = {key: read_saved_setting(directory, name) for key, name in FILENAMES.items()}
        for key, name in FILENAMES.items():
            text, info = existing[key]
            if info is None or (info.st_uid == 0 and not text):
                write_saved_setting(directory, name, staged[key])
            elif info.st_uid != 1000 or not info.st_mode & stat.S_IRUSR or not info.st_mode & stat.S_IWUSR:
                write_saved_setting(directory, name, text)
        atomic_write(private / "file-browser-ini-ready", "enabled\n")
    finally:
        os.close(directory)


def read_files(private, assets, project):
    if file_browser_settings_enabled(private):
        directory = open_saved_settings(saved_settings_volume(project))
        try:
            return {key: read_saved_setting(directory, name)[0] for key, name in FILENAMES.items()}
        finally:
            os.close(directory)
    managed = private / "user-ini.json"
    if managed.is_file():
        return json.loads(managed.read_text(encoding="utf-8"))
    installed = private / "components" / f"dst-{project}-game-1" / SETTINGS_PATH
    files = {}
    for key, name in FILENAMES.items():
        source = installed / name
        if not source.is_file():
            source = assets / "scripts/setup/config" / name
        files[key] = source.read_bytes().decode("utf-8")
    return files


def revision(files):
    serialized = json.dumps(files, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(serialized.encode("utf-8")).hexdigest()


def snapshot(private, assets, project):
    files = read_files(private, assets, project)
    return {"files": files, "revision": revision(files)}


def save_backup(private, snapshot):
    backup = private / f"user-ini-{snapshot['revision']}.backup.json"
    if backup.is_symlink():
        raise ValueError("The INI backup path is invalid.")
    if not backup.exists():
        atomic_write(backup, json.dumps(snapshot["files"], ensure_ascii=False))
    if revision(json.loads(backup.read_text(encoding="utf-8"))) != snapshot["revision"]:
        raise ValueError("Could not verify the saved INI backup.")
    return backup


def update(private, assets, project, request):
    backup_only = isinstance(request, dict) and request.keys() == {"revision", "backupOnly"} and request["backupOnly"] is True
    if not isinstance(request, dict) or (not backup_only and set(request) != {"files", "revision"}):
        raise ValueError("A reviewed INI revision and file changes are required.")
    current = snapshot(private, assets, project)
    if current["revision"] != request["revision"]:
        raise ValueError("Settings changed since they were loaded. Refresh and review them before saving.")
    if backup_only:
        backup = save_backup(private, current)
        return {**current, "backup": {"path": backup.name}}
    changed = request["files"]
    if not isinstance(changed, dict) or not changed or set(changed) - FILENAMES.keys():
        raise ValueError("Unsupported NextGen INI file.")
    for text in changed.values():
        if not isinstance(text, str) or "\0" in text or len(text.encode("utf-8")) > MAX_FILE_BYTES:
            raise ValueError("A NextGen INI file is too large or contains invalid text.")
    files = {**current["files"], **changed}
    backup = None
    if files != current["files"]:
        backup = save_backup(private, current)
        if file_browser_settings_enabled(private):
            directory = open_saved_settings(saved_settings_volume(project))
            applied = []
            try:
                original = {key: read_saved_setting(directory, name) for key, name in FILENAMES.items()}
                if any(text != current["files"][key] for key, (text, _) in original.items()):
                    raise ValueError("Settings changed since they were loaded. Refresh and review them before saving.")
                try:
                    for key in changed:
                        if files[key] != current["files"][key]:
                            write_saved_setting(directory, FILENAMES[key], files[key])
                            applied.append(key)
                except OSError:
                    for key in reversed(applied):
                        name = FILENAMES[key]
                        if read_saved_setting(directory, name)[0] != files[key]:
                            continue
                        text, info = original[key]
                        if info is None:
                            os.unlink(name, dir_fd=directory)
                        else:
                            write_saved_setting(directory, name, text)
                    raise
            finally:
                os.close(directory)
        else:
            atomic_write(private / "user-ini.json", json.dumps(files, ensure_ascii=False))
    return {"files": files, "revision": revision(files), "backup": {"path": str(backup) if backup else ""}}


PVP_SECTION = "/Script/DuneSandbox.PvpPveSettings"
PVP_KEY = re.compile(r"^[+.!-]?(m_bShouldForceEnablePvpOnAllPartitions|m_PvpEnabledPartitions)\s*=", re.I)
PVP_PARTITION = re.compile(r"^\+?m_PvpEnabledPartitions\s*=\s*([0-9]+)\s*$", re.I)


def stage_deep_desert_pvp(private, assets, project, current, configured, active, request):
    if not isinstance(request, dict) or set(request) != {"revision", "enabled", "partitionIds"}:
        raise ValueError("A reviewed Deep Desert PvP selection is required.")
    if request["revision"] != current["revision"]:
        raise ValueError("Settings changed since they were loaded. Refresh before saving.")
    ids = request["partitionIds"]
    enabled = request["enabled"]
    if type(enabled) is not bool or not isinstance(ids, list) or any(type(i) is not int or i <= 0 for i in ids):
        raise ValueError("Select valid Deep Desert partitions.")
    if set(ids) - active or (enabled and not ids):
        raise ValueError("Select at least one currently running Deep Desert partition for PvP.")

    original = current["files"]["game"]
    newline = "\r\n" if "\r\n" in original else "\n"
    output = []
    section = ""
    insert_at = None
    inactive = set()
    for line in original.splitlines(keepends=True):
        text = line.strip().lstrip("\ufeff")
        if text.startswith("[") and text.endswith("]"):
            section = text[1:-1].strip().casefold()
            if section == PVP_SECTION.casefold():
                insert_at = len(output) + 1
        if section == PVP_SECTION.casefold() and PVP_KEY.match(text):
            match = PVP_PARTITION.fullmatch(text)
            if enabled and match:
                inactive.add(int(match[1]))
            continue
        output.append(line)

    if insert_at is None:
        if output and not output[-1].endswith(("\r", "\n")):
            output[-1] += newline
        output.append(f"[{PVP_SECTION}]{newline}")
        insert_at = len(output)
    elif not output[insert_at - 1].endswith(("\r", "\n")):
        output[insert_at - 1] += newline
    selected = sorted(set(ids) | (inactive & configured - active)) if enabled else []
    output[insert_at:insert_at] = [f"m_bShouldForceEnablePvpOnAllPartitions=False{newline}", *(
        f"+m_PvpEnabledPartitions={partition}{newline}" for partition in selected
    )]
    return update(private, assets, project, {"revision": current["revision"], "files": {"game": "".join(output)}})


def preference(private, new=None):
    path = private / "user-ini-preference.json"
    if new is not None:
        if not isinstance(new, dict) or set(new) != {"enabled"} or type(new["enabled"]) is not bool:
            raise ValueError("The NextGen settings preference must be a boolean.")
        atomic_write(path, json.dumps(new))
    return json.loads(path.read_text(encoding="utf-8")) if path.exists() else {"enabled": True}


def ini_backups(private, operation, request=None):
    def get_file(name):
        if not isinstance(name, str) or not BACKUP_PATTERN.fullmatch(name):
            raise ValueError("Select an INI backup from the current list.")
        path = private / name
        if path.is_symlink() or not path.is_file():
            raise ValueError("The INI backup has changed or is missing.")
        return path

    if operation == "ini-backups":
        entries = []
        for path in private.glob("user-ini-*.backup.*"):
            if BACKUP_PATTERN.fullmatch(path.name) and path.is_file() and not path.is_symlink():
                info = path.stat()
                if info.st_size > 4 * 1024 * 1024:
                    continue
                content = path.read_bytes()
                entries.append({"path": path.name, "name": path.name, "folder": "Server settings",
                                "size": len(content), "modified": int(info.st_mtime),
                                "sha256": hashlib.sha256(content).hexdigest()})
        return {"backups": sorted(entries, key=lambda row: row["modified"], reverse=True)[:200]}
    requested = request.get("files") if isinstance(request, dict) else None
    if not isinstance(requested, list) or not 1 <= len(requested) <= 24:
        raise ValueError("Select between one and 24 INI backups.")
    verified = {}
    total = 0
    for row in requested:
        if not isinstance(row, dict):
            raise ValueError("Invalid INI backup selection.")
        path = get_file(row.get("path"))
        total += path.stat().st_size
        if total > 12 * 1024 * 1024:
            raise ValueError("Select fewer backups for this operation.")
        raw = path.read_bytes()
        if hashlib.sha256(raw).hexdigest() != row.get("sha256"):
            raise ValueError("The INI backup changed. Refresh the list first.")
        verified[path] = raw
    if operation == "ini-backup-delete":
        for path in verified:
            path.unlink()
        return {"deleted": len(verified), "results": [{"path": path.name, "ok": True} for path in verified]}
    buffer = io.BytesIO()
    with ZipFile(buffer, "w", ZIP_DEFLATED) as archive:
        for path, raw in verified.items():
            if path.suffix == ".json":
                for key, value in json.loads(raw).items():
                    archive.writestr(f"{path.stem}/{FILENAMES[key]}", value)
            else:
                archive.writestr(f"{path.stem}/{FILENAMES['server']}", raw)
    return {"filename": "DST-server-INI-backups.zip", "base64": base64.b64encode(buffer.getvalue()).decode("ascii")}


def configure_map(private, container, defaults):
    """Refresh stopped containers' existing bind mounts and seed new ones."""
    shared = file_browser_settings_enabled(private)
    managed = preference(private)["enabled"]
    if not shared and not managed:
        return defaults
    path = private / "user-ini.json"
    prefix, _, partition = container.rpartition("-game-")
    override = private / f"user-ini-map-{partition}.ini"
    if not shared and not path.is_file() and not override.is_file():
        return defaults
    files = dict(defaults)
    if shared:
        files.update({FILENAMES[key]: value for key, value in read_files(private, None, prefix.removeprefix("dst-")).items()})
    elif path.is_file():
        files.update({FILENAMES[key]: value for key, value in json.loads(path.read_text(encoding="utf-8")).items()})
    if managed and override.is_file():
        files[FILENAMES["server"]] = override.read_bytes().decode("utf-8")
    installed = private / "components" / container / SETTINGS_PATH
    if installed.is_dir():
        for name, text in files.items():
            atomic_write(installed / name, text, (1000, 65534))
    return files


def map_snapshot(private, assets, project, partition):
    override = private / f"user-ini-map-{partition}.ini"
    overridden = override.is_file()
    raw = override.read_bytes().decode("utf-8") if overridden else read_files(private, assets, project)["server"]
    stamp = revision({"raw": raw, "overridden": overridden})
    active = private / "components" / f"dst-{project}-game-{partition}" / SETTINGS_PATH / FILENAMES["server"]
    pending = (active.read_bytes() != raw.encode("utf-8")) if active.is_file() else overridden
    clock = active.parent.parent / ".dst-effective-settings" / "UserGame.ini"
    # Return only time keys, never unrelated server INI values.
    clock_ini = None
    if not clock.parent.is_symlink() and not clock.is_symlink() and clock.is_file():
        inside = False
        lines = ["[/Script/DuneSandbox.TimeOfDaySettings]"]
        for line in clock.read_text(encoding="utf-8-sig").splitlines():
            key = line.strip().lower()
            if key.startswith("["):
                inside = key == "[/script/dunesandbox.timeofdaysettings]"
            elif inside and key.partition("=")[0].strip() in ("m_starttime", "m_btimeofdayenabled"):
                lines.append(line)
        clock_ini = "\n".join(lines)
    return {"clockIni": clock_ini, "raw": raw, "overridden": overridden, "revision": stamp, "pendingRestart": pending}


def map_update(private, assets, project, partition, request):
    if not isinstance(request, dict) or set(request) != {"revision", "raw"}:
        raise ValueError("A reviewed map INI revision is required.")
    current = map_snapshot(private, assets, project, partition)
    if current["revision"] != request["revision"]:
        raise ValueError("Map settings changed since the review. Refresh before saving.")
    value = request["raw"]
    if value is not None and (not isinstance(value, str) or "\0" in value or len(value.encode("utf-8")) > MAX_FILE_BYTES):
        raise ValueError("The map INI is too large or contains invalid text.")
    override = private / f"user-ini-map-{partition}.ini"
    if current["overridden"] and current["raw"] != value:
        before = private / f"user-ini-map-{partition}-{current['revision']}.backup.ini"
        if not before.exists():
            atomic_write(before, current["raw"])
    if value is None:
        override.unlink(missing_ok=True)
    elif not current["overridden"] or current["raw"] != value:
        global_file = private / "user-ini.json"
        if not global_file.exists():
            atomic_write(global_file, json.dumps(read_files(private, assets, project), ensure_ascii=False))
        atomic_write(override, value)
    return map_snapshot(private, assets, project, partition)
