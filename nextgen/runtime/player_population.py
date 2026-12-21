"""Reconcile map occupancy without exposing player identities."""
import json
import subprocess


def confirmed_arrivals(heartbeats, running_since, now):
    arrivals = {}
    for partition, beat in heartbeats.items():
        started = running_since.get(partition)
        if (not started or beat["gameReady"] is not True
                or not max(started + 1, now - 20) <= beat["observedAt"] <= now + 5):
            continue
        arrivals[partition] = [
            (entry.get("flsId"), entry.get("actorId"))
            for entry in beat["playerEntries"]
            if isinstance(entry, dict) and entry.get("offline") is False
            and entry.get("inAuthorityTransfer") is False
        ]
    return arrivals


def arrived_in_pawn_map(session, arrivals):
    pawn = session.get("pawnPartition")
    controller = session.get("controllerPartition")
    if (session.get("status") != "Online" or not pawn or not controller
            or pawn == controller or session.get("previousPartition") != controller):
        return False
    for fls, actor in arrivals.get(pawn, ()):
        if isinstance(fls, str) and fls and session.get("fls"):
            if fls.lower() == session["fls"].lower():
                return True
        elif type(actor) is int and actor != 0 and actor == session.get("pawn"):
            return True
    return False


def read(query, partitions, arrivals=None):
    """Read non-offline sessions in a single, bounded database snapshot."""
    try:
        sessions = json.loads(query("""
            SET statement_timeout = '1500ms';
            SELECT COALESCE(json_agg(json_build_object(
                'account', ps.account_id, 'fls', accounts."user",
                'pawn', ps.player_pawn_id, 'controller', ps.player_controller_id,
                'pawnPartition', pawn.partition_id, 'controllerPartition', controller.partition_id,
                'previousPartition', ps.previous_server_partition_id, 'status', ps.online_status::text
            )), '[]'::json)
            FROM dune.player_state ps
            LEFT JOIN dune.accounts accounts ON accounts.id = ps.account_id
            LEFT JOIN dune.actors pawn ON pawn.id = ps.player_pawn_id
            LEFT JOIN dune.actors controller ON controller.id = ps.player_controller_id
            WHERE ps.online_status IS DISTINCT FROM 'Offline';
        """))
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError):
        return None
    if not isinstance(sessions, list):
        return None

    arrivals = arrivals or {}
    online = {}
    aliases = {}
    occupied = set()
    unplaced = False
    for session in sessions:
        if not isinstance(session, dict):
            return None
        locations = [session.get(key) for key in ("pawnPartition", "controllerPartition")]
        locations = [p for p in locations if type(p) is int and p in partitions]
        unplaced |= not locations
        if len(locations) == 2 and arrived_in_pawn_map(session, arrivals):
            # A live, completed arrival on the pawn's map can outlast the
            # database controller reference to the map they just left.
            occupied.add(locations[0])
        else:
            occupied.update(locations)
        previous = session.get("previousPartition")
        if session.get("status") == "LoggingOut" and type(previous) is int and previous in partitions:
            occupied.add(previous)

        fls = session.get("fls")
        actors = [session[key] for key in ("pawn", "controller")
                  if type(session.get(key)) is int and session[key] != 0]
        if isinstance(fls, str) and fls:
            identity = ("fls", fls.lower())
        elif actors:
            identity = ("actor", actors[0])
        elif type(session.get("account")) is int and session["account"] != 0:
            identity = ("account", session["account"])
        else:
            return None
        for actor in actors:
            aliases[actor] = identity
        if session.get("status") == "Online" and locations:
            online.setdefault(locations[0], set()).add(identity)
    return online, aliases, occupied, unplaced


def for_map(partition, heartbeat, population):
    """Return the display count and separate evidence for the stop guard."""
    online, aliases, occupied, unplaced = population if population is not None else ({}, {}, set(), True)
    players = set(online.get(partition, ()))
    unkeyed = 0
    details = {"databaseEmpty": not unplaced and partition not in occupied}
    if heartbeat:
        entries = heartbeat["playerEntries"]
        details.update(gameReady=heartbeat["gameReady"], observedAt=heartbeat["observedAt"],
                       heartbeatEmpty=not entries)
        for player in entries:
            if not isinstance(player, dict):
                unkeyed += 1
                continue
            if player.get("offline") is True and player.get("inAuthorityTransfer") is not True:
                continue
            actor, fls = player.get("actorId"), player.get("flsId")
            identity = ("fls", fls.lower()) if isinstance(fls, str) and fls else None
            if type(actor) is int and actor != 0:
                identity = aliases.get(actor) or identity or ("actor", actor)
            if identity is None:
                unkeyed += 1
            else:
                players.add(identity)
    if players or unkeyed or (heartbeat and population is not None and not unplaced):
        details["players"] = len(players) + unkeyed
    return details
