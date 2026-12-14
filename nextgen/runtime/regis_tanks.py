
"""Prepare the shipped Regis Tank recipe using only the selected guest's stock files."""
import base64
import hashlib
import json
import re
import shutil
import tarfile
import tempfile
from pathlib import Path
from uuid import uuid4
from zipfile import ZipFile

import user_ini

# Same recipe as the Windows application. A build or recipe change requires
# a new pin before the guest will run the preparation tools.
RECIPES = {
    "2196818": "e1bf75d6cee8f38071559ea8666df8d364f4ebd4963a1d7b5a4a3c67d66ef162",
}
GAME = "/home/dune/server/DuneSandbox"
BINARY = f"{GAME}/Binaries/Linux/DuneSandboxServer-Linux-Shipping"
STEM = "pakchunk999-DSTRegisTank-2147284-LinuxServer_P"
GENERATED_HASHES = {
    "2196818": {
        "BP_Tank_CHOAM.uexp": "e531a1a4cdfdf46db96c870a49681026c500cd967833b588f0ecedf538a6c4ab",
        "BP_Tank_CHOAM.uasset": "c6dc26f1ee23b9948fa53dfa60d296818263b4e84665b3694b99b5f003b8ca25",
        "DT_Tank_Modules.uexp": "3035801358d36525475da0426302d7d55f93ee476c8c0773158a31e7df7c27c5",
        "DT_Tank_Modules.uasset": "9aafac20f7b6a7c5cfab5d6fe8a937b2c628725bbeea30e66b87fa33390ce5c0",
    },
}
# Verified Podman package output from the same four generated inputs. The
# Kubernetes package pins remain in the shared recipe used by that backend.
PODMAN_PACKAGES = {
    "2196818": {
        "pak": "75e7144577253917f6da7312ef5e585b12fb728226a22b0938323751a6b555cd",
        "ucas": "6d83e5ca7993ea48c85a0d75e4f45aedb15cda9379fe419e64c2119d8c096e8e",
        "utoc": "a294ad047c41052326245a66522f87a8fa875f7b221cf96d4a14da66b30428be",
    },
}
TOOL_NAMES = {"retoc.tar.xz", "liboo2corelinux64.so.9"}
RETOC_SHA = "aa649cd8751a212ee946fa9c27f883770a9d67ca8d5f0b0c76ad856f44cf5eab"
PACKAGE_FILES = {f"{STEM}.{ext}" for ext in ("pak", "ucas", "utoc")}


def digest(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def approved_recipe(value, build):
    checksum = hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    if build not in RECIPES or checksum != RECIPES[build]:
        raise ValueError("The installed game build has no verified Regis Tank recipe.")
    return value


def status(private, build):
    path = private / "regis-tanks.json"
    state = json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}
    enabled = bool(state.get("enabled"))
    return {"enabled": enabled, "supported": build in RECIPES, "build": build,
            "legacyPending": False, "compatible": enabled and state.get("build") == build,
            "message": "Regis Tank compatibility is enabled." if enabled and state.get("build") == build
                       else "Enable Regis Tank compatibility in Server Settings while the battlegroup is stopped."}


def write_state(private, state):
    user_ini.atomic_write(private / "regis-tanks.json", json.dumps(state))


def verified_bundle(source, payload, root):
    if (not isinstance(payload, dict) or payload.keys() != {"sizeBytes", "sha256"}
            or type(payload["sizeBytes"]) is not int or not 0 < payload["sizeBytes"] <= 32 * 1024 * 1024
            or not isinstance(payload["sha256"], str) or not re.fullmatch(r"[a-f0-9]{64}", payload["sha256"])):
        raise ValueError("Invalid Regis Tank preparation bundle.")
    selected = root / "inputs.zip"
    remaining = payload["sizeBytes"]
    with selected.open("xb") as target:
        while remaining:
            chunk = source.read(min(remaining, 64 * 1024))
            if not chunk:
                raise ValueError("The Regis Tank preparation bundle did not finish uploading.")
            target.write(chunk)
            remaining -= len(chunk)
    if source.read(1) or digest(selected) != payload["sha256"]:
        raise ValueError("The Regis Tank bundle failed its transfer checksum.")
    return selected


