"""Refresh authorization for one selected world using its saved Funcom token slot."""
import fcntl
import hmac
import json
import subprocess

from user_ini import atomic_write


def status(private):
    receipt = private / "fls-rotation.json"
    if not receipt.is_file():
        return {"phase": "idle", "running": False}
    current = json.loads(receipt.read_text(encoding="utf-8"))
    if current.get("running"):
        with (private / "control.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return current
        return {"phase": "error", "running": False,
                "error": "Token rotation was interrupted. Check the battlegroup status before continuing."}
    return current


def rotate(world, world_id, payload, stop, start, stop_partial):
    if not isinstance(payload, dict) or payload.keys() != {"token"} or not isinstance(payload["token"], str):
        raise ValueError("Paste the regenerated Funcom self-hosting token.")
    private = world.PRIVATE
    token = payload["token"].strip()
    claims = world.token_claims(token)
    profile = private / "setup-profile.json"
    slot = json.loads(profile.read_text(encoding="utf-8"))["tokenIndex"] if profile.is_file() else 1
    if claims["HostId"].lower() != world_id.split("-")[1] or int(claims["TokenIndex"]) != slot:
        raise ValueError("The token belongs to a different Funcom host or token slot.")

    active = private / "funcom-lab-token"
    original = active.read_text(encoding="utf-8").strip()
    receipt = private / "fls-rotation.json"

    def record(phase, **details):
        atomic_write(receipt, json.dumps({"phase": phase, "running": phase == "running", **details}))

    if hmac.compare_digest(token, original):
        message = "This token is already installed on the selected world."
        record("done", message=message)
        return {"ok": True, "running": False, "message": message}

    backup = private / "fls-previous-token"
    atomic_write(backup, original)
    record("running")
    try:
        stop()
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as exc:
        message = str(exc) if isinstance(exc, ValueError) else "The selected battlegroup could not be stopped."
        record("error", error=message)
        raise ValueError(message) from None

    try:
        atomic_write(active, token)
        start()
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
        atomic_write(active, original)
        try:
            stop_partial()
            start()
        except (ValueError, OSError, RuntimeError, subprocess.SubprocessError):
            message = "The previous token was restored. Check the selected battlegroup status before starting again."
        else:
            message = "The new token could not be applied. The previous token was restored and startup was requested."
        record("error", error=message)
        raise ValueError(message) from None

    message = "Token applied to the selected world. Check the in-game server browser after startup."
    record("done", message=message)
    return {"ok": True, "running": False, "message": message}
