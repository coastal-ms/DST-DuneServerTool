import io
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import world


class NextGenGuestAddressTests(unittest.TestCase):
    def discover(self, configured, addresses):
        routes = [{"dev": "eth0", "gateway": "192.168.77.1"}]
        interfaces = [
            {"ifname": "eth0", "addr_info": [{"local": address} for address in addresses]},
            {"ifname": "podman0", "addr_info": [{"local": "10.88.0.1"}]},
        ]
        with patch.object(
            world.subprocess, "run",
            side_effect=[SimpleNamespace(stdout=json.dumps(data)) for data in (routes, interfaces)],
        ):
            return world.profile(configured)["address"]

    def test_uses_alternate_default_switch_after_import(self):
        self.assertEqual(self.discover("172.27.188.26", ["192.168.77.41"]), "192.168.77.41")

    def test_preserves_an_assigned_pinned_address_and_refuses_to_guess(self):
        addresses = ["192.168.77.41", "192.168.77.42"]
        self.assertEqual(self.discover("192.168.77.42", addresses), "192.168.77.42")
        with self.assertRaisesRegex(ValueError, "uniquely verified"):
            self.discover("172.27.188.26", addresses)

    def test_public_address_does_not_replace_the_private_management_address(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(world, "PRIVATE", Path(folder)):
            profile_path = Path(folder, "setup-profile.json")
            profile_path.write_text(json.dumps({"publicAddress": "8.8.4.4"}), encoding="utf-8")
            self.assertEqual(self.discover("192.168.77.41", ["192.168.77.41"]), "192.168.77.41")
            for address in ("192.168.77.41", "100.64.0.1", "224.0.0.1", "::1"):
                profile_path.write_text(json.dumps({"publicAddress": address}), encoding="utf-8")
                with self.subTest(address=address), self.assertRaisesRegex(ValueError, "public IPv4"):
                    self.discover("192.168.77.41", ["192.168.77.41"])

    def test_public_address_detection_uses_the_guest_and_preserves_saved_settings(self):
        profile = {"name": "Lab", "region": "Europe", "address": "192.168.77.41", "publicAddress": "8.8.8.8"}
        opener = SimpleNamespace(open=lambda *_args, **_kwargs: io.BytesIO(b"8.8.4.4\n"))
        with patch.object(world, "build_opener", return_value=opener):
            self.assertEqual(world.detect_public_address(profile), "8.8.4.4")
        self.assertEqual(profile["publicAddress"], "8.8.8.8")

    def test_public_address_detection_skips_non_public_answers(self):
        profile = {"name": "Lab", "region": "Europe", "address": "192.168.77.41"}
        responses = iter([io.BytesIO(b"192.168.77.41"), io.BytesIO(b"8.8.4.4")])
        opener = SimpleNamespace(open=lambda *_args, **_kwargs: next(responses))
        with patch.object(world, "build_opener", return_value=opener):
            self.assertEqual(world.detect_public_address(profile), "8.8.4.4")

    def test_public_address_detection_failure_leaves_an_editable_manual_path(self):
        profile = {"name": "Lab", "region": "Europe", "address": "192.168.77.41"}
        opener = SimpleNamespace(open=lambda *_args, **_kwargs: io.BytesIO(b"100.64.0.1"))
        with patch.object(world, "build_opener", return_value=opener):
            with self.assertRaisesRegex(ValueError, "Enter it manually"):
                world.detect_public_address(profile)

    def test_accepts_an_assigned_address_ending_in_219_on_another_network(self):
        self.assertEqual(self.discover(None, ["172.19.212.219"]), "172.19.212.219")

    def test_rejects_unassigned_public_and_container_addresses(self):
        with self.assertRaisesRegex(ValueError, "uniquely verified"):
            self.discover("10.88.0.1", ["169.254.1.10", "198.51.100.8"])
        with patch.object(world.subprocess, "run") as run:
            for address in ("203.0.113.8", "198.51.100.8", "127.0.0.1", "::1"):
                with self.subTest(address=address), self.assertRaisesRegex(ValueError, "private isolated"):
                    world.profile(address)
            run.assert_not_called()
