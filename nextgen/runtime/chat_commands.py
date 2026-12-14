"""Operate the bounded chat-command queue and selected online character."""
import base64
import binascii
import math
import re

import game_broadcast
import world


_QUEUE = """
QName = rabbit_misc:r(<<"/">>, queue, <<"dst.nextgen.chat.commands">>),
"""


def queue(broker, request):
    import fcntl

    if not isinstance(request, dict) or request.keys() != {"action"} or request["action"] not in ("enable", "disable", "poll"):
        raise ValueError("Choose a chat queue operation.")
    action = request["action"]
    enabled = world.PRIVATE / "chat-commands.enabled"
    with (world.PRIVATE / "chat-commands.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another chat queue operation is running.") from None
        if action == "enable":
            enabled.touch(mode=0o600)
        elif action == "disable":
            enabled.unlink(missing_ok=True)
        elif not enabled.is_file():
            return {"ok": True, "messages": []}
        return broker_queue(broker, action)


def broker_queue(broker, action):
    current = world.owned("container", broker)
    if not current or not current["State"]["Running"]:
        if action == "disable":
            return {"ok": True, "messages": []}
        raise ValueError("Start the battlegroup before listening for chat commands.")
    if action == "disable":
        operation = """
case rabbit_amqqueue:lookup(QName) of
  {ok, Q} -> rabbit_amqqueue:delete(Q, false, false, <<"dst">>);
  _ -> ok
end,
"""
    else:
        operation = """
Args = [{<<"x-max-length">>, long, 500}, {<<"x-message-ttl">>, long, 300000},
        {<<"x-overflow">>, longstr, <<"drop-head">>}],
rabbit_amqqueue:declare(QName, false, false, Args, none, <<"dst">>),
XName = rabbit_misc:r(<<"/">>, exchange, <<"chat.intercept">>),
ok = rabbit_binding:add({binding, XName, <<"#">>, QName, []}, <<"dst">>),
"""
    if action == "poll":
        operation += """
{ok, Q} = rabbit_amqqueue:lookup(QName),
F = fun(Loop, N) ->
  case N of
    0 -> ok;
    _ ->
      case rabbit_amqqueue:basic_get(Q, true, 0, <<"dst">>, rabbit_queue_type:init()) of
        {ok, _C, {_QN, _QP, _MI, _RD, Msg}, _S} ->
          Content = mc:protocol_state(Msg),
          Body = iolist_to_binary(lists:reverse(element(6, Content))),
          case byte_size(Body) =< 16384 of
            true -> io:format("MSG:~s~n", [base64:encode(Body)]);
            false -> ok
          end,
          Loop(Loop, N - 1);
        _ -> ok
      end
  end
end,
F(F, 25),
"""
    erlang = _QUEUE + operation + "{ok,dst_chat_queue}."
    output = world.podman("exec", "--user", "100:101", broker, "/opt/rabbitmq/sbin/rabbitmqctl",
                         "eval", erlang, capture=True, check=False, timeout=12)
    if output.returncode or "{ok,dst_chat_queue}" not in "".join(output.stdout.split()):
        raise ValueError("The selected game's chat queue did not respond.")
    messages = []
    for line in output.stdout.splitlines():
        if line.startswith("MSG:"):
            try:
                messages.append(base64.b64decode(line[4:], validate=True).decode("utf-8"))
            except (UnicodeError, binascii.Error):
                continue
    return {"ok": True, "messages": messages}


def online_admin_target(database, pawn, fls):
    if (type(pawn) is not int or not 0 <= pawn < 2**63 or not isinstance(fls, str)
            or "\0" in fls or len(fls.encode()) > 256 or (not pawn and not fls)):
        raise ValueError("Choose an exact online character.")
    conditions = ["ps.online_status::text='Online'"]
    if pawn:
        conditions.append(f"ps.player_pawn_id={pawn}::bigint")
    if fls:
        encoded = base64.b64encode(fls.encode()).decode("ascii")
        conditions.append(f'''a."user"=convert_from(decode('{encoded}','base64'),'UTF8')''')
    target = world.player_rows(database, f'''
        SELECT COALESCE(json_agg(player), '[]'::json) FROM (
            SELECT a."user" AS fls, ps.player_pawn_id AS pawn, ps.character_name AS name
            FROM dune.player_state ps JOIN dune.accounts a ON a.id=ps.account_id
            WHERE {" AND ".join(conditions)}
            LIMIT 2
        ) player;
    ''')
    if not isinstance(target, list) or len(target) != 1 or not target[0].get("fls"):
        raise ValueError("The selected character must be online in this battlegroup.")
    return target[0]


