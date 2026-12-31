using System.Buffers.Binary;
using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Data.Sqlite;

namespace DuneSoloDb;

internal static partial class Program
{
    private static Action? RestoreVerificationProbe;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    // These picker-only templates have names but no item rules in the shared
    // catalog. Keep the verified fallback limits aligned with PlayersRmq.ps1.
    private static readonly IReadOnlyDictionary<string, int> KnownStackLimits =
        new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase)
        {
            ["Ammo"] = 1000,
            ["HeavyAmmo"] = 1000,
            ["InfantryRocketAmmo"] = 250,
            ["Napalm"] = 1000,
            ["RocketAmmo"] = 250,
            ["SolarisCoin"] = int.MaxValue,
            ["AntiRadiationPill"] = 20
        };

    // Supply catalog-aligned volumes when a reduced catalog omits vehicle modules.
    // Missing metadata must not manufacture an oversized item to block a grant.
    private static readonly IReadOnlyDictionary<string, double> KnownVolumeFallbacks =
        new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase)
        {
            ["RepairTool5"] = 1d,
            ["TreadwheelHull_6"] = 8d,
            ["SandcrawlerSpiceContainer_Unique_Capacity_6"] = 30d,
            ["SandcrawlerSpiceHeader_6"] = 30d
        };

    private static readonly IReadOnlyDictionary<string, string> SoloStorageLabels =
        new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            ["BasicContainer_Placeable"] = "Chest",
            ["SpiceSilo_Placeable"] = "Small Storage Container",
            ["StorageContainer_Placeable"] = "Storage Container",
            ["MediumStorageContainer_Placeable"] = "Medium Storage Container",
            ["Developer_StorageContainer_Placeable"] = "Developer Storage"
        };

    public static int Main(string[] args)
    {
        try
        {
            var options = ParseArgs(args);
            var command = RequireValue(options, "command").ToLowerInvariant();
            object result = command switch
            {
                "grant-legitimate-customization" => GrantLegitimateCustomization(Require(options, "input"),
                    Require(options, "safety-backup"), Require(options, "adapter"), Require(options, "reviewed-catalog"),
                    RequireValue(options, "customization-id")),
                "character-xp" => ChangeCharacterXp(Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), Require(options, "levels"), RequireValue(options, "action"),
                    ParseBalance(RequireValue(options, "amount"), "Character XP")),
                "diagnostics" => ExportDiagnostics(Require(options, "input")),
                "codex" => ReadCodex(Require(options, "input")),
                "activity" => ReadGameActivity(Require(options,"input")),
                "grant-codex" => GrantCodex(Require(options, "input"), Require(options, "safety-backup"), Require(options, "catalog"), Require(options, "selection")),
                "faction-progression" => SetFactionProgression(Require(options,"input"), Require(options,"safety-backup"),
                    Require(options,"adapter"), Require(options,"nodes"), RequireValue(options,"faction"),
                    RequireValue(options,"action"), ParseBalance(RequireValue(options,"amount"),"Faction reputation")),
                "reset-specialization-rewards" => ResetSpecializationRewards(
                    Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), Require(options, "keystones"), RequireValue(options, "track")),
                "set-specialization" => SetSpecialization(
                    Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), RequireValue(options, "track"),
                    ParseBalance(RequireValue(options, "level"), "Specialization level")),
                "inspect" => InspectPath(
                    Require(options, "input"),
                    options.TryGetValue("catalog", out var inspectCatalog)
                        ? Path.GetFullPath(inspectCatalog)
                        : null,
                    options.TryGetValue("adapter", out var inspectAdapter)
                        ? Path.GetFullPath(inspectAdapter)
                        : null),
                "backup" => Backup(Require(options, "input"), Require(options, "output")),
                "backup-character" => BackupCharacter(Require(options, "input")),
                "backup-characters" => BackupCharacters(Require(options, "input")),
                "edit-item" => EditInventoryItem(Require(options,"input"), Require(options,"safety-backup"), Require(options,"catalog"),
                    long.Parse(RequireValue(options,"item-id")), RequireValue(options,"revision"), RequireValue(options,"field"), File.ReadAllText(Require(options,"values-file"))),
                "restore" => Restore(
                    Require(options, "input"),
                    Require(options, "target"),
                    Require(options, "safety-backup")),
                "grant-items" => GrantItems(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "plan"),
                    Require(options, "catalog"),
                    options.TryGetValue("augment-catalog", out var augmentCatalog)
                        ? Path.GetFullPath(augmentCatalog)
                        : null),
                "delete-item-group" => DeleteInventoryGroup(Require(options, "input"),
                    Require(options, "safety-backup"), RequireValue(options, "template-id"),
                    RequireValue(options, "destination"),
                    ParseItemId(RequireValue(options, "expected-count"), "Expected stack count"),
                    ParseNonNegativeQuantity(RequireValue(options, "expected-total"), "Expected total"),
                    Require(options, "catalog")),
                "delete-item" => DeleteInventoryItem(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    ParseItemId(RequireValue(options, "item-id"), "Solo item id"),
                    ParseNonNegativeQuantity(
                        RequireValue(options, "expected-stack-size"),
                        "Expected stack size"),
                    ParseNonNegativeQuantity(
                        RequireValue(options, "quantity"),
                        "Delete quantity"),
                    Require(options, "catalog")),
                "import-blueprint" => ImportBlueprint(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "blueprint")),
                "list-blueprints" => ListBlueprints(Require(options, "input")),
                "export-blueprint" => ExportBlueprint(
                    Require(options, "input"),
                    ParseItemId(RequireValue(options, "id"), "Solo blueprint id")),
                "set-currencies" => SetCurrencies(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    ParseBalance(RequireValue(options, "solari"), "Solari"),
                    ParseBalance(RequireValue(options, "scrip"), "Landsraad Scrip")),
                "rename-character" => RenameCharacter(
                    Require(options, "input"), Require(options, "safety-backup"),
                    RequireValue(options, "expected-name-base64"), RequireValue(options, "name-base64")),
                "fill-water" => FillWaterContainer(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    ParseItemId(RequireValue(options, "item-id"), "Solo item id"),
                    Require(options, "adapter")),
                "repair-equipment" => RepairEquipment(Require(options, "input"), Require(options, "safety-backup"), Require(options, "catalog"), RequireValue(options, "destination")),
                "set-weapon-ammo" => SetWeaponAmmo(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    ParseItemId(RequireValue(options, "item-id"), "Solo item id"),
                    ParseBalance(RequireValue(options, "ammo"), "Ammo"),
                    Require(options, "catalog")),
                "max-augment-attributes" => MaxAugmentAttributes(
                    Require(options, "input"),
                    Require(options, "safety-backup")),
                "unlock-main-quest" => UnlockMainQuest(
                    Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), Require(options, "tags"),
                    RequireValue(options, "quest"), bool.Parse(options.GetValueOrDefault("include-faction-contracts", "false")),
                    options.GetValueOrDefault("war-profiteer", "auto")),
                "unlock-testing-stations" => UnlockTestingStations(
                    Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), RequireValue(options, "station"),
                    options.TryGetValue("challenge-level", out var challengeLevel) ? int.Parse(challengeLevel) : null),
                "unlock-trainer" => UnlockTrainer(
                    Require(options, "input"), Require(options, "safety-backup"),
                    Require(options, "adapter"), Require(options, "tags"), RequireValue(options, "job")),
                "max-specializations" => MaxSpecializations(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "adapter"),
                    Require(options, "keystones")),
                "complete-fremen" => CompleteFindTheFremen(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "adapter")),
                "reset-post-npe" => ResetPostNpe(Require(options, "input"), Require(options, "safety-backup"), Require(options, "adapter"), Require(options, "reset-catalog")),
                "complete-npe" => CompleteNpe(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "adapter")),
                "enable-skills" => EnableAllSkills(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "adapter"),
                    Require(options, "skills"), Require(options, "tags")),
                "set-progression-points" => SetProgressionPoints(
                    Require(options, "input"),
                    Require(options, "safety-backup"),
                    Require(options, "adapter"),
                    ParseBalance(RequireValue(options, "skill-points"), "Skill points"),
                    ParseBalance(RequireValue(options, "intel"), "Intel points")),
                "journey-nodes" => ReadJourneyNodes(Require(options, "input")),
                "cross-map-restore-status" => SoloCrossMapStatus(Require(options, "input")),
                "cross-map-restore-save" => SetSoloCrossMapRestore(
                    Require(options, "input"), Require(options, "safety-backup"),
                    bool.Parse(RequireValue(options, "enabled"))),
                "self-test-post-npe" => SelfTest(postNpeOnly: true),
                "self-test" => SelfTest(options.GetValueOrDefault("adapter"), shippedCatalogPath: options.GetValueOrDefault("catalog")),
                _ => throw new ArgumentException($"Unknown command: {command}")
            };
            WriteJson(result);
            return 0;
        }
        catch (Exception ex)
        {
            WriteJson(new { ok = false, error = ex.Message });
            return 1;
        }
    }

    private static object SetWeaponAmmo(
        string input,
        string safetyBackup,
        long itemId,
        long ammo,
        string catalogPath,
        bool requireGameClosed = true)
    {
        if (ammo < 0 || ammo > 2_000_000_000)
        {
            throw new InvalidDataException("Ammo must be between 0 and 2000000000.");
        }
        var catalog = ReadCatalog(catalogPath);
        var originalBytes = ReadStable(input);
        EnsureWritableInspection(InspectBytes(originalBytes, input, catalog));
        var wrapped = Unwrap(originalBytes);
        var root = Path.Combine(Path.GetTempPath(), $"dune-solo-ammo-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        var templateId = string.Empty;
        try
        {
            var sqlitePath = Path.Combine(root, "ammo.sqlite");
            File.WriteAllBytes(sqlitePath, wrapped.SqliteBytes);
            var connectionString = new SqliteConnectionStringBuilder
            {
                DataSource = sqlitePath,
                Mode = SqliteOpenMode.ReadWrite,
                Pooling = false
            }.ToString();
            using (var connection = new SqliteConnection(connectionString))
            {
                connection.Open();
                ExecuteNonQuery(connection, "PRAGMA foreign_keys = ON;");
                ExecuteNonQuery(connection, "BEGIN IMMEDIATE;");
                try
                {
                    var supportedInventories = ReadInventoryDestinations(connection, catalog)
                        .Select(value => value.Id)
                        .ToHashSet();
                    var pawnId = ScalarLong(
                        connection,
                        "SELECT player_pawn_id FROM player_state LIMIT 1;");
                    using var lookup = connection.CreateCommand();
                    lookup.CommandText = """
                        SELECT items.template_id,
                               items.inventory_id,
                               inventories.actor_id,
                               json(items.stats)
                        FROM items
                        JOIN inventories ON inventories.id = items.inventory_id
                        WHERE items.id = $item
                          AND json_valid(items.stats);
                        """;
                    lookup.Parameters.AddWithValue("$item", itemId);
                    using var lookupReader = lookup.ExecuteReader();
                    if (!lookupReader.Read())
                    {
                        throw new InvalidDataException(
                            "The selected item is missing or has invalid saved stats. Refresh and try again.");
                    }
                    templateId = lookupReader.GetString(0);
                    var inventoryId = lookupReader.GetInt64(1);
                    var actorId = lookupReader.IsDBNull(2) ? 0 : lookupReader.GetInt64(2);
                    var originalStats = lookupReader.GetString(3);
                    lookupReader.Close();
                    if (!supportedInventories.Contains(inventoryId) && actorId != pawnId)
                    {
                        throw new InvalidDataException(
                            "The selected ranged weapon is not in a supported Solo inventory.");
                    }
                    if (!TryReadWeaponAmmo(originalStats, templateId, catalog, out _))
                        throw new InvalidDataException("The selected item is not an editable ranged weapon. Refresh and try again.");
                    var affected = ExecuteNonQuery(
                        connection,
                        """
                        UPDATE items
                        SET stats = json($stats),
                            is_new = 1
                        WHERE id = $item;
                        """,
                        ("$stats", WithWeaponAmmo(originalStats, ammo)),
                        ("$item", itemId));
                    if (affected != 1)
                    {
                        throw new InvalidDataException("The selected ranged weapon was not updated.");
                    }
                    var verified = ScalarLong(
                        connection,
                        """
                        SELECT CAST(json_extract(
                            stats,
                            '$.FWeaponItemStats[1].CurrentAmmo'
                        ) AS INTEGER)
                        FROM items
                        WHERE id = $item;
                        """,
                        ("$item", itemId));
                    if (verified != ammo)
                    {
                        throw new InvalidDataException("Weapon ammo verification failed.");
                    }
                    var integrity = ScalarString(connection, "PRAGMA integrity_check;");
                    var foreignKeys = ScalarLong(
                        connection,
                        "SELECT COUNT(*) FROM pragma_foreign_key_check;");
                    if (!string.Equals(integrity, "ok", StringComparison.OrdinalIgnoreCase)
                        || foreignKeys != 0)
                    {
                        throw new InvalidDataException(
                            $"Weapon ammo validation failed (integrity={integrity}, foreignKeys={foreignKeys}).");
                    }
                    ExecuteNonQuery(connection, "COMMIT;");
                }
                catch
                {
                    try { ExecuteNonQuery(connection, "ROLLBACK;"); } catch { }
                    throw;
                }
            }

            var mutated = Path.Combine(root, "game.db");
            WrapSqlite(sqlitePath, mutated);
            EnsureWritableInspection(InspectPath(mutated, catalogPath));
            Restore(
                mutated,
                input,
                safetyBackup,
                expectedTargetBytes: originalBytes,
                requireGameClosed);
            return new
            {
                ok = true,
                itemId,
                templateId,
                currentAmmo = ammo,
                safetyBackup,
                inspection = InspectPath(input, catalogPath)
            };
        }
        finally
        {
            try
            {
                if (Directory.Exists(root))
                {
                    Directory.Delete(root, recursive: true);
                }
            }
            catch
            {
                // A stale temp directory is safer than hiding the ammo result.
            }
        }
    }

    private static Dictionary<string, string> ParseArgs(string[] args)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (var i = 0; i < args.Length; i++)
        {
            var key = args[i];
            if (!key.StartsWith("--", StringComparison.Ordinal) || i + 1 >= args.Length)
            {
                throw new ArgumentException($"Expected --name value, found: {key}");
            }
            result[key[2..]] = args[++i];
        }
        return result;
    }

    private static string Require(IReadOnlyDictionary<string, string> options, string key)
    {
        return Path.GetFullPath(RequireValue(options, key));
    }

    private static string RequireValue(IReadOnlyDictionary<string, string> options, string key)
    {
        if (options.TryGetValue(key, out var value) && !string.IsNullOrWhiteSpace(value))
        {
            return value;
        }
        throw new ArgumentException($"Missing --{key}.");
    }

    private static object Backup(string input, string output)
    {
        var bytes = ReadStable(input);
        var inspection = InspectBytes(bytes, input);
        EnsureWritableInspection(inspection);

        var outputDirectory = Path.GetDirectoryName(output)
            ?? throw new InvalidOperationException("Backup output has no parent directory.");
        Directory.CreateDirectory(outputDirectory);
        if (File.Exists(output))
        {
            throw new IOException($"Backup already exists: {output}");
        }

        var temp = Path.Combine(outputDirectory, $".{Path.GetFileName(output)}.{Guid.NewGuid():N}.tmp");
        try
        {
            File.WriteAllBytes(temp, bytes);
            using (var stream = new FileStream(temp, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                stream.Flush(flushToDisk: true);
            }
            File.Move(temp, output);
            WriteBackupCharacter(output);
        }
        finally
        {
            TryDelete(temp);
        }

        return new { ok = true, path = output, inspection };
    }

    private static object Restore(
        string input,
        string target,
        string safetyBackup,
        byte[]? expectedTargetBytes = null,
        bool requireGameClosed = false)
    {
        if (!File.Exists(target))
        {
            throw new FileNotFoundException("Target Solo save was not found.", target);
        }

        if (File.Exists(safetyBackup))
        {
            throw new IOException($"Safety backup already exists: {safetyBackup}");
        }

        var replacementBytes = ReadStable(input);
        var sourceInspection = InspectBytes(replacementBytes, input);
        EnsureWritableInspection(sourceInspection);

        var targetDirectory = Path.GetDirectoryName(target)
            ?? throw new InvalidOperationException("Target save has no parent directory.");
        Directory.CreateDirectory(Path.GetDirectoryName(safetyBackup)
            ?? throw new InvalidOperationException("Safety backup has no parent directory."));

        var temp = Path.Combine(targetDirectory, $".game.db.{Guid.NewGuid():N}.restore");
        var replaceBackup = Path.Combine(targetDirectory, $".game.db.{Guid.NewGuid():N}.previous");
        var safetyTemp = Path.Combine(
            Path.GetDirectoryName(safetyBackup)!,
            $".{Path.GetFileName(safetyBackup)}.{Guid.NewGuid():N}.tmp");
        var targetReplaced = false;
        try
        {
            File.WriteAllBytes(temp, replacementBytes);
            if (requireGameClosed)
            {
                AssertSoloGameClosedForMutation(target);
            }
            if (expectedTargetBytes is not null
                && !CryptographicOperations.FixedTimeEquals(
                    SHA256.HashData(expectedTargetBytes),
                    SHA256.HashData(ReadStable(target))))
            {
                throw new IOException(
                    "Solo save changed while the update was being prepared. Nothing was replaced.");
            }
            File.Replace(temp, target, replaceBackup, ignoreMetadataErrors: true);
            targetReplaced = true;
            File.Copy(replaceBackup, safetyTemp);
            File.Move(safetyTemp, safetyBackup);
            File.SetLastWriteTimeUtc(safetyBackup, DateTime.UtcNow);

            RestoreVerificationProbe?.Invoke();
            var restoredBytes = ReadStable(target);
            if (!CryptographicOperations.FixedTimeEquals(
                    SHA256.HashData(replacementBytes),
                    SHA256.HashData(restoredBytes)))
            {
                throw new InvalidDataException("Restored save does not match the validated backup.");
            }
            var restoredInspection = InspectBytes(restoredBytes, target);
            EnsureWritableInspection(restoredInspection);
            // Keep the immediate previous save until verification succeeds.
            WriteBackupCharacter(safetyBackup);
            File.Delete(replaceBackup);
            return new
            {
                ok = true,
                path = target,
                safetyBackup,
                inspection = restoredInspection
            };
        }
        catch
        {
            if (targetReplaced)
            {
                var previous = File.Exists(replaceBackup)
                    ? replaceBackup
                    : File.Exists(safetyBackup) ? safetyBackup : null;
                if (previous is not null)
                {
                    var rollbackTemp = Path.Combine(
                        targetDirectory,
                        $".game.db.{Guid.NewGuid():N}.rollback");
                    var failedTarget = Path.Combine(
                        targetDirectory,
                        $".game.db.{Guid.NewGuid():N}.failed");
                    try
                    {
                        File.Copy(previous, rollbackTemp);
                        File.Replace(rollbackTemp, target, failedTarget, ignoreMetadataErrors: true);
                        TryDelete(failedTarget);
                    }
                    finally
                    {
                        TryDelete(rollbackTemp);
                    }
                }
            }
            throw;
        }
        finally
        {
            TryDelete(temp);
            TryDelete(safetyTemp);
            if (File.Exists(replaceBackup) && !File.Exists(safetyBackup))
            {
                File.Copy(replaceBackup, safetyTemp);
                File.Move(safetyTemp, safetyBackup);
                File.Delete(replaceBackup);
            }
        }
    }

    private static object GrantItems(
            string input,
            string safetyBackup,
            string planPath,
            string catalogPath,
            string? augmentCatalogPath = null)
        {
            var originalBytes = ReadStable(input);
            var originalInspection = InspectBytes(originalBytes, input);
            EnsureWritableInspection(originalInspection);
            var wrapped = Unwrap(originalBytes);
            var plan = ReadGrantPlan(planPath);
            var catalog = ReadCatalog(catalogPath);
            var augmentCatalog = ReadGrantAugmentCatalog(augmentCatalogPath);

            var root = Path.Combine(Path.GetTempPath(), $"dune-solo-grant-{Guid.NewGuid():N}");
            Directory.CreateDirectory(root);
            try
            {
                var sqlitePath = Path.Combine(root, "grant.sqlite");
                File.WriteAllBytes(sqlitePath, wrapped.SqliteBytes);
                var summaries = ApplyItemGrant(sqlitePath, plan, catalog, augmentCatalog);
                var mutated = Path.Combine(root, "game.db");
                WrapSqlite(sqlitePath, mutated);
                var mutatedInspection = InspectPath(mutated);
                EnsureWritableInspection(mutatedInspection);
                Restore(mutated, input, safetyBackup);
                return new
                {
                    ok = true,
                    destination = plan.Destination,
                    granted = summaries,
                    safetyBackup,
                    inspection = InspectPath(input)
                };
            }
            finally
            {
                try
                {
                    if (Directory.Exists(root))
                    {
                        Directory.Delete(root, recursive: true);
                    }
                }
                catch
                {
                    // A stale temp directory is safer than hiding the grant result.
                }
            }
        }

        private static long ParseBalance(string value, string label)
        {
            if (!long.TryParse(value, out var parsed) || parsed < 0 || parsed > 2_000_000_000)
            {
                throw new ArgumentException($"{label} must be between 0 and 2000000000.");
            }
            return parsed;
        }

        private static long ParseItemId(string value, string label)
        {
            if (!long.TryParse(value, out var parsed) || parsed <= 0)
            {
                throw new ArgumentException($"A valid {label} is required.");
            }
            return parsed;
        }

        private static long ParseNonNegativeQuantity(string value, string label)
        {
            if (!long.TryParse(value, out var parsed) || parsed < 0)
            {
                throw new ArgumentException($"{label} must be a non-negative integer.");
            }
            return parsed;
        }

        private static object SetCurrencies(
            string input,
            string safetyBackup,
            long solari,
            long scrip)
        {
            var originalBytes = ReadStable(input);
            EnsureWritableInspection(InspectBytes(originalBytes, input));
            var wrapped = Unwrap(originalBytes);
            var root = Path.Combine(Path.GetTempPath(), $"dune-solo-currency-{Guid.NewGuid():N}");
            Directory.CreateDirectory(root);
            try
            {
                var sqlitePath = Path.Combine(root, "currency.sqlite");
                File.WriteAllBytes(sqlitePath, wrapped.SqliteBytes);
                var connectionString = new SqliteConnectionStringBuilder
                {
                    DataSource = sqlitePath,
                    Mode = SqliteOpenMode.ReadWrite,
                    Pooling = false
                }.ToString();
                using (var connection = new SqliteConnection(connectionString))
                {
                    connection.Open();
                    ExecuteNonQuery(connection, "PRAGMA foreign_keys = ON;");
                    ExecuteNonQuery(connection, "BEGIN IMMEDIATE;");
                    try
                    {
                        var controllerId = ScalarLong(
                            connection,
                            "SELECT player_controller_id FROM player_state LIMIT 1;");
                        foreach (var currency in new[] { (Id: 0, Balance: solari), (Id: 1, Balance: scrip) })
                        {
                            ExecuteNonQuery(
                                connection,
                                """
                                INSERT INTO player_virtual_currency_balances (
                                    player_controller_id,
                                    currency_id,
                                    balance
                                )
                                VALUES ($controller, $currency, $balance)
                                ON CONFLICT(player_controller_id, currency_id)
                                DO UPDATE SET balance = excluded.balance;
                                """,
                                ("$controller", controllerId),
                                ("$currency", currency.Id),
                                ("$balance", currency.Balance));
                        }
                        var verifiedSolari = ReadCurrencyBalance(connection, controllerId, 0);
                        var verifiedScrip = ReadCurrencyBalance(connection, controllerId, 1);
                        if (verifiedSolari != solari || verifiedScrip != scrip)
                        {
                            throw new InvalidDataException("Solo currency verification failed.");
                        }
                        var integrity = ScalarString(connection, "PRAGMA integrity_check;");
                        var foreignKeys = ScalarLong(
                            connection,
                            "SELECT COUNT(*) FROM pragma_foreign_key_check;");
                        if (!string.Equals(integrity, "ok", StringComparison.OrdinalIgnoreCase)
                            || foreignKeys != 0)
                        {
                            throw new InvalidDataException(
                                $"Currency write validation failed (integrity={integrity}, foreignKeys={foreignKeys}).");
                        }
                        ExecuteNonQuery(connection, "COMMIT;");
                    }
                    catch
                    {
                        try { ExecuteNonQuery(connection, "ROLLBACK;"); } catch { }
                        throw;
                    }
                }

                var mutated = Path.Combine(root, "game.db");
                WrapSqlite(sqlitePath, mutated);
                EnsureWritableInspection(InspectPath(mutated));
                Restore(mutated, input, safetyBackup);
                return new
                {
                    ok = true,
                    solari,
                    scrip,
                    safetyBackup,
                    inspection = InspectPath(input)
                };
            }
            finally
            {
                try
                {
                    if (Directory.Exists(root))
                    {
                        Directory.Delete(root, recursive: true);
                    }
                }
                catch
                {
                    // A stale temp directory is safer than hiding the currency result.
                }
            }
        }

    private static object FillWaterContainer(
        string input,
        string safetyBackup,
        long itemId,
        string adapterPath)
    {
        var adapter = ReadSoloAdapter(adapterPath);
        var originalBytes = ReadStable(input);
        EnsureWritableInspection(InspectBytes(originalBytes, input));
        var wrapped = Unwrap(originalBytes);
        var root = Path.Combine(Path.GetTempPath(), $"dune-solo-fill-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        var templateId = string.Empty;
        var capacity = 0d;
        try
        {
            var sqlitePath = Path.Combine(root, "fill.sqlite");
            File.WriteAllBytes(sqlitePath, wrapped.SqliteBytes);
            var connectionString = new SqliteConnectionStringBuilder
            {
                DataSource = sqlitePath,
                Mode = SqliteOpenMode.ReadWrite,
                Pooling = false
            }.ToString();
            using (var connection = new SqliteConnection(connectionString))
            {
                connection.Open();
                ExecuteNonQuery(connection, "PRAGMA foreign_keys = ON;");
                ExecuteNonQuery(connection, "BEGIN IMMEDIATE;");
                try
                {
                    var pawnId = ScalarLong(
                        connection,
                        "SELECT player_pawn_id FROM player_state LIMIT 1;");
                    using var lookup = connection.CreateCommand();
                    lookup.CommandText = """
                        SELECT items.template_id,
                               COALESCE(
                                   json_extract(items.stats, '$.FFillableItemStats[1].MaxAmount'),
                                   0
                               )
                        FROM items
                        JOIN inventories ON inventories.id = items.inventory_id
                        WHERE items.id = $item
                          AND inventories.actor_id = $pawn
                          AND (
                              lower(items.template_id) LIKE '%literjon%'
                              OR lower(items.template_id) LIKE '%dewpack%'
                              OR lower(items.template_id) LIKE '%decajon%'
                          );
                        """;
                    lookup.Parameters.AddWithValue("$item", itemId);
                    lookup.Parameters.AddWithValue("$pawn", pawnId);
                    using var lookupReader = lookup.ExecuteReader();
                    if (!lookupReader.Read())
                    {
                        throw new InvalidDataException(
                            "The selected water container was not found on the Solo character.");
                    }
                    templateId = lookupReader.GetString(0);
                    var storedMax = lookupReader.GetDouble(1);
                    capacity = storedMax > 0
                        ? storedMax
                        : adapter.WaterCapacities.TryGetValue(
                            templateId.ToLowerInvariant(),
                            out var fallback)
                            ? fallback
                            : 0;
                    if (capacity <= 0)
                    {
                        throw new InvalidDataException(
                            $"No verified water capacity is available for {templateId}.");
                    }
                    lookupReader.Close();
                    var affected = ExecuteNonQuery(
                        connection,
                        """
                        UPDATE items
                        SET stats = json_set(
                            CASE WHEN json_type(stats, '$.FFillableItemStats[1]') = 'object' THEN stats
                            ELSE json_set(stats, '$.FFillableItemStats', json('[[],{}]')) END,
                            '$.FFillableItemStats[1].CurrentAmount',
                            $capacity
                        ),
                            is_new = 1
                        WHERE id = $item
                          AND inventory_id IN (
                              SELECT id
                              FROM inventories
                              WHERE actor_id = $pawn
                          );
                        """,
                        ("$capacity", capacity),
                        ("$item", itemId),
                        ("$pawn", pawnId));
                    if (affected != 1)
                    {
                        throw new InvalidDataException(
                            "The selected water container was not found on the Solo character.");
                    }
                    var verified = ScalarDouble(
                        connection,
                        """
                        SELECT COALESCE(
                            json_extract(stats, '$.FFillableItemStats[1].CurrentAmount'),
                            -1
                        )
                        FROM items
                        WHERE id = $item;
                        """,
                        ("$item", itemId));
                    if (Math.Abs(verified - capacity) > 0.0001)
                    {
                        throw new InvalidDataException("Water-container fill verification failed.");
                    }
                    var integrity = ScalarString(connection, "PRAGMA integrity_check;");
                    var foreignKeys = ScalarLong(
                        connection,
                        "SELECT COUNT(*) FROM pragma_foreign_key_check;");
                    if (!string.Equals(integrity, "ok", StringComparison.OrdinalIgnoreCase)
                        || foreignKeys != 0)
                    {
                        throw new InvalidDataException(
                            $"Fillable write validation failed (integrity={integrity}, foreignKeys={foreignKeys}).");
                    }
                    ExecuteNonQuery(connection, "COMMIT;");
                }
                catch
                {
                    try { ExecuteNonQuery(connection, "ROLLBACK;"); } catch { }
                    throw;
                }
            }

            var mutated = Path.Combine(root, "game.db");
            WrapSqlite(sqlitePath, mutated);
            EnsureWritableInspection(InspectPath(mutated));
            Restore(mutated, input, safetyBackup);
            return new
            {
                ok = true,
                itemId,
                templateId,
                amount = capacity,
                safetyBackup,
                inspection = InspectPath(input, adapterPath: adapterPath)
            };
        }
        finally
        {
            try
            {
                if (Directory.Exists(root))
                {
                    Directory.Delete(root, recursive: true);
                }
            }
            catch
            {
                // A stale temp directory is safer than hiding the fill result.
            }
        }
    }

    private static IReadOnlyList<object> ApplyItemGrant(
            string sqlitePath,
            GrantPlan plan,
            IReadOnlyDictionary<string, CatalogRule> catalog,
            GrantAugmentCatalog? augmentCatalog)
        {
            var connectionString = new SqliteConnectionStringBuilder
            {
                DataSource = sqlitePath,
                Mode = SqliteOpenMode.ReadWrite,
                Pooling = false
            }.ToString();
            using var connection = new SqliteConnection(connectionString);
            connection.Open();
            ExecuteNonQuery(connection, "PRAGMA foreign_keys = ON;");
            var destination = ResolveDestination(connection, plan.Destination);
            var usedPositions = ReadUsedPositions(connection, destination.Id);
            var nextPosition = 0;
            var summaries = new List<object>();
            ExecuteNonQuery(connection, "BEGIN IMMEDIATE;");
            try
            {
                var currentRows = ScalarLong(
                    connection,
                    "SELECT COUNT(*) FROM items WHERE inventory_id = $id;",
                    ("$id", destination.Id));
                var currentVolume = GetUsedVolume(connection, destination.Id, catalog);
                var acquisitionTime = DateTimeOffset.UtcNow.ToUnixTimeSeconds();

                foreach (var item in plan.Items)
                {
                    if (!catalog.TryGetValue(item.TemplateId, out var rule))
                    {
                        throw new InvalidDataException(
                            $"Item template is not in DST's catalog: {item.TemplateId}");
                    }
                    var stackMax = Math.Max(1, rule.StackMax);
                    var beforeQuantity = ScalarLong(
                        connection,
                        """
                        SELECT COALESCE(SUM(stack_size), 0)
                        FROM items
                        WHERE inventory_id = $inventory
                          AND template_id = $template
                          AND quality_level = $quality;
                        """,
                        ("$inventory", destination.Id),
                        ("$template", item.TemplateId),
                        ("$quality", item.Quality));

                    var remaining = item.Quantity;
                    var updatedRows = 0;
                    if (stackMax > 1)
                    {
                        using var existingCommand = connection.CreateCommand();
                        existingCommand.CommandText = """
                            SELECT id, stack_size
                            FROM items
                            WHERE inventory_id = $inventory
                              AND template_id = $template
                              AND quality_level = $quality
                              AND stack_size BETWEEN 0 AND $stackMax - 1
                              AND json_type(COALESCE(stats, '{}'), '$.FAugmentedItemStats') IS NULL
                            ORDER BY position_index, id;
                            """;
                        existingCommand.Parameters.AddWithValue("$inventory", destination.Id);
                        existingCommand.Parameters.AddWithValue("$template", item.TemplateId);
                        existingCommand.Parameters.AddWithValue("$quality", item.Quality);
                        existingCommand.Parameters.AddWithValue("$stackMax", stackMax);
                        var existing = new List<(long Id, long Stack)>();
                        using (var reader = existingCommand.ExecuteReader())
                        {
                            while (reader.Read())
                            {
                                existing.Add((reader.GetInt64(0), reader.GetInt64(1)));
                            }
                        }
                        foreach (var row in existing)
                        {
                            if (remaining == 0) break;
                            var add = (int)Math.Min((long)remaining, stackMax - row.Stack);
                            ExecuteNonQuery(
                                connection,
                                "UPDATE items SET stack_size = stack_size + $add, is_new = 1 WHERE id = $id;",
                                ("$add", add),
                                ("$id", row.Id));
                            remaining -= add;
                            updatedRows++;
                        }
                    }

                    var chunks = new List<int>();
                    while (remaining > 0)
                    {
                        var chunk = Math.Min(remaining, stackMax);
                        chunks.Add(chunk);
                        remaining -= chunk;
                    }
                    if (destination.MaxItemCount > 0
                        && currentRows + chunks.Count > destination.MaxItemCount)
                    {
                        throw new InvalidDataException(
                            $"{destination.Label} needs {chunks.Count} additional slot(s), "
                            + $"but only {Math.Max(0, destination.MaxItemCount - currentRows)} remain.");
                    }
                    var addedVolume = rule.Volume * item.Quantity;
                    if (!plan.ModdedStorageCapacity && destination.MaxItemVolume > 0
                        && currentVolume + addedVolume > destination.MaxItemVolume + 0.0001)
                    {
                        throw new InvalidDataException(
                            $"{destination.Label} does not have enough item volume capacity: needs {currentVolume + addedVolume:0.##} total volume, "
                            + $"but its saved capacity is {destination.MaxItemVolume:0.##}. "
                            + "If a mod increases this capacity in game, enable Modded storage capacity.");
                    }

                    foreach (var chunk in chunks)
                    {
                        while (usedPositions.Contains(nextPosition)) nextPosition++;
                        usedPositions.Add(nextPosition);
                        ExecuteNonQuery(
                            connection,
                            """
                            INSERT INTO items (
                                inventory_id,
                                stack_size,
                                position_index,
                                template_id,
                                is_new,
                                acquisition_time,
                                stats,
                                quality_level,
                                volume_override
                            )
                            VALUES (
                                $inventory,
                                $stack,
                                $position,
                                $template,
                                1,
                                $acquisition,
                                $stats,
                                $quality,
                                NULL
                            );
                            """,
                            ("$inventory", destination.Id),
                            ("$stack", chunk),
                            ("$position", nextPosition),
                            ("$template", item.TemplateId),
                            ("$acquisition", acquisitionTime),
                            ("$stats", BuildAugmentedGrantStats(stackMax, item, rule, augmentCatalog)),
                            ("$quality", item.Quality));
                        nextPosition++;
                    }
                    currentRows += chunks.Count;
                    currentVolume += addedVolume;

                    var afterQuantity = ScalarLong(
                        connection,
                        """
                        SELECT COALESCE(SUM(stack_size), 0)
                        FROM items
                        WHERE inventory_id = $inventory
                          AND template_id = $template
                          AND quality_level = $quality;
                        """,
                        ("$inventory", destination.Id),
                        ("$template", item.TemplateId),
                        ("$quality", item.Quality));
                    if (afterQuantity != beforeQuantity + item.Quantity)
                    {
                        throw new InvalidDataException(
                            $"Item grant verification failed for {item.TemplateId}.");
                    }
                    summaries.Add(new
                    {
                        templateId = item.TemplateId,
                        quantity = item.Quantity,
                        quality = item.Quality,
                        insertedRows = chunks.Count,
                        updatedRows
                    });
                }

                var integrity = ScalarString(connection, "PRAGMA integrity_check;");
                if (!string.Equals(integrity, "ok", StringComparison.OrdinalIgnoreCase))
                {
                    throw new InvalidDataException($"SQLite integrity check failed: {integrity}");
                }
                var foreignKeys = ScalarLong(
                    connection,
                    "SELECT COUNT(*) FROM pragma_foreign_key_check;");
                if (foreignKeys != 0)
                {
                    throw new InvalidDataException(
                        $"SQLite foreign-key check found {foreignKeys} violation(s).");
                }
                ExecuteNonQuery(connection, "COMMIT;");
                return summaries;
            }
            catch
            {
                try { ExecuteNonQuery(connection, "ROLLBACK;"); } catch { }
                throw;
            }
        }

    private static object SelfTest(string? retailAdapterPath = null, bool postNpeOnly = false, string? shippedCatalogPath = null)
    {
        if (!postNpeOnly) { SelfTestCosmeticOwnership(); SelfTestLegitimateCustomizations(); }
        var root = Path.Combine(Path.GetTempPath(), $"dune-solo-self-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(root);
        selfTestFixtureRoot = root;
        try
        {
            var sqlitePath = Path.Combine(root, "fixture.sqlite");
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = sqlitePath,
                       Mode = SqliteOpenMode.ReadWriteCreate,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                using var command = connection.CreateCommand();
                command.CommandText = """
                    PRAGMA foreign_keys = ON;
                    CREATE TABLE player_state (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL,
                        player_pawn_id INTEGER NOT NULL,
                        player_controller_id INTEGER NOT NULL
                    );
                    INSERT INTO player_state (id, name, player_pawn_id, player_controller_id)
                    VALUES (1, 'Solo', 10, 11);
                    CREATE TABLE coriolis_cycle (
                        onerow_id INTEGER PRIMARY KEY,
                        start_date_seconds REAL NOT NULL,
                        end_date_seconds REAL NOT NULL,
                        cycle_index INTEGER NOT NULL
                    );
                    INSERT INTO coriolis_cycle VALUES (1, 0, 1, 14);
                    CREATE TABLE actors (
                        id INTEGER PRIMARY KEY,
                        class TEXT,
                        properties BLOB NOT NULL DEFAULT (jsonb('{}'))
                    );
                    INSERT INTO actors (id, class, properties) VALUES (
                        10,
                        'PlayerPawn',
                        jsonb('{"CraftingRecipesLibraryActorComponent":{"m_KnownItemRecipes":[{"BaseRecipeId":{"Name":"ExistingRecipe"},"m_QualityLevel":2,"m_NumberOfRecipeUses":7,"m_bIsLimitedUseRecipe":true}]},"TechKnowledgePlayerComponent":{"m_TechKnowledgePoints":0,"m_TechKnowledge":{"m_TechKnowledgeData":[]}},"KeystonePlayerComponent":{"m_PurchasedKeystoneIDs":[]}}')
                    );
                    INSERT INTO actors (id, class, properties) VALUES (
                        20,
                        '/Game/Dune/Environment/Props/Interactables/BP_Developer_StorageContainer.BP_Developer_StorageContainer_C',
                        jsonb('{}')
                    );
                    INSERT INTO actors (id, class, properties) VALUES (
                        21,
                        '/Game/Dune/Environment/Props/Interactables/BP_Developer_StorageContainer.BP_Developer_StorageContainer_C',
                        jsonb('{}')
                    );
                    INSERT INTO actors (id, class, properties) VALUES (
                        22,
                        '/Game/Dune/Systems/Building/Pieces/BP_StorageContainer.BP_StorageContainer_C',
                        jsonb('{}')
                    );
                    INSERT INTO actors (id, class, properties) VALUES
                        (23, 'BasicContainer', jsonb('{}')),
                        (24, 'BP_SpiceSiloContainer', jsonb('{}')),
                        (25, 'MediumStorageContainer', jsonb('{}'));
                    CREATE TABLE placeables (
                        id INTEGER PRIMARY KEY,
                        owner_entity_id INTEGER,
                        building_type TEXT,
                        is_hologram INTEGER NOT NULL DEFAULT 0
                    );
                    INSERT INTO placeables VALUES (20, 1, 'Developer_StorageContainer_Placeable', 0);
                    INSERT INTO placeables VALUES (21, 1, 'Developer_StorageContainer_Placeable', 1);
                    INSERT INTO placeables VALUES (22, 1, 'StorageContainer_Placeable', 0);
                    INSERT INTO placeables VALUES (23, 1, 'BasicContainer_Placeable', 0);
                    INSERT INTO placeables VALUES (24, 1, 'SpiceSilo_Placeable', 0);
                    INSERT INTO placeables VALUES (25, 1, 'MediumStorageContainer_Placeable', 0);
                    CREATE TABLE permission_actor (
                        actor_id INTEGER NOT NULL,
                        actor_name TEXT NOT NULL,
                        actor_type INTEGER NOT NULL,
                        access_level INTEGER NOT NULL,
                        is_child INTEGER NOT NULL,
                        edited_by_player_id INTEGER NOT NULL
                    );
                    INSERT INTO permission_actor VALUES
                        (20, '##Developer_StorageContainer_Placeable', 1, 3, 1, 0),
                        (22, 'Crafting', 1, 3, 1, 1);
                    CREATE TABLE fgl_entities (
                        entity_id INTEGER PRIMARY KEY,
                        components BLOB
                    );
                    INSERT INTO fgl_entities (entity_id, components) VALUES (
                        1000,
                        jsonb('{"FLevelComponent":[0,{"ModuleData":{"(TagName=\"Skills.Ability.VoiceStop\")":{"SkillPointsSpent":0},"(TagName=\"Skills.Ability.Hypersprint\")":{"SkillPointsSpent":0},"(TagName=\"Skills.Attribute.Explorer6\")":{"SkillPointsSpent":2}},"TotalSkillPoints":2,"UnspentSkillPoints":0,"KeystoneBonusSkillPoints":0}],"FSpiceAddictionComponent":[0,{"SystemStatus":"AddictionDisabled","SpiceVisionEnabledStatus":"Disabled"}]}')
                    );
                    CREATE TABLE actor_fgl_entities (
                        actor_id INTEGER NOT NULL,
                        entity_id INTEGER NOT NULL,
                        slot_name TEXT NOT NULL
                    );
                    INSERT INTO actor_fgl_entities VALUES (10, 1000, 'DuneCharacter');
                    CREATE TABLE specialization_tracks (
                        player_id INTEGER NOT NULL,
                        track_type INTEGER NOT NULL,
                        xp_amount INTEGER NOT NULL,
                        level REAL NOT NULL,
                        PRIMARY KEY (player_id, track_type)
                    );
                    CREATE TABLE specialization_keystones_map (id INTEGER PRIMARY KEY, name TEXT NOT NULL);
                    INSERT INTO specialization_keystones_map VALUES (1,'Combat_CombatKeystone_SkillPoint1'), (217,'Crafting_CraftingKeystone_RangedWeaponAugmentSlots1'), (209,'Exploration_ExplorationKeystone_WormThreatReduction98');
                    CREATE TABLE purchased_specialization_keystones (
                        player_id INTEGER NOT NULL,
                        keystone_id INTEGER NOT NULL,
                        PRIMARY KEY (player_id, keystone_id)
                    );
                    CREATE TABLE journey_story_node (
                        character_id INTEGER NOT NULL,
                        story_node_id TEXT NOT NULL,
                        override_reward_block INTEGER NOT NULL DEFAULT 0,
                        complete_condition_state BLOB,
                        reveal_condition_state BLOB,
                        has_pending_reward INTEGER NOT NULL DEFAULT 0,
                        metadata_state BLOB,
                        reset_group INTEGER NOT NULL DEFAULT 0,
                        fail_condition_state BLOB,
                        PRIMARY KEY (character_id, story_node_id)
                    );
                    INSERT INTO journey_story_node (
                        character_id,
                        story_node_id,
                        complete_condition_state,
                        reveal_condition_state,
                        has_pending_reward,
                        metadata_state,
                        reset_group,
                        fail_condition_state
                    ) VALUES
                        (1, 'DA_MQ_FindTheFremen', jsonb('false'), jsonb('false'), 1, jsonb('{}'), 1, jsonb('{}')),
                        (1, 'DA_MQ_FindTheFremen.FirstTest', jsonb('false'), jsonb('false'), 1, jsonb('{}'), 1, jsonb('{}')),
                        (1, 'DA_MQ_ANewBeginning', jsonb('false'), jsonb('false'), 1, jsonb('{}'), 0, jsonb('{}')),
                        (1, 'DA_MQ_NPEAutocompleted', jsonb('false'), jsonb('false'), 1, jsonb('{}'), 0, jsonb('{}'));
                    CREATE TABLE player_tags (
                        character_id INTEGER NOT NULL,
                        tag TEXT NOT NULL,
                        PRIMARY KEY (character_id, tag)
                    );
                    CREATE TABLE inventories (
                        id INTEGER PRIMARY KEY,
                        actor_id INTEGER,
                        inventory_type INTEGER,
                        max_item_count INTEGER,
                        max_item_volume REAL
                    );
                    INSERT INTO inventories VALUES (1, 10, 0, 60, 175);
                    INSERT INTO inventories VALUES (2, 20, 4, 1000, 50000);
                    INSERT INTO inventories VALUES (3, 21, 4, 15, 750);
                    INSERT INTO inventories VALUES (4, 22, 4, 15, 750);
                    INSERT INTO inventories VALUES (5, 23, 4, 10, 250);
                    INSERT INTO inventories VALUES (6, 24, 4, 10, 250);
                    INSERT INTO inventories VALUES (7, 25, 4, 25, 1250);
                    INSERT INTO inventories VALUES (8, 10, 15, 1, 0);
                    INSERT INTO inventories VALUES (35, 10, 30, 100, 5000);
                    INSERT INTO inventories VALUES (383, 20, 30, 100, 5000);
                    CREATE TABLE items (
                        id INTEGER PRIMARY KEY,
                        inventory_id INTEGER REFERENCES inventories(id),
                        stack_size INTEGER NOT NULL,
                        position_index INTEGER NOT NULL,
                        template_id TEXT NOT NULL,
                        is_new INTEGER DEFAULT 0,
                        acquisition_time INTEGER NOT NULL DEFAULT 0,
                        stats TEXT NOT NULL,
                        quality_level INTEGER NOT NULL DEFAULT 0,
                        volume_override REAL
                    );
                    CREATE TABLE building_blueprints (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        item_id INTEGER REFERENCES items(id) ON DELETE CASCADE,
                        player_id INTEGER REFERENCES actors(id) ON DELETE CASCADE,
                        building_blueprint_map TEXT
                    );
                    CREATE TABLE building_blueprint_instances (
                        building_blueprint_id INTEGER NOT NULL
                            REFERENCES building_blueprints(id) ON DELETE CASCADE,
                        instance_id INTEGER NOT NULL,
                        building_type TEXT NOT NULL,
                        transform_x REAL,
                        transform_y REAL,
                        transform_z REAL,
                        transform_yaw REAL,
                        provides_stability INTEGER,
                        health REAL,
                        hologram INTEGER,
                        PRIMARY KEY (building_blueprint_id, instance_id)
                    );
                    CREATE TABLE building_blueprint_placeables (
                        building_blueprint_id INTEGER NOT NULL
                            REFERENCES building_blueprints(id) ON DELETE CASCADE,
                        placeable_id INTEGER NOT NULL,
                        building_type TEXT NOT NULL,
                        transform_x REAL,
                        transform_y REAL,
                        transform_z REAL,
                        transform_yaw REAL,
                        transform_pitch REAL,
                        transform_roll REAL,
                        hologram INTEGER,
                        PRIMARY KEY (building_blueprint_id, placeable_id)
                    );
                    CREATE TABLE building_blueprint_pentashields (
                        building_blueprint_id INTEGER NOT NULL
                            REFERENCES building_blueprints(id) ON DELETE CASCADE,
                        placeable_id INTEGER NOT NULL,
                        scale_x INTEGER,
                        scale_y INTEGER,
                        scale_z INTEGER,
                        PRIMARY KEY (building_blueprint_id, placeable_id)
                    );
                    CREATE TABLE player_virtual_currency_balances (
                        player_controller_id INTEGER NOT NULL,
                        currency_id INTEGER NOT NULL,
                        balance INTEGER NOT NULL,
                        PRIMARY KEY (player_controller_id, currency_id)
                    );
                    INSERT INTO items (
                        id,
                        inventory_id,
                        stack_size,
                        position_index,
                        template_id,
                        is_new,
                        acquisition_time,
                        stats,
                        quality_level
                    )
                    VALUES (
                        100,
                        1,
                        1,
                        0,
                        'HighCapacityLiterjon_06',
                        0,
                        0,
                        '{"FItemStackAndDurabilityStats":[[],{}]}',
                        0
                    );
                    INSERT INTO items VALUES (
                        101,
                        1,
                        1,
                        1,
                        'Dewpack',
                        0,
                        0,
                        '{"FItemStackAndDurabilityStats":[[],{}],"FFillableItemStats":[[],{"CurrentAmount":0.0,"MaxAmount":250.0}]}',
                        0,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        102,
                        1,
                        1,
                        2,
                        'Stillsuit_Test',
                        0,
                        0,
                        '{"FItemStackAndDurabilityStats":[[],{}],"FFillableItemStats":[[],{"CurrentAmount":0.0,"MaxAmount":1000.0}]}',
                        0,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        103,
                        1,
                        1,
                        3,
                        'TestAugment_Player',
                        0,
                        0,
                        '{"FAugmentItemStats":[[],{"StatRolls":[0,0.25,"keep",1.003398]}]}',
                        0,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        104,
                        2,
                        1,
                        0,
                        'TestAugment_Storage',
                        0,
                        0,
                        '{"FAugmentItemStats":[[],{"StatRolls":[0.5]}]}',
                        0,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        105,
                        1,
                        0,
                        4,
                        'ZeroStackItem',
                        0,
                        0,
                        '{}',
                        0,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        106,
                        8,
                        1,
                        5,
                        'HarkAr3',
                        0,
                        0,
                        '{"FWeaponItemStats":[[],{"CurrentAmmo":20}]}',
                        3,
                        NULL
                    );
                    INSERT INTO items VALUES (
                        107,
                        1,
                        10,
                        6,
                        'TestResource',
                        0,
                        0,
                        '{}',
                        0,
                        NULL
                    );
                    CREATE TABLE parent (id INTEGER PRIMARY KEY);
                    CREATE TABLE child (
                        id INTEGER PRIMARY KEY,
                        parent_id INTEGER NOT NULL REFERENCES parent(id)
                    );
                    INSERT INTO parent (id) VALUES (1);
                    INSERT INTO child (id, parent_id) VALUES (1, 1);
                    """;
                command.ExecuteNonQuery();
            }

            var source = Path.Combine(root, "game.db");
            WrapSqlite(sqlitePath, source);
            var inspection = InspectPath(source);
            EnsureWritableInspection(inspection);
            if (postNpeOnly) return SelfTestPostNpeReset(root, source);
            if (inspection.MapSeed != 2)
            {
                throw new InvalidOperationException(
                    $"Map seed expected 2 from cycle index 14, found {inspection.MapSeed}.");
            }
            var expectedStorageLabels = new[]
            {
                "Chest #1",
                "Small Storage Container #1",
                "Crafting",
                "Medium Storage Container #1",
                "Developer Storage #1"
            };
            if (inspection.Inventories.Any(value => value.Key == "inventory:3")
                || inspection.Inventories.Count(value => value.Kind == "developer-storage") != 1
                || expectedStorageLabels.Any(label =>
                    inspection.Inventories.All(value => value.Label != label)))
            {
                throw new InvalidOperationException(
                    "Built/hologram storage destination filtering is incorrect.");
            }
            var bank = inspection.Inventories.SingleOrDefault(value => value.Kind == "bank");
            if (bank is null
                || bank.Id != 35
                || bank.Key != "inventory:35"
                || bank.Label != "Bank Storage"
                || inspection.Inventories.Any(value => value.Id == 383))
            {
                throw new InvalidOperationException(
                    "Bank Storage discovery did not select the pawn's type-30 inventory.");
            }
            var initialInventory = inspection.InventoryItems.SingleOrDefault(value =>
                value.TemplateId == "HighCapacityLiterjon_06"
                && value.DestinationLabel == "Backpack");
            if (initialInventory is null
                || initialInventory.TotalQuantity != 1
                || initialInventory.OccurrenceCount != 1)
            {
                throw new InvalidOperationException(
                    "Solo inventory inspection did not return the expected grouped backpack item.");
            }
            if (inspection.InventoryItems.Single(value =>
                    value.TemplateId == "ZeroStackItem").TotalQuantity != 0)
            {
                throw new InvalidOperationException(
                    "Solo inventory inspection changed a stored zero-sized stack.");
            }
            var deleteFixture = inspection.InventoryItems.Single(value =>
                value.TemplateId == "TestResource"
                && value.DestinationLabel == "Backpack");
            if (deleteFixture.Occurrences.Length != 1
                || deleteFixture.Occurrences[0].ItemId != 107
                || deleteFixture.Occurrences[0].StackSize != 10)
            {
                throw new InvalidOperationException(
                    "Solo inventory inspection did not return exact item occurrences.");
            }
            if (inspection.RangedWeapons.Single(value =>
                    value.TemplateId == "HarkAr3").CurrentAmmo != 20)
            {
                throw new InvalidOperationException(
                    "Solo inventory inspection did not identify the ranged weapon ammo field.");
            }

            var backup = Path.Combine(root, "backups", "game-test.db");
            Backup(source, backup);
            var target = Path.Combine(root, "target", "game.db");
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.Copy(source, target);
            var safety = Path.Combine(root, "safety", "game-before-restore.db");
            Restore(backup, target, safety);
            if (!File.Exists(safety))
            {
                throw new InvalidOperationException("Restore did not retain a safety backup.");
            }

            var corrupt = File.ReadAllBytes(source);
            BinaryPrimitives.WriteUInt32LittleEndian(corrupt.AsSpan(0, 4), 99);
            var rejected = false;
            try
            {
                InspectBytes(corrupt, "corrupt-wrapper");
            }
            catch (InvalidDataException)
            {
                rejected = true;
            }
            if (!rejected)
            {
                throw new InvalidOperationException("Unsupported wrapper was not rejected.");
            }

            var augmentSafety = Path.Combine(root, "safety", "before-augment.db");
            MaxAugmentAttributes(target, augmentSafety);
            if (!File.Exists(augmentSafety))
            {
                throw new InvalidOperationException("Augment write did not retain a safety backup.");
            }
            var augmentSqlite = Path.Combine(root, "augment.sqlite");
            File.WriteAllBytes(augmentSqlite, Unwrap(ReadStable(target)).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = augmentSqlite,
                       Mode = SqliteOpenMode.ReadOnly,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                var playerStats = ScalarString(
                    connection,
                    "SELECT stats FROM items WHERE id = 103;");
                var storageStats = ScalarString(
                    connection,
                    "SELECT stats FROM items WHERE id = 104;");
                var playerRolls = GetAugmentRolls(JsonNode.Parse(playerStats));
                var storageRolls = GetAugmentRolls(JsonNode.Parse(storageStats));
                if (playerRolls is null
                    || storageRolls is null
                    || playerRolls.Count != 4
                    || storageRolls.Count != 1
                    || !TryReadJsonDecimal(playerRolls[0], out var playerZero)
                    || playerZero != 0m
                    || !TryReadJsonDecimal(playerRolls[1], out var playerChanged)
                    || playerChanged != DuneAugmentMaxRoll
                    || playerRolls[2]?.GetValue<string>() != "keep"
                    || !TryReadJsonDecimal(playerRolls[3], out var playerMax)
                    || playerMax != DuneAugmentMaxRoll
                    || !TryReadJsonDecimal(storageRolls[0], out var storageValue)
                    || storageValue != 0.5m)
                {
                    throw new InvalidOperationException(
                        "Augment max did not preserve zero/non-numeric rolls or player inventory scope.");
                }
            }

            var planPath = Path.Combine(root, "grant-plan.json");
            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:2","items":[
                  {"templateId":"TestResource","quantity":12,"quality":0},
                  {"templateId":"HeavyAmmo","quantity":1001,"quality":0},
                  {"templateId":"AntiRadiationPill","quantity":21,"quality":0}
                ]}
                """);
            var catalogPath = Path.Combine(root, "catalog.json");
            File.WriteAllText(
                catalogPath,
                """
                {
                  "names":{
                    "HighCapacityLiterjon_06":"High Capacity Literjon Mk6",
                    "HarkAr3":"Harkonnen Assault Rifle Mk3",
                    "TestResource":"Test Resource",
                    "HeavyAmmo":"Heavy Darts",
                    "AntiRadiationPill":"Iodine Pill",
                    "BuggyKnownParts":"Buggy known parts",
                    "RepairTool5":"Welding Torch Mk5",
                    "TreadwheelHull_6":"Treadwheel Hull Mk6",
                    "SandcrawlerSpiceHeader_6":"Sandcrawler Vacuum Mk6"
                  },
                  "items":{
                    "TestResource":{"stack_max":10,"volume":1.0},
                    "WeldingMaterial":{"stack_max":500,"volume":0.01},
                    "BuggyKnownParts":{"stack_max":1,"volume":110.0}
                  }
                }
                """);
            var augmentCatalogPath = Path.Combine(root, "augment-catalog.json");
            File.WriteAllText(
                augmentCatalogPath,
                """
                {
                  "augments":{
                    "T6_Augment_Damage2":{
                      "tags":["Items.Holsters.RangedWeapons"],
                      "gradeEffects":{"1":["Damage +70%"]}
                    },
                    "T6_Augment_Acuracy1":{
                      "tags":["Items.Holsters.RangedWeapons"],
                      "gradeEffects":{"1":["Accuracy +15%"],"2":["Accuracy +20%"]}
                    }
                  },
                  "methodItems":{},
                  "itemAliases":{
                    "HarkAr3":["Items.Holsters.RangedWeapons.Light.Rifle"]
                  }
                }
                """);
            var testAugmentCatalog = ReadGrantAugmentCatalog(augmentCatalogPath)
                ?? throw new InvalidOperationException("Augment catalog fixture did not load.");
            var augmentedStats = JsonNode.Parse(BuildAugmentedGrantStats(
                1,
                new GrantItem(
                    "HarkAr3",
                    1,
                    5,
                    new[]
                    {
                        new GrantAugmentSelection("T6_Augment_Damage2", 5),
                        new GrantAugmentSelection("T6_Augment_Acuracy1", 4)
                    }),
                new CatalogRule(1, 1, true, "Harkonnen Assault Rifle Mk3"),
                testAugmentCatalog));
            var augmentedValues = augmentedStats?["FAugmentedItemStats"]?[1];
            if (augmentedValues?["AppliedAugments"]?[0]?["Name"]?.GetValue<string>()
                    != "T6_Augment_Damage2"
                || augmentedValues?["AppliedAugmentQualities"]?[0]?.GetValue<int>() != 5
                || augmentedValues?["AppliedAugmentQualities"]?[1]?.GetValue<int>() != 4
                || augmentedValues?["AppliedAugmentRollData"]?[0]?["StatRolls"]?[0]
                    ?.GetValue<decimal>() != DuneAugmentMaxRoll
                || augmentedStats?["FWeaponItemStats"]?[1]?["CurrentAmmo"]?.GetValue<int>() != 0)
            {
                throw new InvalidOperationException(
                    "Pre-augmented ranged grant stats did not preserve augments and loaded ammo.");
            }
            TestEquipmentRepair(source, catalogPath, root);
            SelfTestInventoryEditing(source, catalogPath, root);
            var catalog = ReadCatalog(catalogPath);
            if (catalog["RepairTool5"].Volume != 1d
                || catalog["TreadwheelHull_6"].Volume != 8d
                || catalog["SandcrawlerSpiceHeader_6"].Volume != 30d
                || InspectPath(target, catalogPath).InventoryItems.All(value =>
                    value.DisplayName != "High Capacity Literjon Mk6"))
            {
                throw new InvalidOperationException(
                    "Vehicle-kit volume fallbacks were not applied correctly.");
            }
            var explicitVolumeCatalogPath = Path.Combine(root, "explicit-volume-catalog.json");
            File.WriteAllText(explicitVolumeCatalogPath,
                """
                {"names":{"RepairTool5":"Torch","TreadwheelHull_6":"Hull"},"items":{
                  "RepairTool5":{"stack_max":9,"volume":0},
                  "TreadwheelHull_6":{"stack_max":3,"volume":2.5}
                }}
                """);
            var explicitVolumeCatalog = ReadCatalog(explicitVolumeCatalogPath);
            if (explicitVolumeCatalog["RepairTool5"].Volume != 0
                || explicitVolumeCatalog["RepairTool5"].StackMax != 9
                || explicitVolumeCatalog["TreadwheelHull_6"].Volume != 2.5
                || explicitVolumeCatalog["TreadwheelHull_6"].StackMax != 3)
                throw new InvalidOperationException("Vehicle fallbacks overwrote explicit catalog metadata.");

            var ammoSafety = Path.Combine(root, "safety", "before-ammo.db");
            SetWeaponAmmo(target, ammoSafety, 106, 250, catalogPath, requireGameClosed: false);
            var ammoInspection = InspectPath(target, catalogPath);
            if (!File.Exists(ammoSafety)
                || ammoInspection.RangedWeapons.Single(value =>
                    value.ItemId == 106).CurrentAmmo != 250
                || ammoInspection.RangedWeapons.Single(value =>
                    value.ItemId == 106).DisplayName != "Harkonnen Assault Rifle Mk3")
            {
                throw new InvalidOperationException(
                    "Offline weapon ammo update did not retain, write, and verify the exact item.");
            }
            TestInventoryGroupDeletion(target, catalogPath, root);
            var partialDeleteSafety = Path.Combine(root, "safety", "before-partial-delete.db");
            DeleteInventoryItem(
                target,
                partialDeleteSafety,
                107,
                10,
                4,
                catalogPath,
                requireGameClosed: false);
            var partialDelete = InspectPath(target, catalogPath).InventoryItems.Single(value =>
                value.TemplateId == "TestResource"
                && value.DestinationLabel == "Backpack");
            if (!File.Exists(partialDeleteSafety)
                || partialDelete.TotalQuantity != 6
                || partialDelete.Occurrences.Single().StackSize != 6)
            {
                throw new InvalidOperationException(
                    "Partial Solo item deletion did not retain, update, and verify the exact stack.");
            }
            var fullDeleteSafety = Path.Combine(root, "safety", "before-full-delete.db");
            DeleteInventoryItem(
                target,
                fullDeleteSafety,
                107,
                6,
                6,
                catalogPath,
                requireGameClosed: false);
            if (!File.Exists(fullDeleteSafety)
                || InspectPath(target, catalogPath).InventoryItems.Any(value =>
                    value.TemplateId == "TestResource"
                    && value.DestinationLabel == "Backpack"))
            {
                throw new InvalidOperationException(
                    "Full Solo item deletion did not retain, remove, and verify the exact stack.");
            }
            SetWeaponAmmo(
                target,
                Path.Combine(root, "safety", "before-infinite-ammo.db"),
                106,
                2_000_000_000,
                catalogPath,
                requireGameClosed: false);
            if (InspectPath(target, catalogPath).RangedWeapons.Single(value =>
                    value.ItemId == 106).CurrentAmmo != 2_000_000_000)
            {
                throw new InvalidOperationException(
                    "Infinite weapon ammo mode did not retain the verified non-decrementing value.");
            }
            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:3","items":[
                  {"templateId":"TestResource","quantity":1,"quality":0}
                ]}
                """);
            var beforeHologramGrant = File.ReadAllBytes(target);
            var hologramRejected = false;
            try
            {
                GrantItems(
                    target,
                    Path.Combine(root, "safety", "before-hologram-grant.db"),
                    planPath,
                    catalogPath);
            }
            catch (InvalidDataException ex)
                when (ex.Message.Contains("no longer exists", StringComparison.OrdinalIgnoreCase))
            {
                hologramRejected = true;
            }
            if (!hologramRejected
                || !File.ReadAllBytes(target).SequenceEqual(beforeHologramGrant))
            {
                throw new InvalidOperationException(
                    "Hologram Developer Storage grant did not fail closed.");
            }
            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:2","items":[
                  {"templateId":"TestResource","quantity":12,"quality":0},
                  {"templateId":"HeavyAmmo","quantity":1001,"quality":0},
                  {"templateId":"AntiRadiationPill","quantity":21,"quality":0}
                ]}
                """);
            var grantSafety = Path.Combine(root, "safety", "before-grant.db");
            GrantItems(target, grantSafety, planPath, catalogPath);
            if (!File.Exists(grantSafety))
            {
                throw new InvalidOperationException("Item grant did not retain a safety backup.");
            }
            var grantedSqlite = Path.Combine(root, "granted.sqlite");
            File.WriteAllBytes(grantedSqlite, Unwrap(ReadStable(target)).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = grantedSqlite,
                       Mode = SqliteOpenMode.ReadOnly,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                var quantity = ScalarLong(
                    connection,
                    "SELECT COALESCE(SUM(stack_size), 0) FROM items WHERE template_id = 'TestResource';");
                if (quantity != 12)
                {
                    throw new InvalidOperationException(
                        $"Item grant expected quantity 12, found {quantity}.");
                }
                var heavyQuantity = ScalarLong(
                    connection,
                    "SELECT COALESCE(SUM(stack_size), 0) FROM items WHERE template_id = 'HeavyAmmo';");
                var heavyRows = ScalarLong(
                    connection,
                    "SELECT COUNT(*) FROM items WHERE template_id = 'HeavyAmmo';");
                var heavyMax = ScalarLong(
                    connection,
                    "SELECT COALESCE(MAX(stack_size), 0) FROM items WHERE template_id = 'HeavyAmmo';");
                var pillQuantity = ScalarLong(
                    connection,
                    "SELECT COALESCE(SUM(stack_size), 0) FROM items WHERE template_id = 'AntiRadiationPill';");
                var pillRows = ScalarLong(
                    connection,
                    "SELECT COUNT(*) FROM items WHERE template_id = 'AntiRadiationPill';");
                var pillMax = ScalarLong(
                    connection,
                    "SELECT COALESCE(MAX(stack_size), 0) FROM items WHERE template_id = 'AntiRadiationPill';");
                if (heavyQuantity != 1001 || heavyRows != 2 || heavyMax != 1000
                    || pillQuantity != 21 || pillRows != 2 || pillMax != 20)
                {
                    throw new InvalidOperationException(
                        "Picker-only stack-limit fallbacks were not applied correctly.");
                }
            }

            File.WriteAllText(planPath, """
                {"destination":"inventory:2","items":[
                  {"templateId":"TestResource","quantity":13,"quality":0},
                  {"templateId":"TestResource","quantity":7,"quality":1},
                  {"templateId":"WeldingMaterial","quantity":450,"quality":0}
                ]}
                """);
            GrantItems(target, Path.Combine(root,"safety","before-stack-fill.db"),planPath,catalogPath);
            File.WriteAllText(planPath, """
                {"destination":"inventory:2","items":[{"templateId":"WeldingMaterial","quantity":100,"quality":0}]}
                """);
            GrantItems(target, Path.Combine(root,"safety","before-stack-overflow.db"),planPath,catalogPath);
            File.WriteAllBytes(grantedSqlite, Unwrap(ReadStable(target)).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder {DataSource=grantedSqlite,Mode=SqliteOpenMode.ReadOnly,Pooling=false}.ToString()))
            {
                connection.Open();
                if (ScalarLong(connection,"SELECT COUNT(*) FROM items WHERE template_id='TestResource' AND quality_level=0;") != 3
                    || ScalarLong(connection,"SELECT SUM(stack_size) FROM items WHERE template_id='TestResource' AND quality_level=0;") != 25
                    || ScalarLong(connection,"SELECT SUM(stack_size) FROM items WHERE template_id='TestResource' AND quality_level=1;") != 7
                    || ScalarLong(connection,"SELECT COUNT(*) FROM items WHERE template_id='WeldingMaterial';") != 2
                    || ScalarLong(connection,"SELECT MAX(stack_size) FROM items WHERE template_id='WeldingMaterial';") != 500
                    || ScalarLong(connection,"SELECT SUM(stack_size) FROM items WHERE template_id='WeldingMaterial';") != 550)
                    throw new InvalidOperationException("Stack grants failed to fill existing stacks, split overflow or preserve quality.");
            }

            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:35","items":[
                  {"templateId":"TestResource","quantity":3,"quality":0}
                ]}
                """);
            GrantItems(
                target,
                Path.Combine(root, "safety", "before-bank-grant.db"),
                planPath,
                catalogPath);
            var bankGrantInspection = InspectPath(target, catalogPath);
            var bankGrant = bankGrantInspection.InventoryItems.SingleOrDefault(value =>
                value.TemplateId == "TestResource"
                && value.DestinationKey == "inventory:35"
                && value.DestinationLabel == "Bank Storage");
            if (bankGrant is null
                || bankGrant.TotalQuantity != 3
                || bankGrant.DestinationKind != "bank")
            {
                throw new InvalidOperationException(
                    "Bank Storage item delivery did not use the allowlisted pawn destination.");
            }

            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:2","items":[
                  {
                    "templateId":"HarkAr3",
                    "quantity":1,
                    "quality":5,
                    "augments":[
                      {"id":"T6_Augment_Damage2","quality":5},
                      {"id":"T6_Augment_Acuracy1","quality":4}
                    ]
                  }
                ]}
                """);
            var augmentedGrantSafety = Path.Combine(
                root,
                "safety",
                "before-augmented-grant.db");
            GrantItems(
                target,
                augmentedGrantSafety,
                planPath,
                catalogPath,
                augmentCatalogPath);
            var augmentedSqlite = Path.Combine(root, "augmented-grant.sqlite");
            File.WriteAllBytes(augmentedSqlite, Unwrap(ReadStable(target)).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = augmentedSqlite,
                       Mode = SqliteOpenMode.ReadOnly,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                var stats = JsonNode.Parse(ScalarString(
                    connection,
                    """
                    SELECT stats
                    FROM items
                    WHERE template_id = 'HarkAr3'
                      AND quality_level = 5
                    ORDER BY id DESC
                    LIMIT 1;
                    """));
                if (!File.Exists(augmentedGrantSafety)
                    || stats?["FAugmentedItemStats"]?[1]?["AppliedAugments"]?[0]?["Name"]
                        ?.GetValue<string>() != "T6_Augment_Damage2"
                    || stats?["FAugmentedItemStats"]?[1]?["AppliedAugmentQualities"]?[0]
                        ?.GetValue<int>() != 5
                    || stats?["FAugmentedItemStats"]?[1]?["AppliedAugmentQualities"]?[1]
                        ?.GetValue<int>() != 4)
                {
                    throw new InvalidOperationException(
                        "Pre-augmented Solo grant did not retain, write, and verify the selected augment.");
                }
            }

            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:1","items":[
                  {"templateId":"BuggyKnownParts","quantity":1,"quality":0},
                  {"templateId":"RepairTool5","quantity":1,"quality":0}
                ]}
                """);
            var buggySafety = Path.Combine(root, "safety", "before-buggy-grant.db");
            GrantItems(target, buggySafety, planPath, catalogPath);
            if (!File.Exists(buggySafety))
            {
                throw new InvalidOperationException(
                    "Stock-volume Buggy grant did not retain a safety backup.");
            }

            var beforeOversizedGrant = File.ReadAllBytes(target);
            File.WriteAllText(
                planPath,
                """
                {"destination":"inventory:1","items":[
                  {"templateId":"SandcrawlerSpiceHeader_6","quantity":10,"quality":0}
                ]}
                """);
            var oversizedRejected = false;
            try
            {
                GrantItems(
                    target,
                    Path.Combine(root, "safety", "before-oversized-grant.db"),
                    planPath,
                    catalogPath);
            }
            catch (InvalidDataException ex)
                when (ex.Message.Contains("volume capacity", StringComparison.OrdinalIgnoreCase))
            {
                oversizedRejected = true;
            }
            if (!oversizedRejected
                || !File.ReadAllBytes(target).SequenceEqual(beforeOversizedGrant))
            {
                throw new InvalidOperationException(
                    "Over-capacity grant did not preserve the original save.");
            }

            // Explicit modded capacity bypasses volume only on an isolated save copy.
            var moddedTarget = Path.Combine(root, "modded-capacity.db");
            File.Copy(target, moddedTarget);
            File.WriteAllText(planPath,
                """
                {"destination":"inventory:1","moddedStorageCapacity":true,"items":[
                  {"templateId":"SandcrawlerSpiceHeader_6","quantity":10,"quality":0}
                ]}
                """);
            var moddedSafety = Path.Combine(root, "safety", "before-modded-capacity.db");
            GrantItems(moddedTarget, moddedSafety, planPath, catalogPath);
            if (!File.Exists(moddedSafety))
                throw new InvalidOperationException("Modded-capacity grant did not retain its safety backup.");

            using (var oneBasedIdsDocument = JsonDocument.Parse(
                       """[{"instance_id":1},{"instance_id":4}]"""))
            using (var mixedIdsDocument = JsonDocument.Parse(
                       """[{"placeable_id":2},{},{"placeable_id":4},{}]"""))
            {
                var oneBasedIds = NormalizeBlueprintIds(
                    oneBasedIdsDocument.RootElement.EnumerateArray().ToArray(),
                    "instance_id",
                    "instance");
                var mixedIds = NormalizeBlueprintIds(
                    mixedIdsDocument.RootElement.EnumerateArray().ToArray(),
                    "placeable_id",
                    "placeable");
                if (!oneBasedIds.ImportedIds.SequenceEqual([1L, 4L])
                    || !mixedIds.ImportedIds.SequenceEqual([2L, 1L, 4L, 3L]))
                {
                    throw new InvalidOperationException(
                        "Portable blueprint id allocation compatibility failed.");
                }
            }
            foreach (var invalidIdsJson in new[]
            {
                """[{"instance_id":-1}]""",
                """[{"instance_id":1.5}]"""
            })
            {
                using var invalidIdsDocument = JsonDocument.Parse(invalidIdsJson);
                try
                {
                    NormalizeBlueprintIds(
                        invalidIdsDocument.RootElement.EnumerateArray().ToArray(),
                        "instance_id",
                        "instance");
                    throw new InvalidOperationException(
                        "Invalid portable blueprint source id was accepted.");
                }
                catch (InvalidDataException)
                {
                    // Expected fail-closed validation.
                }
            }

            var blueprintPath = Path.Combine(root, "portable-blueprint.json");
            File.WriteAllText(
                blueprintPath,
                """
                {
                  "name":"Self Test Base",
                  "instances":[
                    {
                      "instance_id":0,
                      "building_type":"Atreides_Outpost_Foundation",
                      "x":0,
                      "y":0,
                      "z":0,
                      "rotation":0,
                      "provides_stability":true
                    },
                    {
                      "building_type":"Atreides_Outpost_Wall",
                      "x":512,
                      "y":0,
                      "z":0,
                      "rotation":90
                    }
                  ],
                  "placeables":[
                    {
                      "placeable_id":0,
                      "building_type":"Choam_PentashieldSurfaceHorizontal_Placeable",
                      "x":0,
                      "y":0,
                      "z":256,
                      "rx":12,
                      "ry":45,
                      "rz":67
                    },
                    {
                      "building_type":"StorageContainer_Placeable",
                      "x":128,
                      "y":64,
                      "z":32,
                      "rx":1,
                      "ry":2,
                      "rz":3
                    }
                  ],
                  "pentashields":[
                    {
                      "placeable_id":0,
                      "scale":[10,20,30]
                    }
                  ]
                }
                """);
            var blueprintSafety = Path.Combine(
                root,
                "safety",
                "before-blueprint.db");
            ImportBlueprint(target, blueprintSafety, blueprintPath);
            if (!File.Exists(blueprintSafety))
            {
                throw new InvalidOperationException(
                    "Blueprint import did not retain a safety backup.");
            }
            var blueprintSqlite = Path.Combine(root, "blueprint-result.sqlite");
            File.WriteAllBytes(
                blueprintSqlite,
                Unwrap(ReadStable(target)).SqliteBytes);
            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = blueprintSqlite,
                       Mode = SqliteOpenMode.ReadOnly,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                var blueprintId = ScalarLong(
                    connection,
                    "SELECT id FROM building_blueprints ORDER BY id DESC LIMIT 1;");
                var blueprintItem = ScalarLong(
                    connection,
                    """
                    SELECT item_id
                    FROM building_blueprints
                    WHERE id=$id;
                    """,
                    ("$id", blueprintId));
                var template = ScalarString(
                    connection,
                    "SELECT template_id FROM items WHERE id=$id;",
                    ("$id", blueprintItem));
                var stats = ScalarString(
                    connection,
                    "SELECT stats FROM items WHERE id=$id;",
                    ("$id", blueprintItem));
                var instanceCount = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_instances
                    WHERE building_blueprint_id=$id;
                    """,
                    ("$id", blueprintId));
                var placeableCount = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_placeables
                    WHERE building_blueprint_id=$id;
                    """,
                    ("$id", blueprintId));
                var pentashieldCount = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_pentashields
                    WHERE building_blueprint_id=$id;
                    """,
                    ("$id", blueprintId));
                var rotationMappingCount = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_placeables
                    WHERE building_blueprint_id=$id
                      AND placeable_id=1
                      AND transform_yaw=12
                      AND transform_pitch=45
                      AND transform_roll=67;
                    """,
                    ("$id", blueprintId));
                var normalizedIds = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_instances
                    WHERE building_blueprint_id=$id
                      AND instance_id IN (1, 2);
                    """,
                    ("$id", blueprintId))
                    + ScalarLong(
                        connection,
                        """
                        SELECT COUNT(*)
                        FROM building_blueprint_placeables
                        WHERE building_blueprint_id=$id
                          AND placeable_id IN (1, 2);
                        """,
                        ("$id", blueprintId));
                var preservedPentashieldReference = ScalarLong(
                    connection,
                    """
                    SELECT COUNT(*)
                    FROM building_blueprint_pentashields
                    WHERE building_blueprint_id=$id
                      AND placeable_id=1;
                    """,
                    ("$id", blueprintId));
                if (template != "BuildingBlueprint_CopyDevice"
                    || !stats.Contains(
                        $"!!bbp#{blueprintId}",
                        StringComparison.Ordinal)
                    || !stats.Contains(
                        "Self Test Base",
                        StringComparison.Ordinal)
                    || instanceCount != 2
                    || placeableCount != 2
                    || pentashieldCount != 1
                    || rotationMappingCount != 1
                    || normalizedIds != 4
                    || preservedPentashieldReference != 1)
                {
                    throw new InvalidOperationException(
                        "Portable blueprint import verification failed.");
                }

                var exported = JsonSerializer.Serialize(
                    ExportBlueprint(target, blueprintId),
                    JsonOptions);
                using var exportedDocument = JsonDocument.Parse(exported);
                var exportedPlaceable = exportedDocument.RootElement
                    .GetProperty("blueprint")
                    .GetProperty("placeables")[0];
                if (exportedPlaceable.GetProperty("rx").GetSingle() != 12f
                    || exportedPlaceable.GetProperty("ry").GetSingle() != 45f
                    || exportedPlaceable.GetProperty("rz").GetSingle() != 67f)
                {
                    throw new InvalidOperationException(
                        "Portable blueprint rotation round-trip failed.");
                }
            }

            var invalidBlueprintPath = Path.Combine(
                root,
                "invalid-portable-blueprint.json");
            File.WriteAllText(
                invalidBlueprintPath,
                """
                {
                  "name":"Duplicate",
                  "instances":[
                    {"instance_id":1,"building_type":"Wall","x":0,"y":0,"z":0,"rotation":0},
                    {"instance_id":1,"building_type":"Wall","x":0,"y":0,"z":0,"rotation":0}
                  ],
                  "placeables":[],
                  "pentashields":[]
                }
                """);
            var beforeInvalidBlueprint = File.ReadAllBytes(target);
            var invalidBlueprintRejected = false;
            try
            {
                ImportBlueprint(
                    target,
                    Path.Combine(root, "safety", "invalid-blueprint.db"),
                    invalidBlueprintPath);
            }
            catch (InvalidDataException ex)
                when (ex.Message.Contains(
                    "duplicate instance source ids",
                    StringComparison.OrdinalIgnoreCase))
            {
                invalidBlueprintRejected = true;
            }
            if (!invalidBlueprintRejected
                || !File.ReadAllBytes(target).SequenceEqual(beforeInvalidBlueprint))
            {
                throw new InvalidOperationException(
                    "Invalid blueprint did not fail closed.");
            }

            var invalidSourceIdPath = Path.Combine(
                root,
                "invalid-source-id-blueprint.json");
            File.WriteAllText(
                invalidSourceIdPath,
                """
                {
                  "name":"Invalid source id",
                  "instances":[
                    {"instance_id":-1,"building_type":"Wall","x":0,"y":0,"z":0,"rotation":0}
                  ],
                  "placeables":[],
                  "pentashields":[]
                }
                """);
            var beforeInvalidSourceId = File.ReadAllBytes(target);
            var invalidSourceIdRejected = false;
            try
            {
                ImportBlueprint(
                    target,
                    Path.Combine(root, "safety", "invalid-source-id.db"),
                    invalidSourceIdPath);
            }
            catch (InvalidDataException ex)
                when (ex.Message.Contains(
                    "non-negative integer",
                    StringComparison.OrdinalIgnoreCase))
            {
                invalidSourceIdRejected = true;
            }
            if (!invalidSourceIdRejected
                || !File.ReadAllBytes(target).SequenceEqual(beforeInvalidSourceId))
            {
                throw new InvalidOperationException(
                    "Invalid source id did not fail atomically.");
            }

            var missingTransformBlueprintPath = Path.Combine(
                root,
                "missing-transform-blueprint.json");
            File.WriteAllText(
                missingTransformBlueprintPath,
                """
                {
                  "name":"Truncated",
                  "instances":[
                    {"instance_id":1,"building_type":"Wall","y":0,"z":0,"rotation":0}
                  ],
                  "placeables":[],
                  "pentashields":[]
                }
                """);
            var beforeMissingTransform = File.ReadAllBytes(target);
            var missingTransformRejected = false;
            try
            {
                ImportBlueprint(
                    target,
                    Path.Combine(root, "safety", "missing-transform-blueprint.db"),
                    missingTransformBlueprintPath);
            }
            catch (InvalidDataException ex)
                when (ex.Message.Contains(
                    "instances[0].x is required",
                    StringComparison.OrdinalIgnoreCase))
            {
                missingTransformRejected = true;
            }
            if (!missingTransformRejected
                || !File.ReadAllBytes(target).SequenceEqual(beforeMissingTransform))
            {
                throw new InvalidOperationException(
                    "Truncated blueprint did not fail closed.");
            }

            var currencySafety = Path.Combine(root, "safety", "before-currency.db");
            SetCurrencies(target, currencySafety, 1_000_000, 250_000);
            if (!File.Exists(currencySafety))
            {
                throw new InvalidOperationException("Currency write did not retain a safety backup.");
            }
            var currencyInspection = InspectPath(target);
            if (currencyInspection.Currencies.Solari != 1_000_000
                || currencyInspection.Currencies.Scrip != 250_000)
            {
                throw new InvalidOperationException("Currency write did not verify expected balances.");
            }
            TestRenameCharacter(root, target);

            var adapterPath = Path.Combine(root, "solo-adapter.json");
            var selfTestFingerprint = InspectPath(target).SchemaFingerprint;
            File.WriteAllText(
                adapterPath,
                """
                {
                  "id":"self-test",
                  "schema_fingerprint":"__SCHEMA_FINGERPRINT__",
                  "specializations":{
                    "max_level":100,
                    "max_xp":44182,
                    "tracks":{"Combat":4,"Crafting":1,"Exploration":3,"Gathering":2,"Sabotage":5}
                  },
                  "find_the_fremen":{
                    "nodes":["DA_MQ_FindTheFremen","DA_MQ_FindTheFremen.FirstTest"],
                    "tags":["Journey.Act1.Completed","Journey.RewardsUnblocked"],
                    "recipes":["RCP_TestFremkitRecipe"],
                    "spice_status":"FullyEnabled"
                  },
                  "complete_npe":{
                    "tag":"NPE.SelfTestCompletedNPE",
                    "node_count":2,
                    "nodes":["DA_MQ_ANewBeginning","DA_MQ_NPEAutocompleted"]
                  },
                  "water_fillable_capacities":{
                    "highcapacityliterjon_06":3000
                  },
                  "enable_all_skills":{
                    "level_value":7,
                    "point_buffer":20,
                    "intel_floor":100,
                    "exclude":[
                      "(TagName=\"Skills.Ability.VoiceStop\")",
                      "(TagName=\"Skills.Ability.Hypersprint\")"
                    ]
                  }
                }
                """.Replace("__SCHEMA_FINGERPRINT__", selfTestFingerprint));
            SelfTestAmmoEquipment(root, target, catalogPath, shippedCatalogPath);
            SelfTestCharacterXp(root, target, adapterPath);
            SelfTestJourneyUnlocks(root, target, adapterPath);
            SelfTestGameActivity(root,target);
            SelfTestBackupLifecycle(root, target, backup);
            var beforeNpe = InspectPath(target, adapterPath: adapterPath).Progression;
            if (beforeNpe.NpeNodesTotal != 2 || beforeNpe.NpeNodesComplete != 0)
            {
                throw new InvalidOperationException(
                    "NPE inspection did not use the exact adapter catalog.");
            }
            var fillSafety = Path.Combine(root, "safety", "before-fill.db");
            FillWaterContainer(target, fillSafety, 100, adapterPath);
            var fillInspection = InspectPath(target, adapterPath: adapterPath);
            var literjon = fillInspection.Fillables.SingleOrDefault(value => value.ItemId == 100);
            if (!File.Exists(fillSafety)
                || literjon is null
                || Math.Abs(literjon.CurrentAmount - 3000d) > 0.0001)
            {
                throw new InvalidOperationException("Literjon fill did not verify expected capacity.");
            }
            var dewpackSafety = Path.Combine(root, "safety", "before-dewpack-fill.db");
            FillWaterContainer(target, dewpackSafety, 101, adapterPath);
            fillInspection = InspectPath(target, adapterPath: adapterPath);
            var dewpack = fillInspection.Fillables.SingleOrDefault(value => value.ItemId == 101);
            if (!File.Exists(dewpackSafety)
                || dewpack is null
                || Math.Abs(dewpack.CurrentAmount - 250d) > 0.0001
                || fillInspection.Fillables.Any(value => value.ItemId == 102))
            {
                throw new InvalidOperationException(
                    "Generic water-container detection or stillsuit exclusion failed.");
            }
            if (retailAdapterPath is not null)
            {
                var shipped = JsonNode.Parse(File.ReadAllText(retailAdapterPath))!.AsObject();
                var fixture = JsonNode.Parse(File.ReadAllText(adapterPath))!.AsObject();
                fixture["specializations"] = shipped["specializations"]!.DeepClone();
                File.WriteAllText(adapterPath, fixture.ToJsonString());
            }
            var keystonePath = Path.Combine(root, "keystones.json");
            File.WriteAllText(
                keystonePath,
                """
                {
                  "Combat_CombatKeystone_SkillPoint1":{"track":"Combat","level":1,"name":"DA_CombatKeystone_SkillPoint_Major"},
                  "Crafting_CraftingKeystone_RangedWeaponAugmentSlots1":{"track":"Crafting","level":1,"name":"DA_CraftingKeystone_Test","player_tags":["Character.Keystone.SelfTest.Effect"],"recipes":[{"id":"GrantedRecipe","quality":0,"uses":0}]},
                  "Exploration_ExplorationKeystone_WormThreatReduction98":{"track":"Exploration","level":98,"name":"DA_ExplorationKeystone_WormThreatReduction"}
                }
                """);
            var skillsPath = Path.Combine(root, "skills.json");
            File.WriteAllText(
                skillsPath,
                """
                {
                  "count":4,
                  "keys":[
                    "(TagName=\"Skills.Ability.VoiceStop\")",
                    "(TagName=\"Skills.Ability.Hypersprint\")",
                    "(TagName=\"Skills.Ability.TestOne\")",
                    "(TagName=\"Skills.Attribute.TestTwo\")"
                  ]
                }
                """);
            var journeyTagsPath = Path.Combine(root, "journey-tags.json");
            SelfTestTrainers(root, target, adapterPath, skillsPath);
            SelfTestTestingStations(root, target, adapterPath);
            // Use the same node-to-tag shape as the shipped catalog.
            File.WriteAllText(journeyTagsPath,
                """{"journey_node_tags":{"DA_MQ_ANewBeginning":["Journey.MainQuest.SelfTest"]}}""");
            var questBackup = Path.Combine(root, "safety", "before-main-quest.db");
            var questBefore = File.ReadAllBytes(target);
            UnlockMainQuest(target, questBackup, adapterPath, journeyTagsPath, "DA_MQ_ANewBeginning");
            if (!File.ReadAllBytes(questBackup).SequenceEqual(questBefore))
                throw new InvalidOperationException("Main quest backup did not retain the original save.");
            var questStable = SHA256.HashData(File.ReadAllBytes(target));
            foreach (var unsupportedQuest in new[] { "DA_MQ_Unknown", "DA_MQ_TheGreatConvention" })
            {
                var questRejected = false;
                try { UnlockMainQuest(target, Path.Combine(root, "safety", "rejected-main-quest.db"), adapterPath, journeyTagsPath, unsupportedQuest); }
                catch (Exception ex) when (ex is ArgumentException or InvalidDataException) { questRejected = true; }
                if (!questRejected || !SHA256.HashData(File.ReadAllBytes(target)).SequenceEqual(questStable))
                    throw new InvalidOperationException("Unsupported or absent main quest did not fail closed.");
            }
            MaxSpecializations(
                target,
                Path.Combine(root, "safety", "before-spec.db"),
                adapterPath,
                keystonePath);
            CompleteFindTheFremen(
                target,
                Path.Combine(root, "safety", "before-fremen.db"),
                adapterPath);
            CompleteNpe(
                target,
                Path.Combine(root, "safety", "before-npe.db"),
                adapterPath);
            EnableAllSkills(
                target,
                Path.Combine(root, "safety", "before-skills.db"),
                adapterPath,
                skillsPath);
            SetProgressionPoints(
                target,
                Path.Combine(root, "safety", "before-points.db"),
                adapterPath,
                321,
                654);
            var progressionInspection = InspectPath(target, adapterPath: adapterPath);
            // Diagnostics include only safe progression tags, so assert the
            // effect using a read-only unwrapped snapshot instead.
            bool HasTestEffect()
            {
                var snapshot = Path.Combine(root, "effect-check.sqlite");
                File.WriteAllBytes(snapshot, Unwrap(File.ReadAllBytes(target)).SqliteBytes);
                using var check = OpenWritable(snapshot);
                return ScalarLong(check, "SELECT COUNT(*) FROM player_tags WHERE character_id=1 AND tag='Character.Keystone.SelfTest.Effect';") == 1;
            }
            if (!HasTestEffect())
                throw new InvalidOperationException("Max marked the reward purchased without its effect tag.");
            void VerifyTestRecipes()
            {
                var snapshot = Path.Combine(root, "recipe-check.sqlite");
                File.WriteAllBytes(snapshot, Unwrap(File.ReadAllBytes(target)).SqliteBytes);
                using var check = OpenWritable(snapshot);
                var recipes = ReadActorProperties(check, 10)["CraftingRecipesLibraryActorComponent"]?["m_KnownItemRecipes"] as JsonArray;
                if (recipes?.Count != 2
                    || recipes[0]?["BaseRecipeId"]?["Name"]?.GetValue<string>() != "ExistingRecipe"
                    || GetInt(recipes[0] as JsonObject, "m_NumberOfRecipeUses") != 7
                    || recipes[1]?["BaseRecipeId"]?["Name"]?.GetValue<string>() != "GrantedRecipe"
                    || GetInt(recipes[1] as JsonObject, "m_NumberOfRecipeUses") != 0
                    || recipes[1]?["m_bIsLimitedUseRecipe"]?.GetValue<bool>() != false)
                    throw new InvalidOperationException("Max recipe grant changed an existing recipe or failed to grant unlimited use.");
            }
            VerifyTestRecipes();
            if (progressionInspection.Progression.Specializations.Length != 5
                || progressionInspection.Progression.PurchasedRewards != 3
                || progressionInspection.Progression.AvailableRewards != 3
                || progressionInspection.Progression.FremenNodesComplete != 2
                || progressionInspection.Progression.NpeNodesComplete != 2
                || !progressionInspection.Progression.NpeTagPresent
                || progressionInspection.Progression.SkillsAtSeven != 2
                || progressionInspection.Progression.UnspentSkillPoints != 321
                || progressionInspection.Progression.Intel != 654)
            {
                throw new InvalidOperationException(
                    "Progression self-test did not reach verified target state.");
            }

            var specializationBefore = InspectPath(target).Progression;
            var levelBackup = Path.Combine(root, "safety", "before-lower-specialization.db");
            var beforeLevelBytes = File.ReadAllBytes(target);
            SetSpecialization(target, levelBackup, adapterPath, "Crafting", 37);
            var lowered = InspectPath(target).Progression;
            if (lowered.Specializations.Single(track => track.TrackType == 1).Level != 37
                || lowered.PurchasedRewards != specializationBefore.PurchasedRewards
                || lowered.FremenNodesComplete != specializationBefore.FremenNodesComplete
                || lowered.KeystoneBonusSkillPoints != specializationBefore.KeystoneBonusSkillPoints
                || !beforeLevelBytes.SequenceEqual(File.ReadAllBytes(levelBackup)))
                throw new InvalidOperationException("Lowering a Solo track changed rewards, journeys or backup semantics.");
            SetSpecialization(target, Path.Combine(root, "safety", "before-zero-spec.db"), adapterPath, "Crafting", 0);
            if (InspectPath(target).Progression.Specializations.Single(track => track.TrackType == 1).Level != 0)
                throw new InvalidOperationException("Solo specialization did not reach zero.");
            foreach (var expected in new[] { (Name: "Crafting", Id: 1), (Name: "Gathering", Id: 2),
                (Name: "Exploration", Id: 3), (Name: "Combat", Id: 4), (Name: "Sabotage", Id: 5) })
            {
                var beforeTrack = InspectPath(target).Progression;
                SetSpecialization(target, Path.Combine(root, "safety", $"before-track-{expected.Id}.db"), adapterPath, expected.Name, 43);
                var afterTrack = InspectPath(target).Progression;
                if (afterTrack.Specializations.Single(t => t.TrackType == expected.Id).Level != 43
                    || !beforeTrack.Specializations.Where(t => t.TrackType != expected.Id)
                        .SequenceEqual(afterTrack.Specializations.Where(t => t.TrackType != expected.Id)))
                    throw new InvalidOperationException($"Retail {expected.Name} targeted the wrong track.");
            }
            // Reproduce the reported saved level before exercising the reset.
            SetSpecialization(target, Path.Combine(root, "safety", "before-sabotage-77.db"), adapterPath, "Sabotage", 77);
            var beforeSabotage = InspectPath(target).Progression;
            SetSpecialization(target, Path.Combine(root, "safety", "before-sabotage-reset.db"), adapterPath, "Sabotage", 0);
            var afterSabotage = InspectPath(target).Progression;
            if (afterSabotage.Specializations.Single(track => track.TrackType == 5).Level != 0
                || !beforeSabotage.Specializations.Where(track => track.TrackType != 5)
                    .SequenceEqual(afterSabotage.Specializations.Where(track => track.TrackType != 5))
                || afterSabotage.PurchasedRewards != beforeSabotage.PurchasedRewards
                || afterSabotage.FremenNodesComplete != beforeSabotage.FremenNodesComplete)
                throw new InvalidOperationException("Sabotage reset changed another track, rewards or journeys.");
            var beforeRejectedLevel = File.ReadAllBytes(target);
            foreach (var invalid in new[] { (Track: "Unknown", Level: 20L), (Track: "Crafting", Level: 101L) })
            {
                var levelRejected = false;
                try { SetSpecialization(target, Path.Combine(root, "safety", "invalid-level.db"), adapterPath, invalid.Track, invalid.Level); }
                catch (ArgumentException) { levelRejected = true; }
                if (!levelRejected || !beforeRejectedLevel.SequenceEqual(File.ReadAllBytes(target)))
                    throw new InvalidOperationException("Invalid Solo specialization edit changed the save.");
            }
            var diagnosticBefore = File.ReadAllBytes(target);
            var diagnosticJson = JsonSerializer.Serialize(ExportDiagnostics(target), JsonOptions);
            if (!diagnosticBefore.SequenceEqual(File.ReadAllBytes(target))
                || diagnosticJson.Contains(target, StringComparison.OrdinalIgnoreCase)
                || diagnosticJson.Contains("playerControllerId", StringComparison.OrdinalIgnoreCase)
                || diagnosticJson.Contains("playerPawnId", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Solo diagnostics changed the save or disclosed identity fields.");

            var beforeResetRewards = File.ReadAllBytes(target);
            var rewardsBefore = InspectPath(target).Progression;
            var rewardResetBackup = Path.Combine(root, "safety", "before-crafting-reward-reset.db");
            ResetSpecializationRewards(target, rewardResetBackup, adapterPath, keystonePath, "Crafting");
            if (HasTestEffect())
                throw new InvalidOperationException("Reward reset left its effect tag behind.");
            var rewardsAfter = InspectPath(target).Progression;
            if (rewardsAfter.PurchasedRewards != rewardsBefore.PurchasedRewards - 1
                || rewardsAfter.KeystoneBonusSkillPoints != rewardsBefore.KeystoneBonusSkillPoints
                || rewardsAfter.UnspentSkillPoints != rewardsBefore.UnspentSkillPoints
                || rewardsAfter.FremenNodesComplete != rewardsBefore.FremenNodesComplete
                || JsonSerializer.Serialize(rewardsAfter.Specializations) != JsonSerializer.Serialize(rewardsBefore.Specializations)
                || !beforeResetRewards.SequenceEqual(File.ReadAllBytes(rewardResetBackup)))
                throw new InvalidOperationException("Crafting reward reset changed unrelated progression or did not retain its exact backup.");
            RunProgressionMutation(target, Path.Combine(root, "safety", "before-repurchase.db"), "test-repurchase", path => {
                using var connection = OpenWritable(path);
                var identity = ReadIdentity(connection);
                ExecuteNonQuery(connection, "INSERT INTO purchased_specialization_keystones(player_id,keystone_id) VALUES($player,217);", ("$player", identity.ControllerId));
                return new { repurchased = true };
            });
            if (InspectPath(target).Progression.PurchasedRewards != rewardsBefore.PurchasedRewards)
                throw new InvalidOperationException("Reset Crafting reward could not be purchased again.");
            var beforeCombatReset = InspectPath(target).Progression;
            ResetSpecializationRewards(target, Path.Combine(root, "safety", "before-combat-reward-reset.db"), adapterPath, keystonePath, "Combat");
            var afterCombatReset = InspectPath(target).Progression;
            if (afterCombatReset.KeystoneBonusSkillPoints != beforeCombatReset.KeystoneBonusSkillPoints - 3
                || afterCombatReset.UnspentSkillPoints != beforeCombatReset.UnspentSkillPoints - 3
                || afterCombatReset.PurchasedRewards != 2)
                throw new InvalidOperationException("Skill-point reward reset did not reconcile its bonus.");
            MaxSpecializations(target, Path.Combine(root, "safety", "before-regrant.db"), adapterPath, keystonePath);
            VerifyTestRecipes();
            var afterRegrant = InspectPath(target).Progression;
            if (afterRegrant.KeystoneBonusSkillPoints != beforeCombatReset.KeystoneBonusSkillPoints
                || afterRegrant.UnspentSkillPoints != beforeCombatReset.UnspentSkillPoints)
                throw new InvalidOperationException("Repurchasing skill-point rewards duplicated or lost points.");
            SetProgressionPoints(target, Path.Combine(root, "safety", "before-spent-reward-test.db"), adapterPath, 0, 654);
            var beforeSpentRewardReset = File.ReadAllBytes(target);
            var spentResetRejected = false;
            try { ResetSpecializationRewards(target, Path.Combine(root, "safety", "rejected-spent-reset.db"), adapterPath, keystonePath, "Combat"); }
            catch (InvalidDataException error) when (error.Message.Contains("Respec", StringComparison.Ordinal)) { spentResetRejected = true; }
            if (!spentResetRejected || !beforeSpentRewardReset.SequenceEqual(File.ReadAllBytes(target)))
                throw new InvalidOperationException("Spent specialization reward reset was not rejected without changing the save.");
            SetProgressionPoints(target, Path.Combine(root, "safety", "after-spent-reward-test.db"), adapterPath, 321, 654);

            var compatibleAdapterPath = Path.Combine(root, "compatible-adapter.json");
            File.WriteAllText(
                compatibleAdapterPath,
                File.ReadAllText(adapterPath).Replace(
                    $"\"schema_fingerprint\":\"{selfTestFingerprint}\"",
                    $"\"schema_fingerprint\":\"{new string('1', 64)}\",\"compatible_schema_fingerprints\":[\"{selfTestFingerprint}\"]"));
            EnableAllSkills(
                target,
                Path.Combine(root, "safety", "before-compatible-schema.db"),
                compatibleAdapterPath,
                skillsPath);

            var badAdapterPath = Path.Combine(root, "bad-adapter.json");
            File.WriteAllText(
                badAdapterPath,
                File.ReadAllText(adapterPath).Replace(
                    selfTestFingerprint,
                    new string('0', 64)));
            // A stale baseline hash must not block a compatible save or write.
            InspectPath(target, adapterPath: badAdapterPath);
            EnableAllSkills(target, Path.Combine(root, "safety", "different-hash.db"), badAdapterPath, skillsPath);

            var divergentSqlite = Path.Combine(root, "divergent.sqlite");
            File.WriteAllBytes(divergentSqlite, Unwrap(File.ReadAllBytes(target)).SqliteBytes);
            using (var connection = OpenWritable(divergentSqlite))
            {
                ExecuteNonQuery(connection, "CREATE TABLE unrelated_future_data (id INTEGER PRIMARY KEY, value TEXT); INSERT INTO unrelated_future_data VALUES (1, 'keep'); ALTER TABLE player_state ADD COLUMN unrelated_future_value TEXT DEFAULT 'preserve';");
            }
            var divergentSave = Path.Combine(root, "divergent.db");
            WrapSqlite(divergentSqlite, divergentSave);
            var divergentInspection = InspectPath(divergentSave, adapterPath: adapterPath);
            if (divergentInspection.SchemaFingerprint == selfTestFingerprint)
                throw new InvalidOperationException("Schema variation fixture did not change the fingerprint.");
            SetProgressionPoints(divergentSave, Path.Combine(root, "safety", "divergent.db"), adapterPath, 123, 456);
            var divergentResult = InspectPath(divergentSave).Progression;
            if (divergentResult.UnspentSkillPoints != 123 || divergentResult.Intel != 456)
                throw new InvalidOperationException("Compatible schema variation prevented progression editing.");
            File.WriteAllBytes(divergentSqlite, Unwrap(File.ReadAllBytes(divergentSave)).SqliteBytes);
            using (var connection = OpenWritable(divergentSqlite))
            {
                if (ScalarString(connection, "SELECT value FROM unrelated_future_data;") != "keep"
                    || ScalarString(connection, "SELECT unrelated_future_value FROM player_state;") != "preserve")
                    throw new InvalidOperationException("Progression editing changed unrelated data.");
                ExecuteNonQuery(connection, "ALTER TABLE specialization_tracks RENAME COLUMN xp_amount TO incompatible_xp;");
            }
            WrapSqlite(divergentSqlite, divergentSave);
            var schemaTargetBefore = SHA256.HashData(File.ReadAllBytes(divergentSave));
            var schemaRejected = false;
            try
            {
                MaxSpecializations(
                    divergentSave,
                    Path.Combine(root, "safety", "bad-schema.db"),
                    adapterPath,
                    keystonePath);
            }
            catch (SqliteException)
            {
                schemaRejected = true;
            }
            if (!schemaRejected
                || !CryptographicOperations.FixedTimeEquals(
                    schemaTargetBefore,
                    SHA256.HashData(File.ReadAllBytes(divergentSave))))
            {
                throw new InvalidOperationException(
                    "Missing required progression column did not fail without changing the save.");
            }

            using (var connection = new SqliteConnection(new SqliteConnectionStringBuilder
                   {
                       DataSource = sqlitePath,
                       Mode = SqliteOpenMode.ReadWrite,
                       Pooling = false
                   }.ToString()))
            {
                connection.Open();
                using var command = connection.CreateCommand();
                command.CommandText = """
                    INSERT INTO player_state (
                        id,
                        name,
                        player_pawn_id,
                        player_controller_id
                    )
                    VALUES (2, 'Unexpected', 10, 11);
                    """;
                command.ExecuteNonQuery();
            }
            var invalidRestore = Path.Combine(root, "invalid-two-characters.db");
            WrapSqlite(sqlitePath, invalidRestore);
            var targetBefore = SHA256.HashData(File.ReadAllBytes(target));
            var invalidRejected = false;
            try
            {
                Restore(
                    invalidRestore,
                    target,
                    Path.Combine(root, "safety", "invalid-restore-safety.db"));
            }
            catch (InvalidDataException)
            {
                invalidRejected = true;
            }
            if (!invalidRejected
                || !CryptographicOperations.FixedTimeEquals(
                    targetBefore,
                    SHA256.HashData(File.ReadAllBytes(target))))
            {
                throw new InvalidOperationException("Invalid restore did not fail closed.");
            }

            return new
            {
                ok = true,
                tests = new[]
                {
                    "wrapper-v1-roundtrip",
                    "offline-inventory-stack-water-durability-edits-preserve-backups-and-reject-stale-items",
                    "sqlite-integrity-and-foreign-keys",
                    "exactly-one-character",
                    "map-seed-from-coriolis-cycle",
                    "custom-storage-labels-with-generic-fallback",
                    "bank-storage-destination-discovery",
                    "solo-inventory-grouped-read-model",
                    "offline-weapon-ammo-update-with-safety-backup",
                    "selected-container-equipment-repair-preserves-stats-backup-and-idempotence",
                    "all-ranged-categories-and-unloaded-ammo-initialization",
                    "worn-equipment-display-without-writable-destination-expansion",
                    "invalid-ammo-stats-and-non-weapons-rejected-without-writes",
                    "offline-partial-and-full-item-deletion-with-safety-backups",
                    "offline-19991-stack-group-deletion-with-scope-stale-guard-and-exact-backup",
                    "retained-backup",
                    "atomic-restore-with-safety-backup",
                    "unsupported-wrapper-rejected",
                    "offline-augment-max-with-safety-backup",
                    "offline-item-grant-with-capacity-and-safety-backup",
                    "offline-bank-storage-item-grant-with-safety-backup",
                    "offline-pre-augmented-item-grant-with-safety-backup",
                    "vehicle-kit-volume-fallbacks-preserve-stock-backpack-grants",
                    "offline-portable-blueprint-import-with-safety-backup",
                    "invalid-blueprint-leaves-target-unchanged",
                    "truncated-blueprint-leaves-target-unchanged",
                    "offline-currency-write-with-safety-backup",
                    "offline-character-rename-with-backup-and-stale-name-rejection",
                    "offline-water-container-fills-with-safety-backups",
                    "offline-main-quest-unlock-with-backup-and-absent-quest-rejection",
                    "offline-trainer-unlock-preserves-skills-and-other-contracts-with-backup",
                    "offline-all-seven-dungeons-preserve-higher-progress-repeat-backup-and-restore",
                    "offline-specialization-max-with-rewards",
                    "offline-specialization-lowering-preserves-rewards-and-backup",
                    "retail-all-five-track-targets-preserve-other-tracks",
                    "retail-sabotage-77-reset-preserves-rewards-and-journeys",
                    "invalid-specialization-edit-leaves-save-unchanged",
                    "read-only-solo-diagnostics-excludes-identities-and-paths",
                    "offline-track-reward-reset-preserves-levels-other-tracks-and-journeys",
                    "reset-specialization-reward-can-be-repurchased",
                    "skill-point-reward-reset-and-regrant-do-not-duplicate-points",
                    "spent-reward-reset-rejected-with-save-unchanged",
                    "offline-find-the-fremen-completion",
                    "offline-solo-npe-completion",
                    "offline-enable-all-skills-preserves-unknowns",
                    "offline-exact-progression-points",
                    "offline-character-xp-preserves-bonuses-and-spent-intel",
                    "character-xp-reduction-protects-allocated-skills-and-original-save",
                    "progression-compatible-schema-accepted",
                    "unrelated-schema-changes-allow-inspection-and-verified-write",
                    "unrelated-schema-data-preserved",
                    "missing-required-column-leaves-save-unchanged",
                    "invalid-restore-leaves-target-unchanged"
                }
            };
        }
        finally
        {
            selfTestFixtureRoot = null;
            try
            {
                if (Directory.Exists(root))
                {
                    Directory.Delete(root, recursive: true);
                }
            }
            catch
            {
                // Test result remains authoritative; OS temp cleanup can follow.
            }
        }
    }

    private static void WrapSqlite(string sqlitePath, string outputPath)
    {
        var sqlite = File.ReadAllBytes(sqlitePath);
        using var output = new MemoryStream();
        output.Write(new byte[8]);
        using (var zlib = new ZLibStream(output, CompressionLevel.Optimal, leaveOpen: true))
        {
            zlib.Write(sqlite);
        }
        var wrapped = output.ToArray();
        BinaryPrimitives.WriteUInt32LittleEndian(wrapped.AsSpan(0, 4), 1);
        BinaryPrimitives.WriteUInt32LittleEndian(wrapped.AsSpan(4, 4), checked((uint)sqlite.Length));
        File.WriteAllBytes(outputPath, wrapped);
    }

    private static Inspection InspectPath(
        string input,
        string? catalogPath = null,
        string? adapterPath = null)
    {
        var catalog = catalogPath is null
            ? null
            : ReadCatalog(catalogPath);
        var adapter = adapterPath is null
            ? null
            : ReadSoloAdapter(adapterPath);
        return InspectBytes(
            ReadStable(input),
            input,
            catalog,
            adapter?.WaterCapacities,
            adapter);
    }

    private static byte[] ReadStable(string path)
    {
        if (!File.Exists(path))
        {
            throw new FileNotFoundException("Solo save was not found.", path);
        }

        for (var attempt = 0; attempt < 3; attempt++)
        {
            var before = new FileInfo(path);
            var beforeLength = before.Length;
            var beforeWrite = before.LastWriteTimeUtc;
            byte[] bytes;
            using (var stream = new FileStream(
                       path,
                       FileMode.Open,
                       FileAccess.Read,
                       FileShare.ReadWrite | FileShare.Delete))
            {
                using var memory = new MemoryStream();
                stream.CopyTo(memory);
                bytes = memory.ToArray();
            }

            var after = new FileInfo(path);
            if (beforeLength == after.Length
                && beforeWrite == after.LastWriteTimeUtc
                && bytes.LongLength == after.Length)
            {
                return bytes;
            }
            Thread.Sleep(150);
        }
        throw new IOException("Solo save changed while it was being copied. Try again after the game finishes saving.");
    }

    private static string? selfTestFixtureRoot;

    private static bool IsSelfTestFixture(string path)
    {
        // The CLI cannot select this root. Only SelfTest creates and scopes it.
        if (selfTestFixtureRoot is not { } root)
            return false;
        var full = Path.GetFullPath(path);
        var relative = Path.GetRelativePath(root, full);
        if (relative is "." or ".." || Path.IsPathRooted(relative) ||
            relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal))
            return false;

        // A fixture must remain a real file below the generated directory.
        for (string? part = full; part is not null; part = Path.GetDirectoryName(part))
        {
            if ((File.GetAttributes(part) & FileAttributes.ReparsePoint) != 0)
                return false;
        }
        return true;
    }

    private static void AssertSoloGameClosedForMutation(string path)
    {
        if (IsSelfTestFixture(path))
            return;
        var running = new List<string>();
        foreach (var name in new[] { "DuneSandbox", "DuneSandbox_BE", "DuneSandbox-Win64-Shipping" })
        {
            foreach (var process in System.Diagnostics.Process.GetProcessesByName(name))
            {
                using (process)
                {
                    running.Add($"{process.ProcessName} (PID {process.Id})");
                }
            }
        }
        if (running.Count > 0)
        {
            throw new InvalidOperationException(
                $"Dune: Awakening is running: {string.Join(", ", running)}. Nothing was replaced.");
        }
    }

    private static Inspection InspectBytes(
        byte[] wrapped,
        string sourcePath,
        IReadOnlyDictionary<string, CatalogRule>? catalog = null,
        IReadOnlyDictionary<string, int>? waterCapacities = null,
        SoloAdapter? adapter = null)
    {
        var database = Unwrap(wrapped);
        var sqliteBytes = database.SqliteBytes;
        var wrapperVersion = database.WrapperVersion;
        var declaredLength = database.DeclaredLength;

        var temp = Path.Combine(Path.GetTempPath(), $"dune-solo-{Guid.NewGuid():N}.sqlite");
        try
        {
            File.WriteAllBytes(temp, sqliteBytes);
            return InspectSqlite(
                temp,
                sourcePath,
                wrapped,
                wrapperVersion,
                declaredLength,
                catalog,
                waterCapacities,
                adapter);
        }
        finally
        {
            TryDelete(temp);
        }
    }

    private static WrappedDatabase Unwrap(byte[] wrapped)
    {
        if (wrapped.Length < 10)
        {
            throw new InvalidDataException("Save is too short to contain a wrapped SQLite database.");
        }

        var wrapperVersion = BinaryPrimitives.ReadUInt32LittleEndian(wrapped.AsSpan(0, 4));
        var declaredLength = BinaryPrimitives.ReadUInt32LittleEndian(wrapped.AsSpan(4, 4));
        if (wrapperVersion != 1)
        {
            throw new InvalidDataException($"Unsupported Solo save wrapper version: {wrapperVersion}.");
        }
        if (declaredLength == 0 || declaredLength > 2_147_483_647)
        {
            throw new InvalidDataException($"Invalid declared SQLite length: {declaredLength}.");
        }

        byte[] sqliteBytes;
        using (var compressed = new MemoryStream(wrapped, 8, wrapped.Length - 8, writable: false))
        using (var zlib = new ZLibStream(compressed, CompressionMode.Decompress))
        using (var sqlite = new MemoryStream((int)declaredLength))
        {
            zlib.CopyTo(sqlite);
            sqliteBytes = sqlite.ToArray();
        }
        if (sqliteBytes.LongLength != declaredLength)
        {
            throw new InvalidDataException(
                $"SQLite length mismatch: header says {declaredLength}, decompressed {sqliteBytes.LongLength}.");
        }
        if (sqliteBytes.Length < 16
            || Encoding.ASCII.GetString(sqliteBytes, 0, 16) != "SQLite format 3\0")
        {
            throw new InvalidDataException("Wrapped payload is not a SQLite 3 database.");
        }
        return new WrappedDatabase(wrapperVersion, declaredLength, sqliteBytes);
    }

    private static Inspection InspectSqlite(
        string sqlitePath,
        string sourcePath,
        byte[] wrapped,
        uint wrapperVersion,
        uint declaredLength,
        IReadOnlyDictionary<string, CatalogRule>? catalog,
        IReadOnlyDictionary<string, int>? waterCapacities,
        SoloAdapter? adapter)
    {
        if (adapter is not null && wrapperVersion != adapter.WrapperVersion)
        {
            throw new InvalidDataException(
                $"Solo adapter '{adapter.Id}' requires wrapper version {adapter.WrapperVersion}, found {wrapperVersion}.");
        }
        var connectionString = new SqliteConnectionStringBuilder
        {
            DataSource = sqlitePath,
            Mode = SqliteOpenMode.ReadOnly,
            Pooling = false
        }.ToString();

        using var connection = new SqliteConnection(connectionString);
        connection.Open();

        var integrity = ScalarString(connection, "PRAGMA integrity_check;");
        var foreignKeyViolations = ScalarLong(
            connection,
            "SELECT COUNT(*) FROM pragma_foreign_key_check;");
        var tableCount = ScalarLong(
            connection,
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';");
        var hasPlayerState = ScalarLong(
            connection,
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='player_state';") == 1;
        var characterCount = hasPlayerState
            ? ScalarLong(connection, "SELECT COUNT(*) FROM player_state;")
            : 0;
        var inventories = hasPlayerState
            ? ReadInventoryDestinations(connection, catalog)
            : Array.Empty<InventoryDestination>();
        var displayInventories = hasPlayerState
            ? inventories.Concat(ReadCharacterEquipment(connection)).ToArray()
            : inventories;
        var inventoryItems = hasPlayerState
            ? ReadInventoryItemGroups(connection, displayInventories, catalog)
            : Array.Empty<InventoryItemGroup>();
        var rangedWeapons = hasPlayerState
            ? ReadRangedWeapons(connection, displayInventories, catalog)
            : Array.Empty<RangedWeapon>();
        var hasCurrencies = ScalarLong(
            connection,
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='player_virtual_currency_balances';") == 1;
        var currencies = new CurrencyBalances(0, 0);
        if (hasPlayerState && hasCurrencies && characterCount == 1)
        {
            var controllerId = ScalarLong(
                connection,
                "SELECT player_controller_id FROM player_state LIMIT 1;");
            currencies = new CurrencyBalances(
                Solari: ReadCurrencyBalance(connection, controllerId, 0),
                Scrip: ReadCurrencyBalance(connection, controllerId, 1));
        }
        var fillables = hasPlayerState && characterCount == 1
            ? ReadSupportedFillables(connection, waterCapacities)
            : Array.Empty<FillableItem>();
        var progression = ReadProgressionSummary(connection, adapter);
        long? mapSeed = null;
        var hasSingleCoriolisCycle = ScalarLong(
            connection,
            """
            SELECT COUNT(*)
            FROM sqlite_master
            WHERE type = 'table'
              AND name = 'coriolis_cycle';
            """) == 1
            && ScalarLong(connection, "SELECT COUNT(*) FROM coriolis_cycle;") == 1;
        if (hasSingleCoriolisCycle)
        {
            var cycleIndex = ScalarLong(
                connection,
                "SELECT cycle_index FROM coriolis_cycle LIMIT 1;");
            mapSeed = ((cycleIndex % 12) + 12) % 12;
        }

        using var schemaCommand = connection.CreateCommand();
        schemaCommand.CommandText = """
            SELECT m.name, p.name, COALESCE(p.type, ''), p."notnull", p.pk
            FROM sqlite_master AS m
            JOIN pragma_table_info(m.name) AS p
            WHERE m.type = 'table' AND m.name NOT LIKE 'sqlite_%'
            ORDER BY m.name, p.cid;
            """;
        var schema = new StringBuilder();
        using (var reader = schemaCommand.ExecuteReader())
        {
            while (reader.Read())
            {
                schema.Append(reader.GetString(0)).Append('|')
                    .Append(reader.GetString(1)).Append('|')
                    .Append(reader.GetString(2)).Append('|')
                    .Append(reader.GetInt64(3)).Append('|')
                    .Append(reader.GetInt64(4)).Append('\n');
            }
        }

        var schemaFingerprint = Convert.ToHexString(
            SHA256.HashData(Encoding.UTF8.GetBytes(schema.ToString()))).ToLowerInvariant();
        // Keep the whole-database fingerprint for diagnostics. Unrelated game
        // tables/columns are not a compatibility contract for DST operations.
        // Queries and mutation verification validate the fields each operation
        // actually uses; mutations run on a temporary database before restore.

        return new Inspection(
            Ok: true,
            SourcePath: Path.GetFullPath(sourcePath),
            WrappedBytes: wrapped.LongLength,
            WrappedSha256: Convert.ToHexString(SHA256.HashData(wrapped)).ToLowerInvariant(),
            WrapperVersion: wrapperVersion,
            DeclaredSqliteBytes: declaredLength,
            ActualSqliteBytes: new FileInfo(sqlitePath).Length,
            Integrity: integrity,
            ForeignKeyViolations: foreignKeyViolations,
            TableCount: tableCount,
            CharacterCount: characterCount,
            CharacterName: characterCount == 1 ? ReadSoloCharacterName(connection) : null,
            CharacterPickerName: characterCount == 1 ? ReadSoloPickerName(sourcePath) : null,
            SchemaFingerprint: schemaFingerprint,
            MapSeed: mapSeed,
            Inventories: inventories,
            InventoryItems: inventoryItems,
            RangedWeapons: rangedWeapons,
            Currencies: currencies,
            Fillables: fillables,
            Progression: progression,
            Cosmetics: ReadCosmeticOwnership(connection, inventoryItems));
    }

    private static InventoryDestination[] ReadInventoryDestinations(
        SqliteConnection connection,
        IReadOnlyDictionary<string, CatalogRule>? catalog = null)
    {
        var results = new List<InventoryDestination>();
        var pawnId = ScalarLong(connection, "SELECT player_pawn_id FROM player_state LIMIT 1;");
        using (var backpack = connection.CreateCommand())
        {
            backpack.CommandText = """
                SELECT inv.id, inv.max_item_count, inv.max_item_volume, COUNT(items.id)
                FROM inventories AS inv
                LEFT JOIN items ON items.inventory_id = inv.id
                WHERE inv.actor_id = $pawn
                  AND inv.inventory_type = 0
                  AND COALESCE(inv.max_item_count, 0) > 0
                GROUP BY inv.id
                ORDER BY inv.id
                LIMIT 1;
                """;
            backpack.Parameters.AddWithValue("$pawn", pawnId);
            using var reader = backpack.ExecuteReader();
            if (reader.Read())
            {
                results.Add(new InventoryDestination(
                    Id: reader.GetInt64(0),
                    Key: $"inventory:{reader.GetInt64(0)}",
                    Label: "Backpack",
                    Kind: "backpack",
                    ItemRows: reader.GetInt64(3),
                    MaxItemCount: reader.IsDBNull(1) ? 0 : reader.GetInt64(1),
                    MaxItemVolume: reader.IsDBNull(2) ? 0 : reader.GetDouble(2),
                    UsedVolume: 0));
            }
        }

        using (var bank = connection.CreateCommand())
        {
            bank.CommandText = """
                SELECT inv.id, inv.max_item_count, inv.max_item_volume, COUNT(items.id)
                FROM inventories AS inv
                LEFT JOIN items ON items.inventory_id = inv.id
                WHERE inv.actor_id = $pawn
                  AND inv.inventory_type = 30
                  AND COALESCE(inv.max_item_count, 0) > 0
                GROUP BY inv.id
                ORDER BY inv.id
                LIMIT 1;
                """;
            bank.Parameters.AddWithValue("$pawn", pawnId);
            using var reader = bank.ExecuteReader();
            if (reader.Read())
            {
                results.Add(new InventoryDestination(
                    Id: reader.GetInt64(0),
                    Key: $"inventory:{reader.GetInt64(0)}",
                    Label: "Bank Storage",
                    Kind: "bank",
                    ItemRows: reader.GetInt64(3),
                    MaxItemCount: reader.IsDBNull(1) ? 0 : reader.GetInt64(1),
                    MaxItemVolume: reader.IsDBNull(2) ? 0 : reader.GetDouble(2),
                    UsedVolume: 0));
            }
        }

        var permissionName = TableExists(connection, "permission_actor")
            ? """
              COALESCE(MAX(CASE
                  WHEN permission_actor.actor_name NOT LIKE '##%'
                   AND LOWER(TRIM(permission_actor.actor_name)) <> 'none'
                  THEN TRIM(permission_actor.actor_name)
              END), '')
              """
            : "''";
        var permissionJoin = TableExists(connection, "permission_actor")
            ? "LEFT JOIN permission_actor ON permission_actor.actor_id = placeables.id"
            : "";
        using var storage = connection.CreateCommand();
        storage.CommandText = $"""
            SELECT inv.id,
                   inv.max_item_count,
                   inv.max_item_volume,
                   COUNT(DISTINCT items.id),
                   placeables.building_type,
                   {permissionName} AS custom_name
            FROM inventories AS inv
            JOIN actors ON actors.id = inv.actor_id
            JOIN placeables ON placeables.id = actors.id
            {permissionJoin}
            LEFT JOIN items ON items.inventory_id = inv.id
            WHERE inv.inventory_type = 4
              AND placeables.is_hologram = 0
              AND placeables.owner_entity_id IS NOT NULL
              AND placeables.owner_entity_id != 0
            GROUP BY inv.id, placeables.building_type
            ORDER BY inv.id;
            """;
        using (var reader = storage.ExecuteReader())
        {
            var labelCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            while (reader.Read())
            {
                var buildingType = reader.IsDBNull(4) ? string.Empty : reader.GetString(4);
                if (!SoloStorageLabels.TryGetValue(buildingType, out var baseLabel))
                {
                    continue;
                }
                labelCounts.TryGetValue(baseLabel, out var priorCount);
                var index = priorCount + 1;
                labelCounts[baseLabel] = index;
                var customName = reader.IsDBNull(5) ? string.Empty : reader.GetString(5);
                results.Add(new InventoryDestination(
                    Id: reader.GetInt64(0),
                    Key: $"inventory:{reader.GetInt64(0)}",
                    Label: string.IsNullOrWhiteSpace(customName)
                        ? $"{baseLabel} #{index}"
                        : customName,
                    Kind: string.Equals(
                        baseLabel,
                        "Developer Storage",
                        StringComparison.OrdinalIgnoreCase)
                        ? "developer-storage"
                        : "storage",
                    ItemRows: reader.GetInt64(3),
                    MaxItemCount: reader.IsDBNull(1) ? 0 : reader.GetInt64(1),
                    MaxItemVolume: reader.IsDBNull(2) ? 0 : reader.GetDouble(2),
                    UsedVolume: 0));
            }
        }
        var volumeRules = catalog
            ?? new Dictionary<string, CatalogRule>(StringComparer.OrdinalIgnoreCase);
        return results
            .Select(result => result with
            {
                UsedVolume = GetUsedVolume(connection, result.Id, volumeRules)
            })
            .ToArray();
    }

    private static GrantPlan ReadGrantPlan(string path)
    {
        using var document = JsonDocument.Parse(File.ReadAllText(path));
        var root = document.RootElement;
        var destination = root.GetProperty("destination").GetString()?.Trim() ?? string.Empty;
        if (!destination.StartsWith("inventory:", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidDataException("Choose a valid Solo inventory destination.");
        }
        var items = new List<GrantItem>();
        foreach (var element in root.GetProperty("items").EnumerateArray())
        {
            var templateId = element.GetProperty("templateId").GetString()?.Trim() ?? string.Empty;
            var quantity = element.GetProperty("quantity").GetInt32();
            var quality = element.TryGetProperty("quality", out var qualityElement)
                ? qualityElement.GetInt32()
                : 0;
            var augments = new List<GrantAugmentSelection>();
            if (element.TryGetProperty("augments", out var augmentElement))
            {
                foreach (var augment in augmentElement.EnumerateArray())
                {
                    var id = augment.GetProperty("id").GetString()?.Trim() ?? string.Empty;
                    var augmentQuality = augment.GetProperty("quality").GetInt32();
                    if (string.IsNullOrWhiteSpace(id))
                    {
                        throw new InvalidDataException("Each selected augment requires an id.");
                    }
                    if (augmentQuality < 1 || augmentQuality > 5)
                    {
                        throw new InvalidDataException(
                            $"Augment quality for {id} must be between 1 and 5.");
                    }
                    augments.Add(new GrantAugmentSelection(id, augmentQuality));
                }
            }
            if (string.IsNullOrWhiteSpace(templateId))
            {
                throw new InvalidDataException("Item template id is required.");
            }
            if (quantity < 1 || quantity > 100_000)
            {
                throw new InvalidDataException("Item quantity must be between 1 and 100000.");
            }
            if (quality < 0 || quality > 5)
            {
                throw new InvalidDataException("Item quality must be between 0 and 5.");
            }
            items.Add(new GrantItem(templateId, quantity, quality, augments));
        }
        if (items.Count is < 1 or > 200)
        {
            throw new InvalidDataException("Grant between 1 and 200 item templates per operation.");
        }
        return new GrantPlan(destination, items,
            root.TryGetProperty("moddedStorageCapacity", out var moddedCapacity)
                && moddedCapacity.ValueKind == JsonValueKind.True);
    }

    private static IReadOnlyDictionary<string, CatalogRule> ReadCatalog(string path)
    {
        using var document = JsonDocument.Parse(File.ReadAllText(path));
        var result = new Dictionary<string, CatalogRule>(StringComparer.OrdinalIgnoreCase);
        if (document.RootElement.TryGetProperty("names", out var names))
        {
            foreach (var property in names.EnumerateObject())
            {
                var displayName = property.Value.ValueKind == JsonValueKind.String
                    ? property.Value.GetString() ?? property.Name
                    : property.Name;
                result[property.Name] = new CatalogRule(1, 0, false, displayName);
            }
        }
        if (document.RootElement.TryGetProperty("items", out var rules))
        {
            foreach (var property in rules.EnumerateObject())
            {
                var value = property.Value;
                var stackMax = value.TryGetProperty("stack_max", out var stackElement)
                    && stackElement.ValueKind == JsonValueKind.Number
                    ? Math.Max(1, stackElement.GetInt32())
                    : 1;
                var hasVolume = value.TryGetProperty("volume", out var volumeElement)
                    && volumeElement.ValueKind == JsonValueKind.Number;
                var volume = hasVolume ? volumeElement.GetDouble() : 0;
                var displayName = result.TryGetValue(property.Name, out var existing)
                    ? existing.DisplayName
                    : property.Name;
                var category = value.TryGetProperty("category", out var categoryElement)
                    ? categoryElement.GetString() ?? string.Empty : string.Empty;
                var schematic = value.TryGetProperty("is_schematic", out var schematicElement)
                    && schematicElement.ValueKind == JsonValueKind.True;
                var usesPowerInsteadOfAmmo = value.TryGetProperty("uses_power_instead_of_ammo", out var powerElement)
                    && powerElement.ValueKind == JsonValueKind.True;
                result[property.Name] = new CatalogRule(
                    stackMax, volume, hasVolume, displayName, category, schematic, usesPowerInsteadOfAmmo);
            }
        }
        foreach (var (templateId, stackMax) in KnownStackLimits)
        {
            if (result.TryGetValue(templateId, out var rule)
                && (!document.RootElement.TryGetProperty("items", out var catalogItems)
                    || !catalogItems.TryGetProperty(templateId, out var catalogItem)
                    || !catalogItem.TryGetProperty("stack_max", out _)))
            {
                result[templateId] = rule with
                {
                    StackMax = stackMax
                };
            }
        }
        foreach (var (templateId, volume) in KnownVolumeFallbacks)
        {
            if (result.TryGetValue(templateId, out var existingRule) && !existingRule.HasVolume)
            {
                result[templateId] = existingRule with
                {
                    StackMax = 1,
                    Volume = volume,
                    HasVolume = true
                };
            }
        }
        return result;
    }

    private static InventoryDestination ResolveDestination(
        SqliteConnection connection,
        string key)
    {
        var destination = ReadInventoryDestinations(connection)
            .SingleOrDefault(value => string.Equals(
                value.Key,
                key,
                StringComparison.OrdinalIgnoreCase));
        return destination
            ?? throw new InvalidDataException(
                "The selected backpack, Bank Storage, or built storage inventory no longer exists.");
    }

    private static HashSet<int> ReadUsedPositions(
        SqliteConnection connection,
        long inventoryId)
    {
        var positions = new HashSet<int>();
        using var command = connection.CreateCommand();
        command.CommandText = "SELECT position_index FROM items WHERE inventory_id = $id;";
        command.Parameters.AddWithValue("$id", inventoryId);
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            positions.Add(reader.GetInt32(0));
        }
        return positions;
    }

    private static double GetUsedVolume(
        SqliteConnection connection,
        long inventoryId,
        IReadOnlyDictionary<string, CatalogRule> catalog)
    {
        var total = 0d;
        using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT template_id, stack_size, volume_override
            FROM items
            WHERE inventory_id = $id;
            """;
        command.Parameters.AddWithValue("$id", inventoryId);
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            var templateId = reader.GetString(0);
            var quantity = reader.GetInt64(1);
            var volume = 0d;
            if (catalog.TryGetValue(templateId, out var rule) && rule.HasVolume)
            {
                volume = rule.Volume;
            }
            else if (!reader.IsDBNull(2))
            {
                var overrideVolume = reader.GetDouble(2);
                if (double.IsFinite(overrideVolume) && overrideVolume > 0)
                {
                    volume = overrideVolume;
                }
                else
                {
                    volume = 0;
                }
            }
            else
            {
                volume = 0;
            }
            total += volume * quantity;
        }
        return total;
    }

    private static long ReadCurrencyBalance(
        SqliteConnection connection,
        long controllerId,
        int currencyId)
    {
        return ScalarLong(
            connection,
            """
            SELECT COALESCE(MAX(balance), 0)
            FROM player_virtual_currency_balances
            WHERE player_controller_id = $controller
              AND currency_id = $currency;
            """,
            ("$controller", controllerId),
            ("$currency", currencyId));
    }

    private static FillableItem[] ReadSupportedFillables(
        SqliteConnection connection,
        IReadOnlyDictionary<string, int>? waterCapacities)
    {
        var pawnId = ScalarLong(connection, "SELECT player_pawn_id FROM player_state LIMIT 1;");
        using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT items.id,
                   items.template_id,
                   COALESCE(
                       json_extract(items.stats, '$.FFillableItemStats[1].CurrentAmount'),
                       0
                   ),
                   COALESCE(
                      json_extract(items.stats, '$.FFillableItemStats[1].MaxAmount'),
                      0
                   )
            FROM items
            JOIN inventories ON inventories.id = items.inventory_id
            WHERE inventories.actor_id = $pawn
              AND (
                  lower(items.template_id) LIKE '%literjon%'
                  OR lower(items.template_id) LIKE '%dewpack%'
                  OR lower(items.template_id) LIKE '%decajon%'
              )
            ORDER BY items.id;
            """;
        command.Parameters.AddWithValue("$pawn", pawnId);
        var results = new List<FillableItem>();
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            var templateId = reader.GetString(1);
            var storedMax = reader.GetDouble(3);
            var capacity = storedMax > 0
                ? storedMax
                : waterCapacities is not null
                    && waterCapacities.TryGetValue(
                        templateId.ToLowerInvariant(),
                        out var fallback)
                    ? fallback
                    : 0;
            if (capacity <= 0) { continue; }
            results.Add(new FillableItem(
                ItemId: reader.GetInt64(0),
                TemplateId: templateId,
                Label: templateId,
                CurrentAmount: reader.GetDouble(2),
                Capacity: capacity));
        }
        return results.ToArray();
    }

    private static InventoryItemGroup[] ReadInventoryItemGroups(
        SqliteConnection connection,
        InventoryDestination[] inventories,
        IReadOnlyDictionary<string, CatalogRule>? catalog)
    {
        var results = new List<InventoryItemGroup>();
        foreach (var destination in inventories)
        {
            using var command = connection.CreateCommand();
            command.CommandText = """
                SELECT id,
                       template_id,
                       stack_size,
                       quality_level,
                       json(stats)
                FROM items
                WHERE inventory_id = $inventory
                  AND TRIM(template_id) <> ''
                ORDER BY LOWER(template_id), id;
                """;
            command.Parameters.AddWithValue("$inventory", destination.Id);
            using var reader = command.ExecuteReader();
            var occurrences = new List<InventoryItemOccurrence>();
            while (reader.Read())
            {
                occurrences.Add(new InventoryItemOccurrence(
                    ItemId: reader.GetInt64(0),
                    StackSize: reader.GetInt64(2),
                    Quality: reader.GetInt32(3),
                    TemplateId: reader.GetString(1),
                    Revision: InventoryRevision(destination.Id,reader.GetString(1),reader.GetInt64(2),reader.GetInt32(3),reader.GetString(4)),
                    DurabilityStats: EditableItemBlock(reader.GetString(4),"FItemStackAndDurabilityStats"),
                    WaterStats: EditableItemBlock(reader.GetString(4),"FFillableItemStats")));
            }
            foreach (var group in occurrences.GroupBy(
                         value => value.TemplateId,
                         StringComparer.OrdinalIgnoreCase))
            {
                var templateId = group.First().TemplateId;
                var displayName = catalog is not null
                    && catalog.TryGetValue(templateId, out var rule)
                    ? rule.DisplayName
                    : templateId;
                var groupedOccurrences = group
                    .Select(value => value)
                    .ToArray();
                results.Add(new InventoryItemGroup(
                    InventoryId: destination.Id,
                    DestinationKey: destination.Key,
                    DestinationLabel: destination.Label,
                    DestinationKind: destination.Kind,
                    TemplateId: templateId,
                    DisplayName: displayName,
                    TotalQuantity: groupedOccurrences.Sum(value => value.StackSize),
                    OccurrenceCount: groupedOccurrences.LongLength,
                    MinQuality: groupedOccurrences.Min(value => value.Quality),
                    MaxQuality: groupedOccurrences.Max(value => value.Quality),
                    Occurrences: groupedOccurrences));
            }
        }
        return results.ToArray();
    }

    private static RangedWeapon[] ReadRangedWeapons(
        SqliteConnection connection,
        InventoryDestination[] inventories,
        IReadOnlyDictionary<string, CatalogRule>? catalog)
    {
        var results = new List<RangedWeapon>();
        var destinations = inventories.ToDictionary(value => value.Id);
        var pawnId = ScalarLong(connection, "SELECT player_pawn_id FROM player_state LIMIT 1;");
        using var command = connection.CreateCommand();
        command.CommandText = """
            SELECT items.id,
                   items.template_id,
                   json(items.stats),
                   inventories.id,
                   inventories.actor_id,
                   inventories.inventory_type
            FROM items
            JOIN inventories ON inventories.id = items.inventory_id
            WHERE json_valid(items.stats)
            ORDER BY LOWER(items.template_id), items.id;
            """;
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            var inventoryId = reader.GetInt64(3);
            var actorId = reader.IsDBNull(4) ? 0 : reader.GetInt64(4);
            if (!destinations.TryGetValue(inventoryId, out var destination)
                && actorId != pawnId)
            {
                continue;
            }
            var templateId = reader.GetString(1);
            if (!TryReadWeaponAmmo(reader.GetString(2), templateId, catalog, out var ammo))
                continue;
            var displayName = catalog is not null
                && catalog.TryGetValue(templateId, out var rule)
                ? rule.DisplayName
                : templateId;
            var destinationKey = destination?.Key ?? $"inventory:{inventoryId}";
            var destinationLabel = destination?.Label
                ?? (reader.GetInt64(5) == 15 ? "Equipped weapon" : "Character equipment");
            results.Add(new RangedWeapon(
                ItemId: reader.GetInt64(0),
                InventoryId: inventoryId,
                DestinationKey: destinationKey,
                DestinationLabel: destinationLabel,
                TemplateId: templateId,
                DisplayName: displayName,
                CurrentAmmo: ammo));
        }
        return results.ToArray();
    }

    private static string ItemStatsJson(int stackMax)
    {
        return stackMax > 1
            ? """{"FItemStackAndDurabilityStats":[[],{"DecayedMaxDurability":0.0}]}"""
            : """{"FCustomizationStats":[[],{}],"FItemStackAndDurabilityStats":[[],{}]}""";
    }

    private static int ExecuteNonQuery(
        SqliteConnection connection,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        foreach (var parameter in parameters)
        {
            command.Parameters.AddWithValue(parameter.Name, parameter.Value);
        }
        return command.ExecuteNonQuery();
    }

    private static string ScalarString(
        SqliteConnection connection,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        foreach (var parameter in parameters)
        {
            command.Parameters.AddWithValue(parameter.Name, parameter.Value);
        }
        return Convert.ToString(command.ExecuteScalar()) ?? string.Empty;
    }

    private static long ScalarLong(
        SqliteConnection connection,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        foreach (var parameter in parameters)
        {
            command.Parameters.AddWithValue(parameter.Name, parameter.Value);
        }
        return Convert.ToInt64(command.ExecuteScalar());
    }

    private static double ScalarDouble(
        SqliteConnection connection,
        string sql,
        params (string Name, object Value)[] parameters)
    {
        using var command = connection.CreateCommand();
        command.CommandText = sql;
        foreach (var parameter in parameters)
        {
            command.Parameters.AddWithValue(parameter.Name, parameter.Value);
        }
        return Convert.ToDouble(command.ExecuteScalar());
    }

    private static void EnsureWritableInspection(Inspection inspection)
    {
        if (!string.Equals(inspection.Integrity, "ok", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidDataException($"SQLite integrity check failed: {inspection.Integrity}");
        }
        if (inspection.ForeignKeyViolations != 0)
        {
            throw new InvalidDataException(
                $"SQLite foreign-key check found {inspection.ForeignKeyViolations} violation(s).");
        }
        if (inspection.CharacterCount != 1)
        {
            throw new InvalidDataException(
                $"Expected exactly one Solo character, found {inspection.CharacterCount}.");
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                File.Delete(path);
            }
        }
        catch
        {
            // A stale temp file is safer than hiding the original operation result.
        }
    }

    private static void WriteJson(object value)
    {
        Console.Out.WriteLine(JsonSerializer.Serialize(value, JsonOptions));
    }

    private sealed record Inspection(
        bool Ok,
        string SourcePath,
        long WrappedBytes,
        string WrappedSha256,
        uint WrapperVersion,
        uint DeclaredSqliteBytes,
        long ActualSqliteBytes,
        string Integrity,
        long ForeignKeyViolations,
        long TableCount,
        long CharacterCount,
        string? CharacterName,
        string? CharacterPickerName,
        string SchemaFingerprint,
        long? MapSeed,
        InventoryDestination[] Inventories,
        InventoryItemGroup[] InventoryItems,
        RangedWeapon[] RangedWeapons,
        CurrencyBalances Currencies,
        FillableItem[] Fillables,
        ProgressionSummary Progression,
        CosmeticOwnership Cosmetics);

    private sealed record WrappedDatabase(
        uint WrapperVersion,
        uint DeclaredLength,
        byte[] SqliteBytes);

    private sealed record InventoryDestination(
        long Id,
        string Key,
        string Label,
        string Kind,
        long ItemRows,
        long MaxItemCount,
        double MaxItemVolume,
        double UsedVolume);

    private sealed record InventoryItemGroup(
        long InventoryId,
        string DestinationKey,
        string DestinationLabel,
        string DestinationKind,
        string TemplateId,
        string DisplayName,
        long TotalQuantity,
        long OccurrenceCount,
        int MinQuality,
        int MaxQuality,
        InventoryItemOccurrence[] Occurrences);

    private sealed record InventoryItemOccurrence(
        long ItemId,
        long StackSize,
        int Quality,
        string TemplateId,
        string? Revision = null,
        JsonObject? DurabilityStats = null,
        JsonObject? WaterStats = null);

    private sealed record RangedWeapon(
        long ItemId,
        long InventoryId,
        string DestinationKey,
        string DestinationLabel,
        string TemplateId,
        string DisplayName,
        long CurrentAmmo);

    private sealed record CatalogRule(
        int StackMax,
        double Volume,
        bool HasVolume,
        string DisplayName,
        string Category = "",
        bool IsSchematic = false,
        bool UsesPowerInsteadOfAmmo = false);

    private sealed record CurrencyBalances(
        long Solari,
        long Scrip);


    private sealed record FillableItem(
        long ItemId,
        string TemplateId,
        string Label,
        double CurrentAmount,
        double Capacity);

    private sealed record GrantAugmentSelection(
        string Id,
        int Quality);

    private sealed record GrantItem(
        string TemplateId,
        int Quantity,
        int Quality,
        IReadOnlyList<GrantAugmentSelection> Augments);

    private sealed record GrantPlan(
        string Destination,
        IReadOnlyList<GrantItem> Items,
        bool ModdedStorageCapacity = false);
}
