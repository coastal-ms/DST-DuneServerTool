import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import restart_schedule


class ScheduledUpdateTests(unittest.TestCase):
    def test_legacy_schedule_remains_opted_out(self):
        previous = {"enabled": True, "time": "04:00", "broadcastLeadMinutes": 5, "timeZone": "UTC"}
        self.assertFalse(restart_schedule.validate(previous)["applyFuncomUpdates"])
        with self.assertRaises(ValueError):
            restart_schedule.validate(previous | {"applyFuncomUpdates": "true"})

    def test_update_requires_opt_in_and_a_newer_verified_build(self):
        schedule = {"applyFuncomUpdates": True}
        newer = {"updateAvailable": True, "installedBuild": "10", "latestBuild": "12"}
        with patch.object(restart_schedule.update_status, "read") as check:
            self.assertIsNone(restart_schedule.pending_update({"applyFuncomUpdates": False}))
            check.assert_not_called()
            check.return_value = {"updateAvailable": False, "installedBuild": "10", "latestBuild": "10"}
            self.assertIsNone(restart_schedule.pending_update(schedule))
            check.assert_called_once_with(force=True)
            check.return_value = newer
            self.assertEqual(restart_schedule.pending_update(schedule), newer)
            check.side_effect = ValueError("Build check unavailable")
            self.assertIsNone(restart_schedule.pending_update(schedule))


class DiscordNoticeTests(unittest.TestCase):
    schedule = {"enabled": False, "time": "04:00", "broadcastLeadMinutes": 5, "timeZone": "UTC"}
    webhook = "https://discord.com/api/webhooks/123456789/fixture-token"

    def test_old_schedule_keeps_secret_on_save_and_hides_it_on_read(self):
        saved = self.schedule | restart_schedule.DISCORD_OPTIONS | {"discordWebhookUrl": self.webhook}
        with patch.object(restart_schedule, "settings", return_value=saved.copy()):
            self.assertEqual(restart_schedule.validate(self.schedule)["discordWebhookUrl"], self.webhook)
            projected = restart_schedule.report()
        self.assertTrue(projected["discordWebhookSet"])
        self.assertNotIn("discordWebhookUrl", projected)

    def test_rejects_urls_outside_the_discord_webhook_endpoint(self):
        with self.assertRaisesRegex(ValueError, "valid Discord"):
            restart_schedule.validate(self.schedule | {"discordWebhookUrl": "https://discord.com.example.org/api/webhooks/123/example"})

    def test_only_enabled_events_send_and_tests_do_not_ping(self):
        config = {"discordWebhookUrl": self.webhook, "discordEnabled": True, "discordMentionId": "everyone"}
        with patch.object(restart_schedule, "HTTPSConnection") as connect:
            self.assertFalse(restart_schedule.notify(config, "online", "Lab", "Ready"))
            connect.assert_not_called()
            connect.return_value.getresponse.return_value.status = 204
            self.assertTrue(restart_schedule.notify(config, "notice", "Lab", "Restart soon", sample=True))
            body = json.loads(connect.return_value.request.call_args.args[2])
            self.assertEqual(body["allowed_mentions"], {"parse": []})
            self.assertNotIn("content", body)
            self.assertEqual(connect.return_value.request.call_args.args[:2], ("POST", "/api/webhooks/123456789/fixture-token"))
