
"""Stage Funcom's Steam update and preserve the paired NextGen installation."""
import ctypes
import hashlib
import json
import os
import re
import shutil
import subprocess
import tarfile
import time
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

import regis_tanks
import sietches
import update_status
import user_ini
import world
import world_backup
import world_restart
from game_plan import official_images
from world_template import fresh_partition_sql, reconcile_partitions


def journal():
    path = world.PRIVATE / "game-update.json"
    return json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}


def save(state, **changes):
    phase = changes.get("phase")
    if phase and phase != state.get("phase"):
        state.setdefault("steps", []).append({"phase": phase, "time": datetime.now(timezone.utc).isoformat()})
    state.update(changes)
    user_ini.atomic_write(world.PRIVATE / "game-update.json", json.dumps(state))


SAFE_RETRY_PHASES = ("downloading", "validating", "preparing-tanks")


def progress():
    state = journal()
    if state.get("running") and state.get("phase") in SAFE_RETRY_PHASES:
        worker = state.get("worker")
        if type(worker) is not int or not Path(f"/proc/{worker}").exists():
            state.update(phase="error", running=False, message="Update preparation was interrupted. Run the update again.")
    result = {key: state[key] for key in ("phase", "running", "steps", "message", "previous", "current", "recoveryRequired")
              if key in state}
    stage = state.get("stage", "")
    if state.get("phase") == "downloading" and re.fullmatch(r"dst-update-assets-[a-f0-9]{16}", stage):
        try:
            with (world.ROOT / stage / ".dst-steam-progress").open("rb") as output:
                output.seek(max(0, os.fstat(output.fileno()).st_size - 32768))
                matches = re.findall(rb"Update state \(0x[0-9a-f]+\) (downloading|verifying|staging), progress: (\d{1,3}(?:\.\d+)?)",
                                     output.read(), re.IGNORECASE)
            if matches:
                action, percent = matches[-1]
                result["steam"] = {"action": action.decode().lower(), "percent": min(100.0, float(percent))}
        except OSError:
            pass
    return result


def asset_exchange(first, second):
    if (first != world.ASSETS or second.parent != world.ROOT
            or not re.fullmatch(r"dst-update-assets-[a-f0-9]{16}", second.name)
            or first.is_symlink() or second.is_symlink() or not first.is_dir() or not second.is_dir()):
        raise ValueError("The staged and current server directories could not be verified.")
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(-100, os.fsencode(first), -100, os.fsencode(second), 2) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))


def archive_image(archive, tag):
    if not archive.is_file() or archive.is_symlink():
        raise ValueError("A required Funcom image archive is missing.")
    with tarfile.open(archive) as source:
        manifest = source.getmember("manifest.json")
        if not manifest.isfile() or not 0 < manifest.size < 1024 * 1024:
            raise ValueError("The Funcom image archive metadata is invalid.")
        with closing(source.extractfile(manifest)) as handle:
            listing = json.load(handle)
        if (not isinstance(listing, list) or len(listing) != 1 or listing[0].get("RepoTags") != [tag]
                or not isinstance(listing[0].get("Config"), str)):
            raise ValueError("The Funcom archive does not contain the expected image.")
        config = source.getmember(listing[0]["Config"])
        if not config.isfile() or not 0 < config.size < 8 * 1024 * 1024:
            raise ValueError("The Funcom image configuration is invalid.")
        with closing(source.extractfile(config)) as handle:
            return hashlib.file_digest(handle, "sha256").hexdigest()


IMAGE_IMPORT_TIMEOUT_SECONDS = 900


def installed_id(tag):
    result = world.podman("image", "inspect", tag, capture=True, check=False)
    if result.returncode:
        return None
    rows = json.loads(result.stdout)
    if len(rows) != 1:
        raise ValueError("A staged Funcom image could not be identified.")
    return rows[0]["Id"].removeprefix("sha256:")


def stage_partitions(stage):
    staged = world.stock_template(stage)
    reserved = sietches.settings(world.PRIVATE)["ids"]
    ids = reconcile_partitions(world.world_template(), staged, reserved)
    # The mapping moves with the staged assets through activation and rollback.
    user_ini.atomic_write(stage / world.PARTITION_ASSIGNMENTS,
                          json.dumps({"templateSha256": staged["sha256"], "ids": ids}))
    return world.installed_template(stage)


