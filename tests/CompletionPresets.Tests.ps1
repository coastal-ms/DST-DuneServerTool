BeforeAll {
 . "$PSScriptRoot/_TestHelpers.ps1"
 Import-DstLib 'Gameplay.ps1'
 Import-DstLib 'GameplayPlayers.ps1'
 Import-DstLib 'PlayersRead.ps1'
 Import-DstLib 'PlayersWrites.ps1'
 $script:completionPresets=Get-Content (Join-Path (Get-DstRepoRoot) 'app/data/dune-progression-presets.json') -Raw -Encoding UTF8 | ConvertFrom-Json
}
Describe 'Consolidated story completion' {
 BeforeEach {
  Mock Get-DuneProgressionPresetCatalog { $script:completionPresets }
  Mock Invoke-DunePlayerCompleteJourneyNode { @{ok=$true;recipes=0} }
  Mock Invoke-DunePlayerCompleteContracts { @{ok=$true} }
  Mock Invoke-DunePlayerMarkNpeCompleted { throw 'Unexpected tutorial write' }
 }
 It 'routes journal repair alone on <backend> without replaying any progression' -ForEach @(
  @{backend='Kubernetes';target='';action='clear-journal';undo=$false},
  @{backend='Ubuntu';target='sh-0123456789abcdef-abcdef';action='restore-journal';undo=$true}
 ) {
  Mock Invoke-DuneWarProfiteerJournal { @{ok=$true} }
  $r=Invoke-DunePlayerApplyProgressionPreset -World $target -Ip fixture -AccountId 42 -PresetId faction_atreides_complete -IncludeContracts -WarProfiteer $action
  $r.ok | Should -BeTrue
  (Invoke-DunePlayerApplyProgressionPreset -AccountId 42 -PresetId faction_harkonnen_complete -IncludeContracts -WarProfiteer $action).ok | Should -BeFalse
  (Invoke-DunePlayerApplyProgressionPreset -AccountId 42 -PresetId faction_atreides_complete -WarProfiteer $action).ok | Should -BeFalse
  Should -Invoke Invoke-DuneWarProfiteerJournal -Times 1 -Exactly -ParameterFilter { $World -eq $target -and $AccountId -eq 42 -and [bool]$Restore -eq $undo }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 0
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0
 }
 It 'passes each Moving Base objective explicitly to the Taxation tutorial completion' {
  $r = Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId taxation_intro
  $r.ok | Should -BeTrue
  $r.total | Should -Be 6
  foreach ($node in @('DA_SQ_Taxation', 'DA_SQ_Taxation.MovingBase', 'DA_SQ_Taxation.MovingBase.CopyDevice',
    'DA_SQ_Taxation.MovingBase.CopyDevice.CopyYourBase', 'DA_SQ_Taxation.MovingBase.CopyDevice.FabricateCopyDevice',
    'DA_SQ_Taxation.MovingBase.CopyDevice.ResearchCopyDevice')) {
   Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {
    $NodeId -ceq $node -and $AccountId -eq 42
   }
  }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 0
 }
 It 'completes exactly both agreed Act 2 stories' {
  $r=Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId act2_complete
  $r.ok | Should -BeTrue; $r.total | Should -Be 2
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {$NodeId -eq 'DA_MQ_AssassinsHandbook'}
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {$NodeId -eq 'DA_MQ_TheGreatConvention'}
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 2 -Exactly
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 0
 }
 It 'includes Part III and Dangerous Allies as a separate Act 4 completion' {
  $r=Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId act4_complete
  $r.ok | Should -BeTrue
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {$NodeId -eq 'DA_MQ_TheGreatConventionPt3'}
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $ContractIds.Count -eq 1 -and $ContractIds[0] -eq 'DA_CT_Chapter3_DeliverSpiceToElara'
  }
  $tags=Get-Content (Join-Path (Get-DstRepoRoot) 'app/data/dune-tags.json') -Raw | ConvertFrom-Json
  $tags.journey_node_tags.DA_MQ_TheGreatConventionPt3 | Should -Contain 'Journey.Chapter4.Progression.Completed'
 }
 It 'completes Honorable Death without the other faction or defection branches' {
  $r=Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId faction_atreides_complete
  $r.ok | Should -BeTrue
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {$NodeId -eq 'DA_FQ_ClimbTheRanks.Rank20_Mission_Atreides'}
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0 -ParameterFilter {$NodeId -match 'Harkonnen|Treachery|Betray'}
 }
 It 'completes The Janus Deception for the selected faction on NextGen' -ForEach @(
  @{faction='atreides';house='Atreides';other='Harkonnen'},
  @{faction='harkonnen';house='Harkonnen';other='Atreides'}
 ) {
  $presetId = "faction_${faction}_complete"
  $worldId = 'sh-0123456789abcdef-abcdef'
  $r = Invoke-DunePlayerApplyProgressionPreset -World $worldId -AccountId 42 -PresetId $presetId
  $r.ok | Should -BeTrue
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {
   $World -eq $worldId -and $NodeId -ceq "DA_FQ_ClimbTheRanks.Rank10_PolarCap_$house"
  }
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0 -Exactly -ParameterFilter {
   $NodeId -like "*$other*" -or $NodeId -like '*Betray*'
  }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 0 -Exactly
  $solo = (Get-Content (Join-Path (Get-DstRepoRoot) 'app/data/dune-tags.json') -Raw -Encoding UTF8 | ConvertFrom-Json).completion_plans.$presetId
  ($solo -join ',') | Should -Be (($script:completionPresets | Where-Object id -eq $presetId).nodes -join ',')
 }
 It 'includes the chosen House contracts and preserves standing for NextGen faction completion' -ForEach @(
  @{house='atreides';shortHouse='Atre';contract='DA_CT_Fac_Atre_Rank20';fortress=@('DA_CT_Survival1_Deserters1_01','DA_CT_Survival1_SandFlies2_01','DA_CT_Survival1_Slavers2_01');other='DA_CT_Survival1_Deserters2_01'},
  @{house='harkonnen';shortHouse='Hark';contract='DA_CT_Fac_Hark_Rank20';fortress=@('DA_CT_Survival1_Deserters2_01','DA_CT_Survival1_SandFlies2A_01','DA_CT_Survival1_Kirab2_01');other='DA_CT_Survival1_Deserters1_01'}
 ) {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@()} }
  $r = Invoke-DunePlayerApplyProgressionPreset -World 'sh-0123456789abcdef-abcdef' -AccountId 42 -PresetId "faction_${house}_complete" -IncludeContracts
  $r.ok | Should -BeTrue -Because $r.error
  if ($shortHouse -eq 'Atre') {
   $r.message | Should -Match 'War Profiteer is still open'
   $r.message | Should -Not -Match 'Completed \d+/\d+ contract'
  } else { $r.message | Should -Match 'Completed \d+/\d+ contract' }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $PreserveFactionStanding -and $ContractIds -contains $contract -and $ContractIds -notcontains $other -and
    $ContractIds -contains 'DA_CT_PolarCap_Funnel_ElaraWaterWars' -and
    @($fortress | Where-Object { $ContractIds -notcontains $_ }).Count -eq 0 -and
    @($ContractIds | Where-Object { $_ -match 'Betrayal|Ambrose_P[12]' -or ($_ -like 'DA_CT_Fac_*' -and $_ -notlike "DA_CT_Fac_${shortHouse}_*") }).Count -eq 0
  }
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0 -ParameterFilter { -not $PreserveFactionStanding }
 }
 It 'resolves the Funcom completion flag for Well trained Hands' {
  $r = Resolve-DuneContractTagsForId -ContractId 'PolarCap_Funnel_ElaraWaterWars'
  $r.ok | Should -BeTrue -Because $r.error
  $r.name | Should -BeExactly 'DA_CT_PolarCap_Funnel_ElaraWaterWars'
  $r.tags | Should -Contain 'Contract.Tracking.Completed.DA_CT_PolarCap_Funnel_ElaraWaterWars'
 }
 It 'includes Well trained Hands through the Kubernetes path and reads the selected host for Atreides' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@()} }
  $r = Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId faction_atreides_complete -IncludeContracts
  $r.ok | Should -BeTrue -Because $r.error
  Should -Invoke Invoke-DuneProgressionQuery -Times 1 -Exactly -ParameterFilter {
   $Ip -eq 'fixture' -and -not $World -and $ReadOnly -and $Sql -match 'Ambrose'
  }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $Ip -eq 'fixture' -and -not $World -and $PreserveFactionStanding -and
    $ContractIds -contains 'DA_CT_PolarCap_Funnel_ElaraWaterWars' -and
    $ContractIds -contains 'DA_CT_Fac_Atre_Rank20' -and $ContractIds -notcontains 'DA_CT_Fac_Hark_Rank20'
  }
 }
 It 'preserves rank and allegiance tags while applying contract completion tags' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true} }
  $tags = @('Faction.Atreides.Tier2','Contract.Tracking.Completed.Fac_Atre_Rank01_04_TestLoyalty')
  $remove = @('Faction.Atreides.Aligned','Contract.Tracking.SomePreviousStep')
  $r = Invoke-DuneApplyTagsWithTierBump -World 'sh-0123456789abcdef-abcdef' -AccountId 42 -PreserveFactionStanding -Tags $tags -RemoveTags $remove
  $r.ok | Should -BeTrue
  Should -Invoke Invoke-DuneProgressionQuery -Times 1 -Exactly -ParameterFilter {
   $Sql -match 'Completed\.Fac_Atre_Rank01_04_TestLoyalty' -and
     $Sql -match 'SomePreviousStep' -and $Sql -notmatch 'Faction\.Atreides'
  }
  Should -Invoke Invoke-DuneProgressionQuery -Times 0 -ParameterFilter { $Sql -match 'reputation' }
 }
 It 'finishes the requested War Profiteer ending on <backend>' -ForEach @(
  @{backend='Kubernetes';world='';choice='no-poison';chosen='08_Ambrose_P2_DidNotUsePoison'},
  @{backend='Ubuntu';world='sh-0123456789abcdef-abcdef';choice='poison';chosen='09_Ambrose_P2_UsedPoison'}
 ) {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@()} }
  $r = Invoke-DunePlayerApplyProgressionPreset -World $world -Ip fixture -AccountId 42 -PresetId faction_atreides_complete -IncludeContracts -WarProfiteer $choice
  $r.ok | Should -BeTrue -Because $r.error
  $r.message | Should -Not -Match 'still open'
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $PreserveFactionStanding -and $ContractIds -contains "DA_CT_Fac_Atre_Rank03_$chosen" -and
    @($ContractIds -match 'Ambrose_P2').Count -eq 1 -and $ContractIds -notcontains 'DA_CT_Fac_Atre_Rank03_07_Ambrose_P1'
  }
  Should -Invoke Invoke-DuneProgressionQuery -Times 1 -Exactly -ParameterFilter {
   $ReadOnly -and $Sql -match 'player_tags' -and $Sql -match 'DialogueFlags.Factions.UsedPoison' -and $Sql -match 'inventory_type=29'
  }
 }
 It 'rejects conflicting choices before any journey or contract write' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=,@('DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison')} }
  foreach ($choice in 'no-poison','invalid') {
   $r = Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId faction_atreides_complete -IncludeContracts -WarProfiteer $choice
   $r.ok | Should -BeFalse
  }
  (Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId faction_harkonnen_complete -IncludeContracts -WarProfiteer poison).ok | Should -BeFalse
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 0
 }
 It 'completes the accepted Ambrose branch without selecting the other outcome' {
  Mock Invoke-DuneProgressionQuery {
   @{ok=$true;columns=@('contract_id');rows=,@('DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison')}
  }
  $r = Invoke-DunePlayerApplyProgressionPreset -World 'sh-0123456789abcdef-abcdef' -AccountId 42 -PresetId faction_atreides_complete -IncludeContracts
  $r.ok | Should -BeTrue -Because $r.error
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $ContractIds -contains 'DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison' -and
    $ContractIds -notcontains 'DA_CT_Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison'
  }
 }
 It 'completes Lost Harvest with all three Hix contracts and the remaining authored story contracts' {
  $world = 'sh-0123456789abcdef-abcdef'
  $r = Invoke-DunePlayerApplyProgressionPreset -World $world -AccountId 42 -PresetId lost_harvest_complete
  $r.ok | Should -BeTrue
  $r.total | Should -Be 13
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 1 -Exactly -ParameterFilter {
   $NodeId -eq 'DA_DLC_LostHarvest' -and $World -eq 'sh-0123456789abcdef-abcdef'
  }
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $World -eq 'sh-0123456789abcdef-abcdef' -and $ContractIds.Count -eq 12 -and
    $ContractIds -contains 'DA_CT_MTX_Ch1_Journey1_MedSupplies' -and
    $ContractIds -contains 'DA_CT_MTX_Ch1_Journey1_GunsAmmo' -and
    $ContractIds -contains 'DA_CT_MTX_Ch1_Journey1_KirabHunt' -and
    $ContractIds -contains 'DA_CT_DLC_B1C2_Journey4_EcolabA' -and
    $ContractIds -contains 'DA_CT_DLC_B1C2_Journey4_EcolabB' -and
    $ContractIds -notcontains 'DA_CT_MTX_Ch1_Journey1_CommsRepair3' -and
    @($ContractIds | Where-Object { $_ -notlike 'DA_CT_MTX_Ch1_*' -and $_ -notlike 'DA_CT_DLC_B1C2_Journey4_Ecolab*' }).Count -eq 0
  }
 }
 It 'completes the nine Scourge story contracts through Patient Zero without fake journey nodes' {
  $r=Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId scourge_complete
  $r.ok | Should -BeTrue; $r.total | Should -Be 9
  Should -Invoke Invoke-DunePlayerCompleteJourneyNode -Times 0
  Should -Invoke Invoke-DunePlayerCompleteContracts -Times 1 -Exactly -ParameterFilter {
   $ContractIds.Count -eq 9 -and $ContractIds -contains 'DA_CT_Halloween_Week3_02' -and @($ContractIds | Where-Object {$_ -like '*_Day*' -or $_ -eq 'DA_CT_Halloween_Week3_03'}).Count -eq 0
  }
 }
 It 'reports a failed event operation instead of claiming completion' {
  Mock Invoke-DunePlayerCompleteContracts { @{ok=$false;error='fixture failure'} }
  $r=Invoke-DunePlayerApplyProgressionPreset -Ip fixture -AccountId 42 -PresetId scourge_complete
  $r.ok | Should -BeFalse; $r.completed | Should -Be 0; $r.error | Should -Match 'fixture failure'
 }
}

