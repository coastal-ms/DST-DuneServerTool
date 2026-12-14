"""Run the existing reviewed vehicle delete statements while the world is down."""
import hashlib
import re

import world


def prepare(database, world_id, request):
    if not isinstance(request, dict) or request.keys() != {"scope", "vehicles", "statements"}:
        raise ValueError("Submit the reviewed vehicle deletion queue.")
    scope, vehicles, statements = (request[key] for key in ("scope", "vehicles", "statements"))
    if (not isinstance(scope, str) or not re.fullmatch(r"[a-f0-9]{64}", scope)
            or not isinstance(vehicles, list) or not 1 <= len(vehicles) <= 100
            or any(type(vid) is not int or not 1 <= vid <= 9007199254740991 for vid in vehicles)
            or len(set(vehicles)) != len(vehicles) or not isinstance(statements, list) or len(statements) != len(vehicles)):
        raise ValueError("The selected vehicle queue is invalid.")
    for vid, statement in zip(vehicles, statements):
        if (not isinstance(statement, str) or len(statement.encode()) > 10240
                or not statement.startswith("DO $dst$") or not statement.endswith("$dst$;")
                or statement.count("$dst$") != 2 or scope not in statement
                or f"PERFORM dune.delete_actors(ARRAY[{vid}::bigint]);" not in statement):
            raise ValueError("The vehicle deletion statement does not match its reviewed target.")
    identifier = world.psql(database, "SELECT system_identifier::text FROM pg_control_system();", user="postgres")
    if not re.fullmatch(r"[0-9]{1,20}", identifier) or hashlib.sha256(
            f"nextgen|{world_id}|{identifier}".encode()).hexdigest() != scope:
        raise ValueError("The selected database changed. Refresh and requeue the vehicles.")
    return f"""
DO $nextgen_delete$
BEGIN
    SET LOCAL search_path TO dune, public;
    SET LOCAL lock_timeout TO '5s';
    IF (SELECT system_identifier::text FROM pg_control_system()) IS DISTINCT FROM '{identifier}' THEN
        RAISE EXCEPTION 'The selected database changed.';
    END IF;
    {chr(10).join(statements)}
END;
$nextgen_delete$;
"""