def validate_assets(stage, prepare_tank_update):
    stock = world.inventory()
    candidate = world.inventory(stage)
    images = official_images(candidate)
    template = stage_partitions(stage)
    for name in ("UserEngine.ini", "UserGame.ini", "UserServerCustomSettings.ini"):
        path = stage / "scripts/setup/config" / name
        if not path.is_file() or path.is_symlink():
            raise ValueError("The staged Funcom settings template is incomplete.")
    server_tag = images["game"]["image"]
    build = regis_tanks.game_build(server_tag)
    utilities = world.image(candidate, "server-db-utils.tar")
    for image in [entry["image"] for entry in images.values()] + [utilities]:
        if not build or not image.endswith(f":{build}-0-shipping"):
            raise ValueError("The staged Funcom images do not belong to one game server build.")
    pg_tag = world.image(stock, "igw-postgres.tar")
    new_pg = world.image(candidate, "igw-postgres.tar")
    pg_archive = next(row["archive"] for row in candidate["images"] if row["tags"] == [new_pg])
    pg_installed = next(row["archive"] for row in stock["images"] if row["tags"] == [pg_tag])
    if new_pg != pg_tag or archive_image(stage / "images" / pg_archive, new_pg) != archive_image(
            world.ASSETS / "images" / pg_installed, pg_tag):
        raise ValueError("This update requires a different PostgreSQL image. The active database was preserved.")
    for item in candidate["images"]:
        tag, = item["tags"]
        archive = stage / "images" / item["archive"]
        expected = archive_image(archive, tag)
        installed = installed_id(tag)
        if installed and installed != expected:
            raise ValueError("An existing Funcom image tag resolves to a different image. Nothing was replaced.")
        if installed is None:
            world.podman("load", "--input", archive, capture=True, timeout=IMAGE_IMPORT_TIMEOUT_SECONDS)
            if installed_id(tag) != expected:
                raise ValueError("The imported Funcom image failed verification.")
    prepare_tank_update(server_tag)
    return utilities, template["partitions"], build


def download_with_progress(arguments, output, progress_path, progress):
    deadline = time.monotonic() + 900
    previous = None
    with subprocess.Popen(arguments, stdout=output, stderr=subprocess.STDOUT, cwd=world.ROOT) as steam:
        try:
            while True:
                try:
                    return steam.wait(timeout=max(0, min(2, deadline - time.monotonic())))
                except subprocess.TimeoutExpired:
                    if time.monotonic() >= deadline:
                        raise
                    with progress_path.open("rb") as log:
                        log.seek(max(0, progress_path.stat().st_size - 8192))
                        matches = re.findall(
                            rb"Update state \(0x[0-9a-f]+\) "
                            rb"(preallocating|downloading|validating|verifying (?:install|update)|committing), "
                            rb"progress: ([0-9]+(?:\.[0-9]+)?)",
                            log.read(), re.IGNORECASE,
                        )
                    if matches:
                        state, percent = matches[-1]
                        stage = state.decode("ascii").lower()
                        if stage == "validating" or stage.startswith("verifying"):
                            stage = "verifying"
                        current = (stage, max(0, min(100, int(float(percent)))))
                        if current != previous:
                            progress(*current)
                            previous = current
        finally:
            if steam.poll() is None:
                steam.kill()


