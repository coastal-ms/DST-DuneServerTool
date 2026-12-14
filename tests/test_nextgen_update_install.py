import os
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
if os.name == "nt":
    with patch.dict(sys.modules, {"fcntl": SimpleNamespace()}):
        import update_install
else:
    import update_install


class NextGenUpdateInstallTests(unittest.TestCase):
    def test_update_attempts_its_own_backup_without_using_the_scheduled_backend(self):
        with TemporaryDirectory() as temporary:
            self.enterContext(patch.object(update_install.world, "ROOT", Path(temporary)))
            self.enterContext(patch.object(update_install, "journal", return_value={}))
            self.enterContext(patch.object(update_install, "save"))
            self.enterContext(
                patch.object(update_install.shutil, "disk_usage", return_value=SimpleNamespace(free=20 * 1024**3))
            )
            self.enterContext(patch.object(update_install.subprocess, "run"))
            self.enterContext(patch.object(update_install.update_status, "version", return_value="12"))
            self.enterContext(patch.object(update_install, "validate_assets", return_value=("migration", [], "12")))
            self.enterContext(patch.object(update_install.world, "start"))
            self.enterContext(patch.object(update_install.world, "ready"))
            self.enterContext(patch.object(update_install.world, "psql", return_value="t"))
            self.enterContext(patch.object(update_install.world, "podman"))
            schedule = self.enterContext(
                patch.object(update_install.world_backup, "backup_schedule", return_value={"laneActive": False})
            )
            backup = self.enterContext(
                patch.object(update_install.world_backup, "create", side_effect=ValueError("Backup failed."))
            )
            migrate = self.enterContext(patch.object(update_install.world, "migrate_database"))
            start = Mock()

            with self.assertRaisesRegex(ValueError, "Backup failed."):
                update_install.apply(
                    "test-world", "test-db", "test-network", Mock(), start, True,
                    stage_download=Mock(),
                    check=lambda: {"updateAvailable": True, "installedBuild": "10", "latestBuild": "12"},
                )

            schedule.assert_not_called()
            backup.assert_called_once_with("test-db")
            migrate.assert_not_called()
            start.assert_called_once_with()
