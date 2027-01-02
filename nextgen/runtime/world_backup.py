"""Create and validate PostgreSQL backups for the paired NextGen world."""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from tempfile import NamedTemporaryFile
from uuid import uuid4
from zipfile import BadZipFile, ZipFile

import world
import user_ini
import sietches
from world_template import fresh_partition_sql, remap_partitions, validate_profile
from user_ini import atomic_write

BACKUP_NAME = re.compile(r"dst-nextgen-(?:scheduled-)?[0-9]{8}T[0-9]{6}Z-[a-f0-9]{8}\.backup")
BACKUP_UNIT = "dst-nextgen-backup"
SCHEDULES = {
    "Off": ("Disabled", None),
    "Hourly": ("Every hour (on the hour)", "*-*-* *:00:00 UTC"),
    "Every6Hours": ("Every 6 hours", "*-*-* 00,06,12,18:00:00 UTC"),
    "DailyUtc04": ("Daily at 04:00", "*-*-* 04:00:00 UTC"),
    "TwiceDailyUtc": ("Twice daily (04:00 and 16:00)", "*-*-* 04,16:00:00 UTC"),
    "WeeklyMonUtc04": ("Weekly, Monday 04:00", "Mon *-*-* 04:00:00 UTC"),
}


def systemctl(*args, check=True):
    return subprocess.run(
        ["/usr/bin/systemctl", *args], capture_output=True, check=check, timeout=12
    )


def backup_schedule(expected, request=None, lane_active=None):
    path = world.PRIVATE / "backup-schedule.json"
    current = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {"preset": "Off", "keepLast": 0}
    timer = Path(f"/etc/systemd/system/{BACKUP_UNIT}.timer")
    service = timer.with_suffix(".service")
    if request is not None or lane_active is not None:
        if request is not None and (not isinstance(request, dict) or set(request) != {"preset", "keepLast"}):
            raise ValueError("Choose a backup schedule and retention count.")
        if lane_active is not None and type(lane_active) is not bool:
            raise ValueError("Choose whether NextGen is the active backup backend.")
        updated = current | (request or {})
        if lane_active is not None:
            updated["laneActive"] = lane_active
        preset, keep = updated["preset"], updated["keepLast"]
        if not isinstance(preset, str) or preset not in SCHEDULES or type(keep) is not int or not 0 <= keep <= 999:
            raise ValueError("Choose a supported backup schedule and a retention count between 0 and 999.")
        calendar = SCHEDULES[preset][1] if updated.get("laneActive", True) else None
        previous_timer = timer.read_text(encoding="utf-8") if timer.is_file() else None
        previous_service = service.read_text(encoding="utf-8") if service.is_file() else None
        try:
            if timer.is_file():
                systemctl("disable", "--now", timer.name)
            if calendar:
                atomic_write(service, (
                    "[Unit]\nDescription=DST NextGen scheduled database backup\n"
                    "[Service]\nType=oneshot\n"
                    "ExecStart=/opt/dst-nextgen-preview/control-root\n"
                    f"StandardInput=data\nStandardInputText=backup-tick {expected}\n"
                ))
                atomic_write(timer, (
                    "[Unit]\nDescription=DST NextGen database backup schedule\n"
                    f"[Timer]\nOnCalendar={calendar}\n"
                    "[Install]\nWantedBy=timers.target\n"
                ))
                systemctl("daemon-reload")
                systemctl("enable", "--now", timer.name)
            atomic_write(path, json.dumps(updated))
        except (OSError, subprocess.SubprocessError):
            if timer.is_file():
                systemctl("disable", "--now", timer.name, check=False)
            for unit, content in ((timer, previous_timer), (service, previous_service)):
                if content is None:
                    unit.unlink(missing_ok=True)
                else:
                    atomic_write(unit, content)
            systemctl("daemon-reload", check=False)
            if current["preset"] != "Off" and current.get("laneActive", True) and previous_timer:
                systemctl("enable", "--now", timer.name, check=False)
            raise
        current = updated
    enabled = current["preset"] != "Off" and current.get("laneActive", True)
    active = (enabled and systemctl("is-active", "--quiet", timer.name, check=False).returncode == 0
              and systemctl("is-enabled", "--quiet", timer.name, check=False).returncode == 0)
    status = "Ready" if active else "Off" if current["preset"] == "Off" else "Backup timer is inactive"
    return {
        **current, "enabled": enabled, "laneActive": current.get("laneActive", True), "keepLastPods": 0, "keepDaysPods": 0,
        "vmTimezone": "UTC", "vmNowUtc": datetime.now(timezone.utc).isoformat(),
        "crondRunning": active, "crondStatusRaw": status,
        "presets": [{"id": preset, "label": spec[0]} for preset, spec in SCHEDULES.items()],
    }


