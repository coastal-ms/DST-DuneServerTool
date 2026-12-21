import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen/runtime"))
import map_demand
import player_population


def player(account, partition=8, status="Online"):
    return {"account": account, "fls": f"player-{account}", "pawn": account + 100,
            "controller": account + 200, "pawnPartition": partition,
            "controllerPartition": partition, "status": status}


def snapshot(*rows, arrivals=None):
    return player_population.read(lambda _: json.dumps(rows), {1, 8, 38}, arrivals)


def status(partition, roster, players=(), observed=100):
    heartbeat = {"gameReady": True, "observedAt": observed, "playerEntries": players}
    return {"state": "running", "keepWarm": False, **player_population.for_map(partition, heartbeat, roster)}


class PlayerPopulationTests(unittest.TestCase):
    def test_reconciles_the_live_deep_desert_mismatch_without_counting_pickle_twice(self):
        roster = snapshot(player(1), player(2))
        heartbeat = [{"flsId": "PLAYER-1", "actorId": 201, "offline": False}]
        result = status(8, roster, heartbeat)
        self.assertEqual(result["players"], 2)
        self.assertFalse(map_demand.can_stop_idle_map(result, 101))
        self.assertNotIn("playerEntries", result)

    def test_one_online_player_omitted_by_heartbeat_still_blocks_shutdown(self):
        result = status(8, snapshot(player(1)))
        self.assertEqual(result["players"], 1)
        self.assertTrue(result["heartbeatEmpty"])
        self.assertFalse(map_demand.can_stop_idle_map(result, 101))

    def test_a_heartbeat_only_player_also_blocks_shutdown(self):
        result = status(8, snapshot(), [{"flsId": "arriving", "actorId": 301}])
        self.assertTrue(result["databaseEmpty"])
        self.assertEqual(result["players"], 1)
        self.assertFalse(map_demand.can_stop_idle_map(result, 101))

    def test_transfer_and_logging_out_protect_source_and_destination(self):
        roster = snapshot({**player(1), "controllerPartition": 38},
                          {**player(2, 38, "LoggingOut"), "previousPartition": 1})
        for partition in (1, 8, 38):
            with self.subTest(partition=partition):
                self.assertFalse(map_demand.can_stop_idle_map(status(partition, roster), 101))

    def test_completed_arrival_releases_the_previous_controller_map(self):
        row = {**player(1, 1), "controllerPartition": 38, "previousPartition": 38}
        destination = [{"flsId": "PLAYER-1", "actorId": 101, "offline": False, "inAuthorityTransfer": False}]
        beat = {"gameReady": True, "observedAt": 100, "playerEntries": destination}
        arrivals = player_population.confirmed_arrivals({1: beat}, {1: 50}, 101)
        roster = snapshot(row, arrivals=arrivals)
        self.assertTrue(map_demand.can_stop_idle_map(status(38, roster), 101))
        self.assertFalse(map_demand.can_stop_idle_map(status(1, roster, destination), 101))
        self.assertFalse(map_demand.can_stop_idle_map(status(38, roster, destination), 101))
        map_demand.require_idle_stop(status(38, roster, observed=102),
                                     {"phase": "Stopping", "at": 101}, 103)

    def test_unconfirmed_arrival_keeps_the_previous_controller_map_occupied(self):
        row = {**player(1, 1), "controllerPartition": 38, "previousPartition": 38}
        entry = {"flsId": "player-1", "actorId": 101, "offline": False, "inAuthorityTransfer": False}
        fresh = {"gameReady": True, "observedAt": 100, "playerEntries": [entry]}
        for beat, start in (
            (fresh, 100),
            ({**fresh, "observedAt": 79}, 50),
            ({**fresh, "playerEntries": [{**entry, "inAuthorityTransfer": True}]}, 50),
            ({**fresh, "playerEntries": [{**entry, "flsId": "unrelated"}]}, 50),
        ):
            with self.subTest(heartbeat=beat, started=start):
                arrivals = player_population.confirmed_arrivals({1: beat}, {1: start}, 101)
                self.assertFalse(map_demand.can_stop_idle_map(status(38, snapshot(row, arrivals=arrivals)), 101))

    def test_unplaced_player_or_database_timeout_blocks_automatic_stop(self):
        def timeout(_):
            raise subprocess.TimeoutExpired("psql", 2)
        for roster in (snapshot(player(1, None)), player_population.read(timeout, {8})):
            with self.subTest(roster=roster):
                result = status(8, roster)
                self.assertNotIn("players", result)
                self.assertFalse(map_demand.can_stop_idle_map(result, 101))

    def test_player_arriving_after_the_stop_request_cancels_shutdown(self):
        closing = {"phase": "Stopping", "at": 100}
        with self.assertRaisesRegex(ValueError, "after closing admission"):
            map_demand.require_idle_stop(status(8, snapshot()), closing, 101)
        with self.assertRaisesRegex(ValueError, "occupied"):
            map_demand.require_idle_stop(status(8, snapshot(player(1)), observed=101), closing, 102)
        with self.assertRaisesRegex(ValueError, "admission must be closed"):
            map_demand.require_idle_stop(status(8, snapshot()), {}, 101)
        map_demand.require_idle_stop(status(8, snapshot(), observed=101), closing, 102)

    def test_fresh_empty_heartbeat_and_empty_roster_allow_stop(self):
        result = status(8, snapshot())
        self.assertEqual(result["players"], 0)
        self.assertTrue(map_demand.can_stop_idle_map(result, 101))
        self.assertFalse(map_demand.can_stop_idle_map(result, 121))
