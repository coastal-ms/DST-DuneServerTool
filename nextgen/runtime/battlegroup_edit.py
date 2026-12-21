"""Guided editing of the paired NextGen battlegroup in the guest terminal."""
import curses
from math import floor
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from director_vi import WORLD_ID, control
from game_plan import memory_bytes
from map_memory import GIB, MAX_LIMIT, MIB
from sietches import MAX_SIETCHES
from world_template import REGIONS


def draw(screen, y, text, attrs=0):
    height, width = screen.getmaxyx()
    if 0 <= y < height:
        screen.addnstr(y, 0, text, width - 1, attrs)


def prompt(screen, title, detail):
    value = ""
    while True:
        screen.erase()
        draw(screen, 0, title, curses.A_BOLD)
        draw(screen, 2, detail)
        draw(screen, 4, "> " + value, curses.A_REVERSE)
        draw(screen, 6, "Enter to accept, Esc to cancel")
        screen.refresh()
        key = screen.get_wch()
        if key in ("\n", "\r", curses.KEY_ENTER):
            return value.strip()
        if key == "\x1b":
            return None
        if key in (curses.KEY_BACKSPACE, "\x7f", "\b"):
            value = value[:-1]
        elif isinstance(key, str) and key.isprintable() and len(value) < 256:
            value += key