def scheduled_backup(expected, container):
    schedule = backup_schedule(expected)
    if not schedule["enabled"]:
        return {"skipped": True}
    result = create(container, scheduled=True)
    keep = schedule["keepLast"]
    if keep:
        directory = world.PRIVATE / "backups"
        archives = sorted(
            (path for path in directory.glob("dst-nextgen-scheduled-*.backup")
             if BACKUP_NAME.fullmatch(path.name) and path.is_file() and not path.is_symlink()),
            reverse=True,
        )
        for path in archives[keep:]:
            path.unlink()
            settings_path(path).unlink(missing_ok=True)
    return result


def archive_path(name):
    if not isinstance(name, str) or not BACKUP_NAME.fullmatch(name):
        raise ValueError("Select a backup created by this NextGen world.")
    path = world.PRIVATE / "backups" / name
    if path.is_symlink() or not path.is_file():
        raise ValueError("The selected world backup was not found.")
    return path


def settings_path(archive):
    return archive.with_suffix(".settings.json")


def read_names(report):
    names = report.get("names") if isinstance(report, dict) else None
    if names is None:
        return None
    if (not isinstance(names, dict) or names.keys() != {"server", "count", "sietches"}
            or type(names["count"]) is not int or not 1 <= names["count"] <= sietches.MAX_SIETCHES
            or not isinstance(names["sietches"], list) or len(names["sietches"]) > names["count"]
            or any(not isinstance(name, str) or (name and not sietches.NAME.fullmatch(name))
                   for name in names["sietches"])):
        raise ValueError("The backup does not contain valid saved sietch names.")
    validate_profile({"name": names["server"], "region": "North America", "address": "127.0.0.1"})
    return names


def backup_names(path):
    settings = settings_path(path)
    if settings.is_symlink() or not settings.is_file() or settings.stat().st_size > 4 * 1024 * 1024:
        return None
    return read_names(json.loads(settings.read_text(encoding="utf-8")))


def has_backup_names(path):
    try:
        return backup_names(path) is not None
    except (ValueError, OSError):
        return False


def stream_download(stream):
    stream.seek(0)
    digest = hashlib.file_digest(stream, "sha256").hexdigest()
    size = os.fstat(stream.fileno()).st_size
    stream.seek(0)
    shutil.copyfileobj(stream, sys.stdout.buffer)
    sys.stdout.buffer.flush()
    print(f"DST-BACKUP {digest} {size}", file=sys.stderr, flush=True)


def download(request):
    if (not isinstance(request, dict) or "path" not in request or set(request) - {"path", "bundle"}
            or type(request.get("bundle", False)) is not bool):
        raise ValueError("Select a NextGen backup to download.")
    path = archive_path(request["path"])
    if not request.get("bundle"):
        with path.open("rb") as stream:
            stream_download(stream)
        return
    settings = settings_path(path)
    if not settings.is_file():
        raise ValueError("This backup does not include a saved settings snapshot.")
    with NamedTemporaryFile(dir=path.parent) as stream:
        with ZipFile(stream, "w", allowZip64=True) as bundle:
            bundle.write(path, path.name)
            bundle.write(settings, "server-settings.json")
        stream_download(stream)


def verify_uploaded_archive(container, database, path):
    if database["State"]["Running"]:
        command = ["podman", "exec", "-i", container, "pg_restore", "--list"]
    else:
        image = database["Image"]
        if not re.fullmatch(r"(?:sha256:)?[a-f0-9]{64}", image):
            raise ValueError("The installed database image could not be identified.")
        command = ["podman", "run", "--rm", "--pull=never", "--network=none", "--read-only", "-i",
                   "--entrypoint", "pg_restore", image, "--list"]
    with path.open("rb") as archive:
        inspected = subprocess.run(command, stdin=archive, capture_output=True, check=False, timeout=40)
    if inspected.returncode or b"world_partition" not in inspected.stdout or b"player_state" not in inspected.stdout:
        raise ValueError("Choose a PostgreSQL backup containing the Dune world tables.")