def spawn_vehicle(database, broker, request, expected):
    vehicle, template, faction = (request[key] for key in ("vehicle", "template", "faction"))
    coordinates = [request[key] for key in ("x", "y", "z", "rotation")]
    partition, scope = request["partition"], request["scope"]
    if (not isinstance(vehicle, str) or vehicle not in ("Sandbike", "Buggy", "Sandcrawler",
            "Tank", "TreadWheel", "ContainerVehicle", "OrnithopterLight", "OrnithopterMedium", "OrnithopterTransport")
            or (vehicle == "Tank" and (partition != 1 or template not in ("T6_CombatDart", "T6_CombatFire")))
            or any(not isinstance(value, str) or (value and not re.fullmatch(r"[A-Za-z0-9_ -]{1,96}", value))
                   for value in (template, faction))
            or any(type(value) not in (int, float) or not -1e9 <= value <= 1e9 for value in coordinates)
            or type(partition) is not int or not 0 < partition < 2**63
            or not isinstance(scope, str) or not re.fullmatch(r"[a-f0-9]{64}", scope)
            or not isinstance(expected, str) or not re.fullmatch(r"sh-[a-f0-9]+-[a-z]{6}", expected)):
        raise ValueError("Choose a supported vehicle, live map and spawn location.")
    target = online_admin_target(database, request["pawn"], request["fls"])
    live = world.psql(database, f"""
        SELECT EXISTS (SELECT FROM dune.actors a JOIN dune.player_state ps ON ps.player_pawn_id=a.id
                      WHERE a.id={int(target["pawn"])}::bigint AND a.partition_id={partition}::bigint
                        AND ps.online_status::text='Online')
            AND encode(sha256(convert_to('nextgen|{expected}|' || system_identifier::text
                        || '|' || d.oid::text, 'UTF8')), 'hex')='{scope}'
        FROM pg_control_system() CROSS JOIN pg_database d WHERE d.datname=current_database();
    """, user="postgres")
    if live != "t":
        raise ValueError("The selected player's map or database changed. Review the vehicle grant again.")
    command = {"ServerCommand": "SpawnVehicleAt", "PlayerId": target["fls"], "ClassName": vehicle,
               "X": coordinates[0], "Y": coordinates[1], "Z": coordinates[2], "Persistent": 1.0}
    if coordinates[3]:
        command["Rotation"] = coordinates[3]
    if template:
        command["TemplateName"] = template
    if faction:
        command["Faction"] = faction
    game_broadcast.send_server_command(broker, command)
    return {"ok": True, "path": "rmq"}


def admin_player_action(database, broker, request, expected=None):
    fields = {"action", "pawn", "fls"}
    if not isinstance(request, dict) or not fields <= request.keys():
        raise ValueError("Choose a supported online player action.")
    action = request["action"]
    if action == "spawn-vehicle" and request.keys() == fields | {
            "vehicle", "template", "faction", "partition", "scope", "x", "y", "z", "rotation"}:
        return spawn_vehicle(database, broker, request, expected)
    if action == "whisper" and request.keys() == fields | {"body", "sender", "impersonatedFls"}:
        body, sender, impersonated = (request[key] for key in ("body", "sender", "impersonatedFls"))
        if (not isinstance(body, str) or not body.strip() or len(body) > 4096
                or not isinstance(sender, str) or len(sender) > 128
                or not isinstance(impersonated, str) or len(impersonated) > 128
                or any("\0" in text for text in (body, sender, impersonated))):
            raise ValueError("Enter a valid whisper message and sender name.")
        target = online_admin_target(database, request["pawn"], request["fls"])
        if impersonated:
            impersonated = online_admin_target(database, 0, impersonated)["fls"]
        game_broadcast.send_whisper(broker, target, body, sender, impersonated)
        return {"ok": True, "message": "The game broker accepted the whisper. Check the recipient's Whispers tab for delivery."}
    if action == "fill-water" and request.keys() == fields | {"amount"}:
        amount = request["amount"]
        if type(amount) is not int or not 0 < amount < 2**31:
            raise ValueError("Choose a positive water amount.")
        command = {"ServerCommand": "UpdateAllWaterFillables", "WaterAmount": amount}
    elif action == "set-skill-points" and request.keys() == fields | {"points"}:
        points = request["points"]
        if type(points) is not int or not 0 <= points < 2**31:
            raise ValueError("Choose a valid skill point total.")
        command = {"ServerCommand": "SkillsSetUnspentSkillPoints", "SkillPoints": points}
    elif action == "set-skill-module" and request.keys() == fields | {"module", "level"}:
        module, level = request["module"], request["level"]
        if (not isinstance(module, str) or not re.fullmatch(r"[A-Za-z0-9_.-]{1,256}", module)
                or type(level) is not int or not 0 <= level < 2**31):
            raise ValueError("Choose a supported module and level.")
        command = {"ServerCommand": "SkillsSetModuleLevel", "Module": module, "Level": level}
    elif action == "cheat-script" and request.keys() == fields | {"script"}:
        script = request["script"]
        if not isinstance(script, str) or not re.fullmatch(r"[A-Za-z0-9_./-]{1,256}", script):
            raise ValueError("Choose a supported game script name.")
        command = {"ServerCommand": "CheatScript", "ScriptName": script}
    elif action == "clean-inventory" and request.keys() == fields:
        command = {"ServerCommand": "CleanPlayerInventory"}
    elif action == "reset-progression" and request.keys() == fields:
        command = {"ServerCommand": "ResetProgression"}
    else:
        raise ValueError("Choose a supported online player action.")

    target = online_admin_target(database, request["pawn"], request["fls"])
    if action == "clean-inventory":
        # Match the Windows Reserve preview's exact inventory/component pair.
        count = world.player_rows(database, f"""
            SELECT to_json(COUNT(i.id))
            FROM dune.inventories inv
            JOIN dune.actor_inventories ai ON ai.inventory_id=inv.id AND ai.component_name_hash=-689927216
            LEFT JOIN dune.items i ON i.inventory_id=inv.id
            WHERE inv.actor_id={int(target['pawn'])}::bigint AND inv.inventory_type=33;
        """)
        if type(count) is not int or count < 0:
            raise ValueError("Reserve inventory could not be checked.")
        if count:
            raise ValueError("Clean Inventory is blocked while Reserve contains items. Use Recover Reserve first.")
    command["PlayerId"] = target["fls"]
    game_broadcast.send_server_command(broker, command)
    return {"ok": True, "message": "Command queued for the selected online character.", "path": "rmq"}


