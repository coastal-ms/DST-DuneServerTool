using Microsoft.Data.Sqlite;
using System.Text.Json.Nodes;

namespace DuneSoloDb;

internal static partial class Program
{
    private static void GrantPolarConstruction(SqliteConnection db, long character, long pawn)
    {
        if (ScalarLong(db, "SELECT count(*) FROM journey_story_node WHERE character_id=$id AND story_node_id IN ('DA_SQ_WaterWars','DA_SQ_WaterWars.TheEnd.Reconvene.TalkToTekna');", ("$id", character)) != 2)
            throw new InvalidDataException("Blood and Ice is missing or incomplete in this Solo save.");

        var properties = ReadActorProperties(db, pawn);
        if (properties["TechKnowledgePlayerComponent"]?["m_TechKnowledge"]?["m_TechKnowledgeData"] is not JsonArray tech)
            throw new InvalidDataException("Cannot verify the selected character’s research.");

        foreach (var device in new[] { "PolarFabricator", "IceRefinery", "IsotopeGenerator", "WaterTower" })
        {
            var patent = device + "_Patent";
            var key = "BLD_" + patent;
            var piece = device + "_Placeable";
            var entry = tech.SingleOrDefault(t => t?["ItemKey"]?.GetValue<string>() == key);
            if (entry == null)
                tech.Add(new JsonObject { ["ItemKey"] = key, ["UnlockedState"] = "Purchased", ["bIsNewEntry"] = false });
            else
                entry["UnlockedState"] = "Purchased";

            // Cleared notifications must stay cleared when replaying the journey.
            long Learned() => ScalarLong(db, "SELECT count(*) FROM building_progression_learned_building_sets WHERE character_id=$id AND learned_building_set=$patent;", ("$id", character), ("$patent", patent));
            if (Learned() == 0)
            {
                ExecuteNonQuery(db, "INSERT INTO building_progression_learned_building_sets(character_id,learned_building_set) VALUES($id,$patent);", ("$id", character), ("$patent", patent));
                ExecuteNonQuery(db, "INSERT INTO building_progression_new_buildable_pieces(character_id,new_buildable_piece) SELECT $id,$piece WHERE NOT EXISTS (SELECT 1 FROM building_progression_new_buildable_pieces WHERE character_id=$id AND new_buildable_piece=$piece);", ("$id", character), ("$piece", piece));
            }
            if (Learned() != 1) throw new InvalidDataException($"Could not verify {device} construction access.");
        }
        WriteActorProperties(db, pawn, properties);
        if (!JsonNode.DeepEquals(properties, ReadActorProperties(db, pawn)))
            throw new InvalidDataException("Could not verify the saved Polar device research.");
    }
}