def select(screen, title, rows):
    selected, query = 0, ""
    while True:
        matches = [row for row in rows if query.casefold() in f"{row[1]} {row[2]}".casefold()]
        selected = min(selected, max(0, len(matches) - 1))
        height, _ = screen.getmaxyx()
        page = max(1, (height - 5) // 2)
        first = (selected // page) * page
        screen.erase()
        draw(screen, 0, title, curses.A_BOLD)
        draw(screen, 1, f"{len(matches)} options" + (f" matching '{query}'" if query else ""))
        for index, (_, label, detail) in enumerate(matches[first:first + page], first):
            y = 3 + 2 * (index - first)
            draw(screen, y, label, curses.A_REVERSE if index == selected else curses.A_BOLD)
            draw(screen, y + 1, "  " + detail)
        draw(screen, height - 1, "↑/↓ move  Enter select  / filter  q back")
        screen.refresh()
        key = screen.get_wch()
        if key in ("q", "\x1b"):
            return None
        if key in ("\n", "\r", curses.KEY_ENTER) and matches:
            return matches[selected][0]
        if key in (curses.KEY_UP, "k"):
            selected = max(0, selected - 1)
        elif key in (curses.KEY_DOWN, "j"):
            selected = min(max(0, len(matches) - 1), selected + 1)
        elif key == "/":
            requested = prompt(screen, "Filter options", "Enter a map name or setting. A blank filter shows every option.")
            if requested is not None:
                query, selected = requested, 0


def tell(screen, text):
    screen.erase()
    draw(screen, 0, text)
    draw(screen, 2, "Press a key to return to settings.")
    screen.refresh()
    screen.get_wch()


def general(screen, world_id, status, context):
    choice = select(screen, "General Battlegroup Settings", [
        ("name", "Server name", status["name"]),
        ("access", "Advertised player address", context["publicAddress"] or "Private"),
        ("region", "Region", context["region"]),
    ])
    if choice == "region":
        region = select(screen, "Region (saving can restart the battlegroup)", [
            (value, value, "Current region" if value == context["region"] else "") for value in REGIONS
        ])
        if region and region != context["region"]:
            result = control("player-access-save", world_id, {"region": region}, timeout=660)
            tell(screen, "Region saved." + (" The battlegroup is starting." if result.get("restarted") else ""))
    elif choice == "name":
        value = prompt(screen, "Server name", "Enter a new name. Saving can restart the battlegroup.")
        if value:
            result = control("server-rename", world_id, {"name": value}, timeout=660)
            tell(screen, result["message"])
    elif choice == "access":
        value = prompt(screen, "Advertised player address", "Enter a public IPv4 address or type private. Saving can restart the battlegroup.")
        if value:
            result = control("player-access-save", world_id,
                             {"publicAddress": "" if value.lower() == "private" else value}, timeout=660)
            tell(screen, "Player access saved." + (" The battlegroup is starting." if result.get("restarted") else ""))


def director(screen, world_id, settings):
    policies = {item["value"]: item["label"] for item in settings["policies"]}
    fields = [
        (field, field["label"], policies.get(settings["values"][field["key"]], settings["values"][field["key"]])
         if field["kind"] == "policy" else settings["values"][field["key"]])
        for field in settings["fields"]
    ]
    field = select(screen, "Director Settings", fields)
    if field is None:
        return
    key, kind = field["key"], field["kind"]
    if kind == "policy":
        value = select(screen, field["label"], [(value, label, "") for value, label in policies.items()])
    elif kind == "boolean":
        value = select(screen, field["label"], [("true", "Enabled", ""), ("false", "Disabled", "")])
    else:
        value = prompt(screen, field["label"], f"Current: {settings['values'][key]}. Enter the new value in seconds.")
    if value:
        result = control("director-settings-save", world_id, {"revision": settings["revision"], "changes": {key: value}})
        tell(screen, "Director settings saved." + (" Apply at the next battlegroup start." if result["restartRequired"] else ""))


def sietch_count(screen, world_id):
    settings = control("sietches-read", world_id)
    value = prompt(screen, "Hagga server count", f"Current: {settings['sietchCount']}. Enter 1–{MAX_SIETCHES}. Saving restarts the battlegroup.")
    if not value:
        return
    count = int(value)
    if not 1 <= count <= MAX_SIETCHES:
        raise ValueError(f"Choose a count from 1 to {MAX_SIETCHES}.")
    if count == settings["sietchCount"]:
        return
    apply_names = settings["named"] and count > 1
    names = []
    if apply_names:
        names = [row.get("name") or "" for row in settings["sietches"][:count]]
        while len(names) < count:
            name = prompt(screen, f"Name for Hagga sietch {len(names) + 1}", "Enter the display name for the new sietch.")
            if not name:
                return
            names.append(name)
    result = control("sietches-save", world_id, {"count": count, "names": names, "applyNames": apply_names}, timeout=660)
    tell(screen, result["message"])


def map_settings(screen, world_id, entry):
    name = entry["map"]
    memory = ram_limit_gib(entry)
    rows = [("memory", "RAM limit", memory)]
    if name == "Survival_1":
        rows.append(("count", "Hagga server count", str(len(entry["partitions"]))))
    elif name != "Overmap":
        for partition in entry["partitions"]:
            rows.append((partition, f"Startup for partition {partition}",
                         "Keep Warm" if partition in entry["keepWarm"] else "On Demand"))
    choice = select(screen, name, rows)
    if choice == "memory":
        value = prompt(screen, f"{name} RAM limit", f"Current: {memory}. Enter GiB (0.5–{MAX_LIMIT // GIB}) or type default.")
        if value:
            limit = None
            if value.lower() != "default":
                try:
                    gib = float(value)
                except ValueError:
                    gib = 0
                if not 0.5 <= gib <= MAX_LIMIT / GIB:
                    raise ValueError(f"Enter a RAM limit from 0.5 to {MAX_LIMIT // GIB} GiB or type default.")
                limit = floor(gib * (GIB // MIB) + 0.5)
            control("map-memory-save", world_id, {"map": name, "limitMiB": limit})
            tell(screen, "RAM limit saved. It applies the next time the map starts.")
    elif choice == "count":
        sietch_count(screen, world_id)
    elif isinstance(choice, int):
        enabled = select(screen, f"{name} startup", [
            (True, "Keep Warm", "Start the map and keep it running."),
            (False, "On Demand", "Allow the map to start on demand. DST may stop an empty map when saving."),
        ])
        if enabled is not None and enabled != (choice in entry["keepWarm"]):
            control("map-warm", world_id, {"enabled": enabled}, partition=choice, timeout=240)
            tell(screen, "Map startup saved.")


def ram_limit_gib(entry):
    memory = entry["resources"]["limits"]["memory"]
    return f"{memory_bytes(memory) / GIB:g} GiB"


def run(screen, world_id):
    try:
        curses.curs_set(0)
    except curses.error:
        pass
    while True:
        settings = control("director-settings-read", world_id)
        context = settings["context"]
        status = control("status", world_id)
        running = {row["partition"] for row in status["maps"] if row["state"] == "running"}
        rows = [
            ("general", "General Battlegroup Settings", f"{status['name']} · {context['region']}"),
            ("director", "Director Settings", "Incoming and outgoing character transfer rules"),
        ]
        for entry in context["serverSets"]:
            partitions = set(entry["partitions"])
            rows.append((entry, entry["map"],
                         f"Active: {len(partitions & running)} / {len(partitions)} · RAM: {ram_limit_gib(entry)}"))
        choice = select(screen, "Edit Battlegroup", rows)
        if choice is None:
            return
        try:
            if choice == "general":
                general(screen, world_id, status, context)
            elif choice == "director":
                director(screen, world_id, settings)
            else:
                map_settings(screen, world_id, choice)
        except (ValueError, OSError, subprocess.SubprocessError) as error:
            tell(screen, str(error))


if __name__ == "__main__":
    try:
        curses.wrapper(run, WORLD_ID.read_text(encoding="ascii").strip())
    except (ValueError, OSError, subprocess.SubprocessError, curses.error) as error:
        print(error)
        input("Press Enter to close. ")
