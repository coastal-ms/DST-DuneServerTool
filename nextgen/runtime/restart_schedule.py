"""Schedule guest restarts and their in-game notice in the Windows timezone."""
from datetime import datetime
from http.client import HTTPException, HTTPSConnection
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import urlsplit
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

import world
import update_status
from user_ini import atomic_write
from world_backup import systemctl

UNIT_ROOT = Path("/etc/systemd/system")
UNIT_PREFIX = "dst-nextgen-restart"
DISCORD_EVENTS = {
    "notice": ("discordEnabled", "Scheduled restart"),
    "online": ("discordNotifyOnline", "Server online"),
    "offline": ("discordNotifyOffline", "Server offline"),
    "restarting": ("discordNotifyRestarting", "Server restarting"),
    "update": ("discordNotifyUpdate", "Server update available"),
    "failed": ("discordNotifyUpdate", "Scheduled server update failed"),
}
WEBHOOK = re.compile(r"https://(?:(?:canary|ptb)\.)?discord(?:app)?\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+", re.I)
DISCORD_OPTIONS = {key: False for key, _ in DISCORD_EVENTS.values()} | {"discordMentionId": "", "discordWebhookUrl": ""}


def settings():
    path = world.PRIVATE / "restart-schedule.json"
    defaults = {"enabled": False, "time": "04:00", "broadcastLeadMinutes": 5, "timeZone": "UTC",
                "applyFuncomUpdates": False, **DISCORD_OPTIONS}
    if path.is_file():
        return {**defaults, **json.loads(path.read_text(encoding="utf-8"))}
    return defaults


def report():
    result = world.PRIVATE / "restart-result.json"
    outcome = json.loads(result.read_text(encoding="utf-8")) if result.is_file() else {}
    current = settings()
    active = current["enabled"] and systemctl("is-active", "--quiet", f"{UNIT_PREFIX}.timer", check=False).returncode == 0
    webhook = current.pop("discordWebhookUrl")
    return {**current, **outcome, "backend": "nextgen", "automationActive": active,
            "discordWebhookSet": bool(webhook)}


def notify(schedule, event, server, detail, *, sample=False):
    flag, title = DISCORD_EVENTS[event]
    url = schedule.get("discordWebhookUrl", "")
    if not url or not WEBHOOK.fullmatch(url) or not (sample or schedule.get(flag)):
        return False
    target = urlsplit(url)
    mentions = {"parse": []}
    payload = {"embeds": [{"title": f"Test: {title}" if sample else title,
                           "description": f"{server}\n{detail}"}], "allowed_mentions": mentions}
    mention = schedule.get("discordMentionId", "")
    if not sample and re.fullmatch(r"[0-9]{17,20}", mention):
        mentions["roles"] = [mention]
        payload["content"] = f"<@&{mention}>"
    elif not sample and mention in ("everyone", "here"):
        mentions["parse"] = ["everyone"]
        payload["content"] = f"@{mention}"
    connection = HTTPSConnection(target.hostname, timeout=4)
    try:
        connection.request("POST", target.path, json.dumps(payload), {"Content-Type": "application/json"})
        return 200 <= connection.getresponse().status < 300
    except (HTTPException, OSError):
        return False
    finally:
        connection.close()


def test_discord(server):
    schedule = settings()
    if not schedule["discordWebhookUrl"]:
        raise ValueError("Save a Discord webhook URL first.")
    events = [event for event, (flag, _) in DISCORD_EVENTS.items() if schedule[flag]] or ["notice"]
    delivered = sum(notify(schedule, event, server, "Test from Scheduled Restarts.", sample=True) for event in events)
    return {"ok": delivered == len(events),
            "message": f"Discord accepted {delivered} of {len(events)} test messages."}


def notify_update(schedule, server, checked):
    if not schedule.get("discordNotifyUpdate") or not checked.get("updateAvailable"):
        return
    latest = checked.get("latestBuild")
    stamp = world.PRIVATE / "restart-discord-update"
    try:
        if latest and (not stamp.is_file() or stamp.read_text(encoding="utf-8") != str(latest)):
            if notify(schedule, "update", server, f"Funcom server build {latest} is available."):
                atomic_write(stamp, str(latest))
    except OSError:
        pass


def write_result(message):
    now = datetime.now(ZoneInfo(settings()["timeZone"]))
    atomic_write(world.PRIVATE / "restart-result.json", json.dumps({
        "lastRestartDate": now.isoformat(), "lastResult": message,
    }))


def pending_update(schedule):
    if not schedule.get("applyFuncomUpdates"):
        return None
    try:
        checked = update_status.read(force=True)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None  # A failed build check still permits the normal scheduled restart.
    return checked if checked["updateAvailable"] else None


