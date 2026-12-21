"""Stage an existing battlegroup before the guest can be paired or started."""
from contextlib import contextmanager
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
from tempfile import NamedTemporaryFile
from uuid import uuid4


def validate_move(request, claims):
    if (not isinstance(request, dict)
            or request.keys() != {"worldId", "tokenIndex", "size", "sha256", "name", "region"}
            or not isinstance(request["worldId"], str)
            or not re.fullmatch(r"sh-[a-f0-9]+-[a-z]{6}", request["worldId"])
            or type(request["tokenIndex"]) is not int
            or type(request["size"]) is not int or request["size"] <= 5
            or not isinstance(request["sha256"], str)
            or not re.fullmatch(r"[a-f0-9]{64}", request["sha256"])):
        raise ValueError("Select a database backup and enter the original battlegroup ID and hosting slot.")
    if (not request["worldId"].startswith("sh-" + claims["HostId"].lower() + "-")
            or request["tokenIndex"] != int(claims["TokenIndex"])):
        raise ValueError("The Funcom token must match the original battlegroup and hosting slot.")
    from world_template import validate_profile
    validate_profile({"name": request["name"], "region": request["region"], "address": "192.168.0.2"})


@contextmanager
def receive(stream, request, directory):
    remaining = request["size"]
    if remaining > shutil.disk_usage(directory).free:
        raise ValueError("The NextGen VM needs more disk space for the backup.")
    digest = hashlib.sha256()
    with NamedTemporaryFile(dir=directory, prefix=".dst-move-") as archive:
        signature = stream.read(5)
        if signature != b"PGDMP":
            raise ValueError("Choose a Windows .backup or Docker .dump database archive.")
        digest.update(signature)
        archive.write(signature)
        remaining -= len(signature)
        while remaining:
            chunk = stream.read(min(remaining, 1024 * 1024))
            if not chunk:
                raise ValueError("The backup transfer was interrupted. Choose the backup and retry.")
            archive.write(chunk)
            digest.update(chunk)
            remaining -= len(chunk)
        if stream.read(1) or digest.hexdigest() != request["sha256"]:
            raise ValueError("The backup changed during transfer. Choose the backup again.")
        archive.flush()
        yield Path(archive.name)


def imported_partitions(world, container, database):
    from sietches import bind, settings
    from world_template import preserve_partition_ids

    stock = world.stock_template()
    state = settings(world.PRIVATE)
    template = bind(stock, state)
    rows = world.psql(container, "SELECT partition_id::text || '|' || map FROM dune.world_partition;",
                      db=database, user="postgres").splitlines()
    imported = {(int(key), name) for key, name in (row.split("|", 1) for row in rows)}
    supported = {(row["id"], row["map"]) for row in template["partitions"]}
    assignments = {name: key for key, name in imported - supported}
    adjusted = bind(preserve_partition_ids(stock, assignments), state)
    expected = {(row["id"], row["map"]) for row in adjusted["partitions"]}
    if not imported <= expected or not {"Overmap", "Survival_1"} <= {name for _, name in imported}:
        raise ValueError("The backup's map partitions are incompatible with this server build.")
    missing = [row for row in adjusted["partitions"] if (row["id"], row["map"]) not in imported]
    return assignments, missing


def restore(archive, checksum, container, network, assets):
    import world
    import world_backup
    from update_install import saved_world_state
    from world_template import fresh_partition_sql

    displaced = "dst_before_move_" + checksum[:24]
    existing = world.psql(container, "SELECT datname FROM pg_database WHERE datname LIKE 'dst_before_move_%';",
                          db="postgres", user="postgres").splitlines()
    assignments_path = world.PRIVATE / "imported-partition-ids.json"
    if existing == [displaced]:
        # Recover the catalogue if setup stopped between committing the restore and pairing.
        assignments, missing = imported_partitions(world, container, "dune")
        if missing:
            raise ValueError("The restored world is missing installed map partitions.")
        world.save(assignments_path, json.dumps(assignments, sort_keys=True))
        return
    if existing:
        raise ValueError("This VM already has a restored world from a different backup.")
    world_backup.verify_uploaded_archive(container, world.owned("container", container), archive)
    candidate = "dst_fresh_" + uuid4().hex[:16]
    world.podman("exec", container, "createdb", "-U", "postgres", "-O", "dune", "-T", "template0", candidate)
    try:
        with archive.open("rb") as handle:
            subprocess.run(["podman", "exec", "-i", container, "pg_restore", "--exit-on-error",
                            "--single-transaction", "--no-owner", "--no-acl", "-U", "dune", "-d", candidate],
                           stdin=handle, capture_output=True, check=True, timeout=1800)
        source = saved_world_state(container, candidate)
        if world.psql(container, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline');",
                      db=candidate, user="postgres") != "t":
            raise ValueError("Export the backup after all players have signed out of the old world.")
        world.migrate_database(container, network, world.image(assets, "server-db-utils.tar"), candidate)
        if source != saved_world_state(container, candidate):
            raise ValueError("Updating the backup schema did not preserve the player and world records.")
        assignments, missing = imported_partitions(world, container, candidate)
        if missing:
            world.psql(container, fresh_partition_sql(missing, allow_existing=True), db=candidate)
        world.psql(container, f"BEGIN; ALTER DATABASE dune RENAME TO {displaced}; "
                   f"ALTER DATABASE {candidate} RENAME TO dune; COMMIT;", db="postgres", user="postgres")
        world.save(assignments_path, json.dumps(assignments, sort_keys=True))
    finally:
        world.podman("exec", container, "dropdb", "-U", "postgres", "--if-exists", candidate, check=False)
