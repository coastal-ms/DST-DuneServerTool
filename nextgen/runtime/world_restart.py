"""Reversible, same-battlegroup database replacement in the paired guest."""
import fcntl
import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from uuid import uuid4

import user_ini
import world
import world_backup


def read(*, check_running=True):
    path = world.PRIVATE / "world-restart.json"
    if not path.is_file():
        return {"phase": "idle", "steps": [], "rollbackAvailable": False, "recoveryRequired": False, "running": False}
    state = json.loads(path.read_text(encoding="utf-8"))
    if state.get("running") and check_running:
        with (world.PRIVATE / "control.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return state
        return {**state, "phase": "error", "running": False, "recoveryRequired": True,
                "error": "The previous operation was interrupted. Use the recorded backup before starting this world."}
    return state


def research_snapshot(expected):
    state = read()
    name = state.get("backupPath")
    if state.get("phase") != "done" or state.get("world") != expected or not isinstance(name, str):
        return None
    try:
        archive = world_backup.archive_path(name)
    except ValueError:
        return None
    path = archive.with_suffix(".research.json")
    if not path.is_file() or path.is_symlink():
        return None
    return json.loads(path.read_text(encoding="utf-8"))


def save(state, **changes):
    state.update(changes, updated=datetime.now(timezone.utc).isoformat())
    user_ini.atomic_write(world.PRIVATE / "world-restart.json", json.dumps(state, ensure_ascii=False))


def database_identity(container, names):
    result = world.psql(container, """SELECT json_build_object(
        'cluster', (SELECT system_identifier::text FROM pg_control_system()),
        'databases', (SELECT json_object_agg(datname, oid::text) FROM pg_database))::text;""",
                        db="postgres", user="postgres")
    value = json.loads(result)
    return value["cluster"], [value["databases"].get(name) for name in names]


def exchange(container, candidate, displaced, cluster, current_id, candidate_id):
    if not re.fullmatch(r"dst_(?:fresh|before|after)_[a-f0-9]{16}", candidate) or not re.fullmatch(
            r"dst_(?:before|after|failed)_[a-f0-9]{16}", displaced):
        raise ValueError("The reviewed database names could not be verified.")
    actual_cluster, actual = database_identity(container, ("dune", candidate, displaced))
    if (actual_cluster != cluster or actual != [current_id, candidate_id, None]
            or not current_id or not candidate_id or current_id == candidate_id):
        raise ValueError("The selected database changed. Review its World Restart status.")
    world.psql(container, f"BEGIN; ALTER DATABASE dune RENAME TO {displaced}; "
               f"ALTER DATABASE {candidate} RENAME TO dune; COMMIT;", db="postgres", user="postgres")


def recover_research(container, state, payload):
    if (not isinstance(payload, dict) or payload.keys() != {"confirm", "accountId", "name", "funcomId", "recipes", "groups"}
            or payload["confirm"] != "RESET RESEARCH"):
        raise ValueError("Choose the reviewed research entries and type RESET RESEARCH.")
    account, name, funcom, recipes, groups = (payload[key] for key in
                                             ("accountId", "name", "funcomId", "recipes", "groups"))
    if (type(account) is not int or not 0 < account < 2**63
            or any(not isinstance(value, str) or not value or len(value) > 256 or "\\0" in value
                   for value in (name, funcom))
            or not isinstance(recipes, list) or not 1 <= len(recipes) <= 2000
            or not isinstance(groups, list) or len(groups) > len(recipes)
            or any(not isinstance(key, str) or not re.fullmatch(r"RCP_[A-Za-z0-9_() -]{1,200}", key) for key in recipes)
            or any(not isinstance(key, str) or not re.fullmatch(r"DA_GRP_[A-Za-z0-9_]{1,100}", key) for key in groups)
            or len(set(recipes + groups)) != len(recipes + groups)):
        raise ValueError("The reviewed research selection is invalid.")

    cluster, (db_id,) = database_identity(container, ("dune",))
    if cluster != state.get("cluster") or db_id != state.get("newDatabaseId"):
        raise ValueError("The active database no longer matches the reviewed World Restart.")
    literals = lambda keys: ",".join("'" + key + "'" for key in keys)
    items = literals(recipes + groups)
    bases = literals([key[4:] for key in recipes])
    safe_name, safe_funcom = (value.replace("'", "''") for value in (name, funcom))
    sql = f"""
DO $research$
DECLARE pawn bigint;
BEGIN
    IF (SELECT system_identifier::text FROM pg_control_system()) IS DISTINCT FROM '{cluster}'
       OR (SELECT oid::text FROM pg_database WHERE datname=current_database()) IS DISTINCT FROM '{db_id}'
       OR EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline') THEN
        RAISE EXCEPTION 'The selected database or player presence changed.';
    END IF;
    SELECT ps.player_pawn_id INTO STRICT pawn FROM dune.player_state ps
        JOIN dune.accounts ac ON ac.id=ps.account_id
        WHERE ps.account_id={account}::bigint AND ac.funcom_id='{safe_funcom}'
              AND ps.character_name='{safe_name}' AND ps.online_status::text='Offline';
    IF (SELECT count(*) FROM dune.actors a
        CROSS JOIN LATERAL jsonb_array_elements(a.properties #> '{{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}}') e
        WHERE a.id=pawn AND e->>'ItemKey' IN ({items}) AND e->>'UnlockedState'='Purchased') <> {len(recipes + groups)}
       OR EXISTS (SELECT FROM dune.actors a CROSS JOIN LATERAL jsonb_array_elements(
                  a.properties #> '{{CraftingRecipesLibraryActorComponent,m_KnownItemRecipes}}') e
                  WHERE a.id=pawn AND e->'BaseRecipeId'->>'Name' IN ({bases})) THEN
        RAISE EXCEPTION 'The selected research changed after review.';
    END IF;
    UPDATE dune.actors a SET properties=jsonb_set(a.properties,
        '{{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}}', (
            SELECT jsonb_agg(CASE WHEN e->>'ItemKey' IN ({items})
                    THEN jsonb_set(e,'{{UnlockedState}}','"NotPurchased"'::jsonb)
                    ELSE e END ORDER BY ordinal)
            FROM jsonb_array_elements(a.properties #> '{{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}}')
                 WITH ORDINALITY AS purchased(e,ordinal)
        )) WHERE a.id=pawn;
    IF NOT FOUND OR (SELECT count(*) FROM dune.actors a
        CROSS JOIN LATERAL jsonb_array_elements(a.properties #> '{{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}}') e
        WHERE a.id=pawn AND e->>'ItemKey' IN ({items}) AND e->>'UnlockedState'='NotPurchased') <> {len(recipes + groups)}
    THEN RAISE EXCEPTION 'Research recovery did not verify.'; END IF;
END $research$;"""
    result = world_backup.database_query(container, {"sql": sql, "readOnly": False, "maxRows": 1, "timeoutSec": 90,
                                                     "offlineAccount": account})
    if not result["ok"]:
        raise ValueError(result["error"])
    return {"characterName": name, "funcomId": funcom, "itemKeys": recipes + groups}


def replace(container, expected, address, confirm, rollback, start, stop_after_failure, build=None, research_sql=None):
    required = "ROLL BACK WORLD" if rollback else "RESTART WORLD"
    if confirm != required:
        raise ValueError(f"Type {required} to confirm.")
    old = read(check_running=False)
    if old.get("running") or old.get("recoveryRequired"):
        raise ValueError("Resolve the previous World Restart before continuing.")
    if rollback and (not old.get("rollbackAvailable") or old.get("world") != expected):
        raise ValueError("No verified World Restart backup is available for this battlegroup.")

    stamp = uuid4().hex[:16]
    candidate = old.get("rollbackDatabase") if rollback else f"dst_fresh_{stamp}"
    displaced = f"dst_after_{stamp}" if rollback else f"dst_before_{stamp}"
    state = dict(old) if rollback else {"world": expected, "steps": [], "rollbackAvailable": False}
    changed = False
    starting = False
    backup = None
    restored = False
    steps = [
        {"id": "backup", "label": "Verify the rollback backup", "status": "running"},
        {"id": "database", "label": "Restore the retained database" if rollback else "Create a fresh Dune database", "status": "pending"},
        {"id": "start", "label": "Start the battlegroup", "status": "pending"},
    ]
    try:
        save(state, phase="running", running=True, recoveryRequired=False, error=None,
             operation="rollback" if rollback else "restart", steps=steps)
        world.start(container)
        world.ready("PostgreSQL", lambda: world.podman(
            "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
        if world.psql(container, "SELECT NOT EXISTS (SELECT FROM dune.player_state WHERE online_status::text <> 'Offline');", user="postgres") != "t":
            raise ValueError("Every player must be fully logged out of the selected battlegroup.")
        cluster, (current_id,) = database_identity(container, ("dune",))
        backup = world_backup.create(container)["path"]
        steps[0]["status"], steps[1]["status"] = "done", "running"
        save(state, steps=steps, safetyBackup=backup)
        if rollback:
            world_backup.archive_path(old["backupPath"])
            candidate_id = old["originalDatabaseId"]
            if old.get("cluster") != cluster or old["newDatabaseId"] != current_id:
                raise ValueError("The selected world database no longer matches the last World Restart.")
        else:
            save(state, backupPath=backup, rollbackDatabase=displaced, cluster=cluster, originalDatabaseId=current_id)
            if research_sql is not None:
                result = world_backup.database_query(container, {"sql": research_sql, "readOnly": True,
                                                                 "maxRows": 35000, "timeoutSec": 60})
                if (not result.get("ok") or result.get("truncated") or result.get("columns") != [
                        "character_name", "account_id", "funcom_id", "item_key", "base_recipe_id"]):
                    raise ValueError("The pre-restart research records could not be saved.")
                path = world_backup.archive_path(backup).with_suffix(".research.json")
                user_ini.atomic_write(path, json.dumps(result, ensure_ascii=False))
            if build is None:
                subprocess.run([sys.executable, str(Path(world.__file__)), "database", "--address", address,
                                "--fresh-database", candidate], capture_output=True, check=True, timeout=240)
            else:
                build(candidate)
            cluster_after, (candidate_id,) = database_identity(container, (candidate,))
            if cluster_after != cluster or world.psql(container, """SELECT
                    (SELECT count(*) FROM dune.world_partition)>0
                    AND NOT EXISTS (SELECT FROM dune.player_state)
                    AND NOT EXISTS (SELECT FROM dune.vehicles)
                    AND NOT EXISTS (SELECT FROM dune.building_instances);""",
                    db=candidate, user="postgres") != "t":
                raise ValueError("The candidate database did not verify as an empty Dune world.")
            save(state, newDatabaseId=candidate_id)
        exchange(container, candidate, displaced, cluster, current_id, candidate_id)
        changed = True
        starting = True
        steps[1]["status"], steps[2]["status"] = "done", "running"
        save(state, steps=steps)
        start()
        steps[2]["status"] = "done"
        save(state, phase="rolled-back" if rollback else "done", running=False, rollbackAvailable=not rollback,
             recoveryRequired=False, safetyBackup=backup, steps=steps)
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
        error = str(exc) if isinstance(exc, ValueError) else "World Restart could not complete. See the selected guest logs."
        if changed:
            try:
                stop_after_failure()
                world.start(container)
                world.ready("PostgreSQL", lambda: world.podman(
                    "exec", container, "pg_isready", "-U", "postgres", check=False).returncode == 0, attempts=15)
                exchange(container, displaced, f"dst_failed_{stamp}", cluster, candidate_id, current_id)
                restored = True
                start()
                error += " The original world was restored."
            except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
                error += " Both databases and the safety backup were retained."
        original_state = old if not changed or restored else state
        for step in steps:
            if step["status"] == "running":
                step["status"] = "failed"
        save(original_state, phase="error", running=False, error=error, steps=steps, automaticRollback=restored,
             recoveryRequired=changed and not restored, safetyBackup=backup,
             displacedDatabase=displaced if changed and not restored else None)
        raise ValueError(error) from None
    finally:
        if not starting:
            if not rollback and not changed:
                world.podman("exec", container, "dropdb", "-U", "postgres", "--if-exists", candidate, check=False)
            world.podman("stop", "--time", "15", container, check=False)
    return state