def download(stage, progress=None):
    steam = world.ROOT / "steam" / "steamcmd.sh"
    if not steam.is_file():
        raise ValueError("SteamCMD is unavailable on the selected guest.")
    arguments = ["/usr/sbin/runuser", "-u", "dstlab", "--", str(steam), "+@sSteamCmdForcePlatformType", "linux",
                 "+force_install_dir", str(stage), "+login", "anonymous", "+app_info_update", "1",
                 "+app_update", update_status.APP_ID, "validate", "+quit"]
    progress_path = stage / ".dst-steam-progress"
    try:
        for _ in range(3):
            with progress_path.open("w+b") as output:
                if progress is None:
                    code = subprocess.run(arguments, stdout=output, stderr=subprocess.STDOUT,
                                          check=False, timeout=900, cwd=world.ROOT).returncode
                else:
                    progress("downloading", None)
                    code = download_with_progress(arguments, output, progress_path, progress)
                output.seek(0)
                messages = output.read()
            if code == 0 and b"Failed to install app" not in messages:
                return
            if b"Missing configuration" not in messages:
                raise ValueError("SteamCMD could not download the Funcom server files.")
    finally:
        progress_path.unlink(missing_ok=True)
    raise ValueError("SteamCMD did not provide the server configuration after retries. "
                     "Try again or supply an existing Steam game-files directory.")


def saved_world_state(container, database):
    return json.loads(world.psql(container, """
        SELECT json_build_object(
            'players', (SELECT md5(coalesce(string_agg(json_build_array(account_id, player_pawn_id,
                           player_controller_id, player_state_id, character_name)::text, ',' ORDER BY account_id,
                           player_pawn_id), '')) FROM dune.player_state),
            'vehicles', (SELECT count(*) FROM dune.vehicles),
            'bases', (SELECT count(*) FROM dune.totems),
            'buildingPieces', (SELECT count(*) FROM dune.building_instances),
            'inventoryItems', (SELECT count(*) FROM dune.items));
    """, db=database, user="postgres"))


def database_partitions(container, database):
    rows = world.psql(container, "SELECT partition_id::text || '|' || map || '|' || dimension_index "
                                "FROM dune.world_partition;", db=database, user="postgres").splitlines()
    return {(int(identifier), name, int(dimension))
            for identifier, name, dimension in (row.split("|") for row in rows)}