def validate(payload):
    required = {"enabled", "time", "broadcastLeadMinutes", "timeZone"}
    if not isinstance(payload, dict) or not required <= payload.keys() or payload.keys() - required - {"applyFuncomUpdates"} - DISCORD_OPTIONS.keys():
        raise ValueError("Choose a daily restart time and notice lead.")
    enabled, when, lead, zone = (payload[key] for key in ("enabled", "time", "broadcastLeadMinutes", "timeZone"))
    if type(enabled) is not bool or not isinstance(when, str) or not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", when):
        raise ValueError("Use a 24-hour restart time in HH:mm format.")
    if type(lead) is not int or not 0 <= lead <= 60:
        raise ValueError("Choose an in-game notice from zero to sixty minutes before restart.")
    apply_updates = payload.get("applyFuncomUpdates", False)
    if type(apply_updates) is not bool:
        raise ValueError("Choose whether to apply Funcom updates at the scheduled restart.")
    if not isinstance(zone, str) or len(zone) > 80 or not re.fullmatch(r"[A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)*", zone):
        raise ValueError("A valid local timezone is required.")
    try:
        ZoneInfo(zone)
    except ZoneInfoNotFoundError:
        raise ValueError("The guest does not recognize that timezone.") from None
    current = settings()
    options = {key: payload.get(key, current[key]) for key in DISCORD_OPTIONS}
    if any(type(options[key]) is not bool for key, _ in DISCORD_EVENTS.values()):
        raise ValueError("Choose which Discord notifications to send.")
    url = options["discordWebhookUrl"]
    mention = options["discordMentionId"]
    if not isinstance(url, str) or len(url) > 512 or (url and not WEBHOOK.fullmatch(url)):
        raise ValueError("Enter a valid Discord webhook URL.")
    if not isinstance(mention, str) or (mention and not re.fullmatch(r"[0-9]{17,20}|everyone|here", mention)):
        raise ValueError("Enter a Discord role ID, everyone, or here.")
    if not url and any(options[key] for key, _ in DISCORD_EVENTS.values()):
        raise ValueError("Save a Discord webhook URL before enabling notifications.")
    return {**payload, **options, "applyFuncomUpdates": apply_updates}


def save(expected, payload):
    current = validate(payload)
    units = {}
    hour, minute = map(int, current["time"].split(":"))
    calendar = [(UNIT_PREFIX, "restart-tick", hour * 60 + minute)]
    if current["broadcastLeadMinutes"]:
        calendar.append((f"{UNIT_PREFIX}-notice", "restart-notice", (hour * 60 + minute - current["broadcastLeadMinutes"]) % 1440))
    for base, action, mins in calendar:
        h, m = divmod(mins, 60)
        units[base + ".service"] = (
            "[Unit]\nDescription=DST NextGen scheduled battlegroup operation\n"
            "[Service]\nType=oneshot\nKillMode=process\nDelegate=yes\nExecStart=/opt/dst-nextgen-preview/control-root\n"
            f"StandardInput=data\nStandardInputText={action} {expected}\n"
        )
        units[base + ".timer"] = (
            "[Unit]\nDescription=DST NextGen restart schedule\n"
            f"[Timer]\nOnCalendar=*-*-* {h:02d}:{m:02d}:00 {current['timeZone']}\n"
            "[Install]\nWantedBy=timers.target\n"
        )
    timers = (f"{UNIT_PREFIX}.timer", f"{UNIT_PREFIX}-notice.timer")
    unit_names = (*timers, *(name.removesuffix(".timer") + ".service" for name in timers))
    previous = {}
    previously_active = set()
    for name in unit_names:
        path = UNIT_ROOT / name
        previous[name] = path.read_text(encoding="utf-8") if path.is_file() else None
        if name in timers and systemctl("is-active", "--quiet", name, check=False).returncode == 0:
            previously_active.add(name)
    try:
        for timer in timers:
            if previous[timer] is not None:
                systemctl("disable", "--now", timer)
        if current["enabled"]:
            for name, value in units.items():
                atomic_write(UNIT_ROOT / name, value)
            systemctl("daemon-reload")
            for timer in timers:
                if timer in units:
                    systemctl("enable", "--now", timer)
        atomic_write(world.PRIVATE / "restart-schedule.json", json.dumps(current))
    except (OSError, subprocess.SubprocessError):
        for timer in timers:
            systemctl("disable", "--now", timer, check=False)
        for name, value in previous.items():
            path = UNIT_ROOT / name
            if value is None:
                path.unlink(missing_ok=True)
            else:
                atomic_write(path, value)
        systemctl("daemon-reload", check=False)
        for timer in previously_active:
            systemctl("enable", "--now", timer, check=False)
        raise
    return report()
