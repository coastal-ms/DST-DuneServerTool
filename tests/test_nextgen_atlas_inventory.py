"""Linux-only inventory cache checks for the paired guest."""
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


@unittest.skipUnless(sys.platform.startswith("linux"), "Podman adapter runs on Linux")
class InventoryTests(unittest.TestCase):
    def setUp(self):
        with patch.object(sys, "path", [str(Path(__file__).resolve().parents[1] / "nextgen/runtime"), *sys.path]):
            import atlas_adapter
        self.adapter = atlas_adapter
        folder = self.enterContext(tempfile.TemporaryDirectory())
        self.index = Path(folder) / "game-ids.json"
        self.enterContext(patch.object(atlas_adapter, "Path", return_value=Path(folder)))
        self.clock = self.enterContext(patch.object(atlas_adapter.time, "monotonic", return_value=1))
        self.listing = self.enterContext(patch.object(atlas_adapter, "list_owned_games", return_value={"a"*64}))

    def test_shared_per_project_and_expires_in_one_second(self):
        for _ in range(5):
            self.assertEqual(self.adapter.owned_games("one"), {"a"*64})
        self.listing.assert_called_once_with("one")
        self.clock.return_value = 2
        self.listing.return_value = {"b"*64}
        self.assertEqual(self.adapter.owned_games("one"), {"b"*64})
        self.adapter.owned_games("two")
        self.assertEqual(self.listing.call_count, 3)

    def test_partial_inventory_and_empty_world_are_rechecked(self):
        self.index.write_text("{")
        self.listing.return_value = set()
        self.assertFalse(self.adapter.owned_games("one"))
        self.listing.return_value = {"a"*64}
        self.assertEqual(self.adapter.owned_games("one"), {"a"*64})
        self.assertEqual(self.listing.call_count, 2)
