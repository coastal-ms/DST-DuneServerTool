"""Keep Ubuntu package updates under the NextGen administrator's control."""

import shutil
import subprocess
import tempfile
from pathlib import Path


APT_POLICY = Path("/etc/apt/apt.conf.d/zz-dst-nextgen-manual-updates")
APT_TIMERS = ("apt-daily.timer", "apt-daily-upgrade.timer")


def disable_automatic_updates():
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="ascii", dir=APT_POLICY.parent, prefix=".dst-nextgen-", delete=False
    ) as policy:
        pending = Path(policy.name)
        try:
            policy.write(
                '// DST NextGen uses manual Ubuntu package updates.\n'
                'APT::Periodic::Enable "0";\n'
                'APT::Periodic::Update-Package-Lists "0";\n'
                'APT::Periodic::Download-Upgradeable-Packages "0";\n'
                'APT::Periodic::Unattended-Upgrade "0";\n'
            )
            policy.close()
            pending.chmod(0o644)
            pending.replace(APT_POLICY)
        finally:
            pending.unlink(missing_ok=True)

    subprocess.run(["systemctl", "stop", *APT_TIMERS], check=True)
    subprocess.run(["systemctl", "mask", *APT_TIMERS], check=True)

    snap = shutil.which("snap")
    if snap and subprocess.run(
        ["systemctl", "is-active", "--quiet", "snapd.socket", "snapd.service"], check=False
    ).returncode == 0:
        subprocess.run([snap, "refresh", "--hold"], check=True, timeout=30)


if __name__ == "__main__":
    disable_automatic_updates()
