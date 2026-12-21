# Tests the offline specialization-LEVEL set (the editable Level field on
# Players -> Specs): Invoke-DunePlayerSetSpecLevel in lib/GameplayPlayers.ps1.
#
# Behavior: write an ABSOLUTE level for one track (the admin types the exact level
# they want), clamped 0..100, routing through dune.set_specialization_xp_and_level
# (writes BOTH xp_amount and level). The game treats `level` as authoritative on
# login - it keeps the level and recomputes xp_amount from it on its own non-linear
# curve - so we write the target level plus an xp_amount placeholder (quadratic
# best-fit of observed curve points) for a sensible pre-login readout. The value
# reflects in-game after a full re-login. There is no read-before-write: the UI
# already shows the current value, so the set is a single authoritative proc call.

BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')

    $script:lastWriteSql  = $null
    $script:lastSelectSql = $null
    $script:writeCount    = 0
    $script:playerOffline = $true
    $script:unknownReward = $false

    function global:Invoke-DuneSqlQuery {
        param([string] $Ip, [string] $Sql, [bool] $ReadOnly, [int] $MaxRows, [int] $TimeoutSec)
        if ($ReadOnly) {
            $script:lastSelectSql = $Sql
            $rows = @(
                @{id=1; name='Combat_CombatKeystone_SkillPoint1'}
                @{id=2; name='Combat_CombatKeystone_SkillPoint63'}
                @{id=3; name='Crafting_CraftingKeystone_CraftingJackpot20'}
                @{id=4; name='Combat_CombatKeystone_SlowResistance50'}
                @{id=209; name='Exploration_ExplorationKeystone_WormThreatReduction98'}
                @{id=217; name='Crafting_CraftingKeystone_FragmentUpgrade52'}
                @{id=175; name='Sabotage_SabotageKeystone_ExtraLootOnCorpses40'}
            )
            if ($script:unknownReward) { $rows += @{id=236; name='Combat_Unknown'} }
            return @{ ok = $true; maps = $rows }
        }
        $script:lastWriteSql = $Sql
        $script:writeCount   = $script:writeCount + 1
        return @{ ok = $true; maps = @(); message = 'SELECT 1' }
    }
    function global:ConvertTo-DuneRowMaps {
        param($Result)
        if ($Result -and $Result.maps) { return $Result.maps }
        return @()
    }
    function global:ConvertTo-DuneInt {
        param($Value)
        if ($null -eq $Value) { return 0 }
        return [int]$Value
    }
    function global:Get-DuneKeystoneCatalog {
        return @{
            'Combat_CombatKeystone_SkillPoint1' = @{ track = 'Combat'; level = 1; name = 'DA_CombatKeystone_SkillPoint_Major'; cost = 2 }
            'Combat_CombatKeystone_SkillPoint63' = @{ track = 'Combat'; level = 63; name = 'DA_CombatKeystone_SkillPoint'; cost = 20 }
            'Crafting_CraftingKeystone_CraftingJackpot20' = @{ track = 'Crafting'; level = 20; name = 'Crafting'; cost = 5 }
            'Combat_CombatKeystone_SlowResistance50' = @{ track = 'Combat'; level = 50; name = 'Combat fifty'; cost = 15 }
            'Exploration_ExplorationKeystone_WormThreatReduction98' = @{ track = 'Exploration'; level = 98; name = 'DA_ExplorationKeystone_WormThreatReduction' }
            'Crafting_CraftingKeystone_FragmentUpgrade52' = @{ track = 'Crafting'; level = 52; name = 'DA_CraftingKeystone_FragmentUpgrade_Major'; cost = 20; recipes = @(@{ id = 'T6SchematicFragmentQL2_Recipe'; quality = 0; uses = 0 }) }
            'Sabotage_SabotageKeystone_ExtraLootOnCorpses40' = @{ track = 'Sabotage'; level = 40; name = 'DA_SabotageKeystone_ExtraLootOnCorpses2_Major'; cost = 15; player_tags = @('Character.Keystone.Sabotage.BonusLootEnemies') }
        }
    }
    function global:Test-DunePlayerOfflineByController {
        if ($script:playerOffline) { return @{ ok = $true; reason = $null } }
        return @{ ok = $false; reason = 'player is online' }
    }

    Import-DstLib 'GameplayPlayers.ps1'
}

