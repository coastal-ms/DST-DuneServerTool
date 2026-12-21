"""Install the separate SSH identity staged by the paired Hyper-V host."""
import os
from pathlib import Path
import pwd
import re
import stat
import subprocess

from user_ini import atomic_write


USER = "dstoperator"
HOME = Path("/home") / USER
PENDING = Path(__file__).with_name("operator-pending.pub")
SUDOERS = Path("/etc/sudoers.d/dst-nextgen-operator")
POLICY = f"{USER} ALL=(ALL) NOPASSWD:ALL\n"
RESTRICTIONS = "no-agent-forwarding,no-port-forwarding,no-X11-forwarding"


def activate():
    try:
        descriptor = os.open(PENDING, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return
    with os.fdopen(descriptor, encoding="ascii") as stream:
        entry = os.fstat(stream.fileno())
        if entry.st_uid != 0 or not stat.S_ISREG(entry.st_mode) or entry.st_mode & 0o077:
            raise ValueError("The staged guest operator key could not be verified.")
        key = stream.read(256).strip()
    if not re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/]{68}", key):
        raise ValueError("The staged guest operator key is invalid.")

    try:
        account = pwd.getpwnam(USER)
    except KeyError:
        subprocess.run(["/usr/sbin/useradd", "--create-home", "--user-group", "--shell", "/bin/bash", USER],
                       check=True, timeout=15)
        account = pwd.getpwnam(USER)
    if Path(account.pw_dir) != HOME or HOME.is_symlink() or HOME.stat().st_uid != account.pw_uid:
        raise ValueError("The existing guest SSH operator account could not be verified.")
    ssh = HOME / ".ssh"
    ssh.mkdir(mode=0o700, exist_ok=True)
    if ssh.is_symlink() or ssh.stat().st_uid not in (0, account.pw_uid):
        raise ValueError("The guest SSH operator directory could not be verified.")
    authorized = ssh / "authorized_keys"
    if authorized.is_symlink() or SUDOERS.is_symlink():
        raise ValueError("The guest SSH operator files could not be verified.")
    if authorized.exists():
        existing = authorized.read_text(encoding="ascii")
        if not any(key in line and not line.lstrip().startswith("#") for line in existing.splitlines()):
            raise ValueError("Another SSH operator key is already authorized on this guest.")
    else:
        atomic_write(authorized, f"{RESTRICTIONS} {key}\n", (account.pw_uid, account.pw_gid))
    os.chown(ssh, account.pw_uid, account.pw_gid)
    ssh.chmod(0o700)
    if SUDOERS.exists() and SUDOERS.read_text() != POLICY:
        raise ValueError("The guest SSH operator sudo policy could not be verified.")
    if not SUDOERS.exists():
        atomic_write(SUDOERS, POLICY)
        SUDOERS.chmod(0o440)
    PENDING.unlink()
