"""Give items using the selected world's saved inventory or its live broker."""

import base64
import json
import math
import time

import game_broadcast
import world


def kick(database, broker, request):
    if not isinstance(request, dict) or request.keys() != {"actor", "fls"}:
        raise ValueError("Choose an online player to kick.")
    actor, fls = request["actor"], request["fls"]
    if (type(actor) is not int or not 0 <= actor < 2**63 or not isinstance(fls, str)
            or "\0" in fls or len(fls.encode("utf-8")) > 256 or not (actor or fls.strip())):
        raise ValueError("Choose an online player to kick.")
    account_data = base64.b64encode(fls.encode("utf-8")).decode("ascii")
    players = world.player_rows(database, f"""
        SELECT COALESCE(json_agg(account), '[]'::json)
        FROM (
            SELECT DISTINCT a."user" AS account
            FROM dune.player_state ps JOIN dune.accounts a ON a.id=ps.account_id
            WHERE ps.online_status::text = 'Online' AND COALESCE(a."user", '') <> ''
              AND ({actor} = 0 OR {actor} IN (ps.player_pawn_id, ps.player_controller_id))
              AND ('{account_data}' = '' OR a."user" = convert_from(decode('{account_data}', 'base64'), 'UTF8'))
            LIMIT 2
        ) AS matches;
    """)
    if len(players) != 1:
        raise ValueError("The player is no longer online or could not be uniquely identified in this battlegroup.")
    game_broadcast.send_server_command(broker, {"ServerCommand": "KickPlayer", "PlayerId": players[0]})
    return {"ok": True, "message": "Kick command queued for the online player."}


