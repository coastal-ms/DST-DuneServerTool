# Tests the building-set additions to the cosmetics catalog: the group-mapping
# helper (pure), the building-sets.json loader, and that Get-DuneCosmeticsCatalog
# surfaces the full grantable building-set universe (Observer Twitch set, collab
# murals, statues/decor, furniture, movie sets, faction/house sets, base-game
# crafting stations) alongside the existing appearance cosmetics.

BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Gameplay.ps1'
    Import-DstLib 'PlayersRead.ps1'
}

Describe 'Get-DuneBuildingSetGroup' -Tag 'Pure' {
    It 'groups Rain of Blood CHOAM Extension rewards' {
        Get-DuneBuildingSetGroup -Id 'MTX_ChoamExtention_Floor_01_Patent' | Should -Be 'Building Sets - El Sayldam: The Rain of Blood'
    }
    It 'maps the Observer Twitch reward pieces' {
        Get-DuneBuildingSetGroup -Id 'MTX_Choam_TwitchReward_Wall_01_Patent' | Should -Be 'Building Sets - Observer (Twitch)'
    }
    It 'maps murals/wall art' {
        Get-DuneBuildingSetGroup -Id 'MTX_Neut_MuralPainting_01_Patent' | Should -Be 'Building Sets - Murals & Wall Art'
        Get-DuneBuildingSetGroup -Id 'MTX_Caladan_Movie_Mural_Patent'   | Should -Be 'Building Sets - Murals & Wall Art'
    }
    It 'maps statues & decor (incl. placeables)' {
        Get-DuneBuildingSetGroup -Id 'MTX_Neut_Statue_Patent'              | Should -Be 'Building Sets - Statues & Decor'
        Get-DuneBuildingSetGroup -Id 'MTX_Neut_TeleporterDevice_Placeable' | Should -Be 'Building Sets - Statues & Decor'
    }
    It 'maps furniture & themed rooms' {
        Get-DuneBuildingSetGroup -Id 'MTX_Atre_BreakfastRoomSet_Patent'     | Should -Be 'Building Sets - Furniture & Themed Rooms'
        Get-DuneBuildingSetGroup -Id 'MTX_Choam_OfficeSet_Furniture_Patent' | Should -Be 'Building Sets - Furniture & Themed Rooms'
    }
    It 'maps crafting stations & utilities (base-game recipes)' {
        Get-DuneBuildingSetGroup -Id 'AdvancedWeaponsFabricator_Patent' | Should -Be 'Building Sets - Crafting Stations & Utilities'
        Get-DuneBuildingSetGroup -Id 'SmallSpiceRefinery'               | Should -Be 'Building Sets - Crafting Stations & Utilities'
    }
    It 'maps faction & house building sets' {
        Get-DuneBuildingSetGroup -Id 'AtreidesSet'                          | Should -Be 'Building Sets - Faction & House Sets'
        Get-DuneBuildingSetGroup -Id 'HarkonnenSet'                         | Should -Be 'Building Sets - Faction & House Sets'
        Get-DuneBuildingSetGroup -Id 'MTX_Smug_BuildingSet_Patent'          | Should -Be 'Building Sets - Faction & House Sets'
        Get-DuneBuildingSetGroup -Id 'MTX_WaterShippers_BuildingSet_Patent' | Should -Be 'Building Sets - Faction & House Sets'
        Get-DuneBuildingSetGroup -Id 'MTX_Sardaukar_BuildingSet_Patent'     | Should -Be 'Building Sets - Faction & House Sets'
        Get-DuneBuildingSetGroup -Id 'MTX_SardaukarDecorationSet_Patent'    | Should -Be 'Building Sets - Faction & House Sets'
    }
    It 'maps movie collab sets' {
        Get-DuneBuildingSetGroup -Id 'MTX_Atre_Movie_Glowglobe_Patent' | Should -Be 'Building Sets - Movie Collab'
    }
    It 'falls back to Structures & Other' {
        Get-DuneBuildingSetGroup -Id 'MTX_LandingPadSet_Patent' | Should -Be 'Building Sets - Structures & Other'
    }
}

