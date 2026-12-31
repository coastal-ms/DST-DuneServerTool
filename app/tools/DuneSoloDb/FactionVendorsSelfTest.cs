using System.Text.Json;

namespace DuneSoloDb;

internal static partial class Program
{
    private static void SelfTestFactionVendors(string root, string source, string adapter)
    {
        var catalog = Path.Combine(root, "faction-vendor-nodes.json");
        File.WriteAllText(catalog, JsonSerializer.Serialize(new {
            climb_the_ranks_nodes = new[] { "DA_FQ_ClimbTheRanks.JoinAHouse" },
            climb_the_ranks_story_nodes = Array.Empty<string>(),
            climb_the_ranks_story_nodes_atreides = Array.Empty<string>(),
            climb_the_ranks_story_nodes_harkonnen = Array.Empty<string>(),
            landsraad_mission_nodes_atreides = Array.Empty<string>(),
            landsraad_mission_nodes_harkonnen = Array.Empty<string>()
        }));
        foreach (var house in new[] { "Atreides", "Harkonnen" })
        {
            var target = Path.Combine(root, house + "-vendor.db");
            var sqlite = target + ".sqlite";
            File.WriteAllBytes(sqlite, Unwrap(File.ReadAllBytes(source)).SqliteBytes);
            var houseId = house == "Atreides" ? 1 : 2;
            var otherTag = houseId == 1 ? "Faction.Harkonnen.Tier2" : "Faction.Atreides.Tier2";
            using (var db = OpenWritable(sqlite))
            {
                ExecuteNonQuery(db, "UPDATE player_faction SET faction_id=$house WHERE actor_id=11;", ("$house", houseId));
                ExecuteNonQuery(db, "INSERT INTO player_tags VALUES (1,$other),(1,$current),(999,$higher);",
                    ("$other", otherTag), ("$current", $"Faction.{house}.Tier2"), ("$higher", $"Faction.{house}.Tier5"));
            }
            WrapSqlite(sqlite, target);
            var pass = 0;
            void Check(string action, int amount, int expectedTier)
            {
                var backup = target + "." + pass++ + ".bak";
                var before = File.ReadAllBytes(target);
                SetFactionProgression(target, backup, adapter, catalog, house, action, amount);
                if (!File.ReadAllBytes(backup).SequenceEqual(before)) throw new InvalidOperationException("Faction backup differs.");
                File.WriteAllBytes(sqlite, Unwrap(File.ReadAllBytes(target)).SqliteBytes);
                using var db = OpenWritable(sqlite);
                var actual = ReadStrings(db,"SELECT tag FROM player_tags WHERE character_id=1 AND tag LIKE $prefix ORDER BY tag;",
                    ("$prefix", $"Faction.{house}.Tier%"));
                if (!actual.SequenceEqual(Enumerable.Range(0, expectedTier + 1).Select(t => $"Faction.{house}.Tier{t}"))
                    || ScalarLong(db, "SELECT COUNT(*) FROM player_tags WHERE character_id=1 AND tag=$other;", ("$other", otherTag)) != 1
                    || ScalarLong(db, "SELECT COUNT(*) FROM player_tags WHERE character_id=999 AND tag=$tag;", ("$tag", $"Faction.{house}.Tier5")) != 1
                    || ScalarLong(db, "SELECT COUNT(*) FROM journey_story_node WHERE story_node_id='DA_FQ_ClimbTheRanks.JoinAHouse';") != 0
                    || ScalarLong(db, "SELECT faction_id FROM player_faction WHERE actor_id=11;") != houseId)
                    throw new InvalidOperationException($"Vendor scope mismatch for {house} after {action}.");
            }
            Check("rank20", 0, 5);
            Check("rank20", 0, 5);
            Check("set-reputation", 499, 2);
            Check("add-reputation", 1, 3);
            Check("set-reputation", 0, 0);
        }
    }
}