def teleport_to_player(database, broker, request):
    if not isinstance(request, dict) or request.keys() != {"source", "target", "partition"}:
        raise ValueError("Select the source and destination players.")
    source, target, expected_partition = (request[key] for key in ("source", "target", "partition"))
    if (any(type(pawn) is not int or not 0 < pawn < 2**63 for pawn in (source, target))
            or source == target or (expected_partition is not None
            and (type(expected_partition) is not int or not 0 < expected_partition < 2**63))):
        raise ValueError("Choose two different players and a valid destination.")

    players = world.player_rows(database, f"""
        SELECT COALESCE(json_agg(row), '[]'::json)
        FROM (
            SELECT state.player_pawn_id AS pawn, state.online_status::text AS status,
                   a.map, a.partition_id AS partition, a.dimension_index AS dimension, accounts."user" AS fls,
                   (a.transform).location.x AS x, (a.transform).location.y AS y, (a.transform).location.z AS z
            FROM dune.player_state state
            JOIN dune.actors a ON a.id=state.player_pawn_id
            JOIN dune.accounts ON accounts.id=state.account_id
            WHERE a.id IN ({source},{target})
            LIMIT 3
        ) AS row;
    """)
    if not isinstance(players, list) or len(players) != 2 or {row["pawn"] for row in players} != {source, target}:
        raise ValueError("Both players must resolve exactly once in the selected battlegroup.")
    src, dst = sorted(players, key=lambda row: row["pawn"] != source)
    if not src.get("fls") or src["status"] not in ("Online", "Offline"):
        raise ValueError("Wait for the source player to finish logging in or out.")
    partition = dst["partition"]
    if (type(partition) is not int or not 0 < partition < 2**63 or not dst["map"]
            or (expected_partition is not None and expected_partition != partition)
            or any(type(dst.get(axis)) not in (int, float) or not math.isfinite(dst[axis]) for axis in ("x", "y", "z"))):
        raise ValueError("Refresh the target player and check their current map.")

    if src["status"] == "Online":
        if (dst["status"] != "Online" or any(
                src[field] != dst[field] for field in ("map", "partition", "dimension"))):
            raise ValueError("Both players must be online on the same map for a live teleport.")
        command = {"ServerCommand": "TeleportToExact", "PlayerId": src["fls"]}
        command.update({axis.upper(): dst[axis] for axis in ("x", "y", "z")})
        game_broadcast.send_server_command(broker, command)
        return {"ok": True, "path": "rmq", "message": "Teleport queued for the online player."}

    result = world.psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '18s';
        SET LOCAL lock_timeout = '5s';
        WITH receiver AS MATERIALIZED (
            SELECT state.account_id
            FROM dune.player_state state
            WHERE state.player_pawn_id={source} AND state.online_status::text='Offline'
            FOR UPDATE OF state
        ), destination AS MATERIALIZED (
            SELECT a.partition_id, (a.transform).location AS position
            FROM dune.actors a
            JOIN dune.player_state ps ON ps.player_pawn_id=a.id
            JOIN dune.world_partition wp ON wp.partition_id=a.partition_id
            WHERE a.id={target} AND a.partition_id={partition} AND NOT COALESCE(wp.blocked,false)
              AND (a.transform).location.x IS NOT NULL AND (a.transform).location.y IS NOT NULL
              AND (a.transform).location.z IS NOT NULL
              AND (a.transform).location.x::text NOT IN ('NaN','Infinity','-Infinity')
              AND (a.transform).location.y::text NOT IN ('NaN','Infinity','-Infinity')
              AND (a.transform).location.z::text NOT IN ('NaN','Infinity','-Infinity')
        ), moved AS MATERIALIZED (
            SELECT dune.admin_move_offline_player_to_partition(accounts."user",destination.partition_id,destination.position)
            FROM receiver JOIN dune.accounts ON accounts.id=receiver.account_id CROSS JOIN destination
            WHERE NULLIF(accounts."user",'') IS NOT NULL
              AND (SELECT count(*) FROM receiver)=1 AND (SELECT count(*) FROM destination)=1
        )
        SELECT count(*) FROM moved;
        COMMIT;
    """, quiet=True)
    if result.strip() != "1":
        raise ValueError("The player or target map changed. Refresh and try again.")
    return {"ok": True, "path": "offline", "partition": partition,
            "message": "Teleport saved. It takes effect on the player's next login."}


def delete_item(database, request):
    if not isinstance(request, dict) or request.keys() != {"itemId", "expectedStackSize"}:
        raise ValueError("Choose an item and review its current quantity.")
    item = request["itemId"]
    expected = request["expectedStackSize"]
    if (type(item) is not int or not 0 < item < 2**63
            or expected is not None and (type(expected) is not int or not 0 <= expected < 2**63)):
        raise ValueError("Choose a valid item and quantity.")
    world.require_player_database(database)
    expected_filter = "" if expected is None else f"AND i.stack_size = {expected}::bigint"
    result = world.psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '12s';
        WITH matched AS MATERIALIZED (
            SELECT i.id, inv.actor_id,
                   (inv.inventory_type = 33 AND EXISTS (
                       SELECT 1 FROM dune.actor_inventories ai
                       WHERE ai.inventory_id = inv.id AND ai.component_name_hash = -689927216
                   )) AS is_reserve
            FROM dune.items i JOIN dune.inventories inv ON inv.id = i.inventory_id
            WHERE i.id = {item}::bigint {expected_filter}
            FOR UPDATE OF i
        ), owners AS MATERIALIZED (
            SELECT ps.online_status::text AS status
            FROM dune.player_state ps JOIN matched ON matched.actor_id = ps.player_pawn_id
            FOR UPDATE OF ps
        ), removed AS MATERIALIZED (
            SELECT dune.delete_item(id) FROM matched
            WHERE NOT is_reserve AND NOT EXISTS (
                SELECT 1 FROM owners WHERE status IS DISTINCT FROM 'Offline'
            )
        )
        SELECT CASE
            WHEN NOT EXISTS (SELECT 1 FROM matched) THEN 'changed'
            WHEN EXISTS (SELECT 1 FROM matched WHERE is_reserve) THEN 'reserve'
            WHEN EXISTS (SELECT 1 FROM owners WHERE status IS DISTINCT FROM 'Offline') THEN 'online'
            WHEN (SELECT count(*) FROM removed) = 1 THEN 'deleted'
            ELSE 'changed'
        END;
        COMMIT;
    """, quiet=True)
    status = result.strip()
    if status == "reserve":
        raise ValueError("Reserve items cannot be deleted directly. Use guarded Recover Reserve instead.")
    if status == "online":
        raise ValueError("Log out of the game before deleting saved inventory items.")
    if status != "deleted":
        raise ValueError("Item quantity changed or the item no longer exists. Refresh and try again.")
    return {"ok": True, "message": f"Deleted item {item}."}


