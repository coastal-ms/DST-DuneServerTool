"""Run the shared cross-map base restoration transaction as the game DB owner."""

import json
from pathlib import Path


def change(query, enabled=None):
    action = "status" if enabled is None else "enable" if enabled else "disable"
    mode = "READ ONLY" if enabled is None else "READ WRITE"
    sql = Path(__file__).with_suffix(".sql").read_text(encoding="utf-8")
    sql = sql.replace("__DST_ACTION__", action).replace("__DST_TRANSACTION__", mode)
    result = query(sql)
    states = [line for line in result.splitlines() if line.startswith("{")]
    if len(states) != 1:
        raise ValueError("The battlegroup did not return a cross-map restoration state.")
    return json.loads(states[0])
