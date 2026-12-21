import base64
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import chat_commands
import game_broadcast
import player_inventory


class NextGenGameCommandsTests(unittest.TestCase):
    def test_admin_broker_is_rejected_before_publishing(self):
        with patch.object(game_broadcast.world, "owned") as lookup:
            with self.assertRaisesRegex(ValueError, "game broker"):
                game_broadcast.send_server_command("dst-test-rmq-admin", {"ServerCommand": "KickPlayer"})
            lookup.assert_not_called()

    def test_game_broker_uses_the_world_key_and_checks_notification_routes(self):
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "server-commands.auth").write_text("fixture-world-key", encoding="ascii")
            with patch.object(game_broadcast.world, "PRIVATE", root), \
                    patch.object(game_broadcast.world, "owned", return_value={"State": {"Running": True}}), \
                    patch.object(game_broadcast.world, "podman", return_value=SimpleNamespace(stdout="{ok,enqueued}")) as run:
                game_broadcast.send_server_command("dst-test-rmq-game", {"ServerCommand": "KickPlayer"})
            arguments = run.call_args.args
            self.assertIn("dst-test-rmq-game", arguments)
            expression = arguments[-1]
            self.assertIn("notifications", expression)
            self.assertIn("return_binding_keys => true", expression)
            payload = re.search(r'base64:decode\(<<"([^"]+)"', expression).group(1)
            envelope = json.loads(base64.b64decode(payload))
            self.assertEqual(envelope["AuthToken"], "fixture-world-key")
            self.assertEqual(json.loads(envelope["MessageContent"])["ServerCommand"], "KickPlayer")


    def test_xp_is_queued_only_for_the_verified_online_pawn(self):
        request = {"pawn": 9, "amount": 250, "category": "Science"}
        with patch.object(chat_commands.world, "player_rows", return_value=[{"fls": "target"}]) as lookup, \
                patch.object(game_broadcast, "send_server_command") as send:
            receipt = chat_commands.award_xp("db", "dst-test-rmq-game", request)
            self.assertEqual(receipt["path"], "rmq")
            self.assertIn("ps.online_status::text='Online'", lookup.call_args.args[1])
            self.assertIn("ps.player_pawn_id=9::bigint", lookup.call_args.args[1])
            send.assert_called_once_with("dst-test-rmq-game", {
                "ServerCommand": "AwardXP", "PlayerId": "target",
                "Category": "Science", "Experience": 250,
            })
            lookup.return_value = []
            send.reset_mock()
            with self.assertRaisesRegex(ValueError, "must be online"):
                chat_commands.award_xp("db", "dst-test-rmq-game", request)
            send.assert_not_called()

    def test_live_clean_inventory_checks_the_exact_reserve_before_queuing(self):
        request = {"action": "clean-inventory", "pawn": 9, "fls": "fixture-target"}
        target = [{"fls": "fixture-target", "pawn": 9}]
        with patch.object(chat_commands.world, "player_rows", side_effect=[target, 1, target, 0]) as lookup, \
                patch.object(game_broadcast, "send_server_command") as send:
            with self.assertRaisesRegex(ValueError, "Reserve contains items"):
                chat_commands.admin_player_action("db", "dst-test-rmq-game", request)
            send.assert_not_called()
            receipt = chat_commands.admin_player_action("db", "dst-test-rmq-game", request)
            self.assertEqual(receipt["path"], "rmq")
            self.assertIn("ps.player_pawn_id=9::bigint", lookup.call_args_list[0].args[1])
            self.assertIn("a.\"user\"=convert_from", lookup.call_args_list[0].args[1])
            self.assertIn("ai.component_name_hash=-689927216", lookup.call_args_list[1].args[1])
            send.assert_called_once_with("dst-test-rmq-game", {
                "ServerCommand": "CleanPlayerInventory", "PlayerId": "fixture-target",
            })

    def test_unrecognized_admin_fields_never_reach_the_broker(self):
        with patch.object(game_broadcast, "send_server_command") as send:
            with self.assertRaisesRegex(ValueError, "supported online player action"):
                chat_commands.admin_player_action("db", "dst-test-rmq-game", {
                    "action": "reset-progression", "pawn": 9, "fls": "", "ServerCommand": "other",
                })
            send.assert_not_called()

    def test_online_package_submits_each_entry_once_and_reports_partial_acceptance(self):
        entries = [
            {"template": "Fixture_A", "quantity": 2, "quality": 0, "augmented": False},
            {"template": "Fixture_B", "quantity": 3, "quality": 0, "augmented": False},
        ]
        player = {"status": "Online", "fls": "fixture-player", "account": 42}
        receipt = SimpleNamespace(stdout='{dst_item_batch,<<"10">>}', returncode=0)
        with patch.object(game_broadcast, "command_auth", return_value="fixture-world-key"), \
                patch.object(game_broadcast.world, "podman", return_value=receipt) as run, \
                patch.object(player_inventory, "grant_target", return_value=player), \
                patch.object(player_inventory, "grant_request"):
            result = player_inventory.give_many("db", "dst-test-rmq-game", {
                "pawn": 9, "items": entries, "volumes": {}, "overflow": True,
            })
        run.assert_called_once()
        self.assertEqual(result["failures"], 1)
        self.assertEqual([item["ok"] for item in result["results"]], [True, False])
        expression = run.call_args.args[-1]
        payloads = re.findall(r'<<"dst-[a-f0-9]{32}">>, <<"([A-Za-z0-9+/=]+)">>', expression)
        commands = [json.loads(json.loads(base64.b64decode(payload))["MessageContent"]) for payload in payloads]
        self.assertEqual([(item["ItemName"], item["Quantity"]) for item in commands],
                         [("Fixture_A", 2), ("Fixture_B", 3)])
        self.assertEqual([item["PlayerId"] for item in commands], ["fixture-player", "fixture-player"])

    def test_online_unlock_batch_preserves_pacing_and_stops_when_recipient_changes(self):
        entries = [{"template": f"Fixture_{i}", "quantity": 1, "quality": 0, "augmented": False}
                   for i in range(26)]
        player = {"status": "Online", "fls": "fixture-player", "account": 42}
        receipt = SimpleNamespace(stdout='{dst_item_batch,<<"' + '1' * 25 + '">>}', returncode=0)
        with patch.object(game_broadcast, "command_auth", return_value="fixture-world-key"), \
                patch.object(game_broadcast.world, "podman", return_value=receipt) as run, \
                patch.object(player_inventory, "grant_target", side_effect=[player, player, player | {"status": "Offline"}]), \
                patch.object(player_inventory, "grant_request"):
            result = player_inventory.give_many("db", "dst-test-rmq-game", {
                "pawn": 9, "items": entries, "volumes": {}, "overflow": True, "onlineAccount": 42,
            })
        run.assert_called_once()
        self.assertIn("timer:sleep(200)", run.call_args.args[-1])
        self.assertEqual(result["failures"], 1)
        self.assertEqual(sum(item["ok"] for item in result["results"]), 25)

    def test_online_unlock_handles_full_building_set_size_with_seven_broker_calls(self):
        entries = [{"template": f"Fixture_{i}", "quantity": 1, "quality": 0, "augmented": False}
                   for i in range(175)]
        player = {"status": "Online", "fls": "fixture-player", "account": 42}
        with patch.object(player_inventory, "grant_target", return_value=player) as target, \
                patch.object(player_inventory, "grant_request"), \
                patch.object(game_broadcast, "send_item_batch", return_value=[True] * 25) as send:
            result = player_inventory.give_many("db", "dst-test-rmq-game", {
                "pawn": 9, "items": entries, "volumes": {}, "overflow": True, "onlineAccount": 42,
            })
        self.assertEqual(send.call_count, 7)
        self.assertEqual(target.call_count, 8)
        self.assertEqual([entry["template"] for call in send.call_args_list for entry in call.args[2]],
                         [entry["template"] for entry in entries])
        self.assertEqual(result["total"], 175)
        self.assertEqual(result["failures"], 0)


if __name__ == "__main__":
    unittest.main()
