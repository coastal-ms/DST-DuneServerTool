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

    def test_update_records_the_restart_and_the_result_of_an_actual_rollback(self):
        for startup_error in (None, ValueError("Updated battlegroup could not start.")):
            with self.subTest(startup_error=startup_error), TemporaryDirectory() as temporary:
                with (
                    patch.object(update_install.world, "ROOT", Path(temporary)),
                    patch.object(update_install.world, "PRIVATE", Path(temporary)),
                    patch.object(update_install.shutil, "disk_usage", return_value=SimpleNamespace(free=20 * 1024**3)),
                    patch.object(update_install.subprocess, "run"),
                    patch.object(update_install.update_status, "version", return_value="12"),
                    patch.object(update_install, "validate_assets", return_value=("migration", [{"id": 1, "map": "test"}], "12")),
                    patch.object(update_install, "saved_world_state", return_value={"players": "preserved"}),
                    patch.object(update_install.world, "start"),
                    patch.object(update_install.world, "ready"),
                    patch.object(update_install.world, "psql", side_effect=["t", "1|test"]),
                    patch.object(update_install.world, "podman"),
                    patch.object(update_install.world, "migrate_database"),
                    patch.object(update_install.world_backup, "create", return_value={"path": "backup"}),
                    patch.object(update_install.world_backup, "archive_path", return_value=Path(os.devnull)),
                    patch.object(update_install.world_restart, "database_identity", return_value=("cluster", ("old", "new"))),
                    patch.object(update_install.world_restart, "exchange") as database_exchange,
                    patch.object(update_install, "asset_exchange") as asset_exchange,
                ):
                    start = Mock(side_effect=[startup_error, None])
                    def apply():
                        return update_install.apply(
                            "test-world", "test-db", "test-network", Mock(), start, True,
                            stage_download=Mock(),
                            check=lambda: {"updateAvailable": True, "installedBuild": "10", "latestBuild": "12"},
                        )

                    if startup_error:
                        with self.assertRaisesRegex(ValueError, "Updated battlegroup could not start"):
                            apply()
                        expected = ["starting", "rolling-back", "rolled-back"]
                    else:
                        self.assertTrue(apply()["ok"])
                        expected = ["starting", "done"]

                    progress = update_install.progress()
                    self.assertEqual([step["phase"] for step in progress["steps"]][-len(expected):], expected)
                    self.assertFalse(progress["running"])
                    self.assertFalse(progress["recoveryRequired"])
                    self.assertEqual(asset_exchange.call_count, 2 if startup_error else 1)
                    self.assertEqual(database_exchange.call_count, 2 if startup_error else 1)

    def test_tank_update_prepares_both_builds_and_keeps_the_rollback_payload(self):
        from hashlib import sha256
        import json
        from shutil import copyfile

        tanks = update_install.regis_tanks
        current, target = "2196818", "2205802"
        image = f"registry.funcom.com/funcom/self-hosting/seabass-server:{target}-0-shipping"
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            old_job = "a" * 32
            old = root / "regis-verified" / old_job
            old.mkdir(parents=True)
            for name in tanks.PACKAGE_FILES | {"server"}:
                (old / name).write_bytes(name.encode())
            old_hashes = {path.name: tanks.digest(path) for path in old.iterdir()}
            old_state = {"enabled": True, "build": current, "job": old_job, "hashes": old_hashes}
            tanks.write_state(root, old_state)
            clean = root / "stock-server"
            clean.write_bytes(b"stock-vehicle")
            (root / "regis-update-recipe.json").write_text(json.dumps({
                "baseImage": image, "sites": [[0, b"stock".hex(), b"tanks".hex()]],
                "cleanExecutableSha256": tanks.digest(clean),
                "patchedExecutableSha256": sha256(b"tanks-vehicle").hexdigest(),
            }), encoding="utf-8")
            guest = SimpleNamespace(PRIVATE=root, SCRIPTS=root)
            package_hashes = {name: old_hashes[name] for name in tanks.PACKAGE_FILES}
            old_mounts = tanks.mounts(root, current, 1)
            with (
                patch.object(tanks, "stock_image", return_value=image.replace(target, current)),
                patch.object(tanks, "approved_recipe", side_effect=lambda recipe, build: recipe),
                patch.object(tanks, "package_hashes", return_value=package_hashes.copy()),
                patch.object(tanks, "utility", side_effect=lambda world, ref, folder, args: copyfile(clean, folder / "server")) as utility,
            ):
                progress = Mock()
                tanks.prepare_update(guest, image, progress)
                utility.assert_called_once()
                progress.assert_called_once()
                self.assertEqual(tanks.mounts(root, current, 1), old_mounts)
                new_mounts = tanks.mounts(root, target, 1)
                self.assertEqual(new_mounts[tanks.BINARY].read_bytes(), b"tanks-vehicle")
                self.assertEqual(old_mounts[tanks.BINARY].read_bytes(), b"server")
                self.assertEqual(tanks.mounts(root, target, 2), {})
                for build in (current, target):
                    self.assertTrue(tanks.status(root, build)["compatible"])
                tanks.prepare_update(guest, image, progress)
                utility.assert_called_once()

                old_overlay = next(path for key, path in old_mounts.items() if key != tanks.BINARY)
                old_overlay.write_bytes(b"changed")
                with self.assertRaisesRegex(ValueError, "did not verify"):
                    tanks.mounts(root, current, 1)

    def test_incompatible_tank_update_fails_before_any_server_image_is_patched(self):
        tanks = update_install.regis_tanks
        with TemporaryDirectory() as temporary:
            guest = SimpleNamespace(PRIVATE=Path(temporary))
            tanks.write_state(guest.PRIVATE, {"enabled": True})
            with (
                patch.object(tanks, "stock_image", return_value=""),
                patch.object(tanks, "utility") as utility,
                self.assertRaisesRegex(ValueError, "no verified Regis Tank recipe"),
            ):
                tanks.prepare_update(guest, "registry.funcom.com/funcom/self-hosting/seabass-server:9999999-0-shipping", Mock())
            utility.assert_not_called()
            self.assertEqual(tanks.read_state(guest.PRIVATE), {"enabled": True})
