"""Read host health and clean only unreferenced older official server images."""
import json
from pathlib import Path
import re
import shutil

from game_plan import COMPONENTS, OFFICIAL

REPOSITORIES = {archive[1] for archive in COMPONENTS.values()}
TAG = re.compile(re.escape(OFFICIAL) + r"([^:]+):([1-9][0-9]*)-([0-9]+)-shipping")


def builds(image):
    names = image.get("Names") or []
    tags = [TAG.fullmatch(name) for name in names]
    if not tags or any(not tag or tag[1] not in REPOSITORIES for tag in tags):
        return set()
    return {(int(tag[2]), int(tag[3])) for tag in tags}


def images(world):
    rows = json.loads(world.podman("images", "--format", "json", capture=True).stdout or "[]")
    return [(row, versions) for row in rows if (versions := builds(row))]


def health(world):
    usage = shutil.disk_usage(world.PRIVATE)
    memory = {line.split(":")[0]: int(line.split()[1]) for line in
              Path("/proc/meminfo").read_text().splitlines() if line.startswith(("SwapTotal:", "SwapFree:"))}
    stock = images(world)
    return {"disk": {"known": True, "usePct": round(100 * usage.used / usage.total),
                     "availK": usage.free // 1024, "sizeK": usage.total // 1024},
            "swap": {"active": memory.get("SwapTotal", 0) > 0, "totalK": memory.get("SwapTotal", 0)},
            "images": {"buildCount": len(set().union(*(versions for _, versions in stock))),
                       "totalBytes": sum(row["Size"] for row, _ in stock)}}


def candidates(stock, used, installed):
    installed_versions = set()
    for tag_name in installed:
        tag = TAG.fullmatch(tag_name)
        if not tag or tag[1] not in REPOSITORIES:
            raise ValueError("The current official image build could not be verified.")
        installed_versions.add((int(tag[2]), int(tag[3])))
    if not installed_versions:
        raise ValueError("No current official image build could be verified.")
    prior = sorted({version for _, versions in stock for version in versions if version < min(installed_versions)})
    keep = installed_versions | set(prior[-1:])
    return [row for row, versions in stock if row["Id"].removeprefix("sha256:") not in used
            and not versions & keep and max(versions) < min(installed_versions)]


def clean_images(world):
    stock = images(world)
    used = {line.strip().removeprefix("sha256:") for line in world.podman(
        "ps", "--all", "--no-trunc", "--format", "{{.ImageID}}", capture=True).stdout.splitlines()}
    if any(not re.fullmatch(r"[a-f0-9]{64}", value) for value in used):
        raise ValueError("Could not determine which images are retained by local containers.")
    installed = [tag for record in world.inventory()["images"] for tag in record["tags"]]
    remove = candidates(stock, used, installed)
    removed = []
    failed = []
    before = shutil.disk_usage(world.PRIVATE).free
    for entry in remove:
        identifier = entry["Id"].removeprefix("sha256:")
        if not re.fullmatch(r"[a-f0-9]{64}", identifier):
            raise ValueError("The old build image could not be identified.")
        if world.podman("image", "rm", identifier, check=False).returncode == 0:
            removed.append(identifier)
        else:
            failed.append(identifier)
    message = f"Removed {len(removed)} unused NextGen build images." if removed else "No older unused NextGen build images were removed."
    if failed:
        message += f" Unable to remove {len(failed)} images."
    return {"ok": True, "complete": not failed, "removedCount": len(removed),
            "removedIds": removed, "failedIds": failed, "message": message,
            "reclaimedK": max(0, shutil.disk_usage(world.PRIVATE).free - before) // 1024}