def extract_tool(root):
    with tarfile.open(root / "retoc.tar.xz", "r:xz") as archive:
        members = [item for item in archive.getmembers() if item.isfile() and Path(item.name).name == "retoc"]
        if len(members) != 1 or members[0].size != 96_565_120:
            raise ValueError("The verified archive did not contain the expected asset tool.")
        with archive.extractfile(members[0]) as source, (root / "retoc").open("xb") as target:
            shutil.copyfileobj(source, target)
    binary = root / "retoc"
    if digest(binary) != RETOC_SHA:
        raise ValueError("The installed asset tool checksum did not match the recipe.")
    binary.chmod(0o555)


def utility(world, image, root, command):
    return world.podman("run", "--rm", "--pull=never", "--network=none", "--user", "0",
                        "--security-opt", "no-new-privileges", "--cpus", "2", "--memory", "2500m",
                        "-v", f"{root}:/work",
                        "--env", "LD_LIBRARY_PATH=/work", "--entrypoint", command[0], image,
                        *command[1:], capture=True, timeout=150)


def stock_image(world):
    return world.image(world.inventory(), "server.tar")


def game_build(image):
    match = re.fullmatch(r"registry\.funcom\.com/funcom/self-hosting/seabass-server:([0-9]+)-0-shipping", image)
    return match[1] if match else ""


def verified_stock(world, recipe):
    image = stock_image(world)
    if image != recipe["baseImage"]:
        raise ValueError("The actual installed game image does not match the compatibility recipe.")
    records = json.loads(world.podman("image", "inspect", image, capture=True).stdout)
    if len(records) != 1:
        raise ValueError("The installed game image could not be uniquely identified.")
    record = records[0]
    references = [record.get("Digest", "")] + list(record.get("RepoDigests", []))
    if not any(value.split("@")[-1] == recipe["baseDigest"] for value in references):
        raise ValueError("The installed game image has a different digest.")
    return image


def prepare(world, build, payload, source):
    parent = world.PRIVATE / "regis-work"
    parent.mkdir(mode=0o700, exist_ok=True)
    identifier = uuid4().hex
    path = parent / identifier
    path.mkdir(mode=0o700)
    ready = False
    try:
        inputs = verified_bundle(source, payload, path)
        with ZipFile(inputs) as archive:
            if set(archive.namelist()) != TOOL_NAMES | {"recipe.json"} or len(archive.infolist()) != 3:
                raise ValueError("The Regis Tank preparation bundle contained unexpected files.")
            if archive.getinfo("recipe.json").file_size > 128 * 1024:
                raise ValueError("Invalid Regis Tank recipe size.")
            recipe = approved_recipe(json.loads(archive.read("recipe.json")), build)
            for name in TOOL_NAMES:
                if archive.getinfo(name).file_size > 24 * 1024 * 1024:
                    raise ValueError("Invalid Regis Tank tool size.")
                file = path / name
                file.write_bytes(archive.read(name))
                expected = next(tool["sha256"] for tool in recipe["tools"] if tool["name"] == name)
                if digest(file) != expected:
                    raise ValueError(f"The asset tool checksum did not match the recipe: {name}.")
        inputs.unlink()
        extract_tool(path)
        image = verified_stock(world, recipe)
        utility(world, image, path, ["/bin/cp", BINARY, "/work/server"])
        binary = path / "server"
        if digest(binary) != recipe["cleanExecutableSha256"]:
            raise ValueError("The stock game executable checksum did not match the recipe.")
        with binary.open("r+b") as file:
            for offset, before, after in recipe["sites"]:
                file.seek(offset)
                expected = bytes.fromhex(before)
                if file.read(len(expected)) != expected:
                    raise ValueError("The stock game executable did not match at a compatibility site.")
                file.seek(offset)
                file.write(bytes.fromhex(after))
        if digest(binary) != recipe["patchedExecutableSha256"]:
            raise ValueError("The generated game executable checksum did not match the recipe.")
        binary.chmod(0o555)
        for asset in ("DT_Tank_Modules", "BP_Tank_CHOAM"):
            utility(world, image, path, ["/work/retoc", "to-legacy", f"{GAME}/Content/Paks", "/work/stock",
                                       "--filter", asset, "--no-shaders", "--no-parallel"])
        files = {}
        for name, expected in recipe["stockFiles"].items():
            stock = path / "stock" / name
            if not stock.is_file() or digest(stock) != expected:
                raise ValueError("A stock game asset did not match the compatibility recipe.")
            files[name] = base64.b64encode(stock.read_bytes()).decode("ascii")
        user_ini.atomic_write(path / "recipe.json", json.dumps(recipe))
        ready = True
        return {"ok": True, "job": identifier, "stock": files}
    finally:
        if not ready:
            shutil.rmtree(path)