def grant_request(request):
    fields = {"pawn", "template", "quantity", "quality", "stats", "stackMax", "volumes", "augmented", "overflow"}
    if not isinstance(request, dict) or request.keys() != fields:
        raise ValueError("Choose a character, item, and quantity.")
    pawn, template, quantity, quality, stack_max = (request[k] for k in ("pawn", "template", "quantity", "quality", "stackMax"))
    if (type(pawn) is not int or not 0 < pawn < 2**63
            or not isinstance(template, str) or not template.strip() or template.strip().isdigit()
            or "\0" in template or len(template.encode("utf-8")) > 256
            or type(quantity) is not int or not 0 < quantity < 2**31
            or type(quality) is not int or not 0 <= quality <= 5
            or type(stack_max) is not int or not 0 <= stack_max < 2**31
            or not isinstance(request["stats"], dict)
            or type(request["augmented"]) is not bool or type(request["overflow"]) is not bool):
        raise ValueError("Choose a valid character, item, quantity, and grade.")
    if request["augmented"] and quantity != 1:
        raise ValueError("Pre-augmented grants require a quantity of 1.")
    volumes = request["volumes"]
    if (not isinstance(volumes, dict) or len(volumes) > 10000
            or any(len(key) > 256 or type(value) not in (int, float) or not 0 <= value <= 2**31
                   or not math.isfinite(value) for key, value in volumes.items())):
        raise ValueError("The item catalog contains invalid volume data.")


def capacity_sql(request):
    # Encode the catalog and saved stats as data, never as SQL identifiers or expressions.
    data = base64.b64encode(json.dumps(request).encode("utf-8")).decode("ascii")
    return f"""
        WITH input AS MATERIALIZED (
            SELECT convert_from(decode('{data}', 'base64'), 'UTF8')::jsonb AS settings
        ), requested AS MATERIALIZED (
            SELECT (settings->>'pawn')::bigint AS pawn, settings->>'template' AS template,
                   (settings->>'quantity')::bigint AS quantity, (settings->>'quality')::bigint AS quality,
                   settings->'stats' AS stats, settings->'volumes' AS volumes,
                   (settings->>'augmented')::boolean AS augmented,
                   CASE WHEN (settings->>'augmented')::boolean THEN 1
                        ELSE COALESCE(NULLIF((settings->>'stackMax')::bigint, 0), NULLIF((
                            SELECT max(stack_size) FROM dune.items
                            WHERE template_id = settings->>'template' AND quality_level = (settings->>'quality')::bigint
                        ), 0), 1) END AS stack_max,
                   COALESCE((settings->'volumes'->>lower(settings->>'template'))::float8, (
                       SELECT max(volume_override) FROM dune.items WHERE template_id = settings->>'template'
                   ), 0) AS unit_volume
            FROM input
        ), inventory AS MATERIALIZED (
            SELECT inv.id, coalesce(inv.max_item_count, 0) AS max_count, coalesce(inv.max_item_volume, 0) AS max_volume
            FROM dune.inventories inv JOIN requested r ON inv.actor_id=r.pawn
            WHERE inv.inventory_type=0 ORDER BY inv.id LIMIT 1 INVENTORY_LOCK
        ), existing AS MATERIALIZED (
            SELECT i.id, r.stack_max-i.stack_size AS room,
                   COALESCE(sum(r.stack_max-i.stack_size) OVER (ORDER BY i.position_index,i.id
                       ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING),0) AS prior_room
            FROM dune.items i JOIN inventory inv ON inv.id=i.inventory_id CROSS JOIN requested r
            WHERE i.template_id=r.template AND COALESCE(i.quality_level,0)=r.quality AND NOT r.augmented
              AND i.stack_size BETWEEN 0 AND r.stack_max-1
              AND NOT (COALESCE(i.stats,'{{}}'::jsonb) ? 'FAugmentedItemStats')
        ), allocation AS MATERIALIZED (
            SELECT e.id, least(e.room,greatest(0,r.quantity-e.prior_room))::bigint AS added
            FROM existing e CROSS JOIN requested r
        ), used AS MATERIALIZED (
            SELECT inv.id, inv.max_count, inv.max_volume, count(i.id) AS used_slots,
                   COALESCE(max(i.position_index),-1)::bigint AS last_pos,
                   COALESCE(sum(i.stack_size * CASE WHEN i.volume_override>0 THEN i.volume_override
                                ELSE COALESCE((r.volumes->>lower(i.template_id))::float8, 0) END),0) AS used_volume
            FROM inventory inv CROSS JOIN requested r LEFT JOIN dune.items i ON i.inventory_id=inv.id
            GROUP BY inv.id,inv.max_count,inv.max_volume
        ), needed AS MATERIALIZED (
            SELECT u.*, greatest(0,r.quantity-(SELECT COALESCE(sum(added),0) FROM allocation))::bigint AS remaining,
                   r.stack_max, r.unit_volume, r.quantity
            FROM used u CROSS JOIN requested r
        ), capacity AS MATERIALIZED (
            SELECT n.*, (n.remaining+n.stack_max-1)/n.stack_max AS new_stacks,
                   (n.max_volume<=0 OR n.unit_volume<=0 OR n.used_volume+n.quantity*n.unit_volume<=n.max_volume) AS volume_ok,
                   (n.max_count<=0 OR n.used_slots+(n.remaining+n.stack_max-1)/n.stack_max<=n.max_count) AS slots_ok
            FROM needed n
        )
    """


