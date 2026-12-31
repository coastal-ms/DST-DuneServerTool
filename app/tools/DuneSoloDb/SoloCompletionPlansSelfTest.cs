using System.Text.Json;
using System.Text.Json.Nodes;
namespace DuneSoloDb;
internal static partial class Program
{
    private static void SelfTestSoloCompletionPlans(string root, string original, string adapter)
    {
        var path = Path.Combine(root,"completion-plan.db"); var seed = Path.Combine(root,"completion-plan.sqlite");
        File.WriteAllBytes(seed,Unwrap(File.ReadAllBytes(original)).SqliteBytes);
        var contracts = new[] { "Week1_01","Week1_02","Week1_03","Week2_01","Week2_01_Funnel","Week2_02","Week3_01","Week3_01_Funnel","Week3_02" }.Select(s=>"DA_CT_Halloween_"+s).ToArray();
        const string start = "DA_CT_Fac_Atre_Rank03_07_Ambrose_P1";
        const string spared = "DA_CT_Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison";
        const string poisoned = "DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison";
        var factionContracts = new[] {
            start, spared, poisoned,
            "DA_CT_Fac_Atre_Rank03_Test", "DA_CT_Fac_Hark_Rank03_Test",
            "DA_CT_Fac_Atre_Rank03_Betrayal_Test", "DA_CT_PolarCap_Funnel_ElaraWaterWars"
        };
        using(var db=OpenWritable(seed)) {
            var id=ReadIdentity(db);
            ExecuteNonQuery(db,"CREATE TABLE IF NOT EXISTS building_progression_learned_building_sets(character_id INTEGER,learned_building_set TEXT);");
            ExecuteNonQuery(db,"CREATE TABLE IF NOT EXISTS building_progression_new_buildable_pieces(character_id INTEGER,new_buildable_piece TEXT);");
            foreach(var node in new[]{"DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides","DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides.Child","DA_FQ_ClimbTheRanks.Rank20_Mission_Harkonnen","DA_FQ_ClimbTheRanks.BetrayTheAtreides"})
                ExecuteNonQuery(db,"INSERT OR REPLACE INTO journey_story_node(character_id,story_node_id,has_pending_reward,complete_condition_state,reveal_condition_state,fail_condition_state,metadata_state,reset_group) VALUES($id,$node,1,jsonb('false'),jsonb('false'),jsonb('{}'),jsonb('{}'),'Default');",("$id",id.CharacterId),("$node",node));
            foreach(var node in new[]{"DA_SQ_WaterWars","DA_SQ_WaterWars.TheEnd.Reconvene.TalkToTekna","DA_MQ_AssassinsHandbook","DA_MQ_AssassinsHandbook.Child","DA_MQ_TheGreatConvention","DA_MQ_TheGreatConvention.Child","DA_MQ_TheGreatConventionOther.Child"})
                ExecuteNonQuery(db,"INSERT OR REPLACE INTO journey_story_node(character_id,story_node_id,has_pending_reward,complete_condition_state,reveal_condition_state,fail_condition_state,metadata_state,reset_group) VALUES($id,$node,1,jsonb('false'),jsonb('false'),jsonb('{}'),jsonb('{}'),'Default');",("$id",id.CharacterId),("$node",node));
            ExecuteNonQuery(db,"INSERT INTO inventories(id,actor_id,inventory_type) VALUES(998201,$pawn,29),(998202,20,29);",("$pawn",id.PawnId));
            ExecuteNonQuery(db,"INSERT INTO items(id,inventory_id,stack_size,position_index,template_id,stats) VALUES(998001,998201,1,0,'ContractItem',jsonb('{\"FContractItemStats\":[0,{\"ContractName\":{\"Name\":\"Halloween_Week3_02\"}}]}')),(998002,998202,1,0,'ContractItem',jsonb('{\"FContractItemStats\":[0,{\"ContractName\":{\"Name\":\"Halloween_Week3_02\"}}]}')); ");
            var props=ReadActorProperties(db,id.PawnId);props["ContractsCoordinatorComponent"]=new JsonObject{["m_TrackedContractItemUid"]="!!itm#998001",["OtherKey"]="kept"};WriteActorProperties(db,id.PawnId,props);
            ExecuteNonQuery(db,"INSERT INTO player_tags(character_id,tag) VALUES($id,'Event.Active'),($id,'Unrelated.Kept');",("$id",id.CharacterId));
        }
        WrapSqlite(seed,path);
        var catalog=Path.Combine(root,"completion-plan-tags.json");File.WriteAllText(catalog,JsonSerializer.Serialize(new {
            completion_plans=new Dictionary<string,string[]>{{"faction_atreides_complete",new[]{"DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides","DA_FQ_ClimbTheRanks.Absent"}}},
            journey_node_tags=new Dictionary<string,string[]>{{"DA_MQ_TheGreatConvention",new[]{"Act2.Completed"}}},
            contract_tags=contracts.Concat(factionContracts).ToDictionary(c=>c,c=>c switch {
                spared => new[]{"Contract.Tracking.Completed."+c[6..],"DialogueFlags.Factions.DidNotUsePoison","DialogueFlags.Factions.DidNotUsePoisonComplete"},
                poisoned => new[]{"Contract.Tracking.Completed."+c[6..],"DialogueFlags.Factions.UsedPoison"},
                start => new[]{"Contract.Tracking.Completed."+c[6..]},
                _ => new[]{"Completed."+c}
            }),
            contract_chains=new Dictionary<string,string[]>(),
            contract_remove_tags=new Dictionary<string,string[]>{
                {contracts[0],new[]{"Event.Active"}},
                {spared,new[]{"Contract.Tracking.Completed."+start[6..]}},
                {poisoned,new[]{"Contract.Tracking.Completed."+start[6..]}}
            }
        }));
        foreach(var plan in new[]{"act2_complete","scourge_complete","faction_atreides_complete"}) {
            var before=File.ReadAllBytes(path);var backup=Path.Combine(root,plan+"-plan-before.db");UnlockMainQuest(path,backup,adapter,catalog,plan);
            if(!File.ReadAllBytes(backup).SequenceEqual(before))throw new InvalidOperationException("Completion plan backup changed.");
        }
        var noContracts = File.ReadAllBytes(path);
        File.WriteAllBytes(seed, Unwrap(noContracts).SqliteBytes);
        using (var beforeContracts = OpenWritable(seed))
        {
            if (ScalarLong(beforeContracts, "SELECT COUNT(*) FROM player_tags WHERE tag LIKE 'Completed.DA_CT_Fac_%' OR tag='Completed.DA_CT_PolarCap_Funnel_ElaraWaterWars';") != 0)
                throw new InvalidOperationException("Faction contracts changed without opt-in.");
        }
        var contractBackup = Path.Combine(root, "faction-contracts-before.db");
        var pending = UnlockMainQuest(path, contractBackup, adapter, catalog, "faction_atreides_complete", includeFactionContracts: true);
        if (!JsonSerializer.SerializeToElement(pending).GetProperty("details").GetProperty("endingOpen").GetBoolean())
            throw new InvalidOperationException("Unchosen War Profiteer ending was reported as complete.");
        foreach (var choice in new[] { "poison", "no-poison" })
        {
            var branch = Path.Combine(root, choice + ".db");
            File.WriteAllBytes(seed, Unwrap(File.ReadAllBytes(path)).SqliteBytes);
            using (var prior = OpenWritable(seed))
            {
                var character = ReadIdentity(prior).CharacterId;
                if (ScalarLong(prior, "SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag LIKE '%Ambrose%';", ("$id",character)) != 0)
                    throw new InvalidOperationException("No choice should leave the opening stage alone.");
                ExecuteNonQuery(prior, "INSERT INTO player_tags(character_id,tag) VALUES($id,$tag);",
                    ("$id",character), ("$tag","Contract.Tracking.Completed."+start[6..]));
                if (choice == "no-poison")
                    ExecuteNonQuery(prior, "INSERT INTO player_tags(character_id,tag) VALUES($id,$tag);",
                        ("$id",character), ("$tag","Contract.Tracking.Completed."+spared[6..]));
            }
            WrapSqlite(seed, branch);
            var wanted = choice == "poison" ? poisoned : spared;
            var other = choice == "poison" ? "no-poison" : "poison";
            UnlockMainQuest(branch, branch + ".before", adapter, catalog, "faction_atreides_complete", true, choice);
            var repeated = UnlockMainQuest(branch, branch + ".repeat", adapter, catalog, "faction_atreides_complete", true);
            if (JsonSerializer.SerializeToElement(repeated).GetProperty("details").GetProperty("endingOpen").GetBoolean())
                throw new InvalidOperationException("Saved ending was lost.");
            var beforeConflict = File.ReadAllBytes(branch);
            try
            {
                UnlockMainQuest(branch, branch + ".conflict", adapter, catalog, "faction_atreides_complete", true, other);
                throw new InvalidOperationException("Conflicting War Profiteer outcome accepted.");
            }
            catch (InvalidDataException ex) when (ex.Message.Contains("different ending")) { }
            if (!File.ReadAllBytes(branch).SequenceEqual(beforeConflict)) throw new InvalidOperationException("Conflict changed the save.");
            File.WriteAllBytes(seed, Unwrap(beforeConflict).SqliteBytes);
            using var db = OpenWritable(seed);
            var actual = ReadStrings(db, "SELECT tag FROM player_tags WHERE character_id=$id AND tag LIKE 'Contract.Tracking.Completed.%Ambrose%' ORDER BY tag;", ("$id", ReadIdentity(db).CharacterId));
            var dialogue = choice == "poison" ? "UsedPoison" : "DidNotUsePoisonComplete";
            if (!actual.SequenceEqual(new[] { "Contract.Tracking.Completed." + wanted[6..] })
                || ScalarLong(db, "SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag=$tag;",
                    ("$id",ReadIdentity(db).CharacterId), ("$tag","DialogueFlags.Factions."+dialogue)) != 1)
                throw new InvalidOperationException("Incorrect War Profiteer completion flags.");
        }
        if (!File.ReadAllBytes(contractBackup).SequenceEqual(noContracts))
            throw new InvalidOperationException("Faction contract backup changed.");
        File.WriteAllBytes(seed,Unwrap(File.ReadAllBytes(path)).SqliteBytes);
        var polarPath = Path.Combine(root,"polar.db");
        File.Copy(path, polarPath);
        for (var pass = 0; pass < 3; pass++)
        {
            UnlockMainQuest(polarPath, Path.Combine(root,$"polar-{pass}.bak"), adapter, catalog, "blood_and_ice_complete");
            var fixture = Path.Combine(root,$"polar-{pass}.sqlite");
            File.WriteAllBytes(fixture, Unwrap(File.ReadAllBytes(polarPath)).SqliteBytes);
            using (var db = OpenWritable(fixture))
            {
                var id = ReadIdentity(db);
                if (ScalarLong(db,"SELECT count(*) FROM building_progression_learned_building_sets WHERE character_id=$id;",("$id",id.CharacterId)) != 4 ||
                    ScalarLong(db,"SELECT count(*) FROM building_progression_new_buildable_pieces WHERE character_id=$id;",("$id",id.CharacterId)) != (pass == 0 ? 4 : pass == 1 ? 1 : 0))
                    throw new InvalidOperationException("Polar grant repair or notification preservation failed.");
                ExecuteNonQuery(db,"DELETE FROM building_progression_new_buildable_pieces;");
                if (pass == 0) ExecuteNonQuery(db,"DELETE FROM building_progression_learned_building_sets WHERE learned_building_set='IceRefinery_Patent';");
            }
            File.Delete(polarPath);
            WrapSqlite(fixture,polarPath);
        }
        using var check=OpenWritable(seed);var identity=ReadIdentity(check);
        if (ScalarLong(check, "SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag IN ('Completed.DA_CT_Fac_Atre_Rank03_Test','Completed.DA_CT_PolarCap_Funnel_ElaraWaterWars');", ("$id",identity.CharacterId)) != 2
            || ScalarLong(check, "SELECT COUNT(*) FROM player_tags WHERE tag IN ('Completed.DA_CT_Fac_Hark_Rank03_Test','Completed.DA_CT_Fac_Atre_Rank03_Betrayal_Test');") != 0)
            throw new InvalidOperationException("Faction contract scope verification failed.");
        if(ScalarLong(check,"SELECT COUNT(*) FROM journey_story_node WHERE character_id=$id AND story_node_id IN ('DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides','DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides.Child') AND json(complete_condition_state)='true' AND has_pending_reward=1;",("$id",identity.CharacterId))!=2
            || ScalarLong(check,"SELECT COUNT(*) FROM journey_story_node WHERE character_id=$id AND story_node_id IN ('DA_FQ_ClimbTheRanks.Rank20_Mission_Harkonnen','DA_FQ_ClimbTheRanks.BetrayTheAtreides') AND json(complete_condition_state)='false';",("$id",identity.CharacterId))!=2)
            throw new InvalidOperationException("Faction completion changed the wrong faction or pending rewards.");
        if(ScalarLong(check,"SELECT COUNT(*) FROM journey_story_node WHERE character_id=$id AND story_node_id IN ('DA_MQ_AssassinsHandbook','DA_MQ_AssassinsHandbook.Child','DA_MQ_TheGreatConvention','DA_MQ_TheGreatConvention.Child') AND json(complete_condition_state)='true' AND has_pending_reward=1;",("$id",identity.CharacterId))!=4
            || ScalarLong(check,"SELECT COUNT(*) FROM journey_story_node WHERE character_id=$id AND story_node_id='DA_MQ_TheGreatConventionOther.Child' AND json(complete_condition_state)='false';",("$id",identity.CharacterId))!=1
            || ScalarLong(check,"SELECT COUNT(*) FROM items WHERE id=998001;")!=0 || ScalarLong(check,"SELECT COUNT(*) FROM items WHERE id=998002;")!=1
            || ScalarLong(check,"SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag LIKE 'Completed.DA_CT_Halloween_%';",("$id",identity.CharacterId))!=9
            || ScalarLong(check,"SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag='Event.Active';",("$id",identity.CharacterId))!=0
            || ScalarLong(check,"SELECT COUNT(*) FROM player_tags WHERE character_id=$id AND tag='Unrelated.Kept';",("$id",identity.CharacterId))!=1
            || ReadActorProperties(check,identity.PawnId)["ContractsCoordinatorComponent"]?["m_TrackedContractItemUid"]?.GetValue<string>()!="!!itm#0")
            throw new InvalidOperationException("Completion plans failed scope/reward/contract preservation.");
    }
}