def install_uploaded_bundle(container, database, source, destination):
    with NamedTemporaryFile(dir=destination.parent, prefix=".bundle-", delete=False) as output:
        extracted = Path(output.name)
        try:
            with ZipFile(source) as bundle:
                members = bundle.infolist()
                archive = next((member for member in members if BACKUP_NAME.fullmatch(member.filename)), None)
                settings = next((member for member in members if member.filename == "server-settings.json"), None)
                if len(members) != 2 or archive is None or settings is None or settings.file_size > 4 * 1024 * 1024:
                    raise ValueError("Choose a DST NextGen backup bundle with its database and settings snapshot.")
                if archive.file_size > shutil.disk_usage(destination.parent).free:
                    raise ValueError("The guest does not have enough space to extract this archive.")
                report = json.loads(bundle.read(settings))
                files = report.get("files") if isinstance(report, dict) else None
                if (not isinstance(files, dict) or files.keys() != user_ini.FILENAMES.keys()
                        or any(not isinstance(text, str) or "\0" in text or len(text.encode("utf-8")) > user_ini.MAX_FILE_BYTES
                               for text in files.values()) or report.get("revision") != user_ini.revision(files)):
                    raise ValueError("The backup bundle settings do not match their saved revision.")
                read_names(report)
                with bundle.open(archive) as stream:
                    shutil.copyfileobj(stream, output)
                output.flush()
                os.fsync(output.fileno())
            verify_uploaded_archive(container, database, extracted)
            atomic_write(settings_path(destination), json.dumps(report, ensure_ascii=False))
            try:
                extracted.replace(destination)
            except OSError:
                settings_path(destination).unlink(missing_ok=True)
                raise
        except (BadZipFile, UnicodeError, json.JSONDecodeError) as exc:
            raise ValueError("The backup bundle could not be read.") from exc
        finally:
            extracted.unlink(missing_ok=True)


def upload(container, request, stream):
    if not isinstance(request, dict) or request.keys() != {"sizeBytes", "sha256", "bundle"}:
        raise ValueError("A backup size and checksum are required.")
    size, expected = request["sizeBytes"], request["sha256"]
    if (type(size) is not int or size < 5 or not isinstance(expected, str) or not re.fullmatch(r"[a-f0-9]{64}", expected)
            or type(request["bundle"]) is not bool):
        raise ValueError("The backup transfer metadata is invalid.")
    database = world.owned("container", container)
    if not database:
        raise ValueError("Start the battlegroup once to provision its backup utilities.")
    directory = world.PRIVATE / "backups"
    directory.mkdir(mode=0o700, exist_ok=True)
    if size > shutil.disk_usage(directory).free:
        raise ValueError("The guest does not have enough space for this archive.")
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    path = directory / f"dst-nextgen-{stamp}-{uuid4().hex[:8]}.backup"
    with NamedTemporaryFile(dir=directory, prefix=".upload-", delete=False) as output:
        staged = Path(output.name)
        try:
            digest = hashlib.sha256()
            remaining = size
            while remaining:
                chunk = stream.read(min(remaining, 1024 * 1024))
                if not chunk:
                    raise ValueError("The backup upload was interrupted.")
                output.write(chunk)
                digest.update(chunk)
                remaining -= len(chunk)
            if stream.read(1) or digest.hexdigest() != expected:
                raise ValueError("The uploaded archive did not match the local file.")
            output.flush()
            os.fsync(output.fileno())
            if request["bundle"]:
                install_uploaded_bundle(container, database, staged, path)
            else:
                verify_uploaded_archive(container, database, staged)
                staged.replace(path)
        finally:
            staged.unlink(missing_ok=True)
    return {"path": path.name, "sizeBytes": path.stat().st_size}


def delete(request):
    paths = request.get("paths") if isinstance(request, dict) and request.keys() == {"paths"} else None
    if not isinstance(paths, list) or not 1 <= len(paths) <= 500 or any(not isinstance(path, str) for path in paths):
        raise ValueError("Select one or more backups from this world.")
    deleted, failed = [], []
    for name in dict.fromkeys(paths):
        try:
            archive = archive_path(name)
            archive.unlink()
            settings_path(archive).unlink(missing_ok=True)
            archive.with_suffix(".research.json").unlink(missing_ok=True)
            deleted.append(name)
        except (ValueError, OSError) as exc:
            failed.append({"path": name, "reason": str(exc)})
    return {"ok": not failed, "deleted": deleted, "failed": failed}


