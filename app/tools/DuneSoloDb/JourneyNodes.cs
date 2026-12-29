using Microsoft.Data.Sqlite;

namespace DuneSoloDb;

internal static partial class Program
{
    private static object ReadJourneyNodes(string input) => WithSoloSqlite(input, db =>
    {
        var nodes = new List<object>();
        if (!TableExists(db, "journey_story_node"))
            return new { ok = true, nodes };

        using var command = db.CreateCommand();
        command.CommandText = """
            SELECT story_node_id,
                   COALESCE(json(complete_condition_state) = 'true', 0),
                   COALESCE(json(reveal_condition_state) = 'true', 0),
                   COALESCE(has_pending_reward, 0)
            FROM journey_story_node
            WHERE character_id = (SELECT id FROM player_state LIMIT 1)
            ORDER BY story_node_id;
            """;
        using var rows = command.ExecuteReader();
        while (rows.Read())
            nodes.Add(new
            {
                node_id = rows.GetString(0),
                is_complete = rows.GetBoolean(1),
                is_revealed = rows.GetBoolean(2),
                has_pending_reward = rows.GetBoolean(3)
            });
        return new { ok = true, nodes };
    });
}
