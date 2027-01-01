import json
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


class NextGenServerNameTests(unittest.TestCase):
    def setUp(self):
        temporary = self.enterContext(TemporaryDirectory())
        private = Path(temporary)
        self.world_id = "sh-0123456789abcdef-abcdef"
        self.profile_file = private / "setup-profile.json"
        self.profile = {"name": "Original", "region": "Europe", "tokenIndex": 3}
        self.profile_file.write_text(json.dumps(self.profile), encoding="utf-8")
        (private / "world-id").write_text(self.world_id)
        (private / "project-id").write_text("0" * 32)
        self.enterContext(patch.object(control.os, "geteuid", return_value=0, create=True))
        self.enterContext(patch.object(control.socket, "gethostname", return_value=control.world.OWNER))
        self.enterContext(patch.object(control.world, "PRIVATE", private))
        self.enterContext(patch.object(control.world, "installed_template", return_value={}))
        self.enterContext(patch.object(control.world, "lifecycle_partitions", return_value={}))
        self.enterContext(patch.object(control.world, "profile", return_value={
            "name": "Original", "region": "Europe", "address": "172.27.188.26", "gamePortBase": 7777,
        }))
        self.enterContext(patch.object(control.warm_maps, "preferences", return_value=set()))
        self.enterContext(patch.object(control.warm_maps, "queue_state", return_value={}))
        self.enterContext(patch.object(control.Path, "read_text", self.read_text(control.Path.read_text)))
        self.enterContext(patch.object(control.update_status, "read", side_effect=ValueError))
        self.enterContext(patch.object(control.update_install, "journal", return_value={}))
        self.enterContext(patch.object(control.world_restart, "read", return_value={}))
        self.run = self.enterContext(patch.object(control.subprocess, "run", return_value=SimpleNamespace(stdout="")))

    @staticmethod
    def read_text(original):
        def read(path, *args, **kwargs):
            if path.as_posix() == "/proc/uptime":
                return "10.0 0.0"
            return original(path, *args, **kwargs)
        return read

    def test_stopped_rename_preserves_profile_fields_and_does_not_start(self):
        result = control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": " Renamed ", "stoppedOnly": True})
        self.assertEqual(result["newName"], "Renamed")
        self.assertEqual(json.loads(self.profile_file.read_text()), {**self.profile, "name": "Renamed"})
        self.assertEqual(self.run.call_count, 1)
        self.assertEqual(self.run.call_args.args[0][:2], ["podman", "ps"])

    def test_stale_stopped_rename_cannot_restart_a_running_world(self):
        self.run.return_value = SimpleNamespace(stdout="dst-" + "0" * 32 + "-gateway|running|5")
        with self.assertRaisesRegex(ValueError, "no longer stopped"):
            control.invoke("server-rename", self.world_id, None, "172.27.188.26",
                           {"name": "Renamed", "stoppedOnly": True})
        self.assertEqual(self.run.call_count, 1)
        self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def test_invalid_name_refused_before_guest_operations(self):
        with self.assertRaisesRegex(ValueError, "printable characters"):
            control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Line\nbreak"})
        self.run.assert_not_called()
        self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def test_older_world_without_setup_profile_retains_the_runtime_region_and_slot(self):
        self.profile_file.unlink()
        result = control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Renamed"})
        self.assertEqual(result["newName"], "Renamed")
        self.assertEqual(json.loads(self.profile_file.read_text()), {"name": "Renamed", "region": "Europe", "tokenIndex": 1})

    def test_running_rename_with_connected_player_refuses_before_stopping(self):
        prefix = "dst-" + "0" * 32
        self.run.return_value = SimpleNamespace(stdout=f"{prefix}-gateway|running|5\n{prefix}-postgres|running|5\n")
        with patch.object(control.world, "psql", return_value="f"), patch.object(control.world, "owned") as owned:
            with self.assertRaisesRegex(ValueError, "fully logged out"):
                control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Renamed"})
            owned.assert_not_called()
        self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def test_operator_restart_can_stop_maps_during_a_director_outage(self):
        prefix = "dst-" + "0" * 32
        game = f"{prefix}-game-1"
        states = {f"{prefix}-{role}": ("running", 5) for role in ("gateway", "postgres")}
        states[game] = ("running", 5)
        with patch.object(control.world, "lifecycle_partitions", return_value={1: "Survival_1"}), \
                patch.object(control.world, "container_states", return_value=states), \
                patch.object(control.world, "psql", return_value="[]"), \
                patch.object(control, "stop_battlegroup_containers") as stop, \
                patch.object(control.map_demand, "stop_adapter"), \
                patch.object(control.warm_maps, "reset_queue"), \
                patch.object(control.restart_schedule, "notify"):
            with self.assertRaisesRegex(ValueError, "fresh zero-player report"):
                control.invoke("restart", self.world_id, None, "172.27.188.26")
            stop.assert_not_called()
            self.run.return_value = SimpleNamespace(returncode=0, stderr="")
            control.invoke("restart", self.world_id, None, "172.27.188.26", {"operator": True})
        self.assertEqual(stop.call_args.args[1], [game])
        self.assertIn("start", self.run.call_args.args[0])

    def test_failed_map_stop_recovers_original_profile_for_name_and_access(self):
        prefix = "dst-" + "0" * 32
        running = {prefix + "-gateway": ("running", 5)}
        for action, payload in [("server-rename", {"name": "Renamed"}),
                                ("player-access-save", {"publicAddress": "8.8.4.4"})]:
            with self.subTest(action=action), \
                    patch.object(control.world, "container_states", side_effect=[running, running, {}]), \
                    patch.object(control, "stop_battlegroup_containers", side_effect=control.MapShutdownError("partition 1")), \
                    patch.object(control.warm_maps, "reset_queue"), patch.object(control.warm_maps, "queue"):
                self.run.reset_mock()
                self.run.return_value = SimpleNamespace(returncode=0, stderr="")
                with self.assertRaisesRegex(ValueError, "partition 1.*starting with its previous settings"):
                    control.invoke(action, self.world_id, None, "172.27.188.26", payload)
                self.run.assert_called_once()
                self.assertIn("start", self.run.call_args.args[0])
                self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def deep_desert_fixture(self):
        stock = {"partitions": [
            dict(id=1, map="Survival_1", dimension=0, blocked=False),
            dict(id=8, map="DeepDesert_1", dimension=0, blocked=False),
        ]}
        overview = {"baseInfraGB": 3, "ramPerSietchGB": 8, "vmRamGB": 50}
        self.enterContext(patch.object(control.world, "world_template", return_value=stock, create=True))
        self.enterContext(patch.object(control.sietches, "overview", return_value=overview))
        self.enterContext(patch.object(control.world, "owned", return_value={"State": {"Running": True}}))
        self.enterContext(patch.object(control.world, "lifecycle_partitions", return_value={1: "Survival_1", 8: "DeepDesert_1"}))
        self.enterContext(patch.object(control.map_demand, "map_is_empty", return_value=True))
        self.enterContext(patch.object(control.map_demand, "stop_adapter"))
        self.enterContext(patch.object(control.warm_maps, "reset_queue"))
        self.enterContext(patch.object(control.warm_maps, "queue"))
        self.enterContext(patch.object(control.world, "start"))
        self.enterContext(patch.object(control.world, "ready"))
        backup = self.enterContext(patch.object(control.world_backup, "create", return_value={"path": "fixture-backup"}))
        sync = self.enterContext(patch.object(control.sietches, "sync_database"))
        self.run.return_value = SimpleNamespace(returncode=0, stderr="")
        prefix = "dst-" + "0" * 32
        return (
            {prefix + "-gateway": ("running", 5), prefix + "-game-1": ("running", 5)},
            dict(count=1, names=[], applyNames=False, desertCount=2), backup, sync,
        )

    def test_add_second_deep_desert_recovers_without_writing_after_unclean_stop(self):
        running, request, backup, sync = self.deep_desert_fixture()
        with patch.object(control.world, "container_states", side_effect=[running, running, {}]), \
                patch.object(control, "stop_battlegroup_containers", side_effect=control.MapShutdownError("partition 1: exit code 137")):
            with self.assertRaisesRegex(ValueError, "exit code 137.*No settings were changed.*starting with its previous settings"):
                control.invoke("sietches-save", self.world_id, None, "172.27.188.26", request)
        backup.assert_not_called()
        sync.assert_not_called()
        self.assertEqual(control.sietches.settings(control.world.PRIVATE), {"count": 1, "ids": [1], "names": []})
        self.run.assert_called_once()
        self.assertIn("start", self.run.call_args.args[0])

    def test_add_second_deep_desert_waits_when_another_map_is_still_active(self):
        running, request, backup, sync = self.deep_desert_fixture()
        active_map = {"dst-" + "0" * 32 + "-game-8": ("running", 5)}
        with patch.object(control.world, "container_states", side_effect=[running, running, active_map]), \
                patch.object(control, "stop_battlegroup_containers", side_effect=control.MapShutdownError("partition 1")):
            with self.assertRaisesRegex(ValueError, "No settings were changed.*Check Server Overview"):
                control.invoke("sietches-save", self.world_id, None, "172.27.188.26", request)
        backup.assert_not_called()
        sync.assert_not_called()
        self.run.assert_not_called()

    def test_sietch_change_names_partition_waiting_for_population(self):
        running, request, backup, sync = self.deep_desert_fixture()
        running["dst-" + "0" * 32 + "-game-8"] = ("running", 5)
        with patch.object(control.world, "container_states", return_value=running), \
                patch.object(control.map_demand, "map_is_empty", side_effect=lambda row, now: row["partition"] != 8), \
                patch.object(control, "stop_battlegroup_containers") as stop:
            with self.assertRaisesRegex(ValueError, r"fresh zero-player report from DeepDesert_1 \(partition 8\).*then retry"):
                control.invoke("sietches-save", self.world_id, None, "172.27.188.26", request)
        stop.assert_not_called()
        backup.assert_not_called()
        sync.assert_not_called()

    def test_rename_existing_deep_desert_uses_graceful_operator_restart(self):
        running, request, backup, sync = self.deep_desert_fixture()
        prefix = "dst-" + "0" * 32
        running[prefix + "-game-39"] = ("running", 5)
        before = {"count": 1, "ids": [1], "names": ["Makab"], "desertIds": [39],
                  "desertNames": {"39": "Deep Desert PVP"}}
        control.sietches.save(control.world.PRIVATE, before)
        request.update(names=["Makab"], applyNames=True, desertNames={"39": "Deep Desert FB"})
        with patch.object(control.world, "container_states", return_value=running), \
                patch.object(control.world, "lifecycle_partitions", return_value={
                    1: "Survival_1", 8: "DeepDesert_1", 39: "DeepDesert_1"}), \
                patch.object(control.map_demand, "map_is_empty", return_value=False) as empty, \
                patch.object(control, "stop_battlegroup_containers") as stop:
            result = control.invoke("sietches-save", self.world_id, None, "172.27.188.26", request)
        self.assertTrue(result["ok"])
        empty.assert_not_called()
        stop.assert_called_once()
        backup.assert_called_once()
        sync.assert_not_called()
        self.run.assert_called_once()
        self.assertEqual(control.sietches.settings(control.world.PRIVATE),
                         {**before, "desertNames": {"39": "Deep Desert FB"}})

    def test_add_second_deep_desert_after_clean_stop(self):
        running, request, backup, sync = self.deep_desert_fixture()
        with patch.object(control.world, "container_states", return_value=running), \
                patch.object(control, "stop_battlegroup_containers") as stop:
            result = control.invoke("sietches-save", self.world_id, None, "172.27.188.26", request)
        self.assertEqual(result["backup"], "fixture-backup")
        stop.assert_called_once()
        backup.assert_called_once()
        self.assertEqual(sync.call_args.args[-1]["desertIds"], [9])
        self.assertEqual(control.sietches.settings(control.world.PRIVATE)["desertIds"], [9])
        self.run.assert_called_once()

    def test_unclean_map_exit_and_failed_recovery_leave_original_name(self):
        prefix = "dst-" + "0" * 32
        running = {prefix + "-gateway": ("running", 5), prefix + "-game-1": ("running", 5)}
        stopped = {prefix + "-game-1": ("exited", 5)}
        self.run.return_value = SimpleNamespace(returncode=1, stderr="")
        with patch.object(control.world, "lifecycle_partitions", return_value={1: "Survival_1"}), \
                patch.object(control.world, "container_states", side_effect=[running, running, stopped]), \
                patch.object(control.map_demand, "map_is_empty", return_value=True), \
                patch.object(control.world, "owned", side_effect=[
                    {"State": {"Running": True}}, {"State": {"Running": True}},
                    {"State": {"Running": False, "Status": "exited", "ExitCode": 137}},
                ]), patch.object(control.world, "podman") as podman, \
                patch.object(control.warm_maps, "reset_queue"):
            with self.assertRaisesRegex(ValueError, "partitions: 1.*No settings were changed.*Start Battlegroup"):
                control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Renamed"})
            self.assertEqual([call.args[-1] for call in podman.call_args_list], list(running))
            self.run.assert_called_once()
            self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def test_incomplete_shutdown_does_not_start_over_active_map(self):
        prefix = "dst-" + "0" * 32
        running = {prefix + "-gateway": ("running", 5)}
        with patch.object(control.world, "lifecycle_partitions", return_value={1: "Survival_1"}), \
                patch.object(control.world, "container_states", side_effect=[
                    running, running, {prefix + "-game-1": ("running", 5)}]), \
                patch.object(control, "stop_battlegroup_containers", side_effect=control.MapShutdownError("partition 1")), \
                patch.object(control.warm_maps, "reset_queue"):
            with self.assertRaisesRegex(ValueError, "Check Server Overview"):
                control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Renamed"})
            self.run.assert_not_called()
            self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)

    def test_failed_restart_restores_original_profile_and_restarts(self):
        prefix = "dst-" + "0" * 32
        running = SimpleNamespace(stdout=f"{prefix}-gateway|running|5\n{prefix}-postgres|running|5\n")
        stopped = SimpleNamespace(stdout="")
        startup_names = []

        def run(args, **kwargs):
            if args[:2] == ["podman", "ps"]:
                return next(states)
            startup_names.append(json.loads(self.profile_file.read_text())["name"])
            return SimpleNamespace(returncode=1 if len(startup_names) == 1 else 0, stderr="")

        states = iter((running, running, stopped))
        self.run.side_effect = run
        with patch.object(control.world, "psql", return_value="t"), \
                patch.object(control.world, "owned", return_value={"State": {"Running": True}}), \
                patch.object(control.world, "podman"), \
                patch.object(control.map_demand, "stop_adapter"), \
                patch.object(control.warm_maps, "reset_queue"), patch.object(control.warm_maps, "queue"):
            with self.assertRaisesRegex(ValueError, "previous name was restored"):
                control.invoke("server-rename", self.world_id, None, "172.27.188.26", {"name": "Renamed"})
        self.assertEqual(startup_names, ["Renamed", "Original"])
        self.assertEqual(json.loads(self.profile_file.read_text()), self.profile)