def finish(world, build, request):
    if (not isinstance(request, dict) or request.keys() != {"job", "assets"}
            or not isinstance(request["job"], str) or not re.fullmatch(r"[a-f0-9]{32}", request["job"])):
        raise ValueError("The compatible asset generation job could not be verified.")
    job = world.PRIVATE / "regis-work" / request["job"]
    if job.is_symlink() or not job.is_dir():
        raise ValueError("Prepare an exact-build Regis Tank recipe first.")
    recipe = approved_recipe(json.loads((job / "recipe.json").read_text(encoding="utf-8")), build)
    assets = request["assets"]
    if not isinstance(assets, dict) or assets.keys() != recipe["stockFiles"].keys():
        raise ValueError("All generated Regis Tank assets are required.")
    generated = job / "generated"
    if generated.exists():
        shutil.rmtree(generated)
    for name, value in assets.items():
        if not isinstance(value, str) or len(value) > 1024 * 1024:
            raise ValueError("A generated Regis Tank asset has an invalid size.")
        path = generated / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(base64.b64decode(value, validate=True))
        if digest(path) != GENERATED_HASHES[build][path.name]:
            raise ValueError("The generated asset must match the existing Regis Tank compatibility data.")
    image = verified_stock(world, recipe)
    utility(world, image, job, ["/work/retoc", "to-zen", "/work/generated", f"/work/{STEM}.utoc",
                               "--version", "UE5_2", "--no-parallel"])
    expected = {"server": recipe["patchedExecutableSha256"],
                **{f"{STEM}.{ext}": value for ext, value in PODMAN_PACKAGES[build].items()}}
    for name, checksum in expected.items():
        if digest(job / name) != checksum:
            raise ValueError("The generated compatibility package did not match the pinned recipe.")
    utility(world, image, job, ["/work/retoc", "verify", f"/work/{STEM}.utoc"])
    # Keep only content needed at runtime. The verified payload is mounted
    # read-only into the Hagga game container without editing the base image.
    directory = world.PRIVATE / "regis-verified"
    directory.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".install-", dir=directory) as temp:
        stage = Path(temp) / "payload"
        stage.mkdir()
        for name in expected:
            shutil.copy2(job / name, stage / name)
            (stage / name).chmod(0o555 if name == "server" else 0o444)
        stage.rename(directory / request["job"])
    write_state(world.PRIVATE, {"enabled": True, "build": build, "job": request["job"], "hashes": expected})
    shutil.rmtree(job)
    return {"ok": True, "enabled": True, "message": "Regis Tank compatibility enabled. Start the battlegroup to apply it."}


def mounts(private, build, partition):
    if partition != 1:
        return {}
    path = private / "regis-tanks.json"
    if not path.is_file():
        return {}
    state = json.loads(path.read_text(encoding="utf-8"))
    if not state.get("enabled"):
        return {}
    if build not in RECIPES or state.get("build") != build or not re.fullmatch(r"[a-f0-9]{32}", state.get("job", "")):
        raise ValueError("The enabled Regis Tank files do not match the installed game build.")
    directory = private / "regis-verified" / state["job"]
    hashes = state.get("hashes", {})
    if set(hashes) != PACKAGE_FILES | {"server"} or any(digest(directory / name) != value for name, value in hashes.items()):
        raise ValueError("The enabled Regis Tank files did not verify.")
    return {BINARY: directory / "server",
            **{f"{GAME}/Content/Paks/{name}": directory / name for name in PACKAGE_FILES}}


def ready(world, build, container, game_ready):
    current = world.owned("container", container) if game_ready else None
    expected = mounts(world.PRIVATE, build, 1) if current else {}
    actual = {item["Destination"]: item["Source"] for item in current.get("Mounts", [])
              if is_mount(item["Destination"])} if current else {}
    return bool(expected and actual == {target: str(source) for target, source in expected.items()})


def is_mount(target):
    return target == BINARY or any(target == f"{GAME}/Content/Paks/{name}" for name in PACKAGE_FILES)
