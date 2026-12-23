import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
if os.name == "nt":
    with patch.dict(sys.modules, {
        "fcntl": SimpleNamespace(flock=lambda *_: None, LOCK_EX=1, LOCK_NB=2),
        "pwd": SimpleNamespace(),
    }):
        import control
else:
    import control


class NextGenRestoreTests(unittest.TestCase):
    def setUp(self):
        private = Path(self.enterContext(TemporaryDirectory()))
        self.world_id = "sh-0123456789abcdef-abcdef"
        self.prefix = "dst-" + "0" * 32
        self.database = self.prefix + "-postgres"
        self.gateway = self.prefix + "-gateway"
        self.archive = "dst-nextgen-20261211T000000Z-12345678.backup"
        (private / "world-id").write_text(self.world_id)
        (private / "project-id").write_text("0" * 32)
        (private / "backups").mkdir()
        (private / "backups" / self.archive).touch()
        self.events = []
        self.containers = {self.gateway: ("running", 5), self.database: ("running", 5)}
        self.patch(control.os, "geteuid", return_value=0, create=True)
        self.patch(control.socket, "gethostname", return_value=control.world.OWNER)
        self.patch(control.world, "PRIVATE", new=private)
        self.patch(control.world, "installed_template", return_value={"world": {}, "partitions": []})
        self.patch(control.world, "lifecycle_partitions", return_value={})
        self.patch(control.world, "profile", return_value={"name": "Lab", "address": "172.27.188.26",
                                                         "region": "North America", "gamePortBase": 7777})
        self.patch(control.world, "container_states", side_effect=lambda: self.containers)
        self.patch(control.world, "psql", return_value="t")
        self.patch(control.world, "owned", side_effect=self.owned)
        self.patch(control.world, "podman", side_effect=self.stop)
        self.patch(control.player_population, "read", return_value={})
        self.patch(control.map_demand, "stop_adapter")
        self.patch(control.warm_maps, "queue")
        self.patch(control.update_status, "read", side_effect=ValueError)
        self.patch(control.update_install, "journal", return_value={})
        self.patch(control.world_restart, "read", return_value={})
        self.patch(control.subprocess, "run", side_effect=self.start)
        original_read = Path.read_text
        self.patch(Path, "read_text", lambda path, *args, **kwargs:
                   "10.0 0.0" if path.as_posix() == "/proc/uptime" else original_read(path, *args, **kwargs))
        self.patch(control.world_backup, "restore", side_effect=self.restore_database)

    def patch(self, target, name, *args, **kwargs):
        return self.enterContext(patch.object(target, name, *args, **kwargs))

    def owned(self, kind, name):
        return {"State": {"Running": name in self.containers}} if name in (self.gateway, self.database) else None

    def stop(self, operation, *arguments):
        if operation == "stop":
            name = arguments[-1]
            self.containers.pop(name)
            self.events.append("stop:" + name)

    def restore_database(self, name, request, *, partitions, network):
        self.assertEqual(name, self.database)
        self.assertFalse(self.containers)
        self.assertEqual(partitions, [])
        self.assertEqual(network, self.prefix + "-network")
        self.events.append("restore")
        return {"path": request["path"], "safetyBackup": "retained.backup"}

    def start(self, args, **kwargs):
        self.events.append("start")
        return SimpleNamespace(returncode=0, stderr="")

    def restore(self, archive=None):
        return control.invoke("backup-restore", self.world_id, None, "172.27.188.26",
                              {"confirm": "RESTORE", "path": archive or self.archive})

    def test_restore_running_world_stops_restores_and_restarts(self):
        result = self.restore()
        self.assertEqual(self.events, ["stop:" + self.gateway, "stop:" + self.database, "restore", "start"])
        self.assertEqual(result["safetyBackup"], "retained.backup")
        self.assertTrue(result["restarted"])

    def test_restore_stopped_world_leaves_it_stopped(self):
        self.containers.clear()
        result = self.restore()
        self.assertEqual(self.events, ["restore"])
        self.assertFalse(result["restarted"])

    def test_missing_archive_and_online_players_refuse_before_shutdown(self):
        with self.assertRaisesRegex(ValueError, "not found"):
            self.restore("dst-nextgen-20261211T000001Z-12345678.backup")
        control.world.psql.return_value = "f"
        with self.assertRaisesRegex(ValueError, "fully logged out"):
            self.restore()
        self.assertEqual(self.events, [])

    def test_restore_error_restarts_the_running_world(self):
        control.world_backup.restore.side_effect = ValueError("Invalid restore archive.")
        with self.assertRaisesRegex(ValueError, "Invalid restore archive"):
            self.restore()
        self.assertEqual(self.events, ["stop:" + self.gateway, "stop:" + self.database, "start"])

    def test_saved_director_settings_read_while_the_operation_lock_blocks_writes(self):
        self.patch(control.fcntl, "flock", side_effect=BlockingIOError)
        self.patch(control.map_memory, "stock_limits", return_value={})
        self.patch(control.map_memory, "overrides", return_value={})
        self.patch(control.director_settings, "review_blueprint", return_value={})
        snapshot = self.patch(control.director_settings, "snapshot", return_value={"revision": "saved"})

        result = control.invoke("director-settings-read", self.world_id, None, "172.27.188.26")
        self.assertEqual(result["revision"], "saved")
        self.assertIsNone(snapshot.call_args.args[3])
        with self.assertRaisesRegex(ValueError, "operation is already in progress"):
            control.invoke("director-settings-save", self.world_id, None, "172.27.188.26", {"revision": "saved"})
        snapshot.assert_called_once()

    def test_enabling_management_restarts_the_running_ubuntu_battlegroup(self):
        control.user_ini.preference(control.world.PRIVATE, {"enabled": False})
        self.patch(control.warm_maps, "reset_queue")
        self.patch(control.restart_schedule, "settings", return_value={})
        self.patch(control.restart_schedule, "notify")
        self.patch(control.boot_recovery, "remember")
        result = control.invoke("ini-preference", self.world_id, None, "172.27.188.26",
                                {"enabled": True, "restartConfirmed": True})
        self.assertEqual(self.events, ["stop:" + self.gateway, "stop:" + self.database, "start"])
        self.assertTrue(result["enabled"])
        self.assertTrue(result["restartStarted"])
        self.assertTrue(control.user_ini.preference(control.world.PRIVATE)["enabled"])

    def test_enabling_management_leaves_a_stopped_ubuntu_battlegroup_stopped(self):
        self.containers.clear()
        control.user_ini.preference(control.world.PRIVATE, {"enabled": False})
        result = control.invoke("ini-preference", self.world_id, None, "172.27.188.26",
                                {"enabled": True, "restartConfirmed": True})
        self.assertFalse(result["restartStarted"])
        self.assertTrue(result["enabled"])
        self.assertEqual(self.events, [])