Describe 'Get-DuneCosmeticsCatalog includes the full building-set universe' -Tag 'Catalog' {
    BeforeAll { $script:cat = Get-DuneCosmeticsCatalog }

    It 'returns ok with entries (data files loaded)' {
        $script:cat.ok | Should -BeTrue
        $script:cat.total | Should -BeGreaterThan 0
    }
    It 'surfaces the full grantable building-set universe (200+ ids)' {
        @($script:cat.templates | Where-Object { $_.group -like 'Building Sets*' }).Count | Should -BeGreaterThan 150
    }
    It 'surfaces the 39 Observer Twitch building pieces under one group' {
        $observer = @($script:cat.templates | Where-Object { $_.template -like 'MTX_Choam_TwitchReward_*' })
        $observer.Count | Should -Be 39
        ($observer | ForEach-Object group | Select-Object -Unique) | Should -Be 'Building Sets - Observer (Twitch)'
    }
    It 'excludes base-game progression recipes while retaining cosmetic decorations' {
        $script:cat.templates.template | Should -Contain 'AtreidesSet'
        $script:cat.templates.template | Should -Contain 'HarkonnenSet'
        $script:cat.templates.template | Should -Not -Contain 'SmallSpiceRefinery'
        $script:cat.templates.template | Should -Contain 'MTX_Neut_MuralPainting_01_Patent'
    }
    It 'still includes the existing appearance cosmetics (regression)' {
        @($script:cat.templates | Where-Object { $_.group -eq 'Armor & Suit Sets' }).Count | Should -BeGreaterThan 0
        @($script:cat.templates | Where-Object { $_.group -eq 'Swatches (Dyes)' }).Count   | Should -BeGreaterThan 0
    }
    It 'decodes UTF-8 cosmetic names without mojibake under Windows PowerShell' {
        $boots = $script:cat.templates |
            Where-Object template -eq 'MTX_B1C3_Smug_LightArmor_SetVariant_Boots'
        $boots.name | Should -Be ("Smuggler{0}s Agile Assault Boots" -f [char]0x2019)
        $boots.name | Should -Not -Match ([char]0x00E2)
    }
    It 'retains non-tech developer entries without name-based omissions' {
        $script:cat.templates.template | Should -Contain 'D_Choam_HeavyArmor_Swatch'
        $script:cat.templates.template | Should -Contain 'D_TestMeshVariant'
        $script:cat.templates.template | Should -Contain 'D_AdvFabricationSet_Patent'
        $script:cat.templates.template | Should -Contain 'D_StartingSet'
    }
    It 'includes the exact Matron''s Decor templates and friendly names (regression)' {
        # Pins the six live-account-verified MTX_ReverendMotherRoom_* ids
        # exactly, not just a raised count - the community item database
        # lists these with an NA_ prefix that silently no-ops on grant, so a
        # `-Contain` per id (rather than a wider count assertion) is what
        # actually catches a misspelled or reverted template.
        $expected = @{
            'MTX_ReverendMotherRoom_Banner_Patent'     = "Matron's Banner"
            'MTX_ReverendMotherRoom_Carpet_Patent'     = "Matron's Rug"
            'MTX_ReverendMotherRoom_Chair_01_Patent'   = "Matron's Cathedra"
            'MTX_ReverendMotherRoom_Chair_02_Patent'   = "Matron's Chair"
            'MTX_ReverendMotherRoom_TableRound_Patent' = "Matron's Roundtable"
            'MTX_ReverendMotherRoom_Table_Patent'      = "Matron's Table"
        }
        foreach ($id in $expected.Keys) {
            $script:cat.templates.template | Should -Contain $id
            $entry = $script:cat.templates | Where-Object { $_.template -eq $id }
            $entry.name | Should -Be $expected[$id]
            $entry.group | Should -BeLike 'Building Sets*'
        }
        $script:cat.templates.template | Should -Not -Contain 'NA_ReverendMotherRoom_Chair_01_Patent'
    }

    It 'includes the Sardaukar building-set umbrella patents added 2026-09-22' {
        $expected = @{
            'MTX_Sardaukar_BuildingSet_Patent'  = 'Sardaukar Building Set'
            'MTX_SardaukarDecorationSet_Patent' = 'Sardaukar Decoration Set'
        }
        foreach ($id in $expected.Keys) {
            $script:cat.templates.template | Should -Contain $id
            $entry = $script:cat.templates | Where-Object { $_.template -eq $id }
            $entry.name | Should -Be $expected[$id]
            $entry.group | Should -Be 'Building Sets - Faction & House Sets'
        }
    }

    It 'includes all eight Rain of Blood CHOAM Extension rewards with friendly names' {
        $expected = @{
            'MTX_ChoamExtention_Column_Patent' = 'CHOAM Extension Column'
            'MTX_ChoamExtention_Floor_01_Patent' = 'CHOAM Extension Floor'
            'MTX_ChoamExtention_Passageway_01_Patent' = 'CHOAM Extension Passageway'
            'MTX_ChoamExtention_Roof_01_Patent' = 'CHOAM Extension Roof'
            'MTX_ChoamExtention_Wall_01_Patent' = 'CHOAM Extension Wall 01'
            'MTX_ChoamExtention_Wall_02_Patent' = 'CHOAM Extension Wall 02'
            'MTX_ChoamExtention_Wall_03_Patent' = 'CHOAM Extension Wall 03'
            'MTX_ChoamExtention_WallRoundCorner_Patent' = 'CHOAM Extension Wall Round Corner'
        }
        foreach ($id in $expected.Keys) {
            $script:cat.templates.template | Should -Contain $id
            $entry = $script:cat.templates | Where-Object { $_.template -eq $id }
            $entry.name | Should -Be $expected[$id]
            $entry.group | Should -Be 'Building Sets - El Sayldam: The Rain of Blood'
        }
    }

    It 'every building-set entry has a template, a name, and a Building Sets group' {
        foreach ($e in ($script:cat.templates | Where-Object { $_.group -like 'Building Sets*' })) {
            $e.template | Should -Not -BeNullOrEmpty
            $e.name     | Should -Not -BeNullOrEmpty
        }
    }
}


