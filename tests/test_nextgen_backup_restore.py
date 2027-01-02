import json
import os
from concurrent.futures import ThreadPoolExecutor
from threading import Event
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


class PortableRestoreTests(unittest.TestCase):
    def test_stock_map_order_can_follow_the_archive_in_either_direction(self):
        facility = "CB_Dungeon_TheFacility"
        shipwreck = "CB_Halloween_Event_Shipwreck_01"
        names = ((facility, shipwreck), (shipwreck, facility))
        for first, second in names:
            with self.subTest(first=first):
                rows = [{"id": 36, "map": first, "dimension": 0},
                        {"id": 37, "map": second, "dimension": 0}]
                stock = {"sha256": "test", "partitions": rows, "world": {"spec": {
                    "database": {"template": {"spec": {"deployment": {"spec": {"worldPartitions": []}}}}},
                    "serverGroup": {"template": {"spec": {"sets": []}}},
                }}}
                archive = {(36, second, 0), (37, first, 0)}
                with patch.object(control.world, "stock_template", return_value=stock), \
                     patch.object(control.world, "world_template", return_value=stock):
                    resolved, mapping = control.world_backup.portable_restore_layout(rows, archive)
                self.assertEqual({(row["id"], row["map"], row["dimension"]) for row in resolved}, archive)
                self.assertEqual(mapping["ids"], {36: 37, 37: 36})

    def test_interrupted_promotion_recovers_mapping_by_database_oid(self):
        for oid, promoted in ((100, False), (101, True)):
            with self.subTest(oid=oid), TemporaryDirectory() as directory:
                private = Path(directory)
                journal = private / control.world.RESTORE_CATALOGUE
                mapping = {"templateSha256": "test", "ids": {"36": 37, "37": 36}}
                journal.write_text(json.dumps({"originalOid": 100, "restoredOid": 101, "mapping": mapping}))
                with patch.object(control.world, "PRIVATE", private), patch.object(control.world, "ASSETS", private), \
                     patch.object(control.world, "database_oid", return_value=oid):
                    control.world.recover_restore_catalogue("database")
                self.assertFalse(journal.exists())
                saved = private / control.world.PARTITION_ASSIGNMENTS
                self.assertEqual(saved.exists(), promoted)
                if promoted:
                    self.assertEqual(json.loads(saved.read_text()), mapping)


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

    def scheduled(self, action):
        return control.invoke(action, self.world_id, None, "172.27.188.26")

    def prepare_restart(self):
        self.patch(control.warm_maps, "reset_queue")
        self.patch(control.restart_schedule, "settings", return_value={"enabled": True, "broadcastLeadMinutes": 0})
        self.patch(control.restart_schedule, "pending_update", return_value=None)
        self.patch(control.restart_schedule, "notify")
        self.patch(control.boot_recovery, "remember")
        self.patch(control, "stop_battlegroup_containers")
        return self.patch(control.restart_schedule, "write_result")

    def queue_behind(self, holder, waiter, before_release):
        # Use real Linux flock on independent descriptors. Events ensure the
        # second job reached the contended lock before releasing the first.
        entered, waiting, release = Event(), Event(), Event()
        flock = control.fcntl.flock

        def observe(fd, flags):
            if entered.is_set() and not release.is_set() and not flags & control.fcntl.LOCK_NB:
                waiting.set()
            return flock(fd, flags)

        def hold(*args, **kwargs):
            entered.set()
            self.assertTrue(release.wait(10))
            return {}

        self.patch(control.fcntl, "flock", side_effect=observe)
        if holder == "restart-tick":
            self.patch(control, "stop_battlegroup_containers", side_effect=hold)
        else:
            method = "create" if holder == "backup-create" else "scheduled_backup"
            self.patch(control.world_backup, method, side_effect=hold)
        with ThreadPoolExecutor(max_workers=2) as pool:
            first = pool.submit(self.scheduled, holder)
            try:
                self.assertTrue(entered.wait(5))
                second = pool.submit(self.scheduled, waiter)
                self.assertTrue(waiting.wait(5))
                self.assertFalse(second.done())
                before_release()
            finally:
                release.set()
            first.result()
            return second.result()

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_restart_waits_for_scheduled_backup_then_runs_once(self):
        result = self.prepare_restart()

        def during_backup():
            self.assertFalse(self.events)
            with self.assertRaisesRegex(ValueError, "already in progress"):
                self.scheduled("backup-create")
            with self.assertRaisesRegex(ValueError, "already in progress"):
                self.scheduled("restart")

        self.queue_behind("backup-tick", "restart-tick", during_backup)
        self.assertEqual(self.events, ["start"])
        result.assert_called_once_with("Battlegroup restarted. Maps are loading.")

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_restart_disconnects_players_after_manual_backup(self):
        result = self.prepare_restart()

        def player_arrives():
            self.containers[self.prefix + "-game-1"] = ("running", 5)
            control.world.lifecycle_partitions.return_value = {1: "HaggaBasin"}
            self.patch(control.player_population, "for_map", return_value={"players": 1})

        reply = self.queue_behind("backup-create", "restart-tick", player_arrives)
        self.assertTrue(reply["restarted"])
        result.assert_called_once_with("Battlegroup restarted. Maps are loading.")
        self.assertEqual(control.stop_battlegroup_containers.call_args.args[1], [self.prefix + "-game-1"])
        self.assertEqual(self.events, ["start"])
        control.player_population.read.assert_not_called()

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_backup_waits_for_scheduled_restart_then_runs_once(self):
        self.prepare_restart()
        backup = self.patch(control.world_backup, "scheduled_backup", return_value={})
        self.queue_behind("restart-tick", "backup-tick", backup.assert_not_called)
        backup.assert_called_once_with(self.world_id, self.database)

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_queued_restart_notice_uses_remaining_lead_and_discards_expired_notice(self):
        self.prepare_restart()
        control.restart_schedule.settings.return_value["broadcastLeadMinutes"] = 10
        broadcast = self.patch(control.game_broadcast, "publish", return_value={})
        clock = self.patch(control, "time", wraps=control.time)
        clock.monotonic.return_value = 100
        self.queue_behind("backup-tick", "restart-notice",
                          lambda: setattr(clock.monotonic, "return_value", 221))
        self.assertEqual(broadcast.call_args.args[1], "generic")
        self.assertIn("8 minutes", broadcast.call_args.args[2]["body"])
        self.assertEqual(broadcast.call_count, 1)
        clock.monotonic.side_effect = [300, 901]
        self.assertTrue(self.scheduled("restart-notice")["skipped"])
        self.assertEqual(broadcast.call_count, 1)

    def assert_generic(self, send, title, body):
        send.assert_called_once()
        broker, command = send.call_args.args
        self.assertEqual(broker, self.prefix + "-rmq-game")
        self.assertEqual(command, {
            "ServerCommand": "ServiceBroadcast", "BroadcastType": "Generic",
            "BroadcastPayload": {"BroadcastDuration": 10, "LocalizedText": [
                {"Key": key, "Title": title, "Body": body} for key in ("en", "en-US")
            ]},
        })

    def test_scheduled_warning_uses_generic_message(self):
        self.prepare_restart()
        send = self.patch(control.game_broadcast, "send_server_command")
        for minutes, unit in [(15, "minutes"), (1, "minute")]:
            with self.subTest(minutes=minutes):
                send.reset_mock()
                control.restart_schedule.settings.return_value["broadcastLeadMinutes"] = minutes
                self.scheduled("restart-notice")
                self.assert_generic(send, "Game Server Restart", f"Server restart scheduled in {minutes} {unit}. All players will be disconnected.")
        self.assertFalse(self.events)

    def test_restart_stops_all_running_maps_without_querying_players(self):
        self.prepare_restart()
        control.restart_schedule.settings.return_value["broadcastLeadMinutes"] = 15
        send = self.patch(control.game_broadcast, "send_server_command")
        control.world.lifecycle_partitions.return_value = {1: "HaggaBasin", 8: "Overmap", 38: "DeepDesert"}
        targets = [self.prefix + "-game-1", self.prefix + "-game-8"]
        for name in targets:
            self.containers[name] = ("running", 5)
        self.patch(control.world, "recent_heartbeats", side_effect=AssertionError("unexpected heartbeat check"))
        control.player_population.read.side_effect = AssertionError("unexpected roster check")
        self.containers[self.prefix + "-director"] = ("running", 4)
        self.assertTrue(self.scheduled("restart-tick")["restarted"])
        self.assertEqual(control.stop_battlegroup_containers.call_args.args[1], targets)
        control.world.psql.assert_not_called()
        send.assert_not_called()
        self.assertEqual(self.events, ["start"])

    def test_scheduled_restart_recovers_after_the_failed_map_has_exited(self):
        result = self.prepare_restart()
        control.world.lifecycle_partitions.return_value = {1: "Survival_1"}
        map_name = self.prefix + "-game-1"
        self.containers[map_name] = ("running", 5)

        def failed_stop(*args):
            self.containers[self.gateway] = ("exited", 5)
            self.containers[map_name] = ("exited", 5)
            raise control.MapShutdownError("Partition 1: exit code 137.")

        control.stop_battlegroup_containers.side_effect = failed_stop
        reply = self.scheduled("restart-tick")

        self.assertTrue(reply["restarted"])
        self.assertIn("exit code 137", reply["shutdownWarning"])
        self.assertIn("restarted after all maps exited", result.call_args.args[0])
        self.assertEqual(self.events, ["start"])

    def test_scheduled_restart_does_not_reopen_a_world_with_a_map_still_stopping(self):
        result = self.prepare_restart()
        control.world.lifecycle_partitions.return_value = {1: "Survival_1"}
        map_name = self.prefix + "-game-1"
        self.containers[map_name] = ("running", 5)

        def failed_stop(*args):
            self.containers[self.gateway] = ("exited", 5)
            self.containers[map_name] = ("stopping", 5)
            raise control.MapShutdownError("Partition 1: timed out.")

        control.stop_battlegroup_containers.side_effect = failed_stop
        with self.assertRaisesRegex(control.MapShutdownError, "timed out"):
            self.scheduled("restart-tick")

        self.assertFalse(self.events)
        result.assert_not_called()

    def test_scheduled_restart_keeps_the_shutdown_error_if_recovery_cannot_start(self):
        result = self.prepare_restart()
        control.world.lifecycle_partitions.return_value = {1: "Survival_1"}
        map_name = self.prefix + "-game-1"
        self.containers[map_name] = ("running", 5)

        def failed_stop(*args):
            self.containers[self.gateway] = ("exited", 5)
            self.containers[map_name] = ("exited", 5)
            raise control.MapShutdownError("Partition 1: exit code 137.")

        control.stop_battlegroup_containers.side_effect = failed_stop
        control.subprocess.run.side_effect = RuntimeError("Startup failed.")

        with self.assertRaisesRegex(ValueError, "exit code 137.*recovery start did not complete"):
            self.scheduled("restart-tick")

        result.assert_not_called()

    def test_manual_restart_still_checks_occupancy(self):
        self.prepare_restart()
        self.containers[self.prefix + "-game-1"] = ("running", 5)
        control.world.lifecycle_partitions.return_value = {1: "HaggaBasin"}
        self.patch(control.player_population, "for_map", return_value={"players": 1})
        with self.assertRaisesRegex(ValueError, "fresh zero-player"):
            self.scheduled("restart")
        control.stop_battlegroup_containers.assert_not_called()

    def test_cancel_uses_generic_message_for_transitioning_map(self):
        self.prepare_restart()
        control.restart_schedule.settings.return_value["broadcastLeadMinutes"] = 15
        send = self.patch(control.game_broadcast, "send_server_command")
        self.containers[self.prefix + "-game-1"] = ("stopping", 5)
        control.world.lifecycle_partitions.return_value = {1: "HaggaBasin"}
        self.assertTrue(self.scheduled("restart-tick")["skipped"])
        self.assert_generic(send, "Game Server Restart Cancelled",
                            "The scheduled restart was cancelled. The server will stay online.")
        control.stop_battlegroup_containers.assert_not_called()
        self.assertFalse(self.events)

    def test_zero_lead_sends_neither_warning_nor_cancellation(self):
        self.prepare_restart()
        send = self.patch(control.game_broadcast, "send_server_command")
        self.assertTrue(self.scheduled("restart-notice")["skipped"])
        self.containers[self.prefix + "-game-1"] = ("stopping", 5)
        control.world.lifecycle_partitions.return_value = {1: "HaggaBasin"}
        self.assertTrue(self.scheduled("restart-tick")["skipped"])
        send.assert_not_called()
        self.assertFalse(self.events)

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_queued_restart_honors_disabled_schedule(self):
        self.prepare_restart()
        reply = self.queue_behind("backup-tick", "restart-tick",
                                  lambda: control.restart_schedule.settings.return_value.update(enabled=False))
        self.assertTrue(reply["skipped"])
        self.assertFalse(self.events)

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_scheduled_update_waits_for_backup_before_checking_build(self):
        self.prepare_restart()
        control.restart_schedule.settings.return_value["applyFuncomUpdates"] = True
        check = control.restart_schedule.pending_update
        check.return_value = {"latestBuild": 123}
        self.patch(control.restart_schedule, "notify_update")
        self.containers[self.prefix + "-game-1"] = ("running", 5)
        control.world.lifecycle_partitions.return_value = {1: "HaggaBasin", 8: "Overmap"}
        apply = self.patch(control.update_install, "apply", return_value={"ok": True, "message": "updated"})
        self.queue_behind("backup-tick", "restart-tick", check.assert_not_called)
        check.assert_called_once()
        apply.assert_called_once()
        self.assertEqual(apply.call_args.kwargs["check"](), check.return_value)
        # A second map started while the new build was staging.
        self.containers[self.prefix + "-game-8"] = ("running", 7)
        apply.call_args.args[3]()
        control.stop_battlegroup_containers.assert_called_once()
        self.assertEqual(control.stop_battlegroup_containers.call_args.args[1],
                         [self.prefix + "-game-1", self.prefix + "-game-8"])
        control.player_population.read.assert_not_called()
        control.world.psql.assert_not_called()

    @unittest.skipIf(os.name == "nt", "Requires Linux flock")
    def test_failed_backup_releases_queue_without_retrying_the_backup(self):
        self.prepare_restart()
        backup = self.patch(control.world_backup, "scheduled_backup", side_effect=ValueError("dump failed"))
        with self.assertRaisesRegex(ValueError, "dump failed"):
            self.scheduled("backup-tick")
        self.scheduled("restart-tick")
        backup.assert_called_once()
        self.assertEqual(self.events, ["start"])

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
