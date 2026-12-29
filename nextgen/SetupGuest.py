
"""Prepare the local Ubuntu NextGen guest without starting a game server."""
import argparse
import getpass
import json
import os
import pwd
import re
import secrets
import shutil
import socket
import subprocess
import sys
from contextlib import nullcontext
from pathlib import Path

from runtime.ubuntu_updates import disable_automatic_updates


SOURCE = Path(__file__).resolve().parent / "runtime"
DEFAULT_PUBLIC_KEY = SOURCE.parent / "dst-nextgen.pub"
INSTALLATION = Path("/opt/dst-nextgen-preview")
ROOT = Path("/home/dstlab/nextgen-world")
STEAM = Path("/usr/games/steamcmd")


def run(*args, **options):
    return subprocess.run(args, check=True, **options)


def install_packages(noninteractive=False):
    packages = ["podman", "python3-yaml", "openssh-server", "vim-tiny", f"linux-cloud-tools-{os.uname().release}", "openssl",
                "lvm2", "cloud-guest-utils", "fdisk", "e2fsprogs"]
    if not STEAM.is_file():
        run("dpkg", "--add-architecture", "i386")
        run("apt-get", "update")
        packages.append("steamcmd")
    options = ["-y"] if noninteractive else []
    run("apt-get", "-o", "DPkg::Lock::Timeout=600", *options, "install", *packages)


def read_key(path):
    text = path.read_text(encoding="ascii").strip()
    match = re.fullmatch(r"(ssh-ed25519 [A-Za-z0-9+/]{68})(?: [^\r\n]*)?", text)
    if not match:
        raise ValueError("Select the Windows Ed25519 SSH public key file ending in .pub.")
    run("ssh-keygen", "-l", "-f", str(path), stdout=subprocess.DEVNULL)
    return match[1]


def checked_files():
    files = sorted(item for item in SOURCE.iterdir()
                   if item.suffix in (".py", ".sh") or item.name in ("control-root", "ssh-control", "status-root", "regis-update-recipe.json", "cross_map_restore.sql"))
    required = {"world.py", "control.py", "native-game.sh", "control-root", "ssh-control", "status-root"}
    if not required <= {item.name for item in files} or any(item.is_symlink() or not item.is_file() for item in files):
        raise ValueError("Extract the complete DST NextGen guest bundle before running SetupGuest.py.")
    return files


def authorize(key):
    try:
        account = pwd.getpwnam("dststatus")
    except KeyError:
        run("useradd", "--system", "--create-home", "--home-dir", "/var/lib/dst-nextgen-ssh",
            "--shell", "/bin/sh", "dststatus")
        account = pwd.getpwnam("dststatus")
    home = Path(account.pw_dir)
    if home != Path("/var/lib/dst-nextgen-ssh") or home.is_symlink():
        raise ValueError("The existing restricted SSH account does not belong to NextGen.")
    os.chown(home, 0, 0)
    home.chmod(0o755)
    ssh = home / ".ssh"
    if ssh.is_symlink():
        raise ValueError("The NextGen SSH directory must be a regular directory.")
    ssh.mkdir(exist_ok=True)
    os.chown(ssh, 0, 0)
    ssh.chmod(0o755)
    authorized = ssh / "authorized_keys"
    if authorized.is_symlink():
        raise ValueError("The NextGen authorized-keys file must be regular.")
    forced = f'restrict,command="{INSTALLATION}/ssh-control" {key}\n'
    if authorized.exists() and authorized.read_text(encoding="ascii") != forced:
        raise ValueError("The restricted SSH account already has a different key. Existing pairing was preserved.")
    authorized.write_text(forced, encoding="ascii")
    os.chown(authorized, 0, 0)
    authorized.chmod(0o644)
    sudoers = Path("/etc/sudoers.d/dst-nextgen")
    policy = (
        f"dststatus ALL=(root) NOPASSWD: {INSTALLATION}/control-root \"\", "
        f"{INSTALLATION}/status-root \"\"\n"
    )
    if sudoers.is_symlink() or (sudoers.exists() and sudoers.read_text() != policy):
        raise ValueError("The existing NextGen sudo policy could not be verified.")
    if not sudoers.exists():
        pending = sudoers.with_name(".dst-nextgen.pending")
        with pending.open("x") as handle:
            handle.write(policy)
        pending.chmod(0o440)
        run("visudo", "-cf", str(pending))
        pending.replace(sudoers)
    run("systemctl", "enable", "--now", "ssh")