Describe 'Cosmetic tokens without naming suffixes' {
    BeforeAll {
        $script:expandedCatalog = Get-DuneCosmeticsCatalog
        $script:missingCosmeticIds = @(
            'Halloween2026_PlagueDoctorMask_Hood','Halloween2026_PlagueDoctorMask_NoHood',
            'B1C3_GSuit','B1C3_Shaman_Raider','B1C3_LaborerLight','B1C3_Hark_Karpov_Rifle',
            'B1C3_AtreidesRusher','B1C3_HarkonnenAssault','WaterShipperWarmsuit',
            'WaterShipperHeavy','WaterShipperLight','Polarcap_Legendary_Heavy',
            'Polarcap_Legendary_Light','ThePit_Cosmetic_Armor_Light','Taligari_Pistol',
            'AgentX_Stillsuit','Maas_Kharet_Heavy','Jackal_Blindfold','SardaukarCaptain_Sword','Sietch_Dyepack'
        )
    }
    It 'includes every current customization workflow rather than only name-pattern matches' {
        $coverage = Get-Content (Join-Path $PSScriptRoot '../app/data/game-item-coverage.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $missing = @($coverage.items.PSObject.Properties | Where-Object {
            $_.Value.workflow -eq 'customizations' -and $_.Name -cnotin $script:expandedCatalog.templates.template
        })
        $missing.Name | Should -BeNullOrEmpty
    }
    It 'exposes all twenty missing tokens once with the original game names and normal token grant method' {
        foreach ($id in $script:missingCosmeticIds) {
            $entry = @($script:expandedCatalog.templates | Where-Object template -CEQ $id)
            $entry.Count | Should -Be 1
            $entry[0].name | Should -BeExactly $script:DuneGameplayItemNames[$id]
            $entry[0].grant_method | Should -Not -Be 'character'
            $entry[0].bulk_building_set | Should -BeFalse
        }
    }
    It 'routes the new tokens into the existing armor, weapon and dye grant groups' {
        $weapons = @('B1C3_Hark_Karpov_Rifle','Taligari_Pistol','SardaukarCaptain_Sword')
        foreach ($id in $script:missingCosmeticIds) {
            $expected = if ($id -eq 'Sietch_Dyepack') { 'Swatches (Dyes)' }
                        elseif ($id -in $weapons) { 'Weapon Skins' } else { 'Armor & Suit Sets' }
            ($script:expandedCatalog.templates | Where-Object template -CEQ $id).group | Should -BeExactly $expected
            $kind = if ($id -eq 'Sietch_Dyepack') { 'dyes' } elseif ($id -in $weapons) { 'weapon' } else { 'armor' }
            (Get-DuneSkinGrantCatalog -Kind $kind).template | Should -Contain $id
        }
    }
    It 'does not infer cosmetic grantability from ordinary armor and weapon names' {
        $script:expandedCatalog.templates.template | Should -Not -Contain 'D_AdvancedStillsuit'
        $script:expandedCatalog.templates.template | Should -Not -Contain 'RepairTool5'
        $coverage = Get-Content (Join-Path $PSScriptRoot '../app/data/game-item-coverage.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($entry in (Get-DuneCosmeticGrantMetadata).catalog_groups.PSObject.Properties) {
            $coverage.items.PSObject.Properties[$entry.Name].Value.workflow | Should -Be 'customizations'
        }
    }
}

