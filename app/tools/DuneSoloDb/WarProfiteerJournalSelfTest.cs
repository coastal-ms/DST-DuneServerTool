namespace DuneSoloDb;

internal static partial class Program
{
    private static void SelfTestWarProfiteerJournal(string root, string source, string adapter)
    {
        var target = Path.Combine(root, "journal.db");
        var seed = target + ".sqlite";
        File.WriteAllBytes(seed, Unwrap(ReadStable(source)).SqliteBytes);
        string[] history = [
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract1",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract2",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract3",
            "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract4",
            "Contract.Tracking.Completed.Fac_Atre_Rank03_10_MeetThufir",
            "Contract.Tracking.Completed.Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison"
        ];
        string[] Snapshot() {
            using var db = OpenWritable(seed);
            return ReadStrings(db, "SELECT tag FROM player_tags WHERE character_id=1 ORDER BY tag;");
        }
        using (var db = OpenWritable(seed))
        {
            foreach (var tag in history.Concat(new[] { "DialogueFlags.Factions.DidNotUsePoison",
                "DialogueFlags.Factions.DidNotUsePoisonComplete", "Faction.Atreides.Tier4", "Contract.Tracking.FactionStory.R3C4Completed" }))
                ExecuteNonQuery(db, "INSERT INTO player_tags VALUES(1,$tag);", ("$tag",tag));
            ExecuteNonQuery(db, """
                INSERT INTO journey_story_node(character_id,story_node_id,complete_condition_state,reveal_condition_state,metadata_state,fail_condition_state)
                  VALUES(1,'DA_FQ_ClimbTheRanks.PoisonedSpice_Atreides.PunishTraitor.CompleteWarProfiteerContract',jsonb('true'),jsonb('true'),jsonb('{}'),jsonb('{}'));
                """);
        }
        WrapSqlite(seed,target);
        var before = Snapshot();
        var step = 0;
        foreach (var mode in new[] { "clear-journal", "clear-journal", "restore-journal" })
        {
            var backup = target + "." + step++ + ".bak";
            var original = File.ReadAllBytes(target);
            UnlockMainQuest(target, backup, adapter, "", "faction_atreides_complete", true, mode);
            if (!original.SequenceEqual(File.ReadAllBytes(backup))) throw new InvalidOperationException("Journal backup changed.");
            File.WriteAllBytes(seed, Unwrap(ReadStable(target)).SqliteBytes);
            if (!Snapshot().SequenceEqual(mode == "clear-journal" ? before.Except(history) : before))
                throw new InvalidOperationException("Unexpected journal changes.");
        }
        using (var db = OpenWritable(seed))
            ExecuteNonQuery(db, "INSERT INTO player_tags VALUES(1,'DialogueFlags.Factions.UsedPoison');");
        WrapSqlite(seed,target);
        var conflict = File.ReadAllBytes(target);
        try
        {
            UnlockMainQuest(target, target + ".bad", adapter, "", "faction_atreides_complete", true, "clear-journal");
            throw new InvalidOperationException("Conflicting outcome accepted.");
        }
        catch (InvalidDataException ex) when (ex.Message.Contains("finished no-poison")) { }
        if (!conflict.SequenceEqual(File.ReadAllBytes(target))) throw new InvalidOperationException("Conflict changed the save.");
    }
}