def provision(args, stream):
    from runtime.world_move import receive, validate_move
    if os.geteuid() != 0 or socket.gethostname() != "dst-nextgen-lab":
        raise ValueError("Run this as administrator inside the dedicated dst-nextgen-lab Ubuntu VM.")
    if ROOT.is_symlink() or INSTALLATION.is_symlink():
        raise ValueError("The guest installation paths must be real directories.")
    noninteractive = getattr(args, "token_stdin", False)
    def progress(stage, percent=None):
        if noninteractive:
            value = "" if percent is None else f" {percent}"
            print(f"DST_SETUP_PROGRESS {stage}{value}", flush=True)

    typed = stream.readline(16386).decode("ascii").strip() if noninteractive else None
    if noninteractive and (not typed or len(typed) > 16384):
        raise ValueError("Enter a valid Funcom self-hosting token for this VM.")
    request = json.loads(stream.readline(16386) or b"null") if noninteractive else None
    if request is not None:
        os.environ["DST_NEXTGEN_WORLD_ROOT"] = str(ROOT)
        sys.path.insert(0, str(SOURCE))
        import world
        validate_move(request, world.token_claims(typed))
        progress("receiving-backup")
    archive = receive(stream, request, ROOT.parent) if request is not None else nullcontext(None)
    with archive as backup:
        provision_world(args, typed, noninteractive, progress, request, backup)


