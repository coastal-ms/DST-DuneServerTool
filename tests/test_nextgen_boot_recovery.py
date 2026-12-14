import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import boot_recovery


class NextGenBootRecoveryTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.world = SimpleNamespace(PRIVATE=root, save=lambda path, body: path.write_text(body, encoding="utf-8"))
        self.enterContext(patch.object(boot_recovery, "UNIT_DIR", root))
        self.systemctl = self.enterContext(patch.object(boot_recovery.subprocess, "run"))

    def test_stopped_world_stays_stopped_until_explicitly_started(self):
        recovery = boot_recovery.configure(self.world, True, False, "Nothing", "ShutDown")
        self.assertTrue(recovery["enabled"])
        self.assertFalse(recovery["resume"])
        boot_recovery.remember(self.world, True)
        self.assertTrue(boot_recovery.state(self.world)["resume"])
        boot_recovery.remember(self.world, False)
        self.assertFalse(boot_recovery.state(self.world)["resume"])

    def test_reconcile_retains_the_original_hyperv_actions(self):
        boot_recovery.configure(self.world, True, True, "Start", "Save")
        recovery = boot_recovery.configure(self.world, True, True, "StartIfRunning", "ShutDown")
        self.assertEqual((recovery["hostStart"], recovery["hostStop"]), ("Start", "Save"))
        self.assertEqual(boot_recovery.configure(self.world, False, True), {"enabled": False, "resume": False})
        self.systemctl.assert_called_with(
            ["systemctl", "disable", boot_recovery.UNIT, boot_recovery.STOP_UNIT], check=True, timeout=16,
        )

    def test_boot_uses_a_delegated_worker_and_preserves_the_saved_intent(self):
        self.world.ROOT = self.world.PRIVATE
        boot_recovery.configure(self.world, True, True, "Nothing", "ShutDown")
        self.systemctl.reset_mock()
        with patch.dict(sys.modules, {"world": self.world}), patch.object(sys, "argv", ["boot_recovery.py"]), \
                patch.object(boot_recovery.os, "geteuid", create=True, return_value=0):
            boot_recovery.main()
        (command,), options = self.systemctl.call_args
        self.assertIn("--property=Delegate=yes", command)
        self.assertIn("--property=KillMode=process", command)
        self.assertIn("--wait", command)
        self.assertEqual(command[-1], "--resume")
        self.assertTrue(options["check"])
        self.assertTrue(boot_recovery.state(self.world)["resume"])

    def test_resume_worker_and_shutdown_use_the_existing_guest_actions(self):
        boot_recovery.configure(self.world, True, True, "Nothing", "ShutDown")
        (self.world.PRIVATE / "world-id").write_text("sh-test", encoding="ascii")
        (self.world.PRIVATE / "endpoint").write_text("192.0.2.1", encoding="ascii")
        self.systemctl.reset_mock()
        with patch("boot_recovery.INSTALLATION", self.world.PRIVATE), \
                patch.dict(sys.modules, {"world": self.world, "control": SimpleNamespace(invoke=self.systemctl)}), \
                patch.object(boot_recovery.os, "geteuid", create=True, return_value=0):
            for arg, action in (("--resume", "start"), ("--stop", "host-shutdown")):
                with patch.object(sys, "argv", ["boot_recovery.py", arg]):
                    boot_recovery.main()
                self.systemctl.assert_called_with(action, "sh-test", None, "192.0.2.1")

    def test_boot_does_not_launch_a_worker_after_an_explicit_stop(self):
        boot_recovery.configure(self.world, True, False, "Nothing", "ShutDown")
        self.systemctl.reset_mock()
        with patch.dict(sys.modules, {"world": self.world}), patch.object(sys, "argv", ["boot_recovery.py"]), \
                patch.object(boot_recovery.os, "geteuid", create=True, return_value=0):
            boot_recovery.main()
        self.systemctl.assert_not_called()

    def test_failed_systemd_enable_does_not_claim_recovery_is_enabled(self):
        self.systemctl.side_effect = RuntimeError("fixture enable failed")
        with self.assertRaises(RuntimeError):
            boot_recovery.configure(self.world, True, True, "Nothing", "ShutDown")
        self.assertEqual(boot_recovery.state(self.world), {"enabled": False, "resume": False})
