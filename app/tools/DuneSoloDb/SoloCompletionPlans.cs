using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
namespace DuneSoloDb;
internal static partial class Program
{
    private static object CompleteSoloPlan(string input, string backup, string adapterPath, string tagsPath, string plan, bool includeFactionContracts, string warProfiteer)
    {
        var roots = plan == "act2_complete" ? new[] { "DA_MQ_AssassinsHandbook", "DA_MQ_TheGreatConvention" } : Array.Empty<string>();
        var contracts = plan == "scourge_complete" ? new[] {
            "DA_CT_Halloween_Week1_01", "DA_CT_Halloween_Week1_02", "DA_CT_Halloween_Week1_03",
            "DA_CT_Halloween_Week2_01", "DA_CT_Halloween_Week2_01_Funnel", "DA_CT_Halloween_Week2_02",
            "DA_CT_Halloween_Week3_01", "DA_CT_Halloween_Week3_01_Funnel", "DA_CT_Halloween_Week3_02" } : Array.Empty<string>();
        var polar = plan == "blood_and_ice_complete";
        if (polar) {
            roots = ["DA_SQ_WaterWars"];
            contracts = ["DA_CT_PolarCap_Funnel_ElaraWaterWars"];
        }
        AssertProgressionAdapter(input, ReadSoloAdapter(adapterPath));
        using var document = JsonDocument.Parse(File.ReadAllText(tagsPath));
        var catalog = document.RootElement;
        if (plan is "faction_atreides_complete" or "faction_harkonnen_complete")
            roots = catalog.GetProperty("completion_plans").GetProperty(plan).EnumerateArray().Select(v => v.GetString()!).ToArray();
        string[] Values(string group, string key) => catalog.TryGetProperty(group, out var section) && section.TryGetProperty(key, out var values)
            ? values.EnumerateArray().Select(v => v.GetString() ?? throw new InvalidDataException("Invalid completion catalog.")).ToArray() : [];
        if (contracts.Any(c => Values("contract_tags", c).Length == 0)) throw new InvalidDataException("Event completion catalog is incomplete.");
        var journeyTags = catalog.GetProperty("journey_node_tags").EnumerateObject()
            .Where(p => roots.Any(root => p.Name == root || p.Name.StartsWith(root + ".", StringComparison.Ordinal)))
            .SelectMany(p => p.Value.EnumerateArray().Select(v => v.GetString()!)).ToArray();
        var atreides = plan == "faction_atreides_complete";
        const string ambroseStart = "DA_CT_Fac_Atre_Rank03_07_Ambrose_P1";
        if (includeFactionContracts)
        {
            var faction = atreides ? "Atre" : "Hark";
            var pattern = new Regex($@"^DA_CT_Fac_{faction}_Rank[0-9]{{2}}(?:_|$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
            contracts = catalog.GetProperty("contract_tags").EnumerateObject().Select(p => p.Name)
                .Where(id => pattern.IsMatch(id) && !id.Contains("_Betrayal", StringComparison.OrdinalIgnoreCase)
                    && id != ambroseStart && !id.Contains("_Ambrose_P2_", StringComparison.OrdinalIgnoreCase)
                    && (Values("contract_tags", id).Length > 0 || Values("contract_remove_tags", id).Length > 0)).ToArray();
            if (contracts.Length == 0) throw new InvalidDataException("Faction contract catalog is unavailable.");
            var chains = atreides ? new[] { "The Absent Colonel", "Payload", "The Tisiphone" }
                : new[] { "Cleanup Detail", "Counter Agent", "Pinching Spice" };
            contracts = contracts.Concat(catalog.GetProperty("contract_chains").EnumerateObject()
                    .Where(p => p.Value.EnumerateArray().Any(v => chains.Contains(v.GetString(), StringComparer.OrdinalIgnoreCase)))
                    .Select(p => p.Name))
                // The Janus Deception in either House requires this shared Polar Sink contract.
                .Append("DA_CT_PolarCap_Funnel_ElaraWaterWars").Distinct(StringComparer.Ordinal).ToArray();
        }
        return RunProgressionMutation(input, backup, "complete-story", sqlitePath => {
            using var db = OpenWritable(sqlitePath); var identity = ReadIdentity(db); BeginImmediate(db);
            try {
                var activeContracts = contracts;
                var endingOpen = false;
                if (includeFactionContracts && atreides)
                {
                    const string spared = "Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison";
                    const string poisoned = "Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison";
                    var saved = ReadStrings(db, """
                        SELECT json_extract(stats,'$.FContractItemStats[1].ContractName.Name')
                        FROM items WHERE template_id='ContractItem'
                          AND inventory_id IN (SELECT id FROM inventories WHERE actor_id=$pawn AND inventory_type=29)
                          AND json_extract(stats,'$.FContractItemStats[1].ContractName.Name') IN ($spared, $poisoned)
                        UNION
                        SELECT CASE WHEN tag IN ('DialogueFlags.Factions.UsedPoison', 'Contract.Tracking.FactionStory.HideAmbroseLucifera',
                                                 'Contract.Tracking.Completed.' || $poisoned)
                                    THEN $poisoned ELSE $spared END
                        FROM player_tags WHERE character_id=$character AND tag IN (
                            'Contract.Tracking.Completed.' || $spared, 'Contract.Tracking.Completed.' || $poisoned,
                            'DialogueFlags.Factions.DidNotUsePoison', 'DialogueFlags.Factions.DidNotUsePoisonComplete',
                            'DialogueFlags.Factions.UsedPoison', 'Contract.Tracking.FactionStory.HideAmbroseLucifera');
                        """, ("$pawn", identity.PawnId), ("$character", identity.CharacterId), ("$spared", spared), ("$poisoned", poisoned));
                    if (saved.Length > 1) throw new InvalidDataException("The character has conflicting War Profiteer endings.");
                    var ending = warProfiteer switch { "poison" => poisoned, "no-poison" => spared, _ => saved.FirstOrDefault() };
                    if (saved.Length == 1 && saved[0] != ending)
                        throw new InvalidDataException("The War Profiteer already has a different ending. Keep the recorded choice.");
                    if (ending == null) endingOpen = true;
                    else
                    {
                        var id = "DA_CT_" + ending;
                        if (!Values("contract_tags", id).Contains("Contract.Tracking.Completed." + ending))
                            throw new InvalidDataException("Missing War Profiteer ending in the contract catalog.");
                        activeContracts = contracts.Append(id).ToArray();
                    }
                }
                var tags = journeyTags.Concat(activeContracts.SelectMany(c => Values("contract_tags", c)))
                    .Distinct(StringComparer.Ordinal).ToArray();
                var remove = activeContracts.SelectMany(c => Values("contract_remove_tags", c)).Except(tags)
                    .Distinct(StringComparer.Ordinal).ToArray();
                if (polar) {
                    tags = [
                    "Contract.Tracking.Completed.PolarCap_Funnel_ElaraWaterWars",
                    "Journey.WaterWars.Completed",
                    "Journey.WaterWars.FabricatorUnlocked",
                    "Journey.WaterWars.Facility.BrokenDoors",
                    "Journey.FacilityDungeon.Progression.Completed",
                    "Journey.WaterWars.LingarsOffice.ShowItems"
];
                    remove = [
                    "Contract.Tracking.Active.PolarCap_Funnel_ElaraWaterWars",
                    "Journey.FacilityDungeon.Progression.TriggerEndCinematic",
                    "Journey.WaterWars.Shipwreck.LuvennesNotes1",
                    "Journey.WaterWars.Crashsite.Clue1",
                    "Journey.WaterWars.Crashsite.Clue2",
                    "Journey.WaterWars.Crashsite.Reel",
                    "Journey.WaterWars.LingarsOffice.AccessCard",
                    "Journey.WaterWars.LingarsOffice.Reel",
                    "Journey.WaterWars.LingarsOffice.Document",
                    "Journey.WaterWars.LingarsOffice.EnteredDoor",
                    "Journey.WaterWars.Shipwreck.Completed",
                    "Journey.WaterWars.BewtMansion.Luvenne",
                    "Journey.WaterWars.Intro.CrashCinematic",
                    "Journey.WaterWars.NPC.ClairbyHB.Visible",
                    "Journey.WaterWars.Intro.FindExit.Completed",
                    "Journey.WaterWars.Tradepost.IntroCine",
                    "Journey.WaterWars.NPC.ClairbyPC.Visible",
                    "Journey.WaterWars.NPC.Rami.ShipwreckVisible",
                    "Journey.WaterWars.Crashsite.CluesVisible",
                    "Journey.WaterWars.LingarsOffice.NeedPentaKey",
                    "Journey.WaterWars.NPC.LingarOffice.Visible",
                    "Journey.WaterWars.BewtMansion.LookingForLuvenne",
                    "Journey.WaterWars.NPC.Rami.TPInvisible",
                    "Journey.WaterWars.NPC.MelenaBewt.Visible",
                    "Journey.WaterWars.BewtMansion.LuvenneCellVisible",
                    "Journey.WaterWars.NPC.EsopeFacility.Visible",
                    "Journey.WaterWars.Facility.Active",
                    "Journey.WaterWars.ContractAvailable",
                    "Journey.WaterWars.NPC.BewtGuard.TPInvisible"
];
                    GrantPolarConstruction(db, identity.CharacterId, identity.PawnId);
                }
                var rewards = ReadJourneyRewardState(db); long completed = 0;
                foreach (var root in roots) {
                    var count = ScalarLong(db, "SELECT COUNT(*) FROM journey_story_node WHERE character_id=$character AND (story_node_id=$root OR substr(story_node_id,1,length($root)+1)=$root||'.');", ("$character", identity.CharacterId), ("$root", root));
                    if (count == 0 && plan.StartsWith("faction_", StringComparison.Ordinal)) continue;
                    if (count == 0) throw new InvalidDataException("A selected story is not present in this save. No changes were saved.");
                    ExecuteNonQuery(db, "UPDATE journey_story_node SET complete_condition_state=jsonb('true'),reveal_condition_state=jsonb('true') WHERE character_id=$character AND (story_node_id=$root OR substr(story_node_id,1,length($root)+1)=$root||'.');", ("$character", identity.CharacterId), ("$root", root));
                    var verified = ScalarLong(db, "SELECT COUNT(*) FROM journey_story_node WHERE character_id=$character AND (story_node_id=$root OR substr(story_node_id,1,length($root)+1)=$root||'.') AND json(complete_condition_state)='true' AND json(reveal_condition_state)='true';", ("$character", identity.CharacterId), ("$root", root));
                    if (verified != count) throw new InvalidDataException("Story completion verification failed."); completed += count;
                }
                if (roots.Length > 0 && completed == 0) throw new InvalidDataException("No selected journeys are present in this save. No changes were saved.");
                foreach (var tag in remove) ExecuteNonQuery(db, "DELETE FROM player_tags WHERE character_id=$character AND tag=$tag;", ("$character", identity.CharacterId), ("$tag", tag));
                foreach (var tag in tags) ExecuteNonQuery(db, "INSERT INTO player_tags(character_id,tag) VALUES($character,$tag) ON CONFLICT(character_id,tag) DO NOTHING;", ("$character", identity.CharacterId), ("$tag", tag));
                // Dismiss the opening item on either ending, without adding
                // the obsolete Part 1 completion marker to the saved journal.
                var dismiss = includeFactionContracts && atreides && !endingOpen
                    ? activeContracts.Append(ambroseStart) : activeContracts;
                foreach (var contract in dismiss) ExecuteNonQuery(db, "DELETE FROM items WHERE template_id='ContractItem' AND inventory_id IN (SELECT id FROM inventories WHERE actor_id=$pawn AND inventory_type=29) AND json_extract(stats,'$.FContractItemStats[1].ContractName.Name')=$name;", ("$pawn", identity.PawnId), ("$name", contract[6..]));
                if (activeContracts.Length > 0) {
                    var properties = ReadActorProperties(db, identity.PawnId);
                    if (properties["ContractsCoordinatorComponent"] is JsonObject coordinator && coordinator["m_TrackedContractItemUid"] is JsonValue tracked && tracked.TryGetValue<string>(out var uid) && uid != "!!itm#0") {
                        if (!uid.StartsWith("!!itm#", StringComparison.Ordinal) || !long.TryParse(uid[6..], out var item)) throw new InvalidDataException("Unsupported tracked contract identity.");
                        if (ScalarLong(db, "SELECT COUNT(*) FROM items WHERE id=$id;", ("$id", item)) == 0) { coordinator["m_TrackedContractItemUid"] = "!!itm#0"; WriteActorProperties(db, identity.PawnId, properties); }
                    }
                }
                if (tags.Any(t => ScalarLong(db, "SELECT COUNT(*) FROM player_tags WHERE character_id=$character AND tag=$tag;", ("$character", identity.CharacterId), ("$tag", t)) != 1) || remove.Any(t => ScalarLong(db, "SELECT COUNT(*) FROM player_tags WHERE character_id=$character AND tag=$tag;", ("$character", identity.CharacterId), ("$tag", t)) != 0)) throw new InvalidDataException("Completion tag verification failed.");
                AssertJourneyRewardState(db, rewards); ValidateDatabase(db); Commit(db);
                return new { plan, nodes = completed, contracts = activeContracts.Length, tags = tags.Length, endingOpen };
            } catch { Rollback(db); throw; }
        }, requireGameClosed: true);
    }
}
