import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "nextgen" / "runtime"))
import sietches
import map_demand
import warm_maps
import world as runtime_world


class Instances(TestCase):
    stock = {"partitions": [
        dict(id=1, map="Survival_1", dimension=0, blocked=False, definition={}),
        dict(id=8, map="DeepDesert_1", dimension=0, blocked=False, definition={"maxX": 5}),
    ]}
    initial = {"count": 1, "ids": [1], "names": []}

    def test_single_hagga_name_persists_without_changing_its_partition(self):
        named = sietches.change(self.stock, self.initial, dict(count=1, names=["Makab"], applyNames=True))
        self.assertEqual(sietches.bind(self.stock, named), sietches.bind(self.stock, self.initial))
        with TemporaryDirectory() as directory:
            private = Path(directory)
            sietches.save(private, named)
            with patch.object(sietches.map_memory, "stock_limits", return_value={"Survival_1": 15 * sietches.map_memory.GIB}):
                overview = sietches.overview(private, self.stock, "test-world")
            self.assertEqual(overview["sietches"][0]["partitionId"], 1)
            self.assertEqual(overview["sietches"][0]["name"], "Makab")
        cleared = sietches.change(self.stock, named, dict(count=1, names=[], applyNames=False))
        self.assertEqual(cleared, self.initial)

    def test_deep_desert_names_stay_with_existing_partitions(self):
        request = dict(count=1, names=[], applyNames=False, desertCount=2)
        installed = sietches.change(self.stock, self.initial, request)
        named = sietches.change(self.stock, installed, dict(request, desertNames={"8": "North", "9": " South "}))
        self.assertEqual(sietches.bind(self.stock, named), sietches.bind(self.stock, installed))
        with TemporaryDirectory() as directory:
            private = Path(directory)
            sietches.save(private, named)
            saved = sietches.settings(private)
            self.assertEqual(sietches.name_for(saved, 8, "DeepDesert_1"), "North")
            self.assertEqual(sietches.name_for(saved, 9, "DeepDesert_1"), "South")
            self.assertEqual(sietches.name_for(saved, 9, "Survival_1"), "")
        expanded = sietches.change(self.stock, saved, dict(request, desertCount=3))
        self.assertEqual(expanded["desertNames"], named["desertNames"])
        cleared = sietches.change(self.stock, saved, dict(request, desertNames={"9": ""}))
        self.assertEqual(cleared["desertNames"], {"8": "North"})

    def test_deep_desert_names_reject_other_partitions_and_command_syntax(self):
        request = dict(count=1, names=[], applyNames=False, desertCount=2)
        installed = sietches.change(self.stock, self.initial, request)
        for names in ({"1": "Hagga"}, {"10": "Missing"}, {"8": "Name', OtherCommand"}, {"8": True}):
            with self.subTest(names=names), self.assertRaisesRegex(ValueError, "existing Deep Desert"):
                sietches.change(self.stock, installed, dict(request, desertNames=names))

    def test_deep_desert_names_reach_the_native_startup_command(self):
        if not sys.platform.startswith("linux"):
            self.skipTest("Guest shell")
        launcher = (Path(sietches.__file__).parent / "native-game.sh").read_text()
        projection = launcher[launcher.index("commands=\n"):launcher.index("chown -R dune:nogroup")]
        state = {**self.initial, "desertNames": {"8": "North", "9": "South"}}
        with TemporaryDirectory() as directory:
            (Path(directory) / ".dst-startup-exec-commands").write_text("Existing.Command\n")
            for partition, name in ((8, "North"), (9, "South")):
                result = subprocess.run(
                    ["sh", "-ec", projection + 'printf "%s\\n" "$@"'],
                    env={"settings": directory, "DST_SIETCH_NAME": sietches.name_for(state, partition, "DeepDesert_1")},
                    capture_output=True, text=True, check=True,
                )
                self.assertEqual(result.stdout.strip(), f"-ExecCmds=Existing.Command, Bgd.ServerDisplayName '{name}'")

    def test_overland_launcher_applies_picker_setting_only_when_requested(self):
        if not sys.platform.startswith("linux"):
            self.skipTest("Guest shell")
        launcher = (Path(sietches.__file__).parent / "native-game.sh").read_text()
        projection = launcher[launcher.index("commands=\n"):launcher.index("chown -R dune:nogroup")]
        with TemporaryDirectory() as directory:
            (Path(directory) / ".dst-startup-exec-commands").write_text("Existing.Command\n")
            for enabled in ("0", "1"):
                result = subprocess.run(
                    ["sh", "-ec", projection + 'printf "%s\\n" "$@"'],
                    env={"settings": directory, "DST_DIRECT_DEEP_DESERT": enabled},
                    capture_output=True, text=True, check=True,
                )
                expected = "-ExecCmds=Existing.Command"
                if enabled == "1":
                    expected += ", igw.travel.dimensionselection.enabled 0"
                self.assertEqual(result.stdout.strip(), expected)

    def test_security_zones_are_partition_local_at_each_start(self):
        if not sys.platform.startswith("linux"):
            self.skipTest("Guest shell")
        launcher = (Path(sietches.__file__).parent / "native-game.sh").read_text()
        script = launcher[launcher.index("# Apply the partition"):launcher.index("# The managed copy")]
        source = ("[/Script/DuneSandbox.SecurityZonesSubsystem]\n"
                  "m_bAreSecurityZonesEnabled=False\nOther=True\n"
                  ";DST-SecurityZones 39 DeepDesert_1 True\n"
                  ";DST-SecurityZones 1 Survival_1 True\n"
                  ";DST-SecurityZones 38 PolarCap_1 True\n")
        with TemporaryDirectory() as directory:
            ini = Path(directory) / "UserGame.ini"
            for partition, family, expected in ((8, "DeepDesert_1", "False"),
                                                (39, "DeepDesert_1", "True"),
                                                (1, "Survival_1", "True"),
                                                (38, "PolarCap_1", "True"),
                                                (39, "PolarCap_1", "False")):
                with self.subTest(partition=partition, family=family):
                    for _ in range(2):
                        ini.write_text(source)
                        subprocess.run(["sh", "-ec", script, "game", family],
                                       env={"effective": directory, "SERVER_INDEX": str(partition)}, check=True)
                        actual = [line for line in ini.read_text().splitlines()
                                  if line.startswith("m_bAreSecurityZonesEnabled=")]
                        self.assertEqual(actual, ["m_bAreSecurityZonesEnabled=" + expected])
                        self.assertIn("Other=True", ini.read_text())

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

    def test_disabling_an_extra_restores_stock_travel_and_suspends_its_keep_warm(self):
        installed = sietches.change(self.stock, self.initial, dict(
            count=1, names=[], applyNames=False, desertCount=2, desertNames={"8": "Main"}))
        extra = str(installed["desertIds"][0])
        disabled = sietches.change(self.stock, installed, {"desertEnabled": {extra: False}})
        template = sietches.bind(self.stock, disabled)
        maps = runtime_world.lifecycle_partitions(template)
        self.assertNotIn(int(extra), maps)
        self.assertEqual(disabled["desertIds"], installed["desertIds"])
        self.assertEqual(disabled["desertNames"], installed["desertNames"])
        previous = "[ InstancingModes ]\nDeepDesert_1=Dimension\n[ DeepDesert_1 ]\nEnforceSameHomeDimensionForAll=false\n"
        desired = map_demand.director_config(previous, set(maps.values()),
            fixed_deep_desert=map_demand.uses_fixed_deep_desert(template),
            stock_deep_desert=map_demand.restores_stock_deep_desert(template))
        self.assertIn("DeepDesert_1=ClassicalInstancing", desired)
        self.assertIn("EnforceSameHomeDimensionForAll=true", desired)
        with TemporaryDirectory() as directory, patch.object(runtime_world, "PRIVATE", Path(directory)):
            sietches.save(runtime_world.PRIVATE, disabled)
            (runtime_world.PRIVATE / "warm-maps.json").write_text(f"[{extra}]")
            self.assertEqual(warm_maps.preferences(maps), set())
            reenabled = sietches.change(self.stock, disabled, {"desertEnabled": {extra: True}})
            self.assertEqual(reenabled, installed)
            sietches.save(runtime_world.PRIVATE, reenabled)
            active = sietches.bind(self.stock, reenabled)
            self.assertTrue(map_demand.uses_fixed_deep_desert(active))
            self.assertEqual(warm_maps.preferences(runtime_world.lifecycle_partitions(active)), {int(extra)})
        with self.assertRaises(ValueError):
            sietches.change(self.stock, installed, {"desertEnabled": {"8": False}})
        database = Mock()
        database.psql.side_effect = ['[]', 't']
        with self.assertRaisesRegex(ValueError, 'Move characters'):
            sietches.sync_database(database, "db", self.stock, disabled)
        database.psql.side_effect = ['[]', 'f', '']
        sietches.sync_database(database, "db", self.stock, disabled)
        self.assertIn(f"SET blocked=true WHERE partition_id={extra}", database.psql.call_args.args[1])
