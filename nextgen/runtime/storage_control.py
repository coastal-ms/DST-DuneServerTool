"""Target-bound adapter for the shared storage expansion helper."""
import hashlib
import re

from world_backup import archive_path, stream_download


def helper():
    import storage
    return storage


def inspect():
    return helper().inspect()


def status():
    return helper().read_latest() or {"phase": "idle"}


def prepare(payload):
    if (not isinstance(payload, dict) or payload.keys() != {"revision", "backup", "backupSha256"}
            or not isinstance(payload["revision"], str)
            or not re.fullmatch(r"[a-f0-9]{64}", payload["revision"])):
        raise ValueError("Inspect storage before expanding.")
    storage = helper()
    with storage.locked():
        verify_backup(payload["backup"], payload["backupSha256"])
        prepared = storage.prepare(payload["revision"])
        storage.save(prepared, "prepared", backup=payload["backup"], backupSha256=payload["backupSha256"])
        return prepared


def verify_backup(name, expected):
    with archive_path(name).open("rb") as source:
        if hashlib.file_digest(source, "sha256").hexdigest() != expected:
            raise ValueError("The selected world database backup did not match its verified copy.")


def metadata(payload):
    current = status()
    if (not isinstance(payload, dict) or payload.keys() != {"id"} or current.get("phase") != "prepared"
            or payload["id"] != current["id"]):
        raise ValueError("Select the current prepared metadata archive.")
    with (helper().STATE / current["id"] / "metadata.tar.gz").open("rb") as source:
        stream_download(source)


def apply(payload):
    if (not isinstance(payload, dict) or payload.keys() != {"id", "sha256"}
            or not isinstance(payload["id"], str) or not isinstance(payload["sha256"], str)):
        raise ValueError("Choose the verified prepared operation.")
    storage = helper()
    with storage.locked():
        prepared = status()
        if payload["id"] != prepared.get("id") or not prepared.get("backupSha256"):
            raise ValueError("The prepared storage operation changed.")
        verify_backup(prepared["backup"], prepared["backupSha256"])
        return storage.apply(payload["id"], payload["sha256"])
