using Microsoft.Data.Sqlite;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace DuneSoloDb;

internal static partial class Program
{
    private static string? CharacterNameColumn(SqliteConnection connection)
    {
        var column = ScalarString(connection, """
            SELECT name FROM pragma_table_info('player_state')
            WHERE name IN ('character_name', 'name')
            ORDER BY CASE name WHEN 'character_name' THEN 0 ELSE 1 END
            LIMIT 1;
            """);
        return column is "character_name" or "name" ? column : null;
    }

    private static string? ReadSoloCharacterName(SqliteConnection connection)
    {
        var column = CharacterNameColumn(connection);
        if (column is null) return null;
        var name = ScalarString(connection, $"SELECT {column} FROM player_state LIMIT 1;");
        return string.IsNullOrWhiteSpace(name) ? null : name;
    }

    private static string? SoloPickerPath(string input)
    {
        if (!string.Equals(Path.GetFileName(input), "game.db", StringComparison.OrdinalIgnoreCase))
            return null;
        var directory = Path.GetDirectoryName(Path.GetFullPath(input))!;
        var slot = Path.Combine(directory, "SOLO");
        var picker = Path.Combine(slot, "CharacterData.json");
        var list = Path.Combine(directory, "CharacterList.json");
        if (!File.Exists(picker) || !File.Exists(list) ||
            (File.GetAttributes(slot) & FileAttributes.ReparsePoint) != 0 ||
            (File.GetAttributes(picker) & FileAttributes.ReparsePoint) != 0)
            return null;
        return JsonNode.Parse(File.ReadAllText(list))?["CharacterList"] is JsonArray entries &&
            entries.Any(entry => entry is JsonValue value && value.TryGetValue<string>(out var id) && id == "SOLO")
            ? picker : null;
    }

    private static string? ReadSoloPickerName(string input)
    {
        try
        {
            var picker = SoloPickerPath(input);
            return picker is null ? null : JsonNode.Parse(File.ReadAllText(picker))?["CharacterName"]?.GetValue<string>();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException)
        {
            return null;
        }
    }