def inventory():
    directory = world.PRIVATE / "backups"
    entries = []
    for path in directory.glob("dst-nextgen-*.backup"):
        if not BACKUP_NAME.fullmatch(path.name) or path.is_symlink() or not path.is_file():
            continue
        entry = path.stat()
        entries.append({"path": path.name, "sizeBytes": entry.st_size,
                        "hasSettings": settings_path(path).is_file(), "hasNames": has_backup_names(path),
                        "mtimeEpoch": int(entry.st_mtime),
                        "mtimeIso": datetime.fromtimestamp(entry.st_mtime, timezone.utc).isoformat()})
    entries.sort(key=lambda row: row["mtimeEpoch"], reverse=True)
    return {"recent": entries[:1000], "total": len(entries), "logTail": "",
            "dumpDirPath": str(directory), "dumpDirSize": str(sum(row["sizeBytes"] for row in entries)),
            "logPath": ""}


def inspect_db(container):
    if not world.owned("container", container):
        raise ValueError("Start the battlegroup once before backing up this world.")
    if world.psql(container, "SELECT to_regclass('dune.world_partition') IS NOT NULL;") != "t":
        raise ValueError("The owned PostgreSQL database does not contain the expected world.")


def database_info(container):
    owned = world.owned("container", container)
    if not owned or not owned["State"]["Running"]:
        return {"available": False, "version": "", "database": "", "user": "", "now": "", "tables": []}
    result = world.psql(container, """
        SELECT json_build_object('available',true,'version',version(),'database',current_database(),
          'user',current_user,'now',now(),'tables',COALESCE((
            SELECT json_agg(json_build_object('schema',n.nspname,'name',c.relname,'kind',c.relkind) ORDER BY n.nspname,c.relname)
            FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
            WHERE n.nspname IN ('dune','public') AND c.relkind IN ('r','v','m','f','p')
          ), '[]'::json));
    """)
    return json.loads(result)


def database_query(container, request, *, maintenance_limit=None, export_snapshot=False, verified_fill_count=None):
    fields = {"sql", "readOnly", "maxRows", "timeoutSec"}
    if isinstance(request, dict) and "grantReceipt" in request:
        if request["grantReceipt"] is not True or request.get("readOnly") is not False or request.get("maxRows") != 1:
            raise ValueError("The grant receipt requires a write with one result row.")
    if isinstance(request, dict) and "blueprintReceipt" in request:
        if request["blueprintReceipt"] is not True or request.get("readOnly") is not False or request.get("maxRows") != 1:
            raise ValueError("The blueprint receipt requires an offline character write with one result row.")
    if not isinstance(request, dict) or request.keys() not in (
            fields, fields | {"grantReceipt"}, fields | {"offlineAccount"}, fields | {"offlineCharacter"},
            fields | {"offlineCharacter", "blueprintReceipt"}):
        raise ValueError("Enter a SQL statement.")
    sql, read_only, max_rows, timeout = (request[key] for key in ("sql", "readOnly", "maxRows", "timeoutSec"))
    # Inventory reads include the item catalog for server-side sorting and paging.
    sql_byte_limit = maintenance_limit or (2 * 1024 * 1024 if read_only is True or request.get("blueprintReceipt") else 256 * 1024)
    if (not isinstance(sql, str) or not sql.strip() or "\0" in sql or len(sql.encode("utf-8")) > sql_byte_limit
            or type(read_only) is not bool or type(max_rows) is not int or not 1 <= max_rows <= 100000
            or type(timeout) is not int or not 1 <= timeout <= 300):
        raise ValueError("Enter a SQL statement with valid row and time limits.")
    for name in ("offlineAccount", "offlineCharacter"):
        if name in request and (read_only or type(request[name]) is not int or not 0 < request[name] < 2**63):
            raise ValueError("The progression write needs a valid offline character.")
    world.require_player_database(container)
    script = Path(__file__).with_name("database_query.py").read_text(encoding="utf-8")
    if export_snapshot:
        request = {**request, "exportSnapshot": True}
    if verified_fill_count is not None:
        request = {**request, "verifiedFillCount": verified_fill_count}
    result = world.podman("exec", "-i", "--user", "postgres", container, "python3", "-I", "-c", script,
                          data=json.dumps(request), capture=True, timeout=timeout + 12)
    return json.loads(result.stdout)