def award_xp(database, broker, request):
    if not isinstance(request, dict) or request.keys() != {"pawn", "amount", "category"}:
        raise ValueError("Choose a character, XP amount and category.")
    pawn, amount, category = request["pawn"], request["amount"], request["category"]
    if (type(pawn) is not int or not 0 < pawn < 2**63 or type(amount) is not int
            or not 0 < amount < 2**31 or category not in ("Combat", "Exploration", "Science")):
        raise ValueError("Live XP awards require a positive amount and a supported category.")
    target = online_admin_target(database, pawn, "")
    game_broadcast.send_server_command(broker, {"ServerCommand": "AwardXP", "PlayerId": target["fls"],
                                               "Category": category, "Experience": amount})
    return {"ok": True, "message": "XP award queued for the selected online character.",
            "path": "rmq", "category": category}


def player_command(database, broker, request):
    if not isinstance(request, dict) or not {"action", "funcom"} <= request.keys():
        raise ValueError("Choose a chat command and verify the sender.")
    action, funcom = request["action"], request["funcom"]
    if not isinstance(funcom, str) or not funcom or "\0" in funcom or len(funcom.encode()) > 256:
        raise ValueError("The command sender could not be verified.")
    if action == "give" and request.keys() == {"action", "funcom", "template", "quantity"}:
        template, quantity = request["template"], request["quantity"]
        if not isinstance(template, str) or not re.fullmatch(r"[A-Za-z0-9_./-]{1,256}", template) or type(quantity) is not int or not 1 <= quantity <= 100000:
            raise ValueError("Choose a game item and valid quantity.")
        command = {"ServerCommand": "AddItemToInventory", "ItemName": template, "Quantity": quantity, "Durability": 1.0}
    elif action == "water" and request.keys() == {"action", "funcom"}:
        command = {"ServerCommand": "UpdateAllWaterFillables", "WaterAmount": 1000000}
    elif action == "teleport" and request.keys() == {"action", "funcom", "map", "partition", "dimension", "x", "y", "z"}:
        if (not isinstance(request["map"], str) or not re.fullmatch(r"[A-Za-z0-9_]{1,128}", request["map"])
                or type(request["partition"]) is not int or not 0 < request["partition"] < 2**63
                or type(request["dimension"]) is not int or not 0 <= request["dimension"] < 2**31
                or any(type(request[axis]) not in (int, float) or not -1e12 < request[axis] < 1e12
                       or not math.isfinite(request[axis]) for axis in ("x", "y", "z"))):
            raise ValueError("The destination or current map is invalid.")
        command = {"ServerCommand": "TeleportTo", **{axis.upper(): request[axis] for axis in ("x", "y", "z")}}
    else:
        raise ValueError("Choose a supported chat command.")

    account = base64.b64encode(funcom.encode()).decode("ascii")
    players = world.player_rows(database, f"""
        SELECT COALESCE(json_agg(player), '[]'::json) FROM (
            SELECT a."user" AS fls, pawn.map, pawn.partition_id AS partition, pawn.dimension_index AS dimension
            FROM dune.player_state ps JOIN dune.accounts a ON a.id=ps.account_id
            JOIN dune.actors pawn ON pawn.id=ps.player_pawn_id
            WHERE ps.online_status::text='Online'
              AND lower(a.funcom_id)=lower(convert_from(decode('{account}','base64'),'UTF8'))
            LIMIT 2
        ) player;
    """)
    if len(players) != 1 or not players[0].get("fls"):
        raise ValueError("The command sender must be online in the selected battlegroup.")
    if action == "teleport" and any(players[0][field] != request[field] for field in ("map", "partition", "dimension")):
        raise ValueError("The character changed maps. Travel to the destination map and retry.")
    command["PlayerId"] = players[0]["fls"]
    game_broadcast.send_server_command(broker, command)
    return {"ok": True, "message": "Command queued for the online character."}
