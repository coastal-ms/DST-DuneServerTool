"""Exercise real staged settings with isolated worlds, no running game required."""
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "nextgen/runtime"))
import user_ini as ini


class MapInheritanceTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / "user-ini.json"
        self.baseline = ini.WORLD_SECTION + "\nDifficultyLevel=Custom\nbAllowSandworms=False\nBaseBackupToolTimeRestriction=0.01\n"
        self.path.write_text(json.dumps(dict(server=self.baseline, game="", engine="")))

    def read(self, part):
        return ini.map_snapshot(self.root, None, "fixture", part)

    def save(self, part, raw):
        return ini.map_update(self.root, None, "fixture", part, dict(raw=raw, revision=self.read(part)["revision"]))

    def global_edit(self, text):
        snapshot = ini.snapshot(self.root, None, "fixture")
        ini.update(self.root, None, "fixture", dict(files=dict(server=text), revision=snapshot["revision"]))

    def test_migration_match_diverge_reopen_and_clear(self):
        before = self.baseline.replace("False", "True").replace("0.01", ".010")
        old = self.root / "user-ini-map-1.ini"
        old.write_text(before)
        self.global_edit(before)
        self.assertEqual(self.read(1)["overrideKeys"], ["ballowsandworms"])
        self.assertEqual(next(self.root.glob("user-ini-map-1*.backup.ini")).read_text(), before)
        self.save(1, self.read(1)["raw"] + "BuildingCostMultiplier=0\n")
        self.global_edit(self.baseline + "CraftingCost=0.7\n")
        self.assertIn("bAllowSandworms=True", self.read(1)["raw"])
        self.assertIn("bAllowSandworms=False", self.read(8)["raw"])
        self.assertIn("CraftingCost=0.7", self.read(1)["raw"])
        self.save(1, self.read(1)["raw"].replace("bAllowSandworms=True\n", ""))
        self.assertEqual(self.read(1)["overrideKeys"], ["buildingcostmultiplier"])
        self.assertFalse(self.save(1, None)["overridden"])

    def test_each_catalog_key_in_isolation(self):
        catalog = (ROOT / "app/server/lib/RetailServerSettings.ps1").read_text(encoding="utf-8")
        keys = re.findall(r"'([a-zA-Z_0-9]+)'", catalog.split("'World and economy' = @(")[1].split("\n}")[0])
        keys.remove("Landsraad")
        self.assertEqual(len(keys), 49)
        for part in (1, 8, 38):
            for key in keys:
                with self.subTest(key=key, part=part):
                    other = next(name for name in keys if name != key)
                    def settings(n, v):
                        return f"{ini.WORLD_SECTION}\n{key}={n}\n{other}={v}\n"
                    self.path.write_text(json.dumps({"server": settings(1, 1)}))
                    self.assertEqual(self.save(part, settings(2, 1))["overrideKeys"], [key.lower()])
                    for value in (2, 3):
                        self.path.write_text(json.dumps({"server": settings(value, 4)}))
                        files = ini.configure_map(self.root, f"dst-fixture-game-{part}", {})
                        self.assertEqual(files[ini.FILENAMES["server"]], settings(2, 4))
                    self.save(part, None)

    @unittest.skipUnless(sys.platform.startswith("linux"), "Guest shell")
    def test_game_projection(self):
        import subprocess
        launcher = (ROOT / "nextgen/runtime/native-game.sh").read_text()
        block = launcher[launcher.index("# A restored base"):launcher.index('if [ -L "$settings/.dst-startup-exec-commands"')]
        for family, hours, expected in (("Survival","0.01",36),("DeepDesert",".02",72),("PolarCap","16",None)):
            for explicit in ("", "UserEngine.ini", "UserGame.ini"):
                for name in ("UserGame.ini", "UserEngine.ini"):
                    key = "dw.OverrideBaseBackupToolTimeRestrictionInSeconds" if name == "UserEngine.ini" else "m_BaseBackupToolTimeRestrictionInSeconds"
                    (self.root / name).write_text(key+"=91\n" if name==explicit else "")
                (self.root / "UserServerCustomSettings.ini").write_text(self.baseline.replace("0.01", hours))
                game = self.root / "UserGame.ini"
                subprocess.run(["sh","-ec",block], check=True,
                               env=dict(family=family, effective=str(self.root), ini=str(game)))
                self.assertEqual("RestrictionInSeconds=" in game.read_text(), explicit=="UserGame.ini" or (not explicit and expected is not None))
                if not explicit and expected:
                    self.assertIn(f"RestrictionInSeconds={expected}\n",game.read_text())

    @unittest.skipUnless(sys.platform.startswith("linux"), "Guest file locking")
    def test_file_relay_during_restart(self):
        import fcntl
        from unittest.mock import patch
        import control
        (self.root/"world-id").write_text("fixture")
        (self.root/"project-id").write_text("a"*32)
        with (self.root/"control.lock").open("a") as held, patch.object(control,"world") as w, patch.object(control,"web_tools") as web:
            fcntl.flock(held, fcntl.LOCK_EX)
            w.PRIVATE = self.root
            w.OWNER = control.socket.gethostname()
            w.profile.return_value = {"address":"127.0.0.1"}
            web.create_link.return_value = {"ok":True}
            request={"tool":"fileBrowser","client":"127.0.0.1"}
            self.assertTrue(control.invoke("web-link","fixture",None,"127.0.0.1",request)["ok"])
            web.start_file_browser.assert_called_once()
            with self.assertRaises(ValueError):
                control.invoke("web-link","another",None,"127.0.0.1",request)
            web.start_file_browser.assert_called_once()

    def test_atlas_repair_stops_stale_service_even_without_installed_bundle(self):
        import hashlib
        from io import BytesIO
        from types import SimpleNamespace
        from unittest.mock import Mock, patch
        import atlas_control

        payload = b"test-archive"
        request = {"sizeBytes": len(payload), "sha256": hashlib.sha256(payload).hexdigest()}
        target = self.root / "runtime-fixture"
        active = True

        def stop():
            nonlocal active
            active = False

        def verify(project):
            self.assertEqual(project, "fixture")
            self.assertFalse(active)
            self.assertTrue(target.is_dir())
            return {"enabled": True, "phase": "ready"}

        with patch.object(atlas_control, "data", return_value=self.root), \
             patch.object(atlas_control, "runtime", return_value=target), \
             patch.object(atlas_control, "available_runtime", return_value=None), \
             patch.object(atlas_control, "extract"), patch.object(atlas_control, "stop", side_effect=stop) as stop_unit, \
             patch.object(atlas_control, "subprocess", Mock(run=lambda *args, **kwargs: SimpleNamespace(returncode=0 if active else 3))), \
             patch.object(atlas_control, "state", side_effect=verify):
            result = atlas_control.install("fixture", request, BytesIO(payload))

        stop_unit.assert_called_once_with()
        self.assertEqual(result["phase"], "ready")

    @unittest.skipUnless(sys.platform.startswith("linux"), "Guest CPU affinity")
    def test_aggregate_cpu_quota(self):
        from unittest.mock import patch
        import atlas_control
        sys.path.insert(0, str(ROOT/"app/tools/VmMapHelper"))
        import package
        for cpus in (1,4,16,32):
            spec=package.deployment(dict(guestCpus=cpus, namespace="test",dbPod="test"))
            deployment=spec["items"][-1]["spec"]
            self.assertEqual(deployment["replicas"],1)
            containers=deployment["template"]["spec"]["containers"]
            self.assertEqual(sum(int(c["resources"]["limits"]["cpu"][:-1]) for c in containers),50*cpus)
            with patch.object(atlas_control,"ready",side_effect=[None,True]), patch.object(atlas_control,"enabled",return_value=True), patch.object(atlas_control,"available_runtime",return_value=self.root), patch.object(atlas_control.os,"sched_getaffinity",return_value=set(range(cpus))), patch.object(atlas_control.subprocess,"run") as run:
                run.return_value.returncode=1
                atlas_control.start("test")
                self.assertIn(f"--property=CPUQuota={5*cpus}%",run.call_args_list[1].args[0])