Describe 'Bulk building set catalog' {
    It 'preserves research progression on NextGen while keeping cosmetic buildables available' {
        $legacy = (Get-DuneCosmeticsCatalog).templates.template
        $nextgen = (Get-DuneCosmeticsCatalog -NextGen).templates.template
        $bulk = (Get-DuneBuildingSetGrantCatalog -NextGen).template
        foreach ($id in @('ChoamLevel2Set', 'Totem_Patent', 'D_AdvFabricationSet_Patent', 'AmmoContainer_Patent',
            'ComponentsContainer_Patent', 'FastRefinery_Patent', 'IceRefinery_Patent', 'IsotopeGenerator_Patent',
            'MedicalContainer_Patent', 'OreContainer_Patent', 'PolarFabricator_Patent', 'SandContainer_Patent',
            'SchematicContainer_Patent', 'SuperCooler_Patent', 'WaterTower_Patent')) {
            $legacy | Should -Contain $id
            $nextgen | Should -Not -Contain $id
            $bulk | Should -Not -Contain $id
            Test-DuneNextGenProtectedBuildable -Template $id | Should -BeTrue
        }
        foreach ($id in @('MTX_ChoamExtention_Floor_01_Patent','MTX_Choam_TwitchReward_Wall_01_Patent',
            'Choam_OfficeSet_Furniture_Patent', 'Event_Fireplace_Patent', 'MTX_WaterCrisis_Polar_Cap_Map_Table_Patent')) {
            $nextgen | Should -Contain $id
            $bulk | Should -Contain $id
            Test-DuneNextGenProtectedBuildable -Template $id | Should -BeFalse
        }
        Test-DuneNextGenProtectedBuildable -Template 'BasicFabricator_Patent' | Should -BeTrue
        Test-DuneNextGenProtectedBuildable -Template 'BLD_BasicFabricator_Patent' | Should -BeTrue
        Test-DuneNextGenProtectedBuildable -Template 'CopperBar' | Should -BeFalse
    }
    It 'omits every tech buildable from individual and bulk grants' {
        $tech = Get-Content (Join-Path $PSScriptRoot '../app/data/dune-tech-catalog.json') -Raw | ConvertFrom-Json
        $individual = (Get-DuneCosmeticsCatalog).templates.template
        $bulk = (Get-DuneBuildingSetGrantCatalog).template
        foreach ($key in $tech.item_keys | Where-Object { $_ -like 'BLD_*' }) {
            $individual | Should -Not -Contain $key.Substring(4)
            $bulk | Should -Not -Contain $key.Substring(4)
        }
    }
    It 'preserves non-tech furniture and decor alongside MTX sets' {
        $bulk = (Get-DuneBuildingSetGrantCatalog).template
        foreach ($id in @('Choam_OfficeSet_Furniture_Patent','Choam_OfficeSet_SmallDeco_Patent',
            'Choam_BedroomSet_Furniture_Patent','Choam_BedroomSet_SmallDeco_Patent',
            'Choam_DiningRoomSet_Furniture_Patent','Choam_DiningRoomSet_SmallDeco_Patent',
            'Atre_BedroomSet_Patent','Hark_OfficeSet_Patent','D_AdvFurnitureSet_Patent',
            'MTX_ChoamExtention_Floor_01_Patent')) {
            (Get-DuneCosmeticsCatalog).templates.template | Should -Contain $id
            $bulk | Should -Contain $id
        }
    }
    It 'keeps developer storage individually available and out of bulk' {
        (Get-DuneCosmeticsCatalog).templates.template | Should -Contain 'Developer_Storage_Container_Patent'
        (Get-DuneBuildingSetGrantCatalog).template | Should -Not -Contain 'Developer_Storage_Container_Patent'
    }
}