def apply(expected, container, network, stop, start, was_running, stage_download=download, check=None):
    previous = journal()
    if previous.get("recoveryRequired") or (previous.get("running") and
            previous.get("phase") not in SAFE_RETRY_PHASES):
        raise ValueError("Recover the previous server update before retrying.")
    report = update_status.read(force=True) if check is None else check()
    if not report["updateAvailable"]:
        return {"ok": True, "changed": False, "message": "The selected Funcom server is up to date.", **report}
    stage = world.ROOT / f"dst-update-assets-{uuid4().hex[:16]}"
    if stage.exists() or stage.is_symlink():
        raise ValueError("A previous update folder must be reviewed before retrying.")
    if shutil.disk_usage(world.ROOT).free < 12 * 1024 ** 3:
        raise ValueError("The selected guest needs 12 GiB of free space to stage and preserve the server update.")
    state = {"world": expected, "previous": report["installedBuild"], "stage": stage.name, "worker": os.getpid()}
    assets_changed = database_changed = stopped = committed = False
    stamp = uuid4().hex[:16]
    candidate, displaced = f"dst_fresh_{stamp}", f"dst_before_{stamp}"
    try:
        save(state, phase="downloading", running=True, current=report["latestBuild"])
        subprocess.run(["cp", "-a", "--reflink=auto", "--", world.ASSETS, stage], check=True, timeout=300)
        stage_download(stage)
        save(state, phase="validating")
        build_id = update_status.version(stage)
        if int(build_id) < int(report["latestBuild"]) or int(build_id) <= int(report["installedBuild"]):
            raise ValueError("Steam could not verify a newer complete server installation.")
        migration_image, partitions, build = validate_assets(
            stage, lambda image: regis_tanks.prepare_update(
                world, image, lambda: save(state, phase="preparing-tanks")))
        partition_set = {(row["id"], row["map"], row["dimension"]) for row in partitions}
        save(state, phase="stopping", running=True, current=build_id)
        stop()
        stopped = True
        world.start(container)
        world.ready("PostgreSQL", lambda: world.podman(
            "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
        if world.psql(container, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline');",
                      user="postgres") != "t":
            raise ValueError("Every player must be fully logged out before updating.")
        saved_partitions = database_partitions(container, "dune")
        if not saved_partitions or not saved_partitions <= partition_set:
            raise ValueError("The saved database partition identities disagree with the staged server update.")
        save(state, phase="backing-up")
        archive = world_backup.create(container)
        save(state, phase="migrating", backup=archive["path"])
        world.podman("exec", container, "createdb", "-U", "postgres", "-O", "dune", "-T", "template0", candidate)
        with world_backup.archive_path(archive["path"]).open("rb") as handle:
            subprocess.run(["podman", "exec", "-i", container, "pg_restore", "--exit-on-error",
                            "--single-transaction", "-U", "postgres", "-d", candidate],
                           stdin=handle, capture_output=True, check=True, timeout=180)
        world.migrate_database(container, network, migration_image, candidate)
        migrated = database_partitions(container, candidate)
        if not saved_partitions <= migrated <= partition_set or saved_world_state(
                container, candidate) != saved_world_state(container, "dune"):
            raise ValueError("The migrated database did not preserve the selected world records.")
        new_partitions = [row for row in partitions if (row["id"], row["map"], row["dimension"]) not in migrated]
        if new_partitions:
            world.psql(container, fresh_partition_sql(new_partitions, allow_existing=True), db=candidate)
            if database_partitions(container, candidate) != partition_set:
                raise ValueError("The new server partitions could not be verified.")
        cluster, (original_id, migrated_id) = world_restart.database_identity(container, ("dune", candidate))
        save(state, phase="switching", rollbackDatabase=displaced,
             cluster=cluster, originalDatabaseId=original_id, migratedDatabaseId=migrated_id)
        world_restart.exchange(container, candidate, displaced, cluster, original_id, migrated_id)
        database_changed = True
        asset_exchange(world.ASSETS, stage)
        assets_changed = True
        save(state, phase="starting" if was_running else "keeping-stopped")
        if was_running:
            start()
        else:
            world.podman("stop", "--time", "15", container)
        save(state, phase="done", running=False, recoveryRequired=False)
        committed = True
        return {"ok": True, "changed": True, "installedBuild": build_id, "gameBuild": build,
                "backup": archive["path"], "message": "The selected Funcom server update was applied."}
    except (ValueError, KeyError, TypeError, OSError, RuntimeError, tarfile.TarError, subprocess.SubprocessError) as error:
        message = str(error) if isinstance(error, ValueError) else "The selected server update could not complete."
        rolled_back = False
        if stopped:
            restoring_build = assets_changed or database_changed
            try:
                if restoring_build:
                    try:
                        save(state, phase="rolling-back", message=message)
                    except OSError:
                        # Recovery must proceed even if writing progress fails.
                        pass
                    stop()
                    world.start(container)
                    world.ready("PostgreSQL", lambda: world.podman(
                        "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                if assets_changed:
                    asset_exchange(world.ASSETS, stage)
                    assets_changed = False
                if database_changed:
                    world_restart.exchange(container, displaced, f"dst_failed_{stamp}", cluster, migrated_id, original_id)
                    database_changed = False
                if was_running:
                    start()
                else:
                    world.podman("stop", "--time", "15", container, check=False)
                rolled_back = restoring_build
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                message += " The recovery backup and staged server files were retained."
        save(state, phase="rolled-back" if rolled_back else "error", running=False,
             recoveryRequired=assets_changed or database_changed,
             message=message)
        raise ValueError(message) from None
    finally:
        if not committed and not (assets_changed or database_changed):
            if stopped:
                world.podman("exec", container, "dropdb", "-U", "postgres", "--if-exists", candidate, check=False)
            if stage.is_dir() and not stage.is_symlink():
                shutil.rmtree(stage)

def restore_assets_if_needed(state, selected_backup, expected):
    if not state.get("running") and not state.get("recoveryRequired"):
        return False
    if state.get("world") != expected or not state.get("backup") or selected_backup != state["backup"]:
        raise ValueError("Choose the recorded recovery backup for the interrupted server update.")
    if update_status.version() == state["previous"]:
        return True
    stage = world.ROOT / state["stage"]
    if update_status.version(stage) != state["previous"] or update_status.version() != state["current"]:
        raise ValueError("The previous server installation could not be verified for recovery.")
    asset_exchange(world.ASSETS, stage)
    return True
