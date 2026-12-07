BeforeAll {
    . "$PSScriptRoot\_TestHelpers.ps1"
    Import-DstLib 'Database.ps1'
    Import-DstLib 'Gameplay.ps1'
    Import-DstLib 'PlayersRead.ps1'
    Import-DstLib 'GameplayPlayers.ps1'
    Import-DstLib 'PlayersAdmin.ps1'
    Import-DstLib 'SoloMode.ps1'
    Import-DstLib 'SoloCosmetics.ps1'
    function global:Get-DuneVehicleHostScope { throw 'Mock required.' }
    function global:Invoke-DuneVerifiedSafetyBackup { throw 'Mock required.' }
}
AfterAll {
    Remove-Item function:global:Get-DuneVehicleHostScope -ErrorAction SilentlyContinue
    Remove-Item function:global:Invoke-DuneVerifiedSafetyBackup -ErrorAction SilentlyContinue
}
Describe 'Reviewed ordinary customizations' {
    It 'maps max augmentation grants only to gradeable augmentation schematics' {
        $recipes = @(Get-DuneReviewedCustomization MaxAugmentationSchematics).recipeEntries
        $recipes.Count | Should -Be 160
        $items = Get-Content (Join-Path (Get-DstRepoRoot) 'app/data/item-catalog.json') -Raw | ConvertFrom-Json -AsHashtable
        foreach ($recipe in $recipes) {
            $recipe.BaseRecipeId.Name | Should -Match '^T6_Augment_.*_Recipe$'
            $template = $recipe.BaseRecipeId.Name -replace '_Recipe$','_Schematic'
            $items.items[$template].gradeable | Should -BeTrue -Because $template
            $recipe.m_QualityLevel | Should -Be 5
            $recipe.m_NumberOfRecipeUses | Should -Be 1
            $recipe.m_bIsLimitedUseRecipe | Should -BeTrue
        }
    }
    It 'does not attach finite charge counts to repeatable recipe unlocks' {
        $recipes = (Get-DuneReviewedCustomization ObservedSchematicRecipes).recipeEntries
        $repeatable = @($recipes | Where-Object { -not $_.m_bIsLimitedUseRecipe })
        $repeatable.Count | Should -Be 263
        foreach ($recipe in $repeatable) {
            $recipe.m_NumberOfRecipeUses | Should -BeIn @(0,-1) -Because "$($recipe.BaseRecipeId.Name) is a repeatable unlock, not a bundle of charges"
        }
    }
    It 'grants one limited schematic use except the modules needed for a vehicle kit' {
        $recipes = (Get-DuneReviewedCustomization ObservedSchematicRecipes).recipeEntries
        $kits = Get-Content (Join-Path (Get-DstRepoRoot) 'app/data/vehicle-kits.json') -Raw | ConvertFrom-Json
        foreach ($recipe in $recipes) {
            if (-not $recipe.m_bIsLimitedUseRecipe) { continue }
            $name = [string]$recipe.BaseRecipeId.Name
            if ($name -match '^(OrnithopterLight|OrnithopterMedium|OrnithopterTransport|Sandcrawler)Locomotion_') {
                $vehicle = $kits.vehicles | Where-Object id -eq $Matches[1]
                $module = @($vehicle.qty.PSObject.Properties | Where-Object Name -match 'Locomotion')[0]
                $recipe.m_NumberOfRecipeUses | Should -Be $module.Value -Because "$name should craft one complete vehicle's locomotion modules"
            } else {
                $uses = @{
                    BuggyLocomotion_Unique_ArmoredFastBreaks_6_Recipe = 4
                    TreadwheelLocomotion_Unique_SpikedTreads_6_Recipe = 2
                    B1C4_ThermalNeutralizer_Recipe = 5
                }
                $expectedUses = if ($uses.ContainsKey($name)) { $uses[$name] } else { 1 }
                $recipe.m_NumberOfRecipeUses | Should -Be $expectedUses -Because "$name has a verified permit count"
            }
        }
    }
    It 'grants Blood and Ice recipes with verified Research keys and excludes placeholders' {
        $grant = Get-DuneReviewedCustomization ObservedSchematicRecipes
        $recipes = @{}
        foreach ($entry in $grant.recipeEntries) {
            $recipes[$entry.BaseRecipeId.Name] = $entry
        }
        foreach ($recipe in @('B1C4_Unique_Kindjal1_Recipe','B1C4_Unique_Dirk1_Recipe','B1C4_Unique_DualBlades2_Recipe','B1C6_Unique_Scattergun1_Recipe')) {
            $recipes[$recipe].m_QualityLevel | Should -Be 0
            $recipes[$recipe].m_NumberOfRecipeUses | Should -Be 1
            $grant.researchKeys | Should -Contain ('RCP_' + $recipe)
        }
        $recipes.Keys | Should -Not -Contain 'B1C6_Unique_Kindjal1_Recipe'
        $recipes['T6_Augment_Powerpack1_Recipe'].m_QualityLevel | Should -Be 1
        $recipes['BuggyLocomotion_Unique_ArmoredFastBreaks_6_Recipe'].m_NumberOfRecipeUses | Should -Be 4
        $recipes['OrnithopterLightWaterStorage_1_Recipe'].m_bIsLimitedUseRecipe | Should -BeFalse
    }
    It 'counts exact saved Solo swatches, gear appearances and recipe quality pairs' {
        Mock Add-DuneCosmeticCatalogOwnership {}
        $swatch = (Get-DuneReviewedCustomization ObservedCharacterSwatches).customizationIds[0]
        $gear = (Get-DuneReviewedCustomization ObservedGearAppearances).customizationIds[0]
        $recipe = (Get-DuneReviewedCustomization ObservedSchematicRecipes).recipeEntries[0]
        $inspection = @{cosmetics=@{available=$true;unlocked=@();pending=@();customizations=@($swatch,$gear);recipeKeys=@("$($recipe.BaseRecipeId.Name)|$($recipe.m_QualityLevel)")}}
        (Get-DuneSoloCosmeticOwnership $inspection).reviewedCounts.ObservedSchematicRecipes.remaining | Should -Be 878
        $inspection.cosmetics.researchKeys = @("RCP_$($recipe.BaseRecipeId.Name)")
        $ownership = Get-DuneSoloCosmeticOwnership $inspection
        $ownership.reviewedCounts.ObservedCharacterSwatches.remaining | Should -Be 310
        $ownership.reviewedCounts.ObservedGearAppearances.remaining | Should -Be 400
        $ownership.reviewedCounts.ObservedSchematicRecipes.remaining | Should -Be 877
    }
    It 'rejects malformed recipe mappings and a conflicting unlimited sentinel' {
        foreach ($kind in @('blank','string-quality','limited-sentinel','duplicate')) {
            $entry = [pscustomobject]@{BaseRecipeId=[pscustomobject]@{Name='FixtureRecipe'}; m_QualityLevel=0; m_NumberOfRecipeUses=-1; m_bIsLimitedUseRecipe=$false; m_Source='SchematicPickup'}
            switch ($kind) {
                'blank' { $entry.BaseRecipeId.Name='' }
                'string-quality' { $entry.m_QualityLevel='0' }
                'limited-sentinel' { $entry.m_bIsLimitedUseRecipe=$true }
            }
            $entries = if ($kind -eq 'duplicate') { @($entry,$entry) } else { @($entry) }
            { Get-DuneReviewedRecipeSql 1 2 3 $entries } | Should -Throw
        }
    }
    It 'accepts only exact evidence-backed IDs' {
        (Get-DuneReviewedCustomization StillSCharDyepackImota).label | Should -Be 'House Imota Garment Swatch'
        foreach ($id in @('stillschardyepackimota','MTX_StillSCharDyepackImota','MTX_Atre_Troopship_Relief_Placeable','Unknown')) {
            { Get-DuneReviewedCustomization $id } | Should -Throw
        }
    }
    It 'requires all identities and verifies offline state inside the transaction' {
        { Get-DuneReviewedCustomizationSql 0 2 3 StillSCharDyepackImota } | Should -Throw
        $sql = Get-DuneReviewedCustomizationSql 1 2 3 StillSCharDyepackImota
        $sql | Should -Match "online_status::text='Offline' FOR UPDATE"
        $sql | Should -Match 'player_pawn_id=1::bigint AND player_controller_id=2::bigint'
        $sql | Should -Match 'account_id=3::bigint'
        $sql | Should -Match 'IF NOT EXISTS'
        $sql | Should -Match 'Customization verification failed'
    }
    BeforeEach {
        Mock Get-DuneVehicleHostScope { @{key='fixture'} }
        Mock Test-DunePlayerOffline { @{ok=$true} }
        Mock Invoke-DuneVerifiedSafetyBackup { @{ok=$true;path='backup';database_scope='fixture'} }
        Mock Invoke-DuneSqlQuery { @{ok=$true;rows=@()} }
    }
    It 'does not back up or write an unknown selection' {
        { Invoke-DunePlayerReviewedCustomization fixture 1 2 3 Unknown } | Should -Throw
        Should -Invoke Invoke-DuneVerifiedSafetyBackup -Times 0
        Should -Invoke Invoke-DuneSqlQuery -Times 0
    }
    It 'attempts the offline grant without depending on a backup' {
        Mock Invoke-DuneVerifiedSafetyBackup { @{ok=$false;error='backup failed'} }
        (Invoke-DunePlayerReviewedCustomization fixture 1 2 3 StillSCharDyepackImota).ok | Should -BeFalse
        Should -Invoke Invoke-DuneVerifiedSafetyBackup -Times 0
        Should -Invoke Invoke-DuneSqlQuery -Times 1 -ParameterFilter { $Bulk -and $TimeoutSec -eq 120 }
    }
    It 'does not write when the selected database changes' {
        $script:scopeReads = 0
        Mock Get-DuneVehicleHostScope { $script:scopeReads++; @{key=$(if ($script:scopeReads -eq 1) {'fixture'} else {'other'})} }
        (Invoke-DunePlayerReviewedCustomization fixture 1 2 3 StillSCharDyepackImota).ok | Should -BeFalse
        Should -Invoke Invoke-DuneSqlQuery -Times 0
    }
    It 'does not create a backup while player is online or unknown' {
        Mock Test-DunePlayerOffline { @{ok=$false} }
        (Invoke-DunePlayerReviewedCustomization fixture 1 2 3 StillSCharDyepackImota).ok | Should -BeFalse
        Should -Invoke Invoke-DuneVerifiedSafetyBackup -Times 0
    }
    It 'confirms saved grants after a lost write response without replaying the write' {
        Mock Invoke-DuneSqlQuery { if ($ReadOnly) { @{ok=$true;kind='status'} } else { @{ok=$false;error='timeout'} } }
        Mock ConvertTo-DuneRowMaps { ,@(@{total='311';owned='311'}) }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedCharacterSwatches
        $result.ok | Should -BeTrue
        $result.message | Should -Match 'No retry is needed'
        Should -Invoke Invoke-DuneSqlQuery -Times 1 -ParameterFilter { -not $ReadOnly }
    }
    It 'keeps command status tags out of both grant result streams' {
        foreach ($selection in @('ObservedCharacterSwatches','ObservedSchematicRecipes')) {
            $sql = Get-DuneReviewedCustomizationSql 1 2 3 $selection
            $sql | Should -Match '^\\set QUIET on'
            $sql | Should -Match 'SELECT added::text AS added'
        }
    }
    It 'reports the actual newly added count from the grant result' {
        Mock Invoke-DuneSqlQuery {
            if ($ReadOnly) { @{ok=$true;columns=@('total','owned');rows=,@('311','311')} }
            else { ConvertFrom-DunePsqlCsv -Output "added`n301`n" -MaxRows 1 }
        }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedCharacterSwatches
        $result.ok | Should -BeTrue
        $result.message | Should -Be '301 added; 10 already unlocked. Verified 311 of 311 saved.'
    }
    It 'does not invent zero added when the write result contains command tags instead of a count' {
        Mock Invoke-DuneSqlQuery {
            if ($ReadOnly) { @{ok=$true;columns=@('total','owned');rows=,@('311','311')} }
            else { ConvertFrom-DunePsqlCsv -Output "BEGIN`nSET`nCREATE TABLE`nDO`nadded`n311`nCOMMIT`n" -MaxRows 1 }
        }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedCharacterSwatches
        $result.ok | Should -BeTrue
        $result.message | Should -Not -Match '0 added|already unlocked'
        $result.message | Should -Match 'newly added count is unavailable.*No retry is needed'
    }
    It 'distinguishes a real zero-add repeat from a missing result' {
        Mock Invoke-DuneSqlQuery {
            if ($ReadOnly) { @{ok=$true;columns=@('total','owned');rows=,@('311','311')} }
            else { ConvertFrom-DunePsqlCsv -Output "added`n0`n" -MaxRows 1 }
        }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedCharacterSwatches
        $result.message | Should -Be 'All 311 entries were already unlocked. Verified 311 of 311 saved.'
    }
    It 'reports missing grants rather than claiming success after a timeout' {
        Mock Invoke-DuneSqlQuery { if ($ReadOnly) { @{ok=$true} } else { @{ok=$false;error='timeout'} } }
        Mock ConvertTo-DuneRowMaps { ,@(@{total='311';owned='10'}) }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedCharacterSwatches
        $result.ok | Should -BeFalse
        $result.error | Should -Match '301 remain'
    }
    It 'does not mistake existing recipe ownership for a confirmed reissue after a lost response' {
        Mock Invoke-DuneSqlQuery { if ($ReadOnly) { @{ok=$true} } else { @{ok=$false;error='timeout'} } }
        Mock ConvertTo-DuneRowMaps { ,@(@{total='160';owned='160'}) }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 MaxAugmentationSchematics
        $result.ok | Should -BeFalse
        $result.error | Should -Match 'check remaining uses before granting again'
        Should -Invoke Invoke-DuneSqlQuery -Times 1 -ParameterFilter { -not $ReadOnly }
    }
    It 'reports exhausted recipe grants separately from preserved recipes' {
        Mock Invoke-DuneSqlQuery {
            if ($ReadOnly) { @{ok=$true;columns=@('total','owned');rows=,@('878','878')} }
            else { ConvertFrom-DunePsqlCsv -Output "added`n2`n" -MaxRows 1 }
        }
        $result = Invoke-DunePlayerReviewedCustomization fixture 1 2 3 ObservedSchematicRecipes
        $result.ok | Should -BeTrue
        $result.message | Should -Match '2 missing or exhausted recipes granted; 876 preserved'
    }
}

