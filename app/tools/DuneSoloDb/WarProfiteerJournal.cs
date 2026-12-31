namespace DuneSoloDb;

internal static partial class Program
{
    // This is a separate, opt-in repair. Never complete a different branch,
    // dismiss an active contract or replay the rest of the faction preset.
    private static object ChangeWarProfiteerJournal(string input, string backup, string adapterPath, bool restore)
    {
        AssertProgressionAdapter(input, ReadSoloAdapter(adapterPath));
        string[] entries = [
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract1",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract2",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract3",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract4",
            "Contract.Tracking.Completed.Fac_Atre_Rank03_10_MeetThufir",
            "Contract.Tracking.Completed.Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison"
        ];
        return RunProgressionMutation(input, backup, "war-profiteer-journal", path =>
        {
            using var db = OpenWritable(path);
            var player = ReadIdentity(db);
            BeginImmediate(db);
            try
            {
                HashSet<string> Tags() => ReadStrings(db, "SELECT tag FROM player_tags WHERE character_id=$id;",
                    ("$id", player.CharacterId)).ToHashSet(StringComparer.Ordinal);
                var expected = Tags();
                if (!expected.IsSupersetOf(new[] {
                        "DialogueFlags.Factions.DidNotUsePoison", "DialogueFlags.Factions.DidNotUsePoisonComplete",
                        "Faction.Atreides.Tier4", "Contract.Tracking.FactionStory.R3C4Completed" })
                    || expected.Overlaps(new[] {
                        "DialogueFlags.Factions.UsedPoison", "Contract.Tracking.FactionStory.HideAmbroseLucifera",
                        "Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1",
                        "Contract.Tracking.Completed.Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison" })
                    || ScalarLong(db, "SELECT COUNT(*) FROM player_faction WHERE actor_id=$id AND faction_id=1;",
                        ("$id", player.ControllerId)) != 1
                    || ScalarLong(db, """
                        SELECT COUNT(*) FROM journey_story_node WHERE character_id=$id
                          AND story_node_id='DA_FQ_ClimbTheRanks.PoisonedSpice_Atreides.PunishTraitor.CompleteWarProfiteerContract'
                          AND json(complete_condition_state)='true';
                        """, ("$id", player.CharacterId)) != 1
                    || ScalarLong(db, """
                        SELECT COUNT(*) FROM items i JOIN inventories inv ON inv.id=i.inventory_id
                        WHERE inv.actor_id=$pawn AND i.template_id='ContractItem'
                          AND json_extract(i.stats,'$.FContractItemStats[1].ContractName.Name') GLOB 'Fac_Atre_Rank03_*';
                        """, ("$pawn", player.PawnId)) != 0)
                    throw new InvalidDataException("Only a finished no-poison chain with no active stages can be changed.");
                if (expected.Overlaps(entries) && !expected.IsSupersetOf(entries))
                    throw new InvalidDataException("The chain has partial history. No entries changed.");
                foreach (var tag in entries)
                {
                    ExecuteNonQuery(db, restore
                        ? "INSERT INTO player_tags(character_id,tag) VALUES($id,$tag) ON CONFLICT DO NOTHING;"
                        : "DELETE FROM player_tags WHERE character_id=$id AND tag=$tag;",
                        ("$id", player.CharacterId), ("$tag", tag));
                }
                if (restore) expected.UnionWith(entries);
                else expected.ExceptWith(entries);
                if (!Tags().SetEquals(expected)) throw new InvalidDataException("Journal verification failed.");
                ValidateDatabase(db);
                Commit(db);
                return new { journal = restore ? "restored" : "cleared" };
            }
            catch { Rollback(db); throw; }
        }, requireGameClosed: true);
    }
}
