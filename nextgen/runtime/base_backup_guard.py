"""Preserve stored bases in the selected world's stock Deep Desert cleanup."""

import json
import re

from user_ini import atomic_write

FUNCTION = "delete_actors_and_respawns_on_server"
MATCH_FUNCTION = f"n.nspname = 'dune' AND p.proname = '{FUNCTION}' AND p.prokind = 'f'"
FIND_DEFINITION = f"""
    SELECT encode(convert_to(pg_get_functiondef(p.oid), 'UTF8'), 'hex')
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE {MATCH_FUNCTION}
"""
MARKER = " /* DST Base Backup Guard */"
ANCHOR = re.compile(
    r"^([ \t]*)AND[ \t]+((?:[A-Za-z_][A-Za-z0-9_]*\.)?state)"
    r"[ \t]+(IS[ \t]+DISTINCT[ \t]+FROM|<>)[ \t]+'VehicleRecovery'[ \t]*$",
    re.IGNORECASE | re.MULTILINE,
)
EXCLUSION = re.compile(
    r"\b(?:[A-Za-z_][A-Za-z0-9_]*\.)?state\s+(?:IS\s+DISTINCT\s+FROM|<>)\s+'BaseBackup'",
    re.IGNORECASE,
)


def preference(private):
    path = private / "base-backup-guard.json"
    return json.loads(path.read_text(encoding="utf-8")).get("enabled") is True if path.is_file() else False


def definition(query):
    rows = query(FIND_DEFINITION).splitlines()
    if len(rows) > 1:
        raise ValueError("More than one Deep Desert cleanup function matched. No change was applied.")
    return bytes.fromhex(rows[0]).decode("utf-8") if rows else ""


def edit(current, enabled):
    matches = list(ANCHOR.finditer(current))
    if MARKER in current:
        if len(matches) == 1 and current.count(MARKER) == 1:
            anchor = matches[0]
            indent, column, operator = anchor.groups()
            line = f"\n{indent}AND {column} {operator} 'BaseBackup'{MARKER}"
            if current.startswith(line + "\n", anchor.end()):
                return current if enabled else current[:anchor.end()] + current[anchor.end() + len(line):]
        raise ValueError("DST could not safely identify the previous protection.")
    if EXCLUSION.search(current):
        if not enabled:
            raise ValueError("The selected database already excludes stored bases through an existing rule.")
        return current
    if not enabled:
        return current
    if len(matches) != 1:
        raise ValueError("The Deep Desert cleanup does not contain a unique supported VehicleRecovery exclusion.")
    anchor = matches[0]
    indent, column, operator = anchor.groups()
    line = f"\n{indent}AND {column} {operator} 'BaseBackup'{MARKER}"
    return current[:anchor.end()] + line + current[anchor.end():]


def state(private, query=None):
    current = definition(query) if query is not None else ""
    return {"ok": True, "available": query is not None, "enabled": preference(private),
            "functionFound": bool(current), "applied": bool(EXCLUSION.search(current))}


def change(private, query, enabled, *, save=True):
    current = definition(query)
    if not current:
        raise ValueError("The selected server build does not contain the Deep Desert cleanup function.")
    desired = edit(current, enabled)
    if desired != current:
        replace(query, current, desired)
    if save:
        try:
            atomic_write(private / "base-backup-guard.json", json.dumps({"enabled": enabled}))
        except OSError:
            if desired != current:
                replace(query, desired, current)
            raise
    return {**state(private, query), "changed": desired != current,
            "message": "Stored bases are protected from the Deep Desert reset." if enabled
                       else "DST's stored-base protection was removed."}


def replace(query, current, desired):
    expected = current.encode("utf-8").hex()
    new = desired.encode("utf-8").hex()
    query(f"""
BEGIN;
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '12s';
DO $dst_guard$
DECLARE found text;
BEGIN
    SELECT ({FIND_DEFINITION}) INTO found;
    IF found IS DISTINCT FROM '{expected}' THEN
        RAISE EXCEPTION 'The cleanup definition changed during review';
    END IF;
    EXECUTE convert_from(decode('{new}', 'hex'), 'UTF8');
    SELECT ({FIND_DEFINITION}) INTO found;
    IF found IS DISTINCT FROM '{new}' THEN
        RAISE EXCEPTION 'The changed cleanup definition could not be verified';
    END IF;
END;
$dst_guard$;
COMMIT;
""")