def player_export(container, request):
    if not isinstance(request, dict) or request.keys() != {"accountId"}:
        raise ValueError("Choose the account to export.")
    account = request["accountId"]
    if type(account) is not int or not 0 < account < 2**63:
        raise ValueError("Choose a valid player account.")
    # Funcom's exporter writes scratch tables. Run only this fixed query on
    # this path and roll it back under a repeatable snapshot.
    sql = f'''SELECT a."user" AS funcom_id,
                      dune.character_transfer_export(a."user")::text AS export_json
               FROM dune.accounts a
               WHERE a.id = {account}::bigint AND COALESCE(a."user", '') <> '';'''
    return database_query(container, {"sql": sql, "readOnly": False, "maxRows": 1,
                                      "timeoutSec": 50}, export_snapshot=True)


def create(container, scheduled=False):
    current = world.owned("container", container)
    if not current:
        raise ValueError("Start the battlegroup once before backing up this world.")
    started_here = not current["State"]["Running"]
    if started_here:
        world.start(container)
    try:
        world.ready("PostgreSQL", lambda: world.podman(
            "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
        inspect_db(container)
        directory = world.PRIVATE / "backups"
        directory.mkdir(mode=0o700, exist_ok=True)
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        prefix = "dst-nextgen-scheduled" if scheduled else "dst-nextgen"
        path = directory / f"{prefix}-{stamp}-{uuid4().hex[:8]}.backup"
        with NamedTemporaryFile(dir=directory, prefix=".pgdump-", delete=False) as output:
            temp = directory / os.path.basename(output.name)
            try:
                subprocess.run(
                    ["podman", "exec", container, "pg_dump", "-U", "postgres", "-Fc", "-d", "dune"],
                    stdout=output, stderr=subprocess.PIPE, check=True, timeout=135,
                )
                output.flush()
                os.fsync(output.fileno())
                with temp.open("rb") as archive:
                    verification = subprocess.run(
                        ["podman", "exec", "-i", container, "pg_restore", "--list"],
                        stdin=archive, capture_output=True, check=True, timeout=25,
                    ).stdout
                if b"world_partition" not in verification or b"player_state" not in verification:
                    raise ValueError("The backup archive is missing required world data.")
                project = (world.PRIVATE / "project-id").read_text().strip()
                snapshot = user_ini.snapshot(world.PRIVATE, world.ASSETS, project)
                profile_path = world.PRIVATE / "setup-profile.json"
                profile = json.loads(profile_path.read_text(encoding="utf-8")) if profile_path.is_file() else {}
                state = sietches.settings(world.PRIVATE)
                snapshot["names"] = {"server": profile.get("name", "DST NextGen Lab"), "count": state["count"],
                                     "sietches": state["names"]}
                atomic_write(settings_path(path), json.dumps(snapshot, ensure_ascii=False))
                try:
                    temp.replace(path)
                except OSError:
                    settings_path(path).unlink(missing_ok=True)
                    raise
            finally:
                temp.unlink(missing_ok=True)
        return {"path": path.name, "sizeBytes": path.stat().st_size}
    finally:
        if started_here:
            world.podman("stop", "--time", "15", container)


PORTABLE_STOCK_MAPS = frozenset({
    "CB_Dungeon_TheFacility", "CB_Halloween_Event_Shipwreck_01", "PolarCap_1",
})


def portable_restore_layout(partitions, archived):
    expected = {(row["id"], row["map"], row["dimension"]) for row in partitions}
    if archived <= expected:
        return partitions, None
    if any(name not in PORTABLE_STOCK_MAPS or dimension != 0
           for _, name, dimension in archived - expected):
        raise ValueError("The backup's map partition assignments differ from the installed world.")
    stock = world.stock_template()
    installed_stock = world.world_template()
    stock_ids = {(row["map"], row["dimension"]): row["id"] for row in stock["partitions"]}
    installed_ids = {(row["map"], row["dimension"]): row["id"] for row in installed_stock["partitions"]}
    imported_ids = {}
    for identifier, name, dimension in archived:
        identity = (name, dimension)
        if name in PORTABLE_STOCK_MAPS and dimension == 0:
            if identity in imported_ids or identity not in stock_ids:
                raise ValueError("The backup's stock map assignments are ambiguous.")
            imported_ids[identity] = identifier
    mapping = {identifier: imported_ids.get(identity, installed_ids[identity])
               for identity, identifier in stock_ids.items()}
    remap = {installed_ids[identity]: imported_ids[identity] for identity in imported_ids}
    adjusted = [dict(row, id=remap.get(row["id"], row["id"])) for row in partitions]
    resolved = {(row["id"], row["map"], row["dimension"]) for row in adjusted}
    if len({row["id"] for row in adjusted}) != len(adjusted) or not archived <= resolved:
        raise ValueError("The backup's map partition assignments differ from the installed world.")
    remap_partitions(stock, mapping)
    return adjusted, {"templateSha256": stock["sha256"], "ids": mapping}


def reconcile_restore_partitions(container, candidate, network, partitions):
    def identity(row):
        return row["id"], row["map"], row["dimension"]

    before = world.database_partitions(container, candidate)
    partitions, mapping = portable_restore_layout(partitions, before)
    expected = {identity(row) for row in partitions}
    if before == expected:
        return mapping

    def player_count():
        return world.psql(container, "SELECT count(*) FROM dune.player_state;", db=candidate, user="postgres")

    players = player_count()
    image = world.image(world.inventory(), "server-db-utils.tar")
    try:
        world.migrate_database(container, network, image, candidate)
    finally:
        world.psql(container, "ALTER ROLE dune NOSUPERUSER;", db="postgres", user="postgres")
    migrated = world.database_partitions(container, candidate)
    if not before <= migrated <= expected or player_count() != players:
        raise ValueError("The installed server migration changed existing players or map assignments.")
    missing = [row for row in partitions if identity(row) not in migrated]
    if missing:
        world.psql(container, fresh_partition_sql(missing, allow_existing=True), db=candidate, user="postgres")
    if world.database_partitions(container, candidate) != expected or player_count() != players:
        raise ValueError("The restored map catalogue could not be verified.")
    return mapping


def restore(container, request, *, partitions=None, network=None):
    if not isinstance(request, dict) or request.get("confirm") != "RESTORE":
        raise ValueError("Type RESTORE to confirm restoring this NextGen database.")
    archive = archive_path(request.get("path"))
    current = world.owned("container", container)
    if not current or current["State"]["Running"]:
        raise ValueError("Stop the NextGen battlegroup fully before restoring.")
    stamp = uuid4().hex[:16]
    candidate = f"dst_restore_{stamp}"
    previous = f"dst_before_{stamp}"
    world.start(container)
    changed = False
    try:
        world.ready("PostgreSQL", lambda: world.podman(
            "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
        world.recover_restore_catalogue(container)
        safety = create(container)
        world.podman("exec", container, "createdb", "-U", "postgres", "-O", "dune", "-T", "template0", candidate)
        try:
            with archive.open("rb") as handle:
                subprocess.run(
                    ["podman", "exec", "-i", container, "pg_restore", "--exit-on-error", "--single-transaction",
                     "-U", "postgres", "-d", candidate],
                    stdin=handle, capture_output=True, check=True, timeout=135,
                )
            if world.psql(container, "SELECT count(*)>0 FROM dune.world_partition;", db=candidate, user="postgres") != "t":
                raise ValueError("The restored database has no world partitions.")
            if world.psql(container, "SELECT to_regclass('dune.player_state') IS NOT NULL;",
                           db=candidate, user="postgres") != "t":
                raise ValueError("The restored database is missing its player-state table.")
            if partitions is not None:
                mapping = reconcile_restore_partitions(container, candidate, network, partitions)
                if mapping is not None:
                    journal = {"originalOid": world.database_oid(container, "dune"),
                               "restoredOid": world.database_oid(container, candidate),
                               "mapping": mapping}
                    world.save(world.PRIVATE / world.RESTORE_CATALOGUE, json.dumps(journal))
            world.psql(container, f"BEGIN; ALTER DATABASE dune RENAME TO {previous}; "
                        f"ALTER DATABASE {candidate} RENAME TO dune; COMMIT;",
                        db="postgres", user="postgres")
            changed = True
        finally:
            world.recover_restore_catalogue(container)
            if not changed:
                world.podman("exec", container, "dropdb", "-U", "postgres", "--if-exists", candidate, check=False)
        return {"path": archive.name, "safetyBackup": safety["path"], "rollbackDatabase": previous}
    finally:
        world.podman("stop", "--time", "15", container)
