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
