import json
from pathlib import Path
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"nextgen/runtime"))
import map_demand
import map_memory
import warm_maps
from world_template import preserve_partition_ids


class DirectorRecoveryTests(unittest.TestCase):
    def setUp(self):
        self.prefix = "dst-test-world"
        self.director = f"{self.prefix}-director"
        self.states = {f"{self.prefix}-{role}": ("running", 1)
                       for role in ("gateway", "postgres", "rmq-game", "rmq-admin", "game-1")}
        self.states[self.director] = ("exited", 1)
        self.world = SimpleNamespace(
            PRIVATE=Path(self.enterContext(tempfile.TemporaryDirectory())),
            container_states=Mock(return_value=self.states),
            podman=Mock(),
        )
        self.lock = Mock()
        self.enterContext(patch.dict(sys.modules, {"fcntl": SimpleNamespace(
            flock=self.lock, LOCK_EX=2, LOCK_NB=4,
        )}))

    def recover(self, attempts=0):
        return map_demand.recover_director(self.world, self.prefix, attempts)

    def test_starts_only_the_exited_director_while_the_battlegroup_is_running(self):
        self.assertEqual(self.recover(), 1)
        self.world.podman.assert_called_once_with("start", self.director, timeout=10)

    def test_skips_a_locked_lifecycle_operation_and_a_stopped_gateway(self):
        self.lock.side_effect = BlockingIOError
        self.assertEqual(self.recover(), 0)
        self.world.container_states.assert_not_called()
        self.lock.side_effect = None
        self.states[f"{self.prefix}-gateway"] = ("exited", 1)
        self.assertEqual(self.recover(), 0)
        self.world.podman.assert_not_called()

    def test_caps_failed_attempts_and_resets_after_stable_running_time(self):
        self.world.podman.side_effect = RuntimeError("start failed")
        limit = map_demand.DIRECTOR_RECOVERY_ATTEMPTS
        self.assertEqual(self.recover(limit - 1), limit)
        self.assertEqual(self.recover(limit), limit)
        self.world.podman.assert_called_once()
        self.states[self.director] = ("running", int(time.time()))
        self.assertEqual(self.recover(limit), limit)
        self.states[self.director] = ("running", 1)
        self.assertEqual(self.recover(limit), 0)


class KeepWarmAttemptTests(unittest.TestCase):
    def test_a_previous_deep_desert_exit_does_not_fail_the_new_queue(self):
        queue = {"partitions": [8], "queuedAt": 150}
        self.assertFalse(warm_maps.attempt_is_current(queue, 8, 149, 100))
        self.assertTrue(warm_maps.attempt_is_current(queue, 8, 151, 100))
        self.assertTrue(warm_maps.attempt_is_current(queue, 1, 90, 100))

    def test_existing_queue_uses_the_current_gateway_start(self):
        queue = {"partitions": [8]}
        self.assertFalse(warm_maps.attempt_is_current(queue, 8, 99, 100))
        self.assertTrue(warm_maps.attempt_is_current(queue, 8, 101, 100))
        self.assertTrue(warm_maps.attempt_is_current({}, 8, 99, 100))


class MapSwapTests(unittest.TestCase):
    def test_uses_swap_that_is_already_active_with_its_header_page_reserved(self):
        page = 4096
        with patch.object(map_memory.os, "sysconf", return_value=page, create=True), \
                patch.object(map_memory, "host_memory", return_value={"SwapTotal": map_memory.SWAP_POOL - page}), \
                patch.object(map_memory.subprocess, "run") as run:
            map_memory.ensure_swap(Path("unused"))

        run.assert_not_called()


def change(partitions):
    return [{"op":"replace","path":"/spec/replicas","value":len(partitions)},
            {"op":"replace","path":"/spec/partitions","value":partitions}]