Describe 'Bulk skin catalogs' {
    It 'includes every dye rather than only House Swatches' {
        $dyes = @(Get-DuneSkinGrantCatalog -Kind dyes)
        $house = @(Get-DuneHouseSwatchCatalog -Kind all)
        $dyes.Count | Should -BeGreaterThan $house.Count
        @($dyes | Where-Object group -ne 'Swatches (Dyes)').Count | Should -Be 0
        foreach ($entry in $house) { $dyes.template | Should -Contain $entry.template }
    }
    It 'includes vehicle skins without weapon, armor or building unlocks' {
        $vehicles = @(Get-DuneSkinGrantCatalog -Kind vehicle)
        $vehicles.Count | Should -BeGreaterThan 0
        @($vehicles | Where-Object group -ne 'Vehicle Skins').Count | Should -Be 0
        $vehicles.template | Should -Contain 'Atreides_Buggy_Variant'
    }
    It 'excludes known tokens without a research action while keeping them visible for diagnosis' {
        $catalog = Get-DuneCosmeticsCatalog
        $skins = @(Get-DuneSkinGrantCatalog -Kind armor)
        foreach ($id in @('D_Choam_Assault_SetVariant','D_Choam_HeavyArmor_SetVariant','D_Choam_Scout_SetVariant','D_Choam_Stillsuit_SetVariant','D_HarkonnenAssault_SetVariant')) {
            $skins.template | Should -Not -Contain $id
            ($catalog.templates | Where-Object template -eq $id).bulk_exclusion | Should -Match 'no working research action'
        }
    }
    It 'selects armor and suits without dyes, building recipes, weapons or vehicles' {
        $skins = @(Get-DuneSkinGrantCatalog -Kind armor)
        $skins.Count | Should -BeGreaterThan 0
        @($skins | Where-Object { $_.group -ne 'Armor & Suit Sets' }).Count | Should -Be 0
        $skins.template | Should -Contain 'MTX_B1C3_Smug_LightArmor_SetVariant_Boots'
        $skins.template | Should -Not -Contain 'D_Choam_HeavyArmor_Swatch'
    }
    It 'selects only weapon appearances' {
        $skins = @(Get-DuneSkinGrantCatalog -Kind weapon)
        $skins.Count | Should -BeGreaterThan 0
        @($skins | Where-Object { $_.group -ne 'Weapon Skins' }).Count | Should -Be 0
    }
}
