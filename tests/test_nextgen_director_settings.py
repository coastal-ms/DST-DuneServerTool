from pathlib import Path
import sys
import base64
from unittest.mock import patch
import tempfile
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen/runtime"))

import director_settings
import director_vi
from core_services import DIRECTOR_CONFIG_PATH, service_specs


class DirectorSettingsTests(unittest.TestCase):
    def setUp(self):
        self.private = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.world = SimpleNamespace(
            PRIVATE=self.private, save=lambda path, data: path.write_text(data, encoding="utf-8"))
        self.source = (
            "[ Battlegroup ]\r\nIncomingCharacterTransfers=0 ; retain comment\r\n"
            "AcceptOutgoingCharacterTransfers=false\r\n[ Survival_1 ]\r\nSpawn=1\r\n")
        self.template = {"world": {"spec": {"utilities": {"director": {"spec": {
            "configFiles": {"files": {"director.ini": self.source}}}}}}}}
        self.director = "fixture-director"

    def read(self, payload=None):
        return director_settings.snapshot(self.world, self.template, self.director, payload)

    def test_director_login_survives_restart_and_updates_only_stopped_director(self):
        import world
        with patch.object(world, "PRIVATE", self.private):
            value = world.director_login_secret()
            self.assertEqual(len(base64.b64decode(value, validate=True)), 64)
            self.assertTrue(world.director_login_secret() == value)
            plan = {"profile": {"address": "192.168.1.10", "name": "Fixture", "region": "Europe"},
                    "databaseName": "db", "names": {"rmq-game": "game", "rmq-admin": "admin"},
                    "ports": {"director": 37800, "text-router": 37801, "rmq-game": 5672, "rmq-game-http": 15672}}
            credentials = {"worldId": "sh-aaa-abcdef", "token": "test", "rmqSecret": "test", "apiKey": "test",
                           "dbPassword": "test", "directorLogin": value, "tls": {"ca.pem": "test"}}
            specs = service_specs(plan, self.template, credentials)
            spec = specs["director"]
            self.assertFalse(any(value in repr(s) for k, s in specs.items() if k != "director"))
            self.assertFalse(value in repr(spec["environment"]))
            self.assertFalse(value in spec["files"]["dst-component.sh"]["data"])
            self.assertIn("export SERVER_LOGIN_PASSWORD_SECRET", spec["files"]["dst-component.sh"]["data"])
            folder = self.private / "components" / self.director
            ini = folder / DIRECTOR_CONFIG_PATH
            ini.parent.mkdir(parents=True)
            ini.write_bytes(spec["files"][DIRECTOR_CONFIG_PATH]["data"].encode())
            current = {"ImageName": "image", "State": {"Running": True},
                       "Config": {"Env": [f"{k}={v}" for k, v in spec["environment"].items()]}}
            with patch.object(world, "owned", side_effect=[current, current, None, current]), \
                    patch.object(world, "podman") as podman, patch.object(world.os, "chown", create=True):
                world.component(self.director, "image", spec, "bridge", replace_image=True)
                podman.assert_not_called()
                current["State"]["Running"] = False
                world.component(self.director, "image", spec, "bridge", replace_image=True)
                self.assertEqual([c.args[0] for c in podman.call_args_list], ["rename", "create", "rm"])
                path = folder / "dst-director-login.secret"
                self.assertTrue(path.read_text() == value)
                self.assertIn(f"{path}:/dst-director-login.secret:ro", podman.call_args_list[1].args)
                if sys.platform == "linux":
                    self.assertEqual(path.stat().st_mode & 0o777, 0o400)
                    self.assertEqual((self.private / "director-login.secret").stat().st_mode & 0o777, 0o600)
                current["Mounts"] = [{"Source": str(path), "Destination": "/dst-director-login.secret"}]
                podman.reset_mock()
                world.component(self.director, "image", spec, "bridge", replace_image=True)
                podman.assert_not_called()

    def test_invalid_director_login_data_is_preserved(self):
        import world
        path = self.private / "director-login.secret"
        path.write_text("invalid")
        with patch.object(world, "PRIVATE", self.private), self.assertRaises(ValueError):
            world.director_login_secret()
        self.assertEqual(path.read_text(), "invalid")

    def test_saved_values_survive_restart_and_are_rendered_in_startup_config(self):
        first = self.read()
        updated = self.read({"revision": first["revision"],
                             "changes": {"IncomingCharacterTransfers": "30", "ExportCharacterTimeout": "960"}})
        self.assertTrue(updated["restartRequired"])
        self.assertEqual(self.read(), updated)
        plan = {"profile": {"address": "192.168.1.10", "name": "Fixture", "region": "Europe"},
                "databaseName": "db", "names": {"rmq-game": "game", "rmq-admin": "admin"},
                "ports": {"director": 37800, "text-router": 37801, "rmq-game": 5672, "rmq-game-http": 15672}}
        credentials = {"worldId": "sh-aaa-abcdef", "token": "test", "rmqSecret": "test", "apiKey": "test",
                       "dbPassword": "test", "directorLogin": "fixture", "tls": {"ca.pem": "test"}}
        launch_config = service_specs(plan, self.template, credentials,
                                      director_settings.read_saved(self.private))["director"]["files"]
        rendered = launch_config[DIRECTOR_CONFIG_PATH]["data"]
        self.assertIn("IncomingCharacterTransfers=30 ; retain comment", rendered)
        self.assertIn("ExportCharacterTimeout=960", rendered)
        self.assertIn("AcceptOutgoingCharacterTransfers=false", rendered)
        self.assertIn("[ Survival_1 ]", rendered)
        installed = self.private / "components" / self.director / DIRECTOR_CONFIG_PATH
        installed.parent.mkdir(parents=True)
        installed.write_text(rendered, encoding="utf-8")
        self.assertFalse(self.read()["restartRequired"])
        self.assertEqual(self.read()["values"]["IncomingCharacterTransfers"], "30")

    def test_invalid_or_stale_updates_leave_saved_rules_intact(self):
        first = self.read()
        updated = self.read({"revision": first["revision"], "changes": {"IncomingCharacterTransfers": "20"}})
        with self.assertRaisesRegex(ValueError, "Reload"):
            self.read({"revision": first["revision"], "changes": {"IncomingCharacterTransfers": "40"}})
        with self.assertRaisesRegex(ValueError, "supported value"):
            self.read({"revision": updated["revision"], "changes": {"IncomingCharacterTransfers": "50"}})
        self.assertEqual(self.read()["values"]["IncomingCharacterTransfers"], "20")

    def test_raw_director_edit_uses_same_startup_file_and_transfer_state(self):
        context = {"maps": ["Survival_1"]}
        initial = director_settings.snapshot(self.world, self.template, self.director, context=context)
        raw = initial["source"].replace("Spawn=1", "Spawn=4")
        edited = director_settings.snapshot(self.world, self.template, self.director, {
            "revision": initial["revision"], "source": raw,
        }, context)
        edited = director_settings.snapshot(self.world, self.template, self.director, {
            "revision": edited["revision"], "changes": {"IncomingCharacterTransfers": "40"},
        }, context)
        self.assertIn("Spawn=4", edited["effectiveSource"])
        self.assertIn("IncomingCharacterTransfers=40", edited["effectiveSource"])
        self.assertEqual(edited["source"], director_settings.source_for_start(self.private, self.source, {}))
        self.assertTrue(edited["restartRequired"])
        active = self.private / "components" / self.director / DIRECTOR_CONFIG_PATH
        active.parent.mkdir(parents=True)
        active.write_text(edited["effectiveSource"], encoding="utf-8")
        self.assertFalse(director_settings.snapshot(self.world, self.template, self.director,
                                                     context=context)["restartRequired"])
        with self.assertRaisesRegex(ValueError, "Edit Battlegroup"):
            director_settings.snapshot(self.world, self.template, self.director, {
                "revision": edited["revision"], "source": edited["source"] + "MinServers=4\n",
            }, context)
        self.assertEqual(edited["source"], director_settings.source_for_start(self.private, self.source, {}))

    def test_vi_yaml_shows_native_map_settings_and_saves_funcom_fields(self):
        source = "[ Battlegroup ]\nIncomingCharacterTransfers=40\n\n[ Survival_1 ]\nSpawn=1\n"
        blueprint = self.template["world"]
        blueprint["apiVersion"] = "igw.funcom.com/v1"
        blueprint["kind"] = "BattleGroup"
        blueprint["spec"]["database"] = {"password": "fixture-private-value"}
        blueprint["spec"]["utilities"]["serviceOptions"] = {"enabled": True}
        for service in ("director", "serverGateway", "textRouter"):
            utility = blueprint["spec"]["utilities"].setdefault(service, {"spec": {}})
            utility["spec"]["envVars"] = [
                {"name": "HOST_DATACENTER_IP_ADDRESS", "value": "127.0.0.1"},
                {"name": "HOST_DATACENTER_ID", "value": "dune-testing"},
            ]
        blueprint["spec"]["serverGroup"] = {"template": {"spec": {"sets": [
            {"map": "Survival_1", "resources": {"limits": {"memory": "12Gi"}}},
        ]}}}
        context = {
            "blueprint": director_settings.review_blueprint(blueprint),
            "address": "192.168.1.22", "publicAddress": "203.0.113.10",
            "datacenterId": "fixture", "region": "Europe", "gamePortBase": 7777,
            "serverSets": [{"map": "Survival_1", "partitions": [1], "keepWarm": [],
                            "resources": {"limits": {"memory": "8192Mi"}}}],
        }
        snapshot = {"worldId": "sh-aaa-abcdef", "source": source, "context": context}
        path = self.private / "director.yaml"
        yaml = director_vi.render(snapshot)
        self.assertIn("advertisedPlayerAddress: 203.0.113.10", yaml)
        self.assertEqual(yaml.count("value: 203.0.113.10"), 3)
        self.assertEqual(yaml.count("value: fixture"), 3)
        self.assertNotIn("127.0.0.1", yaml)
        private_snapshot = {**snapshot, "context": {**context, "publicAddress": ""}}
        self.assertEqual(director_vi.render(private_snapshot).count("value: 192.168.1.22"), 3)
        self.assertIn("memory: 8192Mi", yaml)
        self.assertNotIn("fixture-private-value", yaml)
        path.write_text(yaml.replace("Spawn=1", "Spawn=4"), encoding="utf-8")
        self.assertEqual(director_vi.parse(path, snapshot), source.replace("Spawn=1", "Spawn=4"))
        path.write_text(yaml.replace("8192Mi", "2048Mi"), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "Edit Battlegroup"):
            director_vi.parse(path, snapshot)


if __name__ == "__main__":
    unittest.main()