Describe 'Story preset catalog encoding' {
 It 'resolves every bundled story contract to completion flags or removal flags' {
  foreach ($preset in $script:completionPresets) {
   foreach ($id in $preset.contracts) {
    $resolution = Resolve-DuneContractTagsForId -ContractId $id -AllowRemovalOnly
    $resolution.ok | Should -BeTrue -Because "$($preset.id) includes $id"
   }
  }
 }
 It 'preserves UTF-8 story names and descriptions through the actual API catalog loader' {
  $payload = & {
   . (Join-Path (Get-DstRepoRoot) 'app/server/lib/PlayersRead.ps1')
   Get-DuneProgressionPresetsCatalog
  }
  $payload.ok | Should -BeTrue
  $act4 = $payload.presets | Where-Object id -eq 'act4_complete'
  $act4.name | Should -Be ("Complete Act 4 " + [char]0x2014 + " The Great Convention, Part III")
  $act2 = $payload.presets | Where-Object id -eq 'act2_complete'
  $act2.description | Should -Be ("Complete Assassin" + [char]0x2019 + "s Handbook and The Great Convention. Takes effect on next login.")
 }
}

Describe 'Individual War Profiteer completion' {
 BeforeEach {
  Mock Invoke-DuneApplyTagsWithTierBump { @{ok=$true;extra=''} }
  Mock Invoke-DuneDismissActiveContracts { @{ok=$true;extra=''} }
  Mock Invoke-DuneClearDanglingTrackedContract { @{ok=$true;cleared=0} }
  $plain = 'Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison'
  $poison = 'DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison'
 }
 It 'clears both stages for one explicit ending, including short IDs' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@()} }
  $r = Invoke-DunePlayerCompleteContracts -AccountId 42 -Ip fixture -ContractIds @($plain)
  $r.ok | Should -BeTrue -Because $r.error
  Should -Invoke Invoke-DuneApplyTagsWithTierBump -Times 1 -Exactly -ParameterFilter {
   $RemoveTags -contains 'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1' -and
   $Tags -notcontains 'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1' -and
   $Tags -contains "Contract.Tracking.Completed.$plain" -and
   $Tags -contains 'DialogueFlags.Factions.DidNotUsePoison' -and
   $Tags -contains 'DialogueFlags.Factions.DidNotUsePoisonComplete' -and
   $Tags -contains 'DialogueFlags.Factions.MetAmbroseLucifera' -and
   $Tags -contains 'DialogueFlags.Factions.GaveContractToKillAmbroseLucifera' -and
   $Tags -contains 'Contract.Tracking.FactionStory.SentToMeetAndreaGanan' -and
   $Tags -notcontains 'DialogueFlags.Factions.UsedPoison' -and
   $Tags -notcontains 'Contract.Tracking.FactionStory.HideAmbroseLucifera'
  }
  Should -Invoke Invoke-DuneDismissActiveContracts -Times 1 -Exactly -ParameterFilter {
   $ShortNames -contains $plain -and $ShortNames -contains 'Fac_Atre_Rank03_07_Ambrose_P1' -and $ShortNames.Count -eq 2
  }
 }
 It 'reconciles an older completion with both the placeholder and the selected ending' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=,@('DA_CT_Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison')} }
  $start = 'DA_CT_Fac_Atre_Rank03_07_Ambrose_P1'
  (Invoke-DunePlayerCompleteContracts -AccountId 42 -Ip fixture -ContractIds @($start,$plain)).ok | Should -BeTrue
  (Invoke-DunePlayerCompleteContracts -AccountId 42 -Ip fixture -ContractIds @($start)).ok | Should -BeFalse
  Should -Invoke Invoke-DuneApplyTagsWithTierBump -Times 1 -Exactly -ParameterFilter {
   $Tags -contains 'DialogueFlags.Factions.DidNotUsePoisonComplete' -and
   $Tags -notcontains 'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1' -and
   $RemoveTags -contains 'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1'
  }
 }
 It 'keeps the poison outcome distinct and removes the opening marker' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@()} }
  (Invoke-DunePlayerCompleteContracts -AccountId 42 -World 'fixture' -ContractIds @($poison)).ok | Should -BeTrue
  Should -Invoke Invoke-DuneApplyTagsWithTierBump -Times 1 -Exactly -ParameterFilter {
   $Tags -contains 'DialogueFlags.Factions.UsedPoison' -and
   $Tags -notcontains 'DialogueFlags.Factions.DidNotUsePoison' -and
   $Tags -notcontains 'DialogueFlags.Factions.DidNotUsePoisonComplete' -and
   $RemoveTags -contains 'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1'
  }
 }
 It 'stops both selections, a reversal and conflicting stored outcomes before changes' {
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=,@('DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison')} }
  (Invoke-DunePlayerCompleteContracts -Ip fixture -AccountId 42 -ContractIds @($plain,$poison)).ok | Should -BeFalse
  (Invoke-DunePlayerCompleteContracts -Ip fixture -AccountId 42 -ContractIds @($plain)).ok | Should -BeFalse
  Mock Invoke-DuneProgressionQuery { @{ok=$true;columns=@('contract_id');rows=@(@('DA_CT_Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison'),@('DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison'))} }
  (Invoke-DunePlayerCompleteContracts -Ip fixture -AccountId 42 -ContractIds @($poison)).ok | Should -BeFalse
  Should -Invoke Invoke-DuneApplyTagsWithTierBump -Times 0
  Should -Invoke Invoke-DuneDismissActiveContracts -Times 0
 }
}