class MapDemandTests(unittest.TestCase):
    def setUp(self):
        self.private=Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.identity="sh-0123456789abcdef-abcdef"
        self.station="CB_Ecolab_Bronze_Green_089"
        self.rows={1:{"partition":1,"state":"running","gameReady":True,"players":0},
                   19:{"partition":19,"state":"not-created","keepWarm":False}}
        self.calls=[]
        self.error=None
        self.gateway=True
        database={"template":{"spec":{"deployment":{"spec":{"address":"fixture:5432"}}}}}
        self.demand=map_demand.Demand(self.private,self.identity,{"metadata":{},"spec":{"database":database}},
                                     {1:"Survival_1",19:self.station},self.status,self.invoke)
        self.resource=map_demand.SCALES+map_demand.resource_name(self.identity,self.station)
        self.primary=map_demand.SCALES+map_demand.resource_name(self.identity,"Survival_1")

    def test_cold_deep_desert_request_starts_only_the_requested_partition(self):
        self.rows.update({
            8: {"partition": 8, "state": "running", "keepWarm": True},
            39: {"partition": 39, "state": "not-created", "keepWarm": False},
        })
        database = {"template": {"spec": {"deployment": {"spec": {"address": "fixture:5432"}}}}}
        demand = map_demand.Demand(self.private, self.identity, {"metadata": {}, "spec": {"database": database}},
                                   {8: "DeepDesert_1", 39: "DeepDesert_1"}, self.status, self.invoke)
        resource = map_demand.SCALES + map_demand.resource_name(self.identity, "DeepDesert_1")
        demand.update(resource, change([8, 39]))
        demand.run_pending()
        self.assertEqual(self.calls, [("demand-start", 39)])
        self.assertEqual(demand.read(resource)["spec"]["partitions"], [8, 39])

    def status(self):
        return {"gatewayRunning":self.gateway,"postgresRunning":True,"maps":list(self.rows.values())}

    def invoke(self,action,partition):
        self.calls.append((action,partition))
        if self.error:
            return {"error":self.error}
        self.rows[partition]["state"]="running" if action=="demand-start" else "exited"
        return {"ok":True}

    def test_repeated_scale_skips_heavy_status_but_real_change_rechecks_players(self):
        self.rows[19].update(state="running", gameReady=True, players=1, observedAt=time.time(),
                             heartbeatEmpty=False, databaseEmpty=False)
        self.demand.read_status = Mock(side_effect=self.status)
        self.demand.status = Mock(side_effect=self.status)
        for _ in range(5):
            self.assertEqual(self.demand.update(self.resource, change([19]))["spec"]["partitions"], [19])
        self.demand.status.assert_not_called()
        with self.assertRaisesRegex(ValueError, "occupied"):
            self.demand.update(self.resource, change([]))
        self.demand.status.assert_called_once()
        self.assertFalse(self.demand.activity)

    def test_keep_warm_reports_the_running_scale_without_repeated_full_status(self):
        partitions = {8: "DeepDesert_1", 38: "PolarCap_1"}
        rows = [{"partition": p, "state": "running"} for p in partitions]
        summary = lambda: {"gatewayRunning": True, "maps": rows}
        with patch.object(warm_maps.world, "PRIVATE", self.private):
            for partition in partitions:
                warm_maps.save(partition, True, partitions)
            full = Mock(side_effect=AssertionError("unexpected full status"))
            demand = map_demand.Demand(self.private, self.identity, {}, partitions, full, self.invoke,
                                       summary, read_warm=lambda: warm_maps.preferences(partitions))
            with patch.object(demand, "persist") as persist:
                for i in range(61):
                    partition = 38 if i % 2 == 0 else 8
                    key = map_demand.resource_name(self.identity, partitions[partition])
                    result = demand.update(map_demand.SCALES + key, change([]))
                    self.assertEqual(result["kind"], "ServerSetScale")
                    self.assertEqual(result["metadata"]["name"], key)
                    self.assertEqual(result["metadata"]["resourceVersion"], "0")
                    self.assertEqual(result["spec"]["replicas"], 1)
                    self.assertEqual(result["spec"]["partitions"], [partition])
                persist.assert_not_called()
            full.assert_not_called()
            self.assertFalse(demand.activity)
            self.assertFalse(self.calls)

    def test_warm_policy_changes_apply_without_restarting_and_cannot_authorize_a_stop(self):
        row = self.rows[19]
        row.update(state="running", gameReady=True, players=1, keepWarm=True,
                   observedAt=time.time(), heartbeatEmpty=True, databaseEmpty=False)
        self.demand.read_status = Mock(side_effect=self.status)
        self.demand.status = Mock(side_effect=self.status)
        self.demand.read_warm = Mock(return_value={19})
        self.assertEqual(self.demand.update(self.resource, change([]))["spec"]["partitions"], [19])
        self.demand.status.assert_not_called()

        # Unpin, then re-pin between the summary and the full check.
        self.demand.read_warm.return_value = set()
        with self.assertRaisesRegex(ValueError, "stay available"):
            self.demand.update(self.resource, change([]))
        row["keepWarm"] = False
        with self.assertRaisesRegex(ValueError, "occupied"):
            self.demand.update(self.resource, change([]))
        row.update(players=0, databaseEmpty=True)
        self.demand.update(self.resource, change([]))
        self.assertEqual(self.demand.status.call_count, 3)
        self.assertEqual(self.demand.activity[19]["phase"], "Stopping")
        self.assertFalse(self.calls)

    def test_warm_shortcut_never_applies_to_invalid_mixed_or_pending_changes(self):
        self.rows[19].update(state="running", keepWarm=True)
        self.demand.maps[self.station].append(20)
        self.rows[20] = {"partition": 20, "state": "running", "keepWarm": False,
                         "players": 0, "observedAt": time.time(), "heartbeatEmpty": True,
                         "databaseEmpty": True, "gameReady": True}
        self.demand.read_status = Mock(side_effect=self.status)
        self.demand.status = Mock(side_effect=self.status)
        self.demand.read_warm = Mock(return_value={19})
        for invalid in (change([20, 20]), change([1]), change([True]), change([])[:1],
                        [{"op": "replace", "path": "/spec/replicas", "value": False}, change([])[1]]):
            with self.assertRaisesRegex(ValueError, "partitions"):
                self.demand.update(self.resource, invalid)
        with self.assertRaisesRegex(ValueError, "stay available"):
            self.demand.update(self.resource, change([]))
        self.assertFalse(self.demand.activity)
        self.assertEqual(self.demand.update(self.resource, change([20]))["spec"]["partitions"], [19, 20])
        self.demand.activity[19] = {"phase": "Starting", "at": time.time()}
        with self.assertRaisesRegex(ValueError, "stay available"):
            self.demand.update(self.resource, change([20]))
        with self.assertRaisesRegex(ValueError, "Primary"):
            self.demand.update(self.primary, change([]))
        self.gateway = False
        with self.assertRaisesRegex(ValueError, "not accepting"):
            self.demand.update(self.resource, change([20]))
        self.assertFalse(self.calls)

    def test_repeated_travel_launches_one_container_and_exposes_pending(self):
        self.assertEqual(self.demand.read(self.resource)["spec"]["partitions"],[])
        for _ in range(2):
            self.assertEqual(self.demand.update(self.resource, change([19]))["spec"]["partitions"],[19])
        self.assertEqual(map_demand.read_activity(self.private)[19]["phase"],"Queued")
        self.demand.run_pending()
        self.assertEqual(self.calls,[("demand-start",19)])
        self.assertEqual(self.demand.read(self.resource)["spec"]["partitions"],[19])
        self.assertEqual(map_demand.read_activity(self.private),{})

    def test_director_scale_down_keeps_occupied_warm_and_primary_maps(self):
        row=self.rows[19]
        row.update(state="running", gameReady=True, players=1, observedAt=time.time(),
                   heartbeatEmpty=True, databaseEmpty=False)
        with self.assertRaisesRegex(ValueError,"occupied"):
            self.demand.update(self.resource,change([]))
        row.update(players=0,keepWarm=True)
        with self.assertRaisesRegex(ValueError,"stay available"):
            self.demand.update(self.resource,change([]))
        row.update(keepWarm=False,gameReady=None)
        with self.assertRaisesRegex(ValueError,"unknown"):
            self.demand.update(self.resource,change([]))
        with self.assertRaisesRegex(ValueError,"Primary"):
            self.demand.update(self.primary,change([]))
        row.update(gameReady=True)
        with self.assertRaisesRegex(ValueError, "unknown"):
            self.demand.update(self.resource, change([]))
        row.update(databaseEmpty=True)
        self.demand.update(self.resource,change([]))
        with self.assertRaisesRegex(ValueError, "pending scale-down"):
            self.demand.update(self.resource, change([19]))
        self.assertEqual(map_demand.read_activity(self.private)[19]["phase"],"Stopping")
        self.demand.run_pending()
        self.assertEqual(self.calls,[("demand-stop",19)])
        self.assertEqual(self.demand.read(self.resource)["spec"]["partitions"],[])

    def test_idle_stop_accepts_the_full_heartbeat_interval(self):
        row = {"state": "running", "keepWarm": False, "gameReady": True,
               "players": 0, "observedAt": 100, "heartbeatEmpty": True, "databaseEmpty": True}
        for age in (0, 10.53, 14.5, 15, 20):
            with self.subTest(age=age):
                self.assertTrue(map_demand.can_stop_idle_map(row, 100 + age))
        self.assertFalse(map_demand.can_stop_idle_map(row, 120.01))
        for change in ({"players": 1}, {"keepWarm": True}, {"gameReady": False},
                       {"state": "starting"}, {"observedAt": None}, {"observedAt": 106},
                       {"databaseEmpty": False}, {"heartbeatEmpty": False}):
            with self.subTest(change=change):
                self.assertFalse(map_demand.can_stop_idle_map({**row, **change}, 100))

    def test_idle_stop_waits_for_post_admission_heartbeat(self):
        self.rows[19].update(state="running", gameReady=True, players=0, observedAt=time.time(),
                             heartbeatEmpty=True, databaseEmpty=True)
        self.demand.update(self.resource, change([]))
        self.error = map_demand.IDLE_STOP_RECHECK
        with patch.object(self.demand.changed, "wait"):
            self.demand.run_pending()
        self.assertEqual(map_demand.read_activity(self.private)[19]["phase"], "Stopping")
        self.error = "A player entered during the drain."
        self.demand.run_pending()
        self.assertEqual(self.demand.read(self.resource)["spec"]["partitions"], [19])

    def test_admission_failure_is_released_and_visible_to_overview(self):
        self.error="There is insufficient guest RAM."
        self.demand.update(self.resource,change([19]))
        self.demand.run_pending()
        self.assertEqual(self.demand.read(self.resource)["spec"]["partitions"],[])
        self.assertEqual(map_demand.read_activity(self.private)[19]["error"],self.error)

    def test_director_blueprint_can_start_the_restored_facility_partition(self):
        facility = "CB_Dungeon_TheFacility"
        shipwreck = "CB_Halloween_Event_Shipwreck_01"
        world_partitions = [
            {"map": facility, "partitions": [{"id": 36}]},
            {"map": shipwreck, "partitions": [{"id": 37}]},
        ]
        deployment = {"address": "postgres:5432", "worldPartitions": world_partitions}
        blueprint = {"metadata": {}, "spec": {
            "database": {"template": {"spec": {"deployment": {"spec": deployment}}}},
            "serverGroup": {"template": {"spec": {"sets": [{"partitions": [36]}, {"partitions": [37]}]}}},
        }}
        template = {"world": blueprint, "partitions": [
            {"id": 36, "map": facility}, {"id": 37, "map": shipwreck},
        ]}
        restored = preserve_partition_ids(template, {facility: 37, shipwreck: 36})
        available = {row["id"]: row["map"] for row in restored["partitions"]}
        demand = map_demand.Demand(self.private, "world", restored["world"], available,
                                  lambda: {"gatewayRunning": True, "postgresRunning": True, "maps": []},
                                  lambda *_: {})
        document = demand.read("battlegroups/world")
        advertised = document["spec"]["database"]["template"]["spec"]["deployment"]["spec"]["worldPartitions"]
        partitions = {group["map"]: group["partitions"][0]["id"] for group in advertised}
        self.assertEqual(partitions, {facility: 37, shipwreck: 36})
        resource = map_demand.SCALES + map_demand.resource_name("world", facility)
        result = demand.update(resource, change([partitions[facility]]))
        self.assertEqual(result["spec"]["partitions"], [37])
        self.assertEqual(world_partitions[0]["partitions"][0]["id"], 36)

    def test_invalid_partition_and_offline_world_are_refused(self):
        with self.assertRaisesRegex(ValueError,"partitions"):
            self.demand.update(self.resource,change([1]))
        with self.assertRaises(KeyError):
            self.demand.update(map_demand.SCALES+"other-world-map",change([19]))
        self.gateway=False
        with self.assertRaisesRegex(ValueError,"not accepting"):
            self.demand.update(self.resource,change([19]))
        self.assertEqual(self.calls,[])

    def test_stopped_director_adopts_the_new_scaling_interval(self):
        import world
        from core_services import DIRECTOR_CONFIG_PATH

        config = self.private / "components" / "director" / DIRECTOR_CONFIG_PATH
        config.parent.mkdir(parents=True)
        config.write_text("InstanceScalingThrottlingSeconds=30")
        environment = {"DST_DIRECTOR_SCALING": "1", "KUBERNETES_SERVICE_HOST": "10.89.0.1",
                       "KUBERNETES_SERVICE_PORT": "8443"}
        existing = {"ImageName": "director-image", "State": {"Running": True},
                    "Config": {"Env": [f"{key}={value}" for key, value in environment.items()]}}
        new_config = "InstanceScalingThrottlingSeconds=5"
        spec = {"environment": environment, "files": {DIRECTOR_CONFIG_PATH: {"data": new_config}}}
        with (patch.object(world, "PRIVATE", self.private),
              patch.object(world, "owned", side_effect=[existing, existing, None]),
              patch.object(world, "podman") as podman,
              patch.object(world.os, "chown", create=True)):
            world.component("director", "director-image", spec, "bridge", replace_image=True)
            podman.assert_not_called()
            existing["State"]["Running"] = False
            world.component("director", "director-image", spec, "bridge", replace_image=True)
            self.assertEqual(config.read_text(), new_config)
            self.assertEqual([c.args[0] for c in podman.call_args_list], ["rename", "create", "rm"])

    def test_stock_settings_survive_scaler_configuration(self):
        original=("[ Shared ]\nSetting=80\n[ Survival_1 ]\nMinServers=2\nInstanceScalingThrottlingSeconds=47\n"
                  "[ CB_Test ]\nSomeOtherSetting=7\nMinServers = 1\nInstanceScalingThrottlingSeconds=30\n")
        config=map_demand.director_config(original,{"Survival_1","CB_Test","CB_New"})
        self.assertIn("[ Shared ]\nSetting=80",config)
        self.assertIn("[ Survival_1 ]\nInstanceScalingThrottlingSeconds=47\nEnableAutomaticInstanceScaling=false\nMinServers=1",config)
        self.assertIn("[ CB_Test ]\nSomeOtherSetting=7\nEnableAutomaticInstanceScaling=true\nMinServers=0",config)
        self.assertIn("[ CB_New ]\nEnableAutomaticInstanceScaling=true",config)
        self.assertEqual(config.count("InstanceScalingThrottlingSeconds=5"),2)
        self.assertNotIn("InstanceScalingThrottlingSeconds=30",config)

    def test_multiple_deep_deserts_use_fixed_dimensions_without_touching_other_modes(self):
        stock = ("[ InstancingModes ]\nDeepDesert_1=ClassicalInstancing\nPolarCap_1=ClassicalInstancing\n"
                 "[ DeepDesert_1 ]\nEnforceSameHomeDimensionForAll=true\nSomeOtherSetting=7\n")
        maps = {"Survival_1", "DeepDesert_1", "PolarCap_1"}
        template = {"partitions": [{"map": "DeepDesert_1", "id": 8, "blocked": False},
                                   {"map": "DeepDesert_1", "id": 39, "blocked": False}]}
        config = map_demand.director_config(stock, maps, fixed_deep_desert=map_demand.uses_fixed_deep_desert(template))
        self.assertIn("DeepDesert_1=Dimension\n", config)
        self.assertNotIn("DeepDesert_1=ClassicalInstancing", config)
        self.assertIn("PolarCap_1=ClassicalInstancing", config)
        self.assertIn("SomeOtherSetting=7", config)
        self.assertEqual(config.count("EnforceSameHomeDimensionForAll=false"), 1)
        reapplied = map_demand.director_config(config, maps, fixed_deep_desert=True)
        self.assertEqual([line for line in config.splitlines() if line.strip()],
                         [line for line in reapplied.splitlines() if line.strip()])
        template["partitions"][1]["blocked"] = True
        single = map_demand.director_config(stock, maps, fixed_deep_desert=map_demand.uses_fixed_deep_desert(template))
        self.assertIn("DeepDesert_1=ClassicalInstancing", single)
        self.assertNotIn("DeepDesert_1=Dimension", single)


