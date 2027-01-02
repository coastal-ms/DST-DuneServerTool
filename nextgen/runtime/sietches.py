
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
    disabled = state.get("disabledDeserts", [])
    if (not isinstance(disabled, list) or any(type(value) is not int or value not in extra for value in disabled)
            or len(set(disabled)) != len(disabled)):
        raise ValueError("The saved disabled Deep Desert partitions are invalid.")
    if extra:
        deserts = [row for row in stock.values() if row["map"] == "DeepDesert_1"]
        if (not deserts or len(deserts) + len(extra) > 6 or len(set(extra)) != len(extra)
                or any(type(value) is not int or not 1 <= value <= 999
                       or value in assigned or value in stock for value in extra)):
            raise ValueError("Deep Desert partition IDs conflict with the installed world.")
        start = max(row["dimension"] for row in deserts) + 1
        rows.extend(dict(deserts[0], id=value, dimension=start + index, blocked=value in disabled)
                    for index, value in enumerate(extra))
    return {**template, "partitions": sorted([*template["partitions"], *rows], key=lambda row: row["id"])}


def change(template, before, request):
    if isinstance(request, dict) and request.keys() == {"desertEnabled"}:
        enabled = request["desertEnabled"]
        deserts = before.get("desertIds", [])
        if (not isinstance(enabled, dict) or len(enabled) != 1 or enabled.keys() - {str(value) for value in deserts}
                or any(type(value) is not bool for value in enabled.values())):
            raise ValueError("Choose an existing additional Deep Desert partition to enable or disable.")
        disabled = [value for value in deserts
                    if not enabled.get(str(value), value not in before.get("disabledDeserts", []))]
        selected = dict(before)
        if disabled:
            selected["disabledDeserts"] = disabled
        else:
            selected.pop("disabledDeserts", None)
        bind(template, selected)
        return selected
    if (not isinstance(request, dict) or request.keys() - {"desertCount", "desertNames"} != {"count", "names", "applyNames"}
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
    names = [name.strip() for name in request["names"][:count]] if request["applyNames"] else []
    selected = {"count": count, "ids": existing, "names": names}
    first = max(last, max(existing)) + 1
    deserts.extend(range(first, first + requested - current))
    if deserts:
        selected["desertIds"] = deserts
    if before.get("disabledDeserts"):
        selected["disabledDeserts"] = before["disabledDeserts"]
    desert_partitions = {str(row["id"]) for row in bind(template, before)["partitions"]
                         if row["map"] == "DeepDesert_1"}
    updates = request.get("desertNames", {})
    if (not isinstance(updates, dict) or updates.keys() - desert_partitions
            or any(not isinstance(name, str) or (name.strip() and not NAME.fullmatch(name.strip()))
                   for name in updates.values())):
        raise ValueError("Enter valid names for existing Deep Desert partitions.")
    desert_names = dict(before.get("desertNames", {}))
    for partition, name in updates.items():
        if name.strip():
            desert_names[partition] = name.strip()
        else:
            desert_names.pop(partition, None)
    if desert_names:
        selected["desertNames"] = desert_names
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
            "desertInstances": [{"partitionId": row["id"], "name": name_for(state, row["id"], row["map"]),
                                 "enabled": not row["blocked"], "canDisable": row["id"] in state.get("desertIds", [])}
                                for row in partitions if row["map"] == "DeepDesert_1"],
            "sietches": [{"setIndex": index, "sietchNumber": index + 1, "map": "Survival_1",
                          "partitionId": value, "partitions": [value], "replicas": int(running.get(value, False)),
                          "memoryLimit": f"{limit / map_memory.GIB:g} GiB", "name": name_for(state, value)}
                         for index, value in enumerate(state["ids"][:state["count"]])],
            "vmRamGB": round(total / map_memory.GIB, 1), "hostRamGB": round(total / map_memory.GIB, 1),
            "ramPerSietchGB": round(limit / map_memory.GIB, 1), "baseInfraGB": BASE_MEMORY // map_memory.GIB,
            "estimatedAfterAddGB": round((BASE_MEMORY + limit * (state["count"] + 1)) / map_memory.GIB, 1),
            "willExceedHostRam": BASE_MEMORY + limit * (state["count"] + 1) > total,
            "maxPartitionId": max(row["id"] for row in partitions)}


def name_for(state, partition, map_name="Survival_1"):
    if map_name == "DeepDesert_1":
        name = state.get("desertNames", {}).get(str(partition), "")
        return name if isinstance(name, str) and NAME.fullmatch(name) else ""
    if map_name != "Survival_1":
        return ""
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
    disabled = state.get("disabledDeserts", [])
    if disabled:
        ids = ",".join(str(value) for value in disabled)
        occupied = world.psql(database, f"""SELECT EXISTS (
            SELECT FROM dune.player_state ps JOIN dune.actors a ON a.id=ps.player_pawn_id
            WHERE a.partition_id IN ({ids}));""", user="postgres")
        if occupied != "f":
            raise ValueError("Move characters out of the Deep Desert partitions being disabled before applying.")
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
        sql += f"\nUPDATE dune.world_partition SET blocked={str(row['blocked']).lower()} WHERE partition_id={row['id']} AND map='{row['map']}' AND dimension_index={row['dimension']};"
    world.psql(database, sql + "\nCOMMIT;")
