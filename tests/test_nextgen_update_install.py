import json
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
    @staticmethod
    def template(revision, partitions):
        rows = [
            {"map": name, "id": identifier, "dimension": dimension, "blocked": False,
             "definition": {"box": {"min_x": west, "max_x": west + 1}}}
            for name, identifier, dimension, west in partitions
        ]
        blueprint = {"spec": {
            "database": {"template": {"spec": {"deployment": {"spec": {"worldPartitions": [
                {"map": name, "partitions": [{"id": identifier}]}
                for name, identifier, _, _ in partitions
            ]}}}}},
            "serverGroup": {"template": {"spec": {"sets": [
                {"map": name, "partitions": [identifier]} for name, identifier, _, _ in partitions
            ]}}},
        }}
        return {"sha256": revision, "partitions": rows, "world": blueprint}

    def test_staged_renumbering_preserves_world_ids_and_follows_asset_activation(self):
        guest = update_install.world
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            active, stage, later, private = (root / name for name in ("active", "stage", "later", "state"))
            for directory in (active, stage, later, private):
                directory.mkdir()
            (private / "imported-partition-ids.json").write_text(
                json.dumps({"Facility": 37, "Shipwreck": 36}), encoding="utf-8")
            (private / "sietches.json").write_text(
                json.dumps({"count": 1, "ids": [1, 39], "names": []}), encoding="utf-8")
            original = self.template("current", [
                ("Survival_1", 1, 0, 0), ("Overmap", 2, 0, 0),
                ("Facility", 36, 0, 0), ("Shipwreck", 37, 0, 0),
                ("DeepDesert", 8, 0, 0), ("DeepDesert", 9, 0, 1),
            ])
            updated = self.template("updated", [
                ("Survival_1", 101, 0, 0), ("Overmap", 102, 0, 0),
                ("Facility", 46, 0, 0), ("Shipwreck", 47, 0, 0),
                ("DeepDesert", 55, 0, 1), ("DeepDesert", 56, 0, 0),
                ("NewMap", 37, 0, 0), ("OtherMap", 39, 0, 0), ("FreeMap", 3, 0, 0),
            ])
            subsequent = self.template("later", [
                (row["map"], row["id"] + 1000, row["dimension"], row["definition"]["box"]["min_x"])
                for row in updated["partitions"]
            ])
            for directory, template in ((active, original), (stage, updated), (later, subsequent)):
                (directory / "template.json").write_text(json.dumps(template), encoding="utf-8")

            def stock(assets):
                return json.loads((assets / "template.json").read_text(encoding="utf-8"))

            def exchange_assets():
                scratch = root / "exchange"
                active.rename(scratch)
                stage.rename(active)
                scratch.rename(stage)

            with (patch.object(guest, "ASSETS", active), patch.object(guest, "PRIVATE", private),
                  patch.object(guest, "stock_template", side_effect=stock)):
                original_ids = guest.lifecycle_partitions()
                reconciled = update_install.stage_partitions(stage)
                self.assertEqual(guest.lifecycle_partitions(), original_ids)
                ids = guest.lifecycle_partitions(reconciled)
                self.assertEqual(ids, {**original_ids, 3: "FreeMap", 4: "NewMap", 5: "OtherMap"})
                self.assertNotIn(39, ids)
                self.assertEqual({row["definition"]["box"]["min_x"]: row["id"]
                                  for row in reconciled["partitions"] if row["map"] == "DeepDesert"},
                                 {0: 8, 1: 9})
                spec = reconciled["world"]["spec"]
                groups = spec["database"]["template"]["spec"]["deployment"]["spec"]["worldPartitions"]
                sets = spec["serverGroup"]["template"]["spec"]["sets"]
                self.assertEqual({item["id"]: group["map"] for group in groups for item in group["partitions"]}, ids)
                self.assertEqual({part: group["map"] for group in sets for part in group["partitions"]}, ids)
                exchange_assets()
                self.assertEqual(guest.lifecycle_partitions(), ids)
                self.assertEqual(guest.lifecycle_partitions(update_install.stage_partitions(later)), ids)
                exchange_assets()
                self.assertEqual(guest.lifecycle_partitions(), original_ids)
                self.assertFalse((active / guest.PARTITION_ASSIGNMENTS).exists())

    def test_staged_update_refuses_removed_or_ambiguous_saved_partitions(self):
        current = self.template("old", [("Facility", 37, 0, 0), ("Shipwreck", 36, 0, 0)])
        for rows in ([("Facility", 46, 0, 0)], [
            ("Facility", 46, 0, 0), ("Facility", 47, 0, 0), ("Shipwreck", 48, 0, 0),
        ]):
            with self.subTest(rows=rows), self.assertRaisesRegex(ValueError, "saved map partition identity"):
                update_install.reconcile_partitions(current, self.template("new", rows), [])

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
            self.enterContext(patch.object(update_install, "validate_assets", return_value=("migration", [{"id": 1, "map": "test", "dimension": 0}], "12")))
            self.enterContext(patch.object(update_install.world, "start"))
            self.enterContext(patch.object(update_install.world, "ready"))
            self.enterContext(patch.object(update_install.world, "psql", side_effect=["t", "1|test|0"]))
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
        old_partition = {"id": 37, "map": "Facility", "dimension": 0}
        new_partition = {"id": 3, "map": "NewMap", "dimension": 0, "blocked": False, "definition": {}}
        for scenario in ("success", "startup failure", "database renumbered"):
            with self.subTest(scenario=scenario), TemporaryDirectory() as temporary:
                startup_error = ValueError("Updated battlegroup could not start.") if scenario == "startup failure" else None
                migrated_id = 46 if scenario == "database renumbered" else 37
                db_results = ["t", "37|Facility|0", f"{migrated_id}|Facility|0", "", "37|Facility|0\n3|NewMap|0"]
                with (
                    patch.object(update_install.world, "ROOT", Path(temporary)),
                    patch.object(update_install.world, "PRIVATE", Path(temporary)),
                    patch.object(update_install.shutil, "disk_usage", return_value=SimpleNamespace(free=20 * 1024**3)),
                    patch.object(update_install.subprocess, "run"),
                    patch.object(update_install.update_status, "version", return_value="12"),
                    patch.object(update_install, "validate_assets",
                                 return_value=("migration", [old_partition, new_partition], "12")),
                    patch.object(update_install, "saved_world_state", return_value={"players": "preserved"}),
                    patch.object(update_install.world, "start"),
                    patch.object(update_install.world, "ready"),
                    patch.object(update_install.world, "psql", side_effect=db_results) as psql,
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

                    if scenario == "database renumbered":
                        with self.assertRaisesRegex(ValueError, "did not preserve the selected world"):
                            apply()
                        asset_exchange.assert_not_called()
                        database_exchange.assert_not_called()
                        start.assert_called_once_with()
                        self.assertEqual(update_install.progress()["phase"], "error")
                        continue
                    if startup_error:
                        with self.assertRaisesRegex(ValueError, "Updated battlegroup could not start"):
                            apply()
                        expected = ["starting", "rolling-back", "rolled-back"]
                    else:
                        self.assertTrue(apply()["ok"])
                        expected = ["starting", "done"]

                    partition_insert = psql.call_args_list[3].args[1]
                    self.assertIn("VALUES (3,'NewMap'", partition_insert)
                    self.assertNotIn("VALUES (37,'Facility'", partition_insert)
                    progress = update_install.progress()
                    self.assertEqual([step["phase"] for step in progress["steps"]][-len(expected):], expected)
                    self.assertFalse(progress["running"])
                    self.assertFalse(progress["recoveryRequired"])
                    self.assertEqual(asset_exchange.call_count, 2 if startup_error else 1)
                    self.assertEqual(database_exchange.call_count, 2 if startup_error else 1)

    def test_tank_update_prepares_both_builds_and_keeps_the_rollback_payload(self):
        from hashlib import sha256
        from shutil import copyfile

        tanks = update_install.regis_tanks
        current, target = "2205802", "2207598"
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