AfterAll {
    Remove-Item function:global:Invoke-DuneSqlQuery   -ErrorAction SilentlyContinue
    Remove-Item function:global:ConvertTo-DuneRowMaps -ErrorAction SilentlyContinue
    Remove-Item function:global:ConvertTo-DuneInt     -ErrorAction SilentlyContinue
    Remove-Item function:global:Get-DuneKeystoneCatalog -ErrorAction SilentlyContinue
    Remove-Item function:global:Test-DunePlayerOfflineByController -ErrorAction SilentlyContinue
}

Describe 'Invoke-DunePlayerApplySpecLevel (apply specialization rewards)' -Tag 'Players' {
    It 'Max grants rewards and their effects, not just track XP' {
        $result = Invoke-DunePlayerGrantMaxSpec -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Sabotage'
        $result.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match '100::real'
        $script:lastWriteSql | Should -Match 'ARRAY\[175\]::smallint\[\]'
        $script:lastWriteSql | Should -Match 'INSERT INTO dune.player_tags'
    }

    It 'loads all three verified loot effects from the shipped catalog' {
        $catalog = Get-Content (Join-Path $PSScriptRoot '../app/data/dune-keystones.json') -Raw | ConvertFrom-Json
        @($catalog.'Exploration_ExplorationKeystone_CrashedShipBonusLoot10'.player_tags) | Should -Contain 'Character.Keystone.Exploration.BonusShipLoot'
        @($catalog.'Exploration_ExplorationKeystone_LootPoolAlterations40'.player_tags) | Should -Contain 'Character.Keystone.Exploration.BonusLoot'
        @($catalog.'Sabotage_SabotageKeystone_ExtraLootOnCorpses40'.player_tags) | Should -Contain 'Character.Keystone.Sabotage.BonusLootEnemies'
    }

    It 'clears only catalogued specialization effects when all rewards are reset' {
        $result = Invoke-DunePlayerResetAllKeystones -Ip '1.2.3.4' -ControllerId 555
        $result.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match 'DELETE FROM dune.player_tags tags'
        $script:lastWriteSql | Should -Match 'tags.character_id = ps.id'
        $script:lastWriteSql | Should -Match 'tags.tag = effect.tag'
        $script:lastWriteSql | Should -Not -Match 'LIKE'
        $script:lastWriteSql | Should -Match '^BEGIN;'
        $script:lastWriteSql | Should -Match 'COMMIT;$'
    }

    It 'grants IDs from the target map, including Without Rhythm, and applies the right recipe' {
        $r = Invoke-DunePlayerGrantAllKeystones -Ip '1.2.3.4' -ControllerId 555
        $r.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match 'ARRAY\[1,2,3,4,175,209,217\]'
        $script:lastWriteSql | Should -Match "\(217, '.*T6SchematicFragmentQL2_Recipe"
        $script:lastWriteSql | Should -Not -Match 'generate_series'
        $script:lastWriteSql | Should -Match 'ON CONFLICT DO NOTHING'
    }

    It 'rejects an unknown reward map entry before changing the character' {
        $script:unknownReward = $true
        try {
            $r = Invoke-DunePlayerGrantAllKeystones -Ip '1.2.3.4' -ControllerId 555
            $r.ok | Should -BeFalse
            $r.error | Should -Match 'Combat_Unknown'
            $script:writeCount | Should -Be 0
        } finally { $script:unknownReward = $false }
    }

    It 'rejects granting all rewards while the player is online without writing character state' {
        $script:playerOffline = $false
        $result = Invoke-DunePlayerGrantAllKeystones -Ip '1.2.3.4' -ControllerId 555
        $result.ok | Should -BeFalse
        $script:writeCount | Should -Be 0
    }

    It 'repairs effects from existing purchased rewards using the character rather than controller as tag owner' {
        $result = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Sabotage' -Level 100
        $result.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match 'INSERT INTO dune.player_tags\(character_id, tag\)'
        $script:lastWriteSql | Should -Match 'SELECT ps.id, effect.tag'
        $script:lastWriteSql | Should -Match 'claim.player_id = ps.player_controller_id'
        $script:lastWriteSql | Should -Match "175, 'Character.Keystone.Sabotage.BonusLootEnemies'"
        $script:lastWriteSql | Should -Match 'ON CONFLICT DO NOTHING'
        $script:lastWriteSql | Should -Not -Match 'DELETE FROM dune.player_tags'
    }

    BeforeEach {
        $script:lastWriteSql  = $null
        $script:lastSelectSql = $null
        $script:writeCount    = 0
        $script:playerOffline = $true
    }

    It 'sets the selected level and grants only rewards in that track through that level' {
        $r = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 62
        $r.ok | Should -BeTrue
        $r.rewards_applied | Should -Be 2
        $script:lastWriteSql | Should -Match 'set_specialization_xp_and_level'
        $script:lastWriteSql | Should -Match '62::real'
        $script:lastWriteSql | Should -Match 'ARRAY\[1,4\]::smallint\[\]'
        $script:lastWriteSql | Should -Not -Match 'FROM unnest\(ARRAY\[[^\]]*2'
        $script:lastWriteSql | Should -Not -Match 'FROM unnest\(ARRAY\[[^\]]*3'
    }

    It 'maps standard, major, and super skill-point rewards' {
        (Get-DuneSpecSkillPointBonus -RewardName 'DA_CombatKeystone_SkillPoint') | Should -Be 1
        (Get-DuneSpecSkillPointBonus -RewardName 'DA_CombatKeystone_SkillPoint_Major') | Should -Be 3
        (Get-DuneSpecSkillPointBonus -RewardName 'DA_CombatKeystone_SkillPoint_Super') | Should -Be 5
        (Get-DuneSpecSkillPointBonus -RewardName 'DA_CombatKeystone_MaxHealth') | Should -Be 0
    }

    It 'matches the shipped Combat track total of 54 skill points' {
        $path = Join-Path (Get-DstRepoRoot) 'app\data\dune-keystones.json'
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $total = 0
        foreach ($entry in $json.PSObject.Properties.Value) {
            if ($entry.track -eq 'Combat') {
                $total += Get-DuneSpecSkillPointBonus -RewardName ([string]$entry.name)
            }
        }

        $total | Should -Be 54
    }

    It 'reconciles specialization skill-point rewards into the real character fields' {
        $null = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 62

        $script:lastWriteSql | Should -Match 'WHEN 1 THEN 3'
        $script:lastWriteSql | Should -Match 'WHEN 2 THEN 1'
        $script:lastWriteSql | Should -Match 'KeystoneBonusSkillPoints'
        $script:lastWriteSql | Should -Match 'TotalSkillPoints'
        $script:lastWriteSql | Should -Not -Match 'TotalSkillPointsEarned'
        $script:lastWriteSql | Should -Match 'UnspentSkillPoints'
        $script:lastWriteSql | Should -Match 'expected\.amount > target\.current_bonus'
    }

    It 'preserves unspent points when prior live edits created an overallocated state' {
        $null = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 62

        $script:lastWriteSql | Should -Match 'target\.module_spent \+ target\.current_unspent > target\.current_total'
        $script:lastWriteSql | Should -Match 'THEN target\.current_unspent'
        $script:lastWriteSql | Should -Match 'ELSE target\.current_unspent \+ expected\.amount - target\.current_bonus'
    }

    It 'preserves existing and above-level rewards' {
        $null = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 62
        $script:lastWriteSql | Should -Match 'ON CONFLICT DO NOTHING'
        $script:lastWriteSql | Should -Not -Match '\bDELETE\b'
    }

    It 'sets level zero without attempting an empty reward insert' {
        $r = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 0
        $r.ok | Should -BeTrue
        $r.rewards_applied | Should -Be 0
        $script:lastWriteSql | Should -Match '0::real'
        $script:lastWriteSql | Should -Not -Match 'INSERT INTO dune\.purchased_specialization_keystones'
    }

    It 'rejects Apply level while the player is online' {
        $script:playerOffline = $false

        $r = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 2

        $r.ok | Should -BeFalse
        $r.error | Should -Be 'player is online'
        $script:writeCount | Should -Be 0
    }

    It 'grants Pattern Upgrading and reconciles recipes without replacing existing recipes' {
        $r = Invoke-DunePlayerApplySpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Crafting' -Level 100

        $r.ok | Should -BeTrue
        $r.rewards_applied | Should -Be 2
        $r.pattern_upgrading_manual_purchase | Should -BeFalse
        $script:lastWriteSql | Should -Match 'ARRAY\[3,217\]::smallint\[\]'
        $script:lastWriteSql | Should -Match 'T6SchematicFragmentQL2_Recipe'
        $script:lastWriteSql | Should -Match 'WHERE NOT EXISTS'
        $script:lastWriteSql | Should -Match 'missing.recipes'
        $script:lastWriteSql | Should -Match 'm_QualityLevel'
    }
}