    private static void ReplaceSoloPicker(string path, byte[] expected, byte[] replacement)
    {
        var temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            File.WriteAllBytes(temp, replacement);
            if (!ReadStable(path).SequenceEqual(expected))
                throw new IOException("The Solo character picker changed. Refresh before renaming.");
            File.Replace(temp, path, null, ignoreMetadataErrors: true);
        }
        finally
        {
            TryDelete(temp);
        }
    }

    private static object RenameCharacter(string input, string safetyBackup, string expectedEncoded, string nameEncoded,
        bool requireGameClosed = true)
    {
        var utf8 = new UTF8Encoding(false, true);
        var expected = utf8.GetString(Convert.FromBase64String(expectedEncoded));
        var name = utf8.GetString(Convert.FromBase64String(nameEncoded)).Trim();
        if (name.Length == 0 || name.Any(char.IsControl) || utf8.GetByteCount(name) > 256)
            throw new InvalidDataException("Enter a character name of at most 256 UTF-8 bytes without control characters.");
        var picker = SoloPickerPath(input)
            ?? throw new InvalidDataException("The Steam Solo character picker data is unavailable. Load this Solo character in Dune once, close the game, and refresh.");
        var originalPicker = ReadStable(picker);
        var summary = JsonNode.Parse(utf8.GetString(originalPicker).TrimStart('\uFEFF')) as JsonObject
            ?? throw new InvalidDataException("Solo character picker data is invalid.");
        if (summary["CharacterName"]?.GetValue<string>() != expected)
            throw new InvalidDataException("The Solo character name changed. Refresh the connected profile and try again.");
        if (name == expected && InspectPath(input).CharacterName == name)
            throw new InvalidDataException("Enter a different character name.");

        summary["CharacterName"] = name;
        var updatedPicker = JsonSerializer.SerializeToUtf8Bytes(summary);
        var pickerBackup = safetyBackup + ".picker.json";
        var replacedPicker = false;
        try
        {
            return RunProgressionMutation(input, safetyBackup, "rename-character", sqlite =>
            {
                using var connection = OpenWritable(sqlite);
                BeginImmediate(connection);
                var column = CharacterNameColumn(connection)
                    ?? throw new InvalidDataException("This Solo save has no supported character name field.");
                var changed = ExecuteNonQuery(connection, $"""
                    UPDATE player_state SET {column} = $name
                    WHERE (SELECT COUNT(*) FROM player_state) = 1;
                    """, ("$name", name));
                if (changed != 1 || !string.Equals(ReadSoloCharacterName(connection), name, StringComparison.Ordinal))
                    throw new InvalidDataException("The new Solo character name could not be verified.");
                ValidateDatabase(connection);
                Commit(connection);
                return new { characterName = name, pickerBackup };
            }, requireGameClosed: requireGameClosed, beforeReplace: () =>
            {
                if (requireGameClosed) AssertSoloGameClosedForMutation(input);
                Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(pickerBackup))!);
                using (var backup = new FileStream(pickerBackup, FileMode.CreateNew, FileAccess.Write))
                    backup.Write(originalPicker);
                ReplaceSoloPicker(picker, originalPicker, updatedPicker);
                replacedPicker = true;
                if (!ReadStable(picker).SequenceEqual(updatedPicker))
                    throw new InvalidDataException("The new character picker name could not be verified.");
            });
        }
        catch
        {
            if (replacedPicker && InspectPath(input).CharacterName != name)
                ReplaceSoloPicker(picker, updatedPicker, originalPicker);
            throw;
        }
    }

    private static void TestRenameCharacter(string root, string source)
    {
        var profile = Path.Combine(root, "rename-fixture");
        var slot = Path.Combine(profile, "SOLO");
        Directory.CreateDirectory(slot);
        var input = Path.Combine(profile, "game.db");
        File.Copy(source, input);
        var original = ReadStable(input);
        var before = InspectPath(input);
        var previous = before.CharacterName ?? throw new InvalidDataException("Missing fixture character name.");
        File.WriteAllText(Path.Combine(profile, "CharacterList.json"), """{"CharacterList":["SOLO","OtherSlot"]}""");
        var picker = Path.Combine(slot, "CharacterData.json");
        var oldPicker = JsonSerializer.SerializeToUtf8Bytes(new { CharacterName = "Picker name", Level = 39 });
        File.WriteAllBytes(picker, oldPicker);
        var safety = Path.Combine(root, "safety", "game-before-rename.db");
        const string name = "Irulan d’Arrakis";
        static string Encode(string text) => Convert.ToBase64String(Encoding.UTF8.GetBytes(text));

        RenameCharacter(input, safety, Encode("Picker name"), Encode(name), requireGameClosed: false);
        var after = InspectPath(input);
        if (after.CharacterName != name || after.CharacterPickerName != name || after.CharacterCount != 1 ||
            after.Currencies != before.Currencies || !ReadStable(safety).SequenceEqual(original) ||
            !ReadStable(safety + ".picker.json").SequenceEqual(oldPicker) ||
            JsonNode.Parse(File.ReadAllText(picker))?["Level"]?.GetValue<int>() != 39)
            throw new InvalidDataException("Solo rename did not preserve the original save and currency state.");

        var staleBackup = Path.Combine(root, "safety", "stale-rename.db");
        var renamedBytes = ReadStable(input);
        try
        {
            RenameCharacter(input, staleBackup, Encode(previous), Encode("Other"), requireGameClosed: false);
            throw new InvalidOperationException("A stale rename unexpectedly succeeded.");
        }
        catch (InvalidDataException error) when (error.Message.Contains("name changed", StringComparison.Ordinal))
        {
            if (File.Exists(staleBackup) || !ReadStable(input).SequenceEqual(renamedBytes))
                throw new InvalidOperationException("A stale rename changed the save or created a backup.");
        }

        var renamedPicker = ReadStable(picker);
        try
        {
            RestoreVerificationProbe = () => throw new InvalidOperationException("Forced rename verification failure.");
            RenameCharacter(input, Path.Combine(root, "safety", "rollback-rename.db"),
                Encode(name), Encode("Other"), requireGameClosed: false);
            throw new InvalidOperationException("Rename rollback fixture unexpectedly succeeded.");
        }
        catch (InvalidOperationException error) when (error.Message == "Forced rename verification failure.")
        {
            if (!ReadStable(input).SequenceEqual(renamedBytes) || !ReadStable(picker).SequenceEqual(renamedPicker))
                throw new InvalidOperationException("A failed rename did not restore both files.");
        }
        finally
        {
            RestoreVerificationProbe = null;
        }
    }
}