class WarmStartupQueueTests(unittest.TestCase):
    def test_parallel_startup_issues_all_launches_before_waiting_for_readiness(self):
        from unittest.mock import Mock, call
        import warm_maps

        queue_id = "a" * 32
        expected = "sh-0123456789abcdef-abcdef"
        state = {"id": queue_id, "phase": "waiting", "world": expected,
                 "partitions": [8, 19], "sequence": False}
        effects = Mock()
        effects.start.return_value = None
        effects.wait.return_value = ""

        with patch.object(sys, "argv", ["warm_maps.py", queue_id]), \
                patch.object(warm_maps, "queue_state", return_value=state), \
                patch.object(warm_maps, "preferences", return_value={8, 19}), \
                patch.object(warm_maps, "start_queued", effects.start), \
                patch.object(warm_maps, "wait_ready", effects.wait), \
                patch.object(warm_maps, "control", effects.finish):
            warm_maps.main()

        self.assertEqual(effects.mock_calls, [
            call.start(expected, queue_id, 8),
            call.start(expected, queue_id, 19),
            call.wait(expected, queue_id, (8,)),
            call.wait(expected, queue_id, (19,)),
            call.finish(f"warm-cascade-finish {expected}", {"id": queue_id, "message": "", "held": False}),
        ])
