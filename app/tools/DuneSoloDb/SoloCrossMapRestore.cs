using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;

namespace DuneSoloDb;

internal static partial class Program
{
    private const string BackupSchemaPrefix = "dst_solo_backup_";
    private static readonly Lazy<string> BackupSchema = new(() =>
    {
        using var resource = typeof(Program).Assembly.GetManifestResourceStream("DuneSoloDb.CrossMapRestore.sql")
            ?? throw new InvalidDataException("The Solo cross-map restore rules are missing.");
        using var reader = new StreamReader(resource);
        return reader.ReadToEnd().ReplaceLineEndings("\n");
    });

    private static readonly Lazy<Dictionary<string, string>> BackupDefinitions = new(() =>
        Regex.Matches(BackupSchema.Value, @"(?ms)^CREATE (?:TABLE|VIEW|TRIGGER) (dst_solo_backup_[a-z_]+)\b.*?(?=^CREATE |^INSERT |\z)")
            .ToDictionary(match => match.Groups[1].Value, match => match.Value.Trim().TrimEnd(';'), StringComparer.Ordinal));

    private static (bool Enabled, bool Supported) ReadSoloCrossMapState(SqliteConnection connection)
    {
        var definitions = new Dictionary<string, string>(StringComparer.Ordinal);
        using (var command = connection.CreateCommand())
        {
            command.CommandText = """
                SELECT name, COALESCE(sql, '') FROM sqlite_schema WHERE name GLOB 'dst_solo_backup_*';
                """;
            using var rows = command.ExecuteReader();
            while (rows.Read())
                definitions.Add(rows.GetString(0), rows.GetString(1).ReplaceLineEndings("\n").Trim().TrimEnd(';'));
        }

        var enabled = definitions.Count != 0;
        var supported = new[] { "actors", "totems", "base_backups", "base_backup_linked_actors", "player_state" }
            .All(table => TableExists(connection, table));
        if (supported && enabled)
        {
            var expected = BackupDefinitions.Value;
            supported = definitions.Count == expected.Count &&
                expected.All(entry => definitions.TryGetValue(entry.Key, out var actual) && actual == entry.Value);
            if (supported)
            {
                try { ScalarLong(connection, "SELECT COUNT(*) FROM dst_solo_backup_candidates;"); }
                catch (SqliteException) { supported = false; }
            }
        }

        return (enabled, supported);
    }

    private static object SoloCrossMapStatus(string input) =>
        WithSoloSqlite(input, connection =>
        {
            var (enabled, supported) = ReadSoloCrossMapState(connection);
            return new { ok = true, available = true, enabled, supported, applied = enabled && supported };
        });

    private static object SetSoloCrossMapRestore(string input, string backup, bool enable)
    {
        var original = ReadStable(input);
        EnsureWritableInspection(InspectBytes(original, input));
        var temp = Path.Combine(Path.GetTempPath(), $"dune-solo-cross-map-{Guid.NewGuid():N}");
        Directory.CreateDirectory(temp);
        try
        {
            var sqlite = Path.Combine(temp, "game.sqlite");
            File.WriteAllBytes(sqlite, Unwrap(original).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
            {
                DataSource = sqlite, Mode = SqliteOpenMode.ReadWrite, Pooling = false
            }.ToString()))
            {
                connection.Open();
                ExecuteNonQuery(connection, "PRAGMA foreign_keys = ON; BEGIN IMMEDIATE;");
                var state = ReadSoloCrossMapState(connection);
                if (!state.Supported)
                    throw new InvalidDataException("The Solo save contains unsupported cross-map restoration data.");
                if (state.Enabled == enable)
                    return new { ok = true, available = true, enabled = enable, supported = true, applied = enable };

                if (enable)
                {
                    ExecuteNonQuery(connection, BackupSchema.Value);
                }
                else
                {
                    var owned = new List<(string Type, string Name)>();
                    using (var query = connection.CreateCommand())
                    {
                        query.CommandText = """
                            SELECT type, name FROM sqlite_schema WHERE name GLOB 'dst_solo_backup_*'
                            ORDER BY CASE type WHEN 'trigger' THEN 0 WHEN 'view' THEN 1 ELSE 2 END;
                            """;
                        using var reader = query.ExecuteReader();
                        while (reader.Read())
                            owned.Add((reader.GetString(0), reader.GetString(1)));
                    }
                    foreach (var (type, name) in owned.Where(item => item.Type == "trigger"))
                        DropSoloBackupSchemaObject(connection, type, name);
                    ExecuteNonQuery(connection, """
                        UPDATE actors SET map = (SELECT original_map FROM dst_solo_backup_original_map WHERE actor_id = actors.id)
                        WHERE state > 0 AND dimension_index = 0
                          AND map = (SELECT projected_map FROM dst_solo_backup_original_map WHERE actor_id = actors.id)
                          AND EXISTS (SELECT 1 FROM base_backup_linked_actors WHERE actor_id = actors.id);
                        """);
                    foreach (var (type, name) in owned.Where(item => item.Type != "trigger"))
                        DropSoloBackupSchemaObject(connection, type, name);
                }

                if (ReadSoloCrossMapState(connection) != (enable, true))
                    throw new InvalidDataException("The Solo cross-map restoration setting could not be verified.");
                ExecuteNonQuery(connection, "COMMIT;");
            }

            var candidate = Path.Combine(temp, "candidate.db");
            WrapSqlite(sqlite, candidate);
            Restore(candidate, input, backup, expectedTargetBytes: original, requireGameClosed: true);
            return new { ok = true, available = true, enabled = enable, supported = true, applied = enable, safetyBackup = backup };
        }
        finally
        {
            try { Directory.Delete(temp, recursive: true); }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }

    private static void DropSoloBackupSchemaObject(SqliteConnection connection, string type, string name)
    {
        if (type is not ("trigger" or "view" or "table") ||
            !name.StartsWith(BackupSchemaPrefix, StringComparison.Ordinal) ||
            name.Any(character => !(char.IsAsciiLetterLower(character) || character == '_')))
            throw new InvalidDataException("Unrecognized Solo backup schema object.");
        ExecuteNonQuery(connection, $"DROP {type} \"{name}\";");
    }
}
