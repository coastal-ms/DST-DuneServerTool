import json
import os
import subprocess
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import user_ini


class ManualIniBackupTests(unittest.TestCase):
    def test_manual_backup_verifies_the_source_without_writing_settings(self):
        with TemporaryDirectory() as directory:
            private = Path(directory)
            path = private / "user-ini.json"
            files = {"game": "[Fixture]\nFlag=1\n", "engine": "", "server": ""}
            path.write_text(json.dumps(files), encoding="utf-8")
            before = path.read_bytes()
            revision = user_ini.revision(files)
            request = {"revision": revision, "backupOnly": True}
            saved = user_ini.update(private, private, "fixture", request)
            self.assertEqual(path.read_bytes(), before)
            backup = private / saved["backup"]["path"]
            self.assertEqual(json.loads(backup.read_text(encoding="utf-8")), files)
            self.assertEqual(user_ini.update(private, private, "fixture", request), saved)
            with self.assertRaisesRegex(ValueError, "Settings changed"):
                user_ini.update(private, private, "fixture", request | {"revision": "stale"})
            backup.write_text("{}", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "verify the saved INI backup"):
                user_ini.update(private, private, "fixture", request)
            self.assertEqual(path.read_bytes(), before)

@unittest.skipUnless(sys.platform.startswith("linux"), "NextGen uses Linux file ownership")
class SharedIniAuthorityTests(unittest.TestCase):
    def setUp(self):
        from unittest.mock import patch

        self.root = Path(self.enterContext(TemporaryDirectory()))
        self.private = self.root / "state"
        self.private.mkdir()
        self.settings = self.root / "volume/UserSettings"
        self.settings.mkdir(parents=True)
        self.volume = {"Mountpoint": str(self.settings.parent)}
        self.enterContext(patch.object(user_ini, "saved_settings_volume", return_value=self.volume))
        self.staged = {"game": "Game=1\n", "engine": "Engine=2\n", "server": "Server=3\n"}
        (self.private / "user-ini.json").write_text(json.dumps(self.staged), encoding="utf-8")

    @unittest.skipUnless(getattr(os, "geteuid", lambda: -1)() == 0, "Requires fixture ownership setup")
    def test_migrates_placeholders_and_keeps_browser_edits_on_restart(self):
        server = self.settings / user_ini.FILENAMES["server"]
        server.touch(mode=0o700)
        unrelated = self.settings / "Other.txt"
        unrelated.write_text("Unrelated", encoding="utf-8")
        from types import SimpleNamespace
        from unittest.mock import patch
        import web_tools

        template = {"world": {"spec": {"utilities": {"fileBrowser": {"spec": {
            "image": "filebrowser/filebrowser:v2.18.0",
        }}}}}}
        world = SimpleNamespace(PRIVATE=self.private, ASSETS=self.root,
                                owned=lambda kind, _: self.volume if kind == "volume" else {"State": {"Running": True}})
        with patch.object(web_tools, "wait_for_file_browser", return_value=True):
            self.assertEqual(web_tools.start_file_browser(world, "fixture", template), 18888)
        self.assertEqual(server.read_text(encoding="utf-8"), self.staged["server"])
        self.assertEqual((server.stat().st_uid, server.stat().st_gid), (1000, 65534))
        self.assertEqual(server.stat().st_mode & 0o777, 0o600)
        self.root.chmod(0o711)
        subprocess.run([sys.executable, "-B", "-c",
                        "from pathlib import Path; import sys; Path(sys.argv[1]).write_text('Server=BrowserEdit\\n')",
                        str(server)], user=1000, group=65534, extra_groups=[], check=True)
        user_ini.enable_file_browser_settings(self.private, self.root, "fixture", self.volume)
        status = user_ini.snapshot(self.private, self.root, "fixture")
        self.assertEqual(status["files"]["server"], "Server=BrowserEdit\n")
        result = user_ini.update(self.private, self.root, "fixture",
                                 {"revision": status["revision"], "files": {"engine": "Engine=DstEdit\n"}})
        self.assertEqual((self.settings / user_ini.FILENAMES["engine"]).read_text(encoding="utf-8"), "Engine=DstEdit\n")
        defaults = {name: "TemplateDefault\n" for name in user_ini.FILENAMES.values()}
        active = user_ini.configure_map(self.private, "dst-fixture-game-38", defaults)
        self.assertEqual(active, {user_ini.FILENAMES[key]: value for key, value in result["files"].items()})
        self.assertEqual(unrelated.read_text(encoding="utf-8"), "Unrelated")

    def test_rejects_symlink_without_reading_or_modifying_its_target(self):
        outside = self.root / "outside.ini"
        outside.write_text("Outside", encoding="utf-8")
        (self.settings / user_ini.FILENAMES["server"]).symlink_to(outside)
        with self.assertRaises(OSError):
            user_ini.enable_file_browser_settings(self.private, self.root, "fixture", self.volume)
        self.assertEqual(outside.read_text(encoding="utf-8"), "Outside")
        self.assertFalse(user_ini.file_browser_settings_enabled(self.private))
