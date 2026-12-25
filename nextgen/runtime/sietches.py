
"""Manage additional Hagga Basin and Deep Desert partitions in the selected NextGen world."""
import json
import re

import map_memory
import user_ini
from world_template import fresh_partition_sql

BASE_MEMORY = 3 * map_memory.GIB
MAX_SIETCHES = 6
NAME = re.compile(r"[\w .()&\-]{1,50}", re.UNICODE)


def settings(private):
    path = private / "sietches.json"
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))
    return {"count": 1, "ids": [1], "names": []}


def save(private, state):
    user_ini.atomic_write(private / "sietches.json", json.dumps(state, ensure_ascii=False))


def bind(template, state):
    stock = {row["id"]: row for row in template["partitions"]}
    primary = stock.get(1)
    count, assigned = state["count"], state["ids"]
    if not primary or primary["map"] != "Survival_1" or primary["dimension"] != 0 or primary["blocked"]:
        raise ValueError("The primary Hagga partition could not be verified.")
    if (type(count) is not int or not 1 <= count <= len(assigned) <= MAX_SIETCHES or assigned[0] != 1
            or any(type(value) is not int or not 1 <= value <= 999 for value in assigned)
            or len(set(assigned)) != len(assigned) or any(value in stock for value in assigned[1:])):
        raise ValueError("The selected world's saved sietch partitions disagree with the official catalogue.")
    rows = [dict(primary, id=value, dimension=index, blocked=index >= count)
            for index, value in enumerate(assigned) if index > 0]
    extra = state.get("desertIds", [])
    if extra:
        deserts = [row for row in stock.values() if row["map"] == "DeepDesert_1"]
        if (not deserts or len(deserts) + len(extra) > 6 or len(set(extra)) != len(extra)
                or any(type(value) is not int or not 1 <= value <= 999
                       or value in assigned or value in stock for value in extra)):
            raise ValueError("Deep Desert partition IDs conflict with the installed world.")
        start = max(row["dimension"] for row in deserts) + 1
        rows.extend(dict(deserts[0], id=value, dimension=start + index, blocked=False)
                    for index, value in enumerate(extra))
    return {**template, "partitions": sorted([*template["partitions"], *rows], key=lambda row: row["id"])}


def change(template, before, request):
    if (not isinstance(request, dict) or request.keys() - {"desertCount"} != {"count", "names", "applyNames"}
            or type(request["count"]) is not int or not 1 <= request["count"] <= MAX_SIETCHES
            or type(request["applyNames"]) is not bool or not isinstance(request["names"], list)
            or len(request["names"]) > MAX_SIETCHES
            or any(not isinstance(value, str) or (value and not NAME.fullmatch(value))
                   for value in request["names"])):
        raise ValueError("Choose one to six sietches and enter valid optional display names.")
    existing = list(before["ids"])
    deserts = list(before.get("desertIds", []))
    current = len(deserts) + sum(row["map"] == "DeepDesert_1" for row in template["partitions"])
    requested = request.get("desertCount", 0)
    if type(requested) is int and requested == 0:
        requested = current
    if type(requested) is not int or not current <= requested <= 6 or (not current and requested):
        raise ValueError("Choose up to six Deep Deserts. Existing partitions are retained.")
    last = max(max(existing + deserts), max(row["id"] for row in template["partitions"]))
    count = request["count"]
    existing.extend(range(last + 1, last + 1 + max(0, count - len(existing))))
    names = [name.strip() for name in request["names"][:count]] if request["applyNames"] and count > 1 else []
    selected = {"count": count, "ids": existing, "names": names}
    first = max(last, max(existing)) + 1
    deserts.extend(range(first, first + requested - current))
    if deserts:
        selected["desertIds"] = deserts
    bind(template, selected)
    return selected


def overview(private, stock, world, running=None):
    state = settings(private)
    partitions = bind(stock, state)["partitions"]
    configured = map_memory.overrides(private, stock, (row["map"] for row in stock["partitions"]))
    limit = configured.get("Survival_1", map_memory.stock_limits(stock)["Survival_1"])
    total = map_memory.host_memory()["MemTotal"]
    running = running or {}
    return {"ok": True, "ns": world, "name": world, "sietchCount": state["count"], "named": bool(state["names"]),
            "desertCount": sum(row["map"] == "DeepDesert_1" for row in partitions),
            "sietches": [{"setIndex": index, "sietchNumber": index + 1, "map": "Survival_1",
                          "partitionId": value, "partitions": [value], "replicas": int(running.get(value, False)),
                          "memoryLimit": f"{limit / map_memory.GIB:g} GiB", "name": name_for(state, value)}
                         for index, value in enumerate(state["ids"][:state["count"]])],
            "vmRamGB": round(total / map_memory.GIB, 1), "hostRamGB": round(total / map_memory.GIB, 1),
            "ramPerSietchGB": round(limit / map_memory.GIB, 1), "baseInfraGB": BASE_MEMORY // map_memory.GIB,
            "estimatedAfterAddGB": round((BASE_MEMORY + limit * (state["count"] + 1)) / map_memory.GIB, 1),
            "willExceedHostRam": BASE_MEMORY + limit * (state["count"] + 1) > total,
            "maxPartitionId": max(row["id"] for row in partitions)}


def name_for(state, partition):
    if partition not in state["ids"]:
        return ""
    index = state["ids"].index(partition)
    return state["names"][index] if index < len(state["names"]) else ""


def sync_database(world, database, stock, state):
    full = bind(stock, state)["partitions"]
    assigned = state["ids"]
    deserts = state.get("desertIds", [])
    if len(assigned) == 1 and not deserts:
        return
    extra = [row for row in full if row["id"] in assigned[1:] + deserts]
    existing = json.loads(world.psql(database, """SELECT coalesce(json_agg(p), '[]'::json) FROM
        (SELECT partition_id, map, dimension_index FROM dune.world_partition) p;""",
        user="postgres"))
    parked = assigned[state["count"]:]
    if parked:
        ids = ",".join(str(value) for value in parked)
        quit_shard = world.psql(database, f"""SELECT EXISTS (
            SELECT FROM dune.player_state ps JOIN dune.actors a ON a.id=ps.player_pawn_id
            WHERE a.partition_id IN ({ids}));""", user="postgres")
        if quit_shard != "f":
            raise ValueError("Move characters out of the sietches being retired before reducing the count.")
    other = {row["partition_id"]: (row["map"], row["dimension_index"]) for row in existing}
    missing = []
    for row in extra:
        identity = (row["map"], row["dimension"])
        if row["id"] in other:
            if other[row["id"]] != identity:
                raise ValueError("An existing map has a different saved partition or dimension.")
        elif identity in other.values():
            raise ValueError("Another partition already owns that map dimension.")
        else:
            missing.append(row)
    sql = fresh_partition_sql(missing, allow_existing=True).rsplit(" COMMIT;", 1)[0] if missing else "BEGIN;"
    # Retirement changes only the blocked flag. Partition IDs, save rows and
    # volumes remain available when the operator re-enables that sietch.
    for row in extra:
        if row["map"] != "Survival_1":
            continue
        sql += f"\nUPDATE dune.world_partition SET blocked={str(row['blocked']).lower()} WHERE partition_id={row['id']} AND map='Survival_1' AND dimension_index={row['dimension']};"
    world.psql(database, sql + "\nCOMMIT;")