def check_capacity(receipt):
    if not receipt:
        raise ValueError("No backpack inventory found for that player.")
    if not receipt["volume_ok"]:
        raise ValueError("The grant would exceed the backpack's volume limit.")
    if not receipt["slots_ok"]:
        raise ValueError("The backpack does not have enough free slots for this grant.")


def grant_target(database, pawn):
    player = world.player_rows(database, f"""
        SELECT json_build_object('status', ps.online_status, 'fls', a."user", 'account', ps.account_id)
        FROM dune.player_state ps LEFT JOIN dune.accounts a ON a.id=ps.account_id
        WHERE ps.player_pawn_id={pawn} LIMIT 1;
    """)
    if not player or player["status"] not in ("Online", "Offline"):
        raise ValueError("The character's online status could not be verified.")
    return player


def give_many(database, broker, request):
    fields = {"pawn", "items", "volumes", "overflow"}
    if (not isinstance(request, dict) or request.keys() not in (fields, fields | {"onlineAccount"})
            or not isinstance(request["items"], list) or not request["items"]):
        raise ValueError("Choose a character and at least one item.")
    account = request.get("onlineAccount")
    if "onlineAccount" in request and (type(account) is not int or not 0 < account < 2**63):
        raise ValueError("Choose a valid account for online token delivery.")
    common = {key: request[key] for key in ("pawn", "volumes", "overflow")}
    entries = []
    for item in request["items"]:
        if not isinstance(item, dict) or item.keys() & common.keys():
            raise ValueError("A package entry contains invalid fields.")
        entry = item | common
        grant_request(entry)
        entries.append(entry)
    target = grant_target(database, request["pawn"])
    status = target["status"]
    if account is not None and (target["account"] != account or status != "Online"):
        raise ValueError("The matching character must be online for token delivery.")
    if status == "Online" and any(entry["quality"] or entry["augmented"] for entry in entries):
        raise ValueError("Ask the character to log out before giving graded or pre-augmented items. No package items were sent.")
    results = []
    if status == "Online" and request["overflow"]:
        if not target["fls"]:
            raise ValueError("The online character has no verified Funcom account ID.")
        # Pace unlock tokens and revalidate the recipient between smaller batches.
        size, spacing = (25, 200) if account is not None else (100, 0)
        for offset in range(0, len(entries), size):
            pending = entries[offset:offset + size]
            try:
                if grant_target(database, request["pawn"]) != target:
                    raise ValueError("The character changed during package delivery.")
                accepted = game_broadcast.send_item_batch(broker, target["fls"], pending, spacing_ms=spacing)
            except ValueError as exc:
                results.extend({"ok": False, "error": str(exc)} for _ in entries[offset:])
                break
            results.extend({"ok": True, "path": "rmq", "message": "Accepted in live item batch."} if sent
                           else {"ok": False, "error": "The game broker did not accept the item."}
                           for sent in accepted)
    else:
        for entry in entries:
            if account is not None and results:
                time.sleep(0.2)
            try:
                results.append(give(database, broker, entry, expected_status=status, expected_account=account))
            except ValueError as exc:
                results.append({"ok": False, "error": str(exc)})
    total = len(results)
    failures = sum(not result["ok"] for result in results)
    action = "Submitted" if status == "Online" else "Gave"
    message = f"{action} {total} item template(s)." if not failures else (
        f"{action} {total - failures}/{total} item templates. {failures} failed. "
        f"{next(result['error'] for result in results if not result['ok'])}")
    return {"ok": failures < total, "message": message, "results": results, "failures": failures, "total": total}


