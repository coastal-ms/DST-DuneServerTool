import os
from tempfile import TemporaryDirectory
from pathlib import Path
import sys
from threading import Barrier
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
if os.name == "nt":
    with patch.dict(sys.modules, {"fcntl": SimpleNamespace(), "pwd": SimpleNamespace()}):
        import control
else:
    import control


class DiagnosticExportTests(unittest.TestCase):
    def test_director_snapshots_do_not_displace_login_events(self):
        snapshot = '2026-12-31T22:10:00Z {"apiVersion":"example","kind":"BattleGroup","data":"' + 'x' * 62000 + '"}\n'
        log = '2026-12-31T22:09:58Z login request fixture-private director-private\n' + snapshot * 3 + '2026-12-31T22:12:00Z queue status'
        with TemporaryDirectory() as tmp, patch.object(control.world, "PRIVATE", Path(tmp)), \
                patch.object(control.world, "owned", return_value=True), \
                patch.object(control.subprocess, "run", return_value=SimpleNamespace(returncode=0, stdout=log.encode())) as run:
            Path(tmp, "gateway-api.key").write_text("fixture-private")
            Path(tmp, "director-login.secret").write_text("director-private")
            result = control.export_logs(["example-director", "example-gateway"])
        self.assertIn("2000", run.call_args_list[0].args[0])
        self.assertIn("250", run.call_args_list[1].args[0])
        self.assertIn("login request [redacted]", result)
        self.assertNotIn("fixture-private", result)
        self.assertNotIn("director-private", result)
        self.assertEqual(result.count("snapshot omitted"), 3)
        self.assertEqual(result.count("queue status"), 2)
        self.assertLess(len(result), 129 * 1024)

    def test_preserves_other_json_and_incomplete_lines(self):
        log = 'time {"kind":"BattleGroup","error":\ntime {"kind":"Login","name":"BattleGroup"}'
        self.assertEqual(control.director_diagnostic_log(log), log)


class NextGenShutdownTests(unittest.TestCase):
    def setUp(self):
        self.services = ["gateway", "director", "text-router", "rmq-game", "rmq-admin", "postgres"]
        self.maps = ["world-game-1", "world-game-2", "world-game-8"]
        self.states = {name: {"Running": True, "Status": "running"} for name in self.services + self.maps}
        self.stopped = []
        self.ready_to_exit = Barrier(len(self.maps), timeout=5)
        self.exit_codes = {}
        self.command_errors = set()
        self.enterContext(patch.object(control.world, "owned", side_effect=self.inspect))
        self.podman = self.enterContext(patch.object(control.world, "podman", side_effect=self.stop))

    def inspect(self, kind, name):
        self.assertEqual(kind, "container")
        return {"State": self.states[name].copy()}

    def stop(self, action, time_flag, grace, name, timeout=None):
        self.assertEqual((action, time_flag), ("stop", "--time"))
        if name in self.maps:
            self.assertEqual((grace, timeout), ("60", 75))
            self.assertFalse(self.states["gateway"]["Running"])
            self.assertTrue(all(self.states[service]["Running"] for service in self.services[1:]))
            self.ready_to_exit.wait()
        else:
            self.assertEqual((grace, timeout), ("15", None))
        if name in self.command_errors:
            raise RuntimeError("Podman stop failed")
        self.states[name].update(Running=False, Status="exited", ExitCode=self.exit_codes.get(name, 0))
        self.stopped.append(name)
        if name in self.services[1:]:
            self.assertTrue(all(not self.states[map_name]["Running"] for map_name in self.maps))

    def test_stops_maps_concurrently_between_gateway_and_shared_services(self):
        self.exit_codes[self.maps[0]] = 143
        control.stop_battlegroup_containers(self.services, self.maps)
        self.assertEqual(self.stopped[0], "gateway")
        self.assertCountEqual(self.stopped[1:4], self.maps)
        self.assertEqual(self.stopped[4:], self.services[1:])

    def test_reports_timeout_and_confirmed_memory_kill_separately(self):
        self.states[self.maps[0]]["OOMKilled"] = True
        def timed_stop(*args, **kwargs):
            if args[-1] == self.maps[1]:
                self.ready_to_exit.wait()
                raise control.subprocess.TimeoutExpired("stop", 75)
            self.stop(*args, **kwargs)
        self.podman.side_effect = timed_stop
        with self.assertRaises(control.MapShutdownError) as error:
            control.stop_battlegroup_containers(self.services, self.maps)
        self.assertIn("1: out of memory", str(error.exception))
        self.assertIn("2: timed out", str(error.exception))
        self.assertTrue(all(self.states[service]["Running"] for service in self.services[1:]))

    def test_exit_137_reports_elapsed_stop_time_without_inventing_a_cause(self):
        name = self.maps[0]
        def stop_one(*args, **kwargs):
            self.states[name].update(Running=False, Status="exited", ExitCode=137)

        self.podman.side_effect = stop_one
        with patch.object(control.time, "monotonic", side_effect=(15.0, 75.25)):
            reason = control.stop_map_for_shutdown(name)

        self.assertEqual(reason, "exit code 137 after 60.2s (grace period 60s)")
        self.podman.assert_called_once_with("stop", "--time", "60", name, timeout=75)

    def test_waits_for_all_maps_and_keeps_services_when_any_fail(self):
        self.exit_codes[self.maps[0]] = 137
        self.command_errors.add(self.maps[1])
        with self.assertRaisesRegex(ValueError, "partitions: 1, 2.*Shared services were left running") as error:
            control.stop_battlegroup_containers(self.services, self.maps)
        self.assertIn("1: exit code 137", str(error.exception))
        self.assertNotIn("out of memory", str(error.exception))
        self.assertIn("2: stop command failed", str(error.exception))
        self.assertEqual(self.podman.call_count, 1 + len(self.maps))
        self.assertIn(self.maps[2], self.stopped)
        self.assertTrue(all(self.states[service]["Running"] for service in self.services[1:]))


if __name__ == "__main__":
    unittest.main()