Describe 'Unified individual appearance catalog' {
    It 'exposes every batch appearance and swatch through the same individual search catalog' {
        $catalog = Get-DuneCosmeticsCatalog
        $individual = @($catalog.templates | Where-Object { $_.grant_method -eq 'character' })
        $gear = @(Get-DuneReviewedCustomization 'ObservedGearAppearances').customizationIds
        $swatches = @(Get-DuneReviewedCustomization 'ObservedCharacterSwatches').customizationIds
        $expected = @(@($gear) + @($swatches) | Sort-Object -Unique)
        @($individual.customization_ids | Sort-Object -Unique).Count | Should -Be $expected.Count
        foreach ($id in $expected) { @($individual | Where-Object { $_.template -ceq ('appearance:' + $id) }).Count | Should -Be 1 }
        ($individual | Where-Object template -EQ 'appearance:B1C3_Shaman_Raider_Top').name | Should -BeLike '*Hidden Hand*'
        ($individual | Where-Object template -EQ 'appearance:AgentX_Stillsuit_Torso').name | Should -BeLike '*Awakened*'
    }
    It 'selects exactly one batch ID and rejects unknown or differently cased IDs' {
        $entry = Get-DuneReviewedCustomization 'appearance:AgentX_Stillsuit_Torso'
        @($entry.customizationIds).Count | Should -Be 1
        $entry.customizationIds[0] | Should -BeExactly 'AgentX_Stillsuit_Torso'
        foreach ($id in @('appearance:Unknown','appearance:agentx_stillsuit_torso','appearance:ObservedGearAppearances')) { { Get-DuneReviewedCustomization $id } | Should -Throw }
        $sql = Get-DuneReviewedCustomizationSql 1 2 3 'appearance:B1C3_Shaman_Raider_Top'
        $sql | Should -Match 'B1C3_Shaman_Raider_Top'
        $sql | Should -Not -Match 'B1C3_Shaman_Raider_Boots'
        $sql | Should -Match 'Offline'
    }
    It 'recognizes exact per-character ownership without granting a whole set' {
        $owned = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        Add-DuneCosmeticCatalogOwnership -Owned $owned -CustomizationIds @('B1C3_Shaman_Raider_Top')
        $owned.Contains('appearance:B1C3_Shaman_Raider_Top') | Should -BeTrue
        $owned.Contains('appearance:B1C3_Shaman_Raider_Boots') | Should -BeFalse
    }
}