class RestorePartitionsTests(unittest.TestCase):
    catalogue = [
        {"id": identifier, "map": name, "dimension": 0, "definition": {}, "blocked": False}
        for identifier, name in ((1, "Survival_1"), (41, "PolarCap_1"), (99, "FutureMap"))
    ]

    def test_old_backup_keeps_migrated_rows_and_adds_missing_official_ids(self):
        before = {(1, "Survival_1", 0)}
        migrated = before | {(41, "PolarCap_1", 0)}
        final = migrated | {(99, "FutureMap", 0)}
        world = control.world_backup.world
        with (patch.object(world, "database_partitions", side_effect=[before, migrated, final]),
              patch.object(world, "psql", return_value="7") as psql,
              patch.object(world, "inventory", return_value={}),
              patch.object(world, "image", return_value="official-updater"),
              patch.object(world, "migrate_database") as migrate):
            control.world_backup.reconcile_restore_partitions("database", "stage", "network", self.catalogue)
        migrate.assert_called_once_with("database", "network", "official-updater", "stage")
        statements = [call.args[1] for call in psql.call_args_list if "INSERT INTO" in call.args[1]]
        self.assertEqual(len(statements), 1)
        self.assertIn("(99,'FutureMap'", statements[0])
        self.assertNotIn("(41,'PolarCap_1'", statements[0])
        self.assertIn("GREATEST", statements[0])

    def test_conflicting_backup_ids_fail_before_migration(self):
        world = control.world_backup.world
        with (patch.object(world, "database_partitions", return_value={(41, "DifferentMap", 0)}),
              patch.object(world, "migrate_database") as migrate):
            with self.assertRaisesRegex(ValueError, "assignments differ"):
                control.world_backup.reconcile_restore_partitions("database", "stage", "network", self.catalogue)
        migrate.assert_not_called()

    def test_full_start_repairs_missing_map_rows_and_skips_writes_when_complete(self):
        world = control.world
        before = {(1, "Survival_1", 0)}
        after = before | {(41, "PolarCap_1", 0), (99, "FutureMap", 0)}
        with (patch.object(world, "database_partitions", side_effect=[before, after]),
              patch.object(world, "psql") as psql):
            world.repair_startup_partitions("database", self.catalogue)
            world.repair_startup_partitions("database", self.catalogue)
        psql.assert_called_once()
        sql = psql.call_args.args[1]
        self.assertIn("(41,'PolarCap_1'", sql)
        self.assertIn("(99,'FutureMap'", sql)
        self.assertNotIn("(1,'Survival_1'", sql)