def give(database, broker, request, expected_status=None, expected_account=None):
    grant_request(request)
    player = grant_target(database, request["pawn"])
    if expected_status and player["status"] != expected_status:
        raise ValueError("The character changed online status during delivery.")
    if expected_account is not None and player["account"] != expected_account:
        raise ValueError("The character account changed during delivery.")
    sql = capacity_sql(request)
    template, quantity, quality = (request[field] for field in ("template", "quantity", "quality"))
    if player["status"] == "Online":
        if quality or request["augmented"]:
            raise ValueError("Ask the character to log out before giving graded or pre-augmented items.")
        if not player["fls"]:
            raise ValueError("The online character has no verified Funcom account ID.")
        if not request["overflow"]:
            check_capacity(world.player_rows(database, sql.replace("INVENTORY_LOCK", "") +
                                            "SELECT to_jsonb(capacity) FROM capacity;"))
        game_broadcast.send_server_command(broker, {
            "ServerCommand": "AddItemToInventory", "PlayerId": player["fls"], "ItemName": template,
            "Quantity": quantity, "Durability": 1.0,
        })
        return {"ok": True, "path": "rmq", "message": f"Sent {quantity} × {template} to the online character."}

    result = world.psql(database, "BEGIN; SET LOCAL statement_timeout = '12s';\n" +
        sql.replace("INVENTORY_LOCK", "FOR UPDATE OF inv") + """
        , allowed AS MATERIALIZED (
            SELECT c.* FROM capacity c CROSS JOIN requested r WHERE c.volume_ok AND c.slots_ok
            AND EXISTS (SELECT 1 FROM dune.player_state ps WHERE ps.player_pawn_id=r.pawn
                        AND ps.online_status::text='Offline' FOR UPDATE)
        ), updated AS (
            UPDATE dune.items i SET stack_size=i.stack_size+a.added
            FROM allocation a,allowed WHERE i.id=a.id AND a.added>0 RETURNING i.id,i.stats
        ), inserted AS (
            INSERT INTO dune.items (inventory_id,stack_size,position_index,template_id,quality_level,acquisition_time,stats)
            SELECT a.id, least(r.stack_max,a.remaining-(n-1)*r.stack_max),
                   a.last_pos+n,r.template,r.quality,extract(epoch FROM now())::bigint,r.stats
            FROM allowed a CROSS JOIN requested r CROSS JOIN LATERAL generate_series(1::bigint,a.new_stacks) AS n
            RETURNING id,stats
        ), chosen AS (SELECT * FROM updated UNION ALL SELECT * FROM inserted)
        SELECT json_build_object('volume_ok', c.volume_ok, 'slots_ok', c.slots_ok,
            'item_id', (SELECT min(id) FROM chosen), 'stats_match', (SELECT bool_and(stats=r.stats) FROM chosen))
        FROM capacity c CROSS JOIN requested r;
        COMMIT;
    """, quiet=True)
    receipt = json.loads(result) if result else None
    check_capacity(receipt)
    if not receipt["item_id"]:
        raise ValueError("The character went online or the inventory changed before the grant.")
    if request["augmented"] and not receipt["stats_match"]:
        raise ValueError("The granted item's augments could not be verified.")
    return {"ok": True, "path": "sql", "item_id": receipt["item_id"],
            "message": f"Gave {quantity} × {template} (grade {quality}). Available after the next login."}