def provision_world(args, typed, noninteractive, progress, request, backup):
    desktop = read_key(args.public_key)
    owner = pwd.getpwnam("dstlab")
    existing = ROOT / "state" / "world-id"
    profile_file = ROOT / "state" / "setup-profile.json"
    if existing.exists() and not profile_file.is_file():
        raise ValueError("An older NextGen world already exists here. Import or pair it without reprovisioning.")
    progress("packages")
    disable_automatic_updates()
    if noninteractive:
        run("debconf-set-selections", input="steamcmd steam/question select I AGREE\n", text=True)
    install_packages(noninteractive)
    if Path("/dev/vmbus/hv_kvp").exists():
        device = run("udevadm", "info", "--query=path", "--name=/dev/vmbus/hv_kvp",
                     capture_output=True, text=True, timeout=10).stdout.strip()
        run("udevadm", "control", "--reload", timeout=10)
        run("udevadm", "trigger", "--action=add", "--settle", f"/sys{device}", timeout=15)
    run("systemctl", "enable", "--now", "hv-kvp-daemon.service", timeout=25)
    os.environ["DST_NEXTGEN_WORLD_ROOT"] = str(ROOT)
    sys.path.insert(0, str(SOURCE))
    import world
    import update_install
    import update_status
    from world_template import validate_profile

    if world.PRIVATE.is_symlink() or world.ASSETS.is_symlink():
        raise ValueError("The world state and game files must use real directories.")
    marker = world.PRIVATE / "project-id"
    if marker.is_file():
        project = marker.read_text(encoding="ascii").strip()
        if not re.fullmatch(r"[a-f0-9]{32}", project):
            raise ValueError("The stored NextGen project identity could not be verified.")
        result = world.podman("ps", "--filter", f"label=io.dst.nextgen.owner={world.OWNER}",
                              "--format", "{{.Names}}", capture=True)
        if any(name.startswith(f"dst-{project}-") for name in result.stdout.splitlines()):
            raise ValueError("Stop the existing NextGen battlegroup before running guest setup again.")
    progress("network")
    target = world.profile(args.address)
    progress("configuration")
    name, region = (request["name"], request["region"]) if request else (args.name, args.region)
    setting = validate_profile({"name": name, "region": region, "address": target["address"]})
    before = json.loads(profile_file.read_text(encoding="utf-8")) if profile_file.is_file() else {}
    moved_id = request["worldId"] if request else None
    if before:
        if before.get("adoptedWorldId") != moved_id:
            raise ValueError("This VM already belongs to another setup. Its world was preserved.")
        if before["name"] != setting["name"] or before["region"] != setting["region"]:
            raise ValueError("The existing world name and region differ. Pair the saved world instead.")
        if args.game_files:
            raise ValueError("The existing NextGen world's game files were preserved.")
    if not noninteractive:
        typed = getpass.getpass("Funcom self-hosting token for this VM: ")
    if not typed or len(typed) > 16384:
        raise ValueError("Enter a valid Funcom self-hosting token for this VM.")
    claims = world.token_claims(typed)
    host_id, slot = claims["HostId"].lower(), int(claims["TokenIndex"])
    if existing.exists() and not existing.read_text(encoding="ascii").strip().startswith(f"sh-{host_id}-"):
        raise ValueError("The token does not belong to this existing world.")
    if profile_file.exists() and before["tokenIndex"] != slot:
        raise ValueError("The token slot does not match this existing world.")

    files = checked_files()
    INSTALLATION.mkdir(mode=0o755, exist_ok=True)
    for file in files:
        destination = INSTALLATION / file.name
        if destination.is_symlink():
            raise ValueError("A runtime file needs review before it can be updated.")
        # Archive extraction on Windows may have preserved CRLF.
        destination.write_bytes(file.read_bytes().replace(b"\r\n", b"\n"))
        destination.chmod(0o755 if file.suffix == ".sh" or file.name.endswith(("-root", "-control")) else 0o644)
    world.save(INSTALLATION / "endpoint", target["address"] + "\n")
    ROOT.mkdir(mode=0o755, exist_ok=True)
    world.PRIVATE.mkdir(mode=0o700, exist_ok=True)
    world.ASSETS.mkdir(mode=0o755, exist_ok=True)
    steam_folder = ROOT / "steam"
    steam_folder.mkdir(mode=0o755, exist_ok=True)
    os.chown(world.ASSETS, owner.pw_uid, owner.pw_gid)
    launcher = steam_folder / "steamcmd.sh"
    launcher.write_text("#!/bin/sh\nexec /usr/games/steamcmd \"$@\"\n")
    launcher.chmod(0o755)
    if args.game_files:
        source = args.game_files.resolve(strict=True)
        if source == world.ASSETS or source.is_relative_to(ROOT) or not source.is_dir():
            raise ValueError("Choose an existing Steam installation directory outside the new world.")
        update_status.version(source)
        run("cp", "-a", "--reflink=auto", f"{source}/.", str(world.ASSETS))
        run("chown", "-R", f"{owner.pw_uid}:{owner.pw_gid}", str(world.ASSETS))
    else:
        print("Downloading and verifying the Funcom server files.", flush=True)
        update_install.download(world.ASSETS, progress=progress if noninteractive else None)
    progress("verifying")
    update_status.version()
    assets = world.inventory()
    from game_plan import official_images
    official_images(assets)
    world.installed_template()
    for index, item in enumerate(assets["images"], 1):
        progress("images", (index - 1) * 100 // len(assets["images"]))
        tag, = item["tags"]
        archive = world.ASSETS / "images" / item["archive"]
        wanted = update_install.archive_image(archive, tag)
        stored = update_install.installed_id(tag)
        if stored and stored != wanted:
            raise ValueError("An installed image tag disagrees with the Steam package. Existing image preserved.")
        if not stored:
            world.podman("load", "--input", archive, capture=True,
                         timeout=update_install.IMAGE_IMPORT_TIMEOUT_SECONDS)
            if update_install.installed_id(tag) != wanted:
                raise ValueError("A required server image could not be verified.")

    progress("database")
    world.save(profile_file, json.dumps({"name": setting["name"], "region": setting["region"], "tokenIndex": slot,
                                         "adoptedWorldId": moved_id}))
    identity = world.secret("world-id", lambda: moved_id or f"sh-{host_id}-" + "".join(
        secrets.choice("abcdefghijklmnopqrstuvwxyz") for _ in range(6)))
    if moved_id and identity != moved_id:
        raise ValueError("The VM already has a different battlegroup ID.")
    world.save(world.PRIVATE / "funcom-lab-token", typed + "\n")
    authorize(desktop)
    env = {**os.environ, "DST_NEXTGEN_WORLD_ROOT": str(ROOT)}
    run(sys.executable, str(INSTALLATION / "world.py"), "database", "--address", target["address"], env=env)
    prefix = "dst-" + (world.PRIVATE / "project-id").read_text().strip() + "-"
    db = prefix + "postgres"
    try:
        if request:
            from runtime.world_move import restore
            progress("restoring-world")
            restore(backup, request["sha256"], db, prefix + "network", assets)
    finally:
        if world.owned("container", db):
            world.podman("stop", "--time", "15", db)
    progress("pairing")
    run("ssh-keygen", "-A")
    ssh_public = Path("/etc/ssh/ssh_host_ed25519_key.pub").read_text(encoding="ascii").split()
    pairing = {"version": 1, "endpoint": target["address"], "worldId": identity,
               "hostKey": " ".join(ssh_public[:2]), "managedKey": args.public_key.resolve() == DEFAULT_PUBLIC_KEY}
    pairing_file = SOURCE.parent / "dst-nextgen-pairing.json"
    world.save(pairing_file, json.dumps(pairing, indent=2) + "\n")
    pairing_file.chmod(0o644)
    print(f"NextGen address  {pairing['endpoint']}\nWorld ID  {identity}\nSSH host public key  {pairing['hostKey']}")
    print(f"Import {pairing_file} in Windows DST Setup. Start the battlegroup there when ready.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--public-key", type=Path, default=DEFAULT_PUBLIC_KEY)
    parser.add_argument("--address", help="IPv4 address already assigned to the guest. By default uses its active uplink.")
    parser.add_argument("--name", required=True)
    parser.add_argument("--region", default="North America")
    parser.add_argument("--game-files", type=Path)
    parser.add_argument("--token-stdin", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    try:
        provision(args, sys.stdin.buffer)
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        detail = str(error) if isinstance(error, ValueError) else "Guest setup failed. Check the preceding output and retry."
        parser.exit(1, detail + "\n")


if __name__ == "__main__":
    main()
