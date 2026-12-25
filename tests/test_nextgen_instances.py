import sys
from pathlib import Path
from unittest import TestCase
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import sietches


class Instances(TestCase):
    stock = {"partitions": [
        dict(id=1, map="Survival_1", dimension=0, blocked=False, definition={}),
        dict(id=8, map="DeepDesert_1", dimension=0, blocked=False, definition={"maxX": 5}),
    ]}
    initial = {"count": 1, "ids": [1], "names": []}

    def test_stable_identity_and_add_only(self):
        request = dict(count=2, names=["Main", "Second"], applyNames=True, desertCount=2)
        saved = sietches.change(self.stock, self.initial, request)
        self.assertEqual(saved["ids"], [1, 9])
        self.assertEqual(saved["desertIds"], [10])
        self.assertEqual(sietches.name_for(saved, 9), "Second")
        self.assertEqual(sietches.change(self.stock, saved, request), saved)
        with self.assertRaises(ValueError):
            sietches.change(self.stock, saved, dict(request, desertCount=1))
        expanded = sietches.change(self.stock, saved, dict(request, count=6, desertCount=6))
        rows = sietches.bind(self.stock, expanded)["partitions"]
        self.assertEqual(len({r["id"] for r in rows}), 12)
        self.assertEqual([r["dimension"] for r in rows if r["map"] == "DeepDesert_1"], list(range(6)))
        world = Mock()
        world.psql.return_value = "[]"
        sietches.sync_database(world, "db", self.stock, saved)
        sql = world.psql.call_args.args[1]
        self.assertIn("10,'DeepDesert_1'", sql)
        self.assertNotIn("DELETE", sql)
        world.psql.return_value = '[{"partition_id":10,"dimension_index":1,"map":"Other"}]'
        with self.assertRaises(ValueError):
            sietches.sync_database(world, "db", self.stock, saved)
