import json
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import world_backup


class NextGenBackupTimerTests(unittest.TestCase):
    def test_report_only_active_persistent_timer_as_ready(self):
        with TemporaryDirectory() as tmp, patch.object(world_backup.world, "PRIVATE", Path(tmp)), \
                patch.object(world_backup, "systemctl") as ctl:
            def read(preset, selected):
                (Path(tmp) / "backup-schedule.json").write_text(json.dumps({
                    "preset": preset, "laneActive": selected, "keepLast": 8
                }))
                return world_backup.backup_schedule("world")

            self.assertEqual(read("Off", True)["crondStatusRaw"], "Off")
            paused = read("Hourly", False)
            self.assertFalse(paused["enabled"])
            self.assertFalse(paused["crondRunning"])
            ctl.assert_not_called()
            for active, persistent in [(False, True), (True, False), (True, True)]:
                ctl.side_effect = [SimpleNamespace(returncode=int(not ok)) for ok in (active, persistent)]
                self.assertEqual(read("Hourly", True)["crondRunning"], active and persistent)