Describe 'Invoke-DunePlayerPreparePatternUpgrading' -Tag 'Players' {
    BeforeEach {
        $script:lastWriteSql = $null
        $script:writeCount = 0
        $script:playerOffline = $true
    }

    It 'deletes only Pattern Upgrading for the selected controller' {
        $r = Invoke-DunePlayerPreparePatternUpgrading -Ip '1.2.3.4' -ControllerId 555

        $r.ok | Should -BeTrue
        $r.keystone_id | Should -Be 217
        $r.message | Should -Match 'repurchase'
        $script:lastWriteSql | Should -Match 'DELETE FROM dune\.purchased_specialization_keystones'
        $script:lastWriteSql | Should -Match 'player_id = 555::bigint'
        $script:lastWriteSql | Should -Match 'keystone_id = 217::smallint'
        $script:lastWriteSql | Should -Not -Match 'DELETE FROM dune\.specialization_tracks'
    }

    It 'rejects the repair while the player is online' {
        $script:playerOffline = $false

        $r = Invoke-DunePlayerPreparePatternUpgrading -Ip '1.2.3.4' -ControllerId 555

        $r.ok | Should -BeFalse
        $r.error | Should -Be 'player is online'
        $script:writeCount | Should -Be 0
    }
}

Describe 'Invoke-DunePlayerSetSpecLevel (offline spec level set)' -Tag 'Players' {
    BeforeEach {
        $script:lastWriteSql  = $null
        $script:lastSelectSql = $null
        $script:writeCount    = 0
    }

    It 'routes through the stored proc and never does a raw level-only UPDATE' {
        $r = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 50
        $r.ok | Should -BeTrue

        $script:lastWriteSql | Should -Match 'dune\.set_specialization_xp_and_level'
        $script:lastWriteSql | Should -Not -Match 'UPDATE\s+dune\.specialization_tracks'
        # writes the typed level, on the right track + controller
        $script:lastWriteSql | Should -Match '50::real'
        $script:lastWriteSql | Should -Match "'Combat'::dune\.specializationtracktype"
        $script:lastWriteSql | Should -Match '555::bigint'
    }

    It 'writes the typed level verbatim (does not add to anything)' {
        $r = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Gathering' -Level 37
        $r.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match '37::real'
    }

    It 'does not read the track before writing (set is authoritative, single call)' {
        $null = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 777 -TrackType 'Combat' -Level 10
        $script:lastSelectSql | Should -BeNullOrEmpty
        $script:writeCount | Should -Be 1
    }

    It 'caps level at the maximum (100) and writes the max XP' {
        $r = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level 999
        $r.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match '100::real'
        $script:lastWriteSql | Should -Match '44182::integer'   # max xp anchor
    }

    It 'clamps a negative value to zero level and zero XP' {
        $r = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Combat' -Level -5
        $r.ok | Should -BeTrue
        $script:lastWriteSql | Should -Match '0::real'
        $script:lastWriteSql | Should -Match '0::integer'
    }

    It 'returns a message reporting the level that was set' {
        $r = Invoke-DunePlayerSetSpecLevel -Ip '1.2.3.4' -ControllerId 555 -TrackType 'Crafting' -Level 50
        $r.message | Should -Match 'level'
        $r.message | Should -Match '50'
    }
}
