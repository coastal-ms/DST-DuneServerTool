import os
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

    def test_waits_for_all_maps_and_keeps_services_when_any_fail(self):
        self.exit_codes[self.maps[0]] = 137
        self.command_errors.add(self.maps[1])
        with self.assertRaisesRegex(ValueError, "partitions: 1, 2.*Shared services were left running"):
            control.stop_battlegroup_containers(self.services, self.maps)
        self.assertEqual(self.podman.call_count, 1 + len(self.maps))
        self.assertIn(self.maps[2], self.stopped)
        self.assertTrue(all(self.states[service]["Running"] for service in self.services[1:]))


if __name__ == "__main__":
    unittest.main()
