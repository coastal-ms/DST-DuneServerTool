# Gameplay lib — native port of the legacy Market / Exchange
# and Market Bot features. Runs entirely inside the DST backend (one console).
#
# Market data is read straight from the live game Postgres via the existing
# Invoke-DuneSqlQuery bridge (psql over kubectl/SSH) — the SAME database and
# schema the reference implementation used, so its SQL ports verbatim. Item names/categories/
# tiers are enriched from the bundled app\data\gameplay-item-data.json.
#
# Every market getter returns @{ source = 'live' | 'demo'; ... }. When the
# battlegroup VM/DB isn't reachable (or ?demo=1 is passed) a small realistic
# demo dataset is returned so the UI works out-of-the-box and flips to live
# automatically once the battlegroup is running.
#
# The Market Bot is an external HTTP service (Duke). We proxy to it with
# Invoke-RestMethod using the configured address + bearer token, mirroring
# the reference implementation's botProxy. Lifecycle (start/stop/restart) is left as a no-op
# stub here and surfaced honestly in the UI until the control plane is wired.

# ----------------------------------------------------------------------------
# Item catalog (bundled gameplay-item-data.json) — lazy loaded + cached.
# ----------------------------------------------------------------------------
$script:DuneGameplayItemRules = $null   # hashtable templateId -> @{name;category;tier;rarity;icon}
$script:DuneGameplayItemNames = $null   # hashtable templateId -> displayName
$script:DuneGameplayItemLoaded = $false

function Get-DuneGameplayItemDataPath {
    foreach ($candidate in @(
        (Join-Path $PSScriptRoot '..\..\data\gameplay-item-data.json'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) '..\data\gameplay-item-data.json')
    )) {
        $resolved = $null
        try { $resolved = (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path } catch {}
        if ($resolved) { return $resolved }
    }
    return $null
}

function Initialize-DuneGameplayItemData {
    if ($script:DuneGameplayItemLoaded) { return }
    $script:DuneGameplayItemLoaded = $true
    $rules = @{}   # case-insensitive by default
    $names = @{}
    $path = Get-DuneGameplayItemDataPath
    if (-not $path) {
        $script:DuneGameplayItemRules = $rules
        $script:DuneGameplayItemNames = $names
        return
    }
    try {
        # gameplay-item-data.json is UTF-8 without a BOM. Windows PowerShell 5.1
        # otherwise decodes it through the active ANSI code page and turns names
        # such as Smuggler's curly apostrophe into mojibake.
        $json = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($json.items) {
            foreach ($p in $json.items.PSObject.Properties) {
                $v = $p.Value
                $rules[$p.Name] = @{
                    name              = [string]$v.name
                    category          = [string]$v.category
                    tier              = if ($null -ne $v.tier) { [int]$v.tier } else { 0 }
                    rarity            = [string]$v.rarity
                    icon              = [string]$v.icon
                    max_durability    = if ($null -ne $v.max_durability) { [double]$v.max_durability } else { 0.0 }
                    durability_known  = [bool]$v.durability_known
                    stack_max         = if ($null -ne $v.stack_max) { [int]$v.stack_max } else { 0 }
                    volume            = if ($null -ne $v.volume) { [double]$v.volume } else { 0.0 }
                    vendor_price      = if ($null -ne $v.vendor_price) { [int]$v.vendor_price } else { 0 }
                    is_gradeable      = [bool]$v.is_gradeable
                    uses_power_instead_of_ammo = [bool]$v.uses_power_instead_of_ammo
                    min_quality_level = if ($null -ne $v.min_quality_level) { [int]$v.min_quality_level } else { 0 }
                }
            }
        }
        if ($json.names) {
            foreach ($p in $json.names.PSObject.Properties) {
                $names[$p.Name] = [string]$p.Value
            }
        }
    } catch {}
    $script:DuneGameplayItemRules = $rules
    $script:DuneGameplayItemNames = $names
}

function Get-DuneGameplayItemRule {
    param([string]$TemplateId)
    Initialize-DuneGameplayItemData
    if ($script:DuneGameplayItemRules.ContainsKey($TemplateId)) {
        return $script:DuneGameplayItemRules[$TemplateId]
    }
    return @{ name = ''; category = ''; tier = 0; rarity = ''; icon = ''; max_durability = 0.0; durability_known = $false }
}

function Get-DuneGameplayItemName {
    param([string]$TemplateId)
    Initialize-DuneGameplayItemData
    if ($script:DuneGameplayItemNames.ContainsKey($TemplateId) -and $script:DuneGameplayItemNames[$TemplateId]) {
        return $script:DuneGameplayItemNames[$TemplateId]
    }
    $rule = Get-DuneGameplayItemRule -TemplateId $TemplateId
    if ($rule.name) { return $rule.name }
    return $TemplateId
}

# Cosmetic-unlockable catalog: appearance set variants, colour swatches, and
# vehicle mesh customizations drawn from the bundled gameplay-item-data names.
# These are NOT in the standard Give Item picker (item-catalog.json), which is
# why operators can't find them — but they ARE deliverable via the normal
# give-item path (a plain dune.items insert), so the player unlocks the
# appearance when it lands. Developer cosmetics remain visible so operators can
# test every grantable template shipped in the bundled item metadata. Returns
# @{ templates = @(@{template;name;group}); total }.
# Building grant catalog cross-referenced against tech BLD_ keys.
# Only tech buildables are omitted; preserve non-tech grants regardless of prefix.
# Loaded once into a case-insensitive set; friendly names come from gameplay-item-data.json.
$script:DuneBuildingSetIds = $null
$script:DuneBuildingSetLabels = $null
$script:DuneBuildingSetNoItemIds = $null
$script:DuneNextGenProtectedBuildables = $null
function Get-DuneBuildingSetsPath {
    foreach ($candidate in @(
        (Join-Path $PSScriptRoot '..\..\data\building-sets.json'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) '..\data\building-sets.json')
    )) {
        try { return (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path } catch {}
    }
    return $null
}
function Initialize-DuneBuildingSets {
    if ($null -ne $script:DuneBuildingSetIds) { return }
    $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $labels = @{}
    $noItems = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $protected = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $path = Get-DuneBuildingSetsPath
    if ($path) {
        try {
            $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            foreach ($id in @($json.ids)) { if ($id) { [void]$set.Add([string]$id) } }
            foreach ($id in @($json._meta.flagged_no_item_form)) { if ($id) { [void]$noItems.Add([string]$id) } }
            foreach ($id in @($json._meta.nextgen_research_templates) + @($json._meta.nextgen_deprecated_templates)) {
                if ($id) { [void]$protected.Add([string]$id) }
            }
            foreach ($property in $json.labels.PSObject.Properties) {
                if ($property.Name -and $property.Value) { $labels[[string]$property.Name] = [string]$property.Value }
            }
        } catch {}
    }
    $script:DuneBuildingSetIds = $set
    $script:DuneBuildingSetLabels = $labels
    $script:DuneBuildingSetNoItemIds = $noItems
    $script:DuneNextGenProtectedBuildables = $protected
}

function Test-DuneNextGenProtectedBuildable {
    param([string]$Template)
    Initialize-DuneBuildingSets
    if ($script:DuneNextGenProtectedBuildables.Contains($Template) -or $script:DuneBuildingSetNoItemIds.Contains($Template)) { return $true }
    $tech = Get-DuneTechCatalog
    return ($tech -contains "BLD_$Template" -or ($Template -like 'BLD_*' -and $tech -contains $Template))
}

# Readable group label for a grantable building set / building recipe (Observer Twitch
# set, collab murals/reliefs, statues/decor, themed furniture, movie sets, faction/house
# sets, and base-game crafting stations). These are recipes the game stores per-character
# in dune.building_progression.learned_building_sets and delivers as items via the normal
# give-item path (the Patent/Placeable item auto-applies on receipt) — same mechanism as
# the appearance cosmetics, just absent from the give-item catalog.
function Get-DuneBuildingSetGroup {
    param([string]$Id)
    if ($Id -match '^MTX_ChoamExtention_.*_Patent$') { return 'Building Sets - El Sayldam: The Rain of Blood' }
    if ($Id -match 'TwitchReward')                                              { return 'Building Sets - Observer (Twitch)' }
    if ($Id -match 'Mural')                                                     { return 'Building Sets - Murals & Wall Art' }
    if ($Id -match 'Movie')                                                     { return 'Building Sets - Movie Collab' }
    if ($Id -match 'Fabricator|Refinery|Station|Container|Extraction|Augment|Compactor|Printer|Workbench|Generator|Pentashield') { return 'Building Sets - Crafting Stations & Utilities' }
    if ($Id -match 'Statue|Miniature|Cage|Hologram|Flagpole|Flagship|ChristmasTree|Glowglobe|Plaque|Seal|Raider|Gunner|Placeable|Carpet|Banner|Trophy') { return 'Building Sets - Statues & Decor' }
    if ($Id -match 'BedroomSet|DiningRoomSet|OfficeSet|BreakfastRoomSet|TeaHouse|TeaSet|Lighting|Strategy|Kaitan|RoomSet|Furniture|Chair|Table') { return 'Building Sets - Furniture & Themed Rooms' }
    if ($Id -match 'Atre|Harko|Choam|Smug|WaterShipper|Watershipper|Frem|AtreidesSet|HarkonnenSet|Sardaukar') { return 'Building Sets - Faction & House Sets' }
    return 'Building Sets - Structures & Other'
}

$script:DuneCosmeticGrantMetadata = $null
function Get-DuneCosmeticGrantMetadata {
    if ($null -eq $script:DuneCosmeticGrantMetadata) {
        $path = Join-Path $PSScriptRoot '..\..\data\cosmetic-grants.json'
        $script:DuneCosmeticGrantMetadata = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    }
    return $script:DuneCosmeticGrantMetadata
}

function Get-DuneCharacterAppearanceCatalog {
    $path = Join-Path $PSScriptRoot '..\..\data\legitimate-customizations.json'
    $catalog = [IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json
    if ($catalog.schemaVersion -ne 1) { throw 'Unsupported character appearance catalog.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($batch in @($catalog.entries | Where-Object { $_.id -in @('ObservedGearAppearances','ObservedCharacterSwatches') })) {
        if (-not $batch.acquisition -or -not $batch.mappingEvidence) { throw 'Character appearance mapping is unavailable.' }
        foreach ($id in @($batch.customizationIds)) {
            if (-not $seen.Add([string]$id)) { continue }
            $stem = [string]$id; $suffix = ''
            while ($stem -and -not $script:DuneGameplayItemNames.ContainsKey($stem)) {
                $split = $stem.LastIndexOf('_')
                if ($split -lt 0) { break }
                $suffix = $stem.Substring($split + 1) + ' ' + $suffix
                $stem = $stem.Substring(0,$split)
            }
            $name = if ($script:DuneGameplayItemNames.ContainsKey($stem)) { ([string]$script:DuneGameplayItemNames[$stem] + ' ' + $suffix).Trim() } else { ([string]$id -creplace '([a-z])([A-Z])','$1 $2') -replace '_',' ' }
            @{
                template='appearance:' + $id; name=$name
                group=$(if ($batch.id -eq 'ObservedGearAppearances') { 'Gear Appearances' } else { 'Character Swatches' })
                grant_method='character'; customization_id='appearance:' + $id; customization_ids=@([string]$id)
            }
        }
    }
}

function Get-DuneCosmeticsCatalog {
    param([switch]$NextGen)
    Initialize-DuneGameplayItemData
    Initialize-DuneBuildingSets
    # Exact cosmetic tokens whose game IDs lack the historical naming suffixes.
    # Keep their group explicit; do not infer grantability from every armor/weapon name.
    $catalogGroups = (Get-DuneCosmeticGrantMetadata).catalog_groups
    $out = @()
    foreach ($k in $script:DuneGameplayItemNames.Keys) {
        $name = [string]$script:DuneGameplayItemNames[$k]
        if (-not $name) { $name = [string]$k }
        $group = $null
        $explicitGroup = if ($catalogGroups) { $catalogGroups.PSObject.Properties[[string]$k] } else { $null }
        if ($explicitGroup) {
            if ([string]$explicitGroup.Value -notin @('Armor & Suit Sets','Weapon Skins','Swatches (Dyes)','Vehicle Skins','Other Customization')) {
                throw 'Unsupported cosmetic catalog group.'
            }
            $group = [string]$explicitGroup.Value
        }
        elseif ($k -match 'SetVariant')        { $group = 'Armor & Suit Sets' }
        elseif ($k -match 'Swatch')            { $group = 'Swatches (Dyes)' }
        elseif ($k -match 'MeshCustomization') { $group = 'Vehicle Skins' }
        elseif ($k -match 'Variant$' -or $name -match '\bVariant$') {
            # `<thing>_Variant` (distinct from the armor `SetVariant`, matched above)
            # and display names ending in Variant identify grantable skin cosmetics — vehicles, weapons,
            # and a few armor/mask pieces. None of these matched the groups above, so
            # the whole family was silently dropped from the catalog. Bucket by the
            # object keyword so they surface under a sensible header; anything that
            # doesn't clearly read as a vehicle/weapon/armor still lands in
            # "Other Customization" (grantable) rather than vanishing.
            if     ($k -match '(Buggy|Ornithopter|Orni|Sandbike|Sandcrawler|MechanicBike)') { $group = 'Vehicle Skins' }
            elseif ($k -match '(Sword|Pistol|Rifle|SMG|LMG|Shotgun|Knife|Kindjal|Dirk|Rapier|Flamethrower|Battlerifle|Sniper|Blade|Melee|Memento|Snubnose|Drillshot|Fireballer|Frameblade|Lasgun|Maula)') { $group = 'Weapon Skins' }
            elseif ($k -match '(Armor|Suit|Mask|Helmet)') { $group = 'Armor & Suit Sets' }
            else   { $group = 'Other Customization' }
        }
        elseif ($k -match 'Customization')     { $group = 'Other Customization' }
        elseif ($k -eq 'Developer_Storage_Container_Patent') { $group = 'Building Sets - Developer Storage' }
        elseif ($script:DuneBuildingSetIds.Contains($k)) { $group = Get-DuneBuildingSetGroup -Id $k }

        if ($group) {
            $out += @{ template = [string]$k; name = $name; group = $group }
        }
    }
    foreach ($id in $script:DuneBuildingSetLabels.Keys) {
        if ($out.template -contains $id) { continue }
        $out += @{ template = [string]$id; name = [string]$script:DuneBuildingSetLabels[$id]; group = Get-DuneBuildingSetGroup -Id $id }
    }
    $out = @($out | Where-Object { $_.group -notlike 'Building Sets - *' -or $_.template -eq 'Developer_Storage_Container_Patent' -or $script:DuneBuildingSetIds.Contains([string]$_.template) })
    if ($NextGen) {
        $out = @($out | Where-Object { $_.group -notlike 'Building Sets - *' -or -not (Test-DuneNextGenProtectedBuildable -Template $_.template) })
    }
    $out += @(Get-DuneCharacterAppearanceCatalog)
    foreach ($entry in $out) {
        $entry.bulk_exclusion = if ($entry.template -eq 'Developer_Storage_Container_Patent') {
            'Developer storage is an individual-grant exception; excluded from All Building Sets.'
        } elseif ($entry.template -in (Get-DuneCosmeticGrantMetadata).unsupported_tokens) {
            'This token has no working research action; excluded from bulk grants.'
        } else { '' }
        $entry.bulk_building_set = $entry.group -like 'Building Sets - *' -and
            $entry.template -ne 'Developer_Storage_Container_Patent'
    }
    $out = @($out | Sort-Object { $_.group }, { $_.name })
    return @{ ok = $true; templates = $out; total = $out.Count }
}

function Get-DuneBuildingSetGrantCatalog {
    param([switch]$NextGen)
    $catalog = Get-DuneCosmeticsCatalog -NextGen:$NextGen
    return @($catalog.templates | Where-Object { $_.bulk_building_set })
}

function Get-DuneSkinGrantCatalog {
    param([ValidateSet('armor','weapon','vehicle','dyes')][string]$Kind)
    $group = switch ($Kind) { 'armor' { 'Armor & Suit Sets' }; 'weapon' { 'Weapon Skins' }; 'vehicle' { 'Vehicle Skins' }; 'dyes' { 'Swatches (Dyes)' } }
    $catalog = Get-DuneCosmeticsCatalog
    return @($catalog.templates | Where-Object { $_.group -eq $group -and -not $_.bulk_exclusion })
}

function Get-DuneHouseSwatchCatalog {
    param([ValidateSet('all','placeables')][string]$Kind = 'all')
    $catalog = Get-DuneCosmeticsCatalog
    return @($catalog.templates |
        Where-Object {
            [string]$_.group -eq 'Swatches (Dyes)' -and
            (
                (
                    $Kind -eq 'all' -and
                    [string]$_.name -match '^House .+ Swatch$'
                ) -or (
                    $Kind -eq 'placeables' -and
                    [string]$_.template -match '_Placeables_Swatch$'
                )
            )
        } |
        Sort-Object { $_.name }, { $_.template })
}

# Stats blob for a freshly-inserted give-item row. The game cannot deserialize an
# item with empty stats ('{}') and silently drops it on zone/login load, so the
# row exists in the DB but never materializes in-game. It also needs the SHAPE
# that matches the item kind:
#   * stackable resources (stack_max > 1, e.g. Copper Ingot, Basalt) require
#     "FItemStackAndDurabilityStats":[[],{"DecayedMaxDurability":0.0}] — without
#     the DecayedMaxDurability key the game drops them (Discord/SpiceSilo report).
#   * equipment / non-stackables use the FCustomizationStats + empty-durability
#     shape, which is the shipped-safe default for everything else.
# Mirrors the proven icehunter port (Add-V6InventoryItem) and app\data\stat-reference.json.
# stack_max comes from gameplay-item-data.json; the dead Test-DuneIsEquipmentCategory
# heuristic is NOT used (its prefix list is never initialized). Returns a bare
# JSON literal (no SQL quoting) — the value is one of two fixed constants.
function Get-DuneItemStatDefaults {
    param([string]$TemplateId)
    if (-not $script:DuneItemStatDefaults) {
        $path=Join-Path $PSScriptRoot '../../data/item-stat-defaults.json'
        $script:DuneItemStatDefaults=(Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).items
    }
    if (-not $TemplateId) { return $null }
    $entry=$script:DuneItemStatDefaults.PSObject.Properties[$TemplateId.ToLowerInvariant()]
    if($entry){return $entry.Value}
    return $null
}

function Get-DuneItemStatDefaultsSql {
    param([ValidateSet('FWeaponItemStats','FFillableItemStats')][string]$Block)
    $null=Get-DuneItemStatDefaults -TemplateId ''
    $map=[ordered]@{}
    foreach($item in $script:DuneItemStatDefaults.PSObject.Properties) {
        $entry=$item.Value.PSObject.Properties[$Block]
        if($entry){$map[$item.Name]=$entry.Value}
    }
    $json=($map | ConvertTo-Json -Depth 10 -Compress).Replace("'","''")
    return "'$json'::jsonb"
}

function Get-DuneGiveItemStatsJson {
    param(
        [string]$TemplateId,
        $Augments = @()
    )
    if (@($Augments).Count -gt 0) {
        $augmented=New-DuneAugmentedItemStatsJson -TemplateId $TemplateId -Augments $Augments
        return Add-DuneItemStatDefaults -TemplateId $TemplateId -StatsJson $augmented
    }
    $stackMax = 0
    if ($TemplateId -and (Get-Command Get-DuneGameplayItemRule -ErrorAction SilentlyContinue)) {
        try {
            $rule = Get-DuneGameplayItemRule -TemplateId $TemplateId
            if ($null -ne $rule -and $null -ne $rule.stack_max) { $stackMax = [int]$rule.stack_max }
        } catch {}
    }
    if ($stackMax -gt 1) {
        return '{"FItemStackAndDurabilityStats":[[],{"DecayedMaxDurability":0.0}]}'
    }
    return Add-DuneItemStatDefaults -TemplateId $TemplateId -StatsJson '{"FCustomizationStats":[[],{}],"FItemStackAndDurabilityStats":[[],{}]}'
}

function Add-DuneItemStatDefaults {
    param([string]$TemplateId,[string]$StatsJson)
    $defaults=Get-DuneItemStatDefaults -TemplateId $TemplateId
    if(-not $defaults){return $StatsJson}
    $stats=$StatsJson | ConvertFrom-Json
    foreach($block in $defaults.PSObject.Properties){
        if(-not $stats.PSObject.Properties[$block.Name]){$stats | Add-Member -NotePropertyName $block.Name -NotePropertyValue $block.Value}
    }
    return ($stats | ConvertTo-Json -Depth 12 -Compress)
}

# Validate a give-item template id before it reaches an INSERT. The game's
# dune.items.template_id is a class string (e.g. CopperBar, Buggy_Booster_Mk6);
# a purely-numeric id ("859") can never resolve, so the row is inserted but the
# item is invisible in-game and dropped on zone/login load. Reject empty and
# numeric ids with a clear message. Non-numeric unknowns are allowed through
# (class strings legitimately exist that aren't in the bundled catalog), since
# numeric is the proven, unambiguous failure mode.
function Test-DuneValidGiveTemplate {
    param([string]$TemplateId)
    $t = if ($null -ne $TemplateId) { $TemplateId.Trim() } else { '' }
    if (-not $t) {
        return @{ ok = $false; error = 'Item id is required.' }
    }
    if ($t -match '^\d+$') {
        return @{ ok = $false; error = "Invalid item id '$t' — expected a class name (e.g. CopperBar), not a number. Pick the item from the search list." }
    }
    return @{ ok = $true }
}

# Classify an inventory item as a normal 'item', an 'emote', or a 'contract'
# (quest) item so the Players view can separate clutter from real gear/loot.
# Emotes and contract turn-in items are not in the catalog metadata (no
# category); a handful of "Contract*" template_ids ARE real catalogued items
# (e.g. ContractSeronVarlinDamasteelSword, a longblade) — those stay 'item'.
function Get-DuneItemKind {
    param([string]$TemplateId)
    if (-not $TemplateId) { return 'item' }
    $rule = Get-DuneGameplayItemRule -TemplateId $TemplateId
    if (-not $rule.category) {
        if ($TemplateId -match 'Emote')        { return 'emote' }
        if ($TemplateId -match '^(D_)?Contract') { return 'contract' }
    }
    return 'item'
}

# Reclassify "*_Schematic" items under schematics/<first-segment> (matches the reference implementation).
function Get-DuneSchematicCategory {
    param([string]$TemplateId, [string]$BaseCategory)
    if (-not $TemplateId.ToLower().EndsWith('_schematic')) { return $BaseCategory }
    $rest = if ($BaseCategory.StartsWith('items/')) { $BaseCategory.Substring(6) } else { $BaseCategory }
    if (-not $rest -or $rest -eq $BaseCategory) { return 'schematics' }
    $idx = $rest.IndexOf('/')
    if ($idx -ne -1) { $rest = $rest.Substring(0, $idx) }
    return "schematics/$rest"
}

# ----------------------------------------------------------------------------
# SQL result helper — turn Invoke-DuneSqlQuery's positional rows into name-keyed
# hashtables so the rest of the code is column-order independent.
# ----------------------------------------------------------------------------
function ConvertTo-DuneRowMaps {
    param($Result)
    $maps = [Collections.Generic.List[object]]::new()
    if (-not $Result -or -not $Result.ok -or -not $Result.columns) { return ,@() }
    $cols = @($Result.columns)
    foreach ($row in @($Result.rows)) {
        $m = @{}
        for ($i = 0; $i -lt $cols.Count; $i++) {
            $m[[string]$cols[$i]] = if ($i -lt $row.Length) { $row[$i] } else { $null }
        }
        $maps.Add($m)
    }
    return ,$maps.ToArray()
}

function ConvertTo-DuneInt {
    param($Value)
    if ($null -eq $Value) { return 0L }
    # Defend against single-element arrays / Object[] coming out of
    # ConvertFrom-Json for ambiguously typed JSON values. PowerShell's
    # [int]@(5) cast is unreliable and [int]$arr fails outright with
    # "Cannot convert ... System.Object[] to System.Int32".
    if ($Value -is [System.Array] -or $Value -is [System.Collections.IList]) {
        $arr = @($Value)
        if ($arr.Count -eq 0) { return 0L }
        $Value = $arr[0]
    }
    $n = 0L
    if ([Int64]::TryParse([string]$Value, [ref]$n)) { return $n }
    return 0L
}

function Test-DuneTruthy {
    param($Value)
    $s = ([string]$Value).Trim().ToLower()
    return ($s -eq 't' -or $s -eq 'true' -or $s -eq '1' -or $s -eq 'yes')
}

# ----------------------------------------------------------------------------
# Market — live SQL (ported from the reference implementation db_market.go), prices stored x0.1
# so multiply by 10; NPC orders are shown as the bot vendor "Duke".
# ----------------------------------------------------------------------------
$script:DuneMarketItemsSql = @'
SELECT
    o.template_id,
    o.quality_level,
    MIN(o.item_price)                                              AS lowest_price,
    COALESCE(SUM(COALESCE(i.stack_size, s.initial_stack_size)), 0) AS total_stock,
    COALESCE(SUM(CASE WHEN o.is_npc_order
        THEN COALESCE(i.stack_size, s.initial_stack_size) ELSE 0 END), 0) AS bot_stock,
    COUNT(*)                                                       AS listing_count
FROM dune.dune_exchange_orders o
JOIN dune.dune_exchange_sell_orders s ON s.order_id = o.id
LEFT JOIN dune.items i ON i.id = o.item_id
GROUP BY o.template_id, o.quality_level
ORDER BY o.template_id, o.quality_level
'@

$script:DuneMarketListingsSql = @'
SELECT
    o.id,
    o.template_id,
    o.is_npc_order,
    COALESCE(ps.character_name, a.class, 'Unknown') AS owner_name,
    o.item_price,
    COALESCE(i.stack_size, s.initial_stack_size)    AS stock,
    COALESCE(o.quality_level, 0)                    AS quality
FROM dune.dune_exchange_orders o
JOIN dune.dune_exchange_sell_orders s ON s.order_id = o.id
LEFT JOIN dune.items i ON i.id = o.item_id
LEFT JOIN dune.actors a ON a.id = o.owner_id
LEFT JOIN dune.player_state ps ON ps.account_id = a.owner_account_id
{0}
ORDER BY o.template_id, o.item_price
'@

$script:DuneMarketSalesSql = @'
SELECT
    f.order_id,
    o.template_id,
    o.is_npc_order,
    COALESCE(ps.character_name, a.class, 'Unknown') AS seller_name,
    o.item_price,
    f.stack_size
FROM dune.dune_exchange_fulfilled_orders f
JOIN dune.dune_exchange_orders o ON o.id = f.order_id
LEFT JOIN dune.actors a ON a.id = o.owner_id
LEFT JOIN dune.player_state ps ON ps.account_id = a.owner_account_id
ORDER BY f.order_id DESC
LIMIT 200
'@

$script:DuneMarketStatsSql = @'
SELECT
    COUNT(*)                                                        AS total_listings,
    COUNT(*) FILTER (WHERE o.is_npc_order)                          AS bot_listings,
    COUNT(*) FILTER (WHERE NOT o.is_npc_order)                      AS player_listings,
    COALESCE(SUM(COALESCE(i.stack_size, s.initial_stack_size)), 0)  AS total_stock,
    COALESCE(SUM(CASE WHEN o.is_npc_order
        THEN COALESCE(i.stack_size, s.initial_stack_size) ELSE 0 END), 0) AS bot_stock,
    COALESCE(SUM(CASE WHEN NOT o.is_npc_order
        THEN COALESCE(i.stack_size, s.initial_stack_size) ELSE 0 END), 0) AS player_stock,
    COUNT(DISTINCT o.template_id)                                   AS unique_items
FROM dune.dune_exchange_orders o
JOIN dune.dune_exchange_sell_orders s ON s.order_id = o.id
LEFT JOIN dune.items i ON i.id = o.item_id
'@

function Get-DuneMarketItemsLive {
    param([string]$Ip, [string]$World)
    $res = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $script:DuneMarketItemsSql -MaxRows 5000 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $script:DuneMarketItemsSql -ReadOnly $true -MaxRows 5000 -TimeoutSec 30
    }
    if (-not $res.ok) { return @{ ok = $false; error = $res.error } }
    $items = @()
    foreach ($r in (ConvertTo-DuneRowMaps -Result $res)) {
        $tmpl = [string]$r['template_id']
        $rule = Get-DuneGameplayItemRule -TemplateId $tmpl
        $cat  = Get-DuneSchematicCategory -TemplateId $tmpl -BaseCategory $rule.category
        $name = Get-DuneGameplayItemName -TemplateId $tmpl
        if ($tmpl.ToLower().EndsWith('_schematic')) { $name += ' (Schematic)' }
        $items += [ordered]@{
            template_id   = $tmpl
            quality       = (ConvertTo-DuneInt $r['quality_level'])
            display_name  = $name
            category      = $cat
            tier          = $rule.tier
            rarity        = $rule.rarity
            lowest_price  = (ConvertTo-DuneInt $r['lowest_price']) * 10
            total_stock   = (ConvertTo-DuneInt $r['total_stock'])
            bot_stock     = (ConvertTo-DuneInt $r['bot_stock'])
            listing_count = (ConvertTo-DuneInt $r['listing_count'])
            icon          = $rule.icon
        }
    }
    return @{ ok = $true; items = $items }
}

# ----------------------------------------------------------------------------
# Cached wrapper for Get-DuneMarketItemsLive. Sort/filter/page requests all
# re-fetch the full ~15k-row set; without this cache, every column sort flip
# in the UI re-hits Postgres for ~1s of SQL + ~0.5s of PS enrichment. With a
# 15 s TTL, subsequent sort/page/filter requests reuse the enriched list and
# the table feels instant.
#
# Cache is bypassed (and replaced on success) when -NoCache is set, which the
# route handler wires up to the ?nocache=1 query param so the Refresh button
# still pulls live data.
# ----------------------------------------------------------------------------
$script:DuneMarketItemsCache         = $null
$script:DuneMarketItemsCacheTtlSec   = 15

function Get-DuneMarketItemsCached {
    param([string]$Ip, [switch]$NoCache)
    $now = [DateTime]::UtcNow
    if (-not $NoCache -and $script:DuneMarketItemsCache -and
        $script:DuneMarketItemsCache.ip -eq $Ip -and
        $script:DuneMarketItemsCache.expiresAt -gt $now) {
        return @{ ok = $true; items = $script:DuneMarketItemsCache.items; cached = $true }
    }
    $live = Get-DuneMarketItemsLive -Ip $Ip
    if ($live.ok) {
        $script:DuneMarketItemsCache = @{
            ip        = $Ip
            items     = $live.items
            expiresAt = $now.AddSeconds($script:DuneMarketItemsCacheTtlSec)
        }
        $live['cached'] = $false
    }
    return $live
}

function Clear-DuneMarketItemsCache { $script:DuneMarketItemsCache = $null }

function Get-DuneMarketListingsLive {
    param([string]$Ip, [string]$TemplateId, [string]$World)
    $where = ''
    if ($TemplateId) {
        $safe = $TemplateId -replace "'", "''"
        $where = "WHERE o.template_id = '$safe'"
    }
    $sql = [string]::Format($script:DuneMarketListingsSql, $where)
    $res = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 5000 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows 5000 -TimeoutSec 30
    }
    if (-not $res.ok) { return @{ ok = $false; error = $res.error } }
    $listings = @()
    foreach ($r in (ConvertTo-DuneRowMaps -Result $res)) {
        $isNpc = Test-DuneTruthy $r['is_npc_order']
        $listings += [ordered]@{
            order_id    = [string]$r['id']
            template_id = [string]$r['template_id']
            owner_type  = if ($isNpc) { 'bot' } else { 'player' }
            # owner_name = actor.class for NPCs (Duke, Revy, etc.) or the
            # character_name fallback for players; never hard-code one bot name.
            owner_name  = [string]$r['owner_name']
            price       = (ConvertTo-DuneInt $r['item_price']) * 10
            stock       = (ConvertTo-DuneInt $r['stock'])
            quality     = (ConvertTo-DuneInt $r['quality'])
        }
    }
    return @{ ok = $true; listings = $listings }
}

function Get-DuneMarketSalesLive {
    param([string]$Ip, [string]$World)
    $res = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $script:DuneMarketSalesSql -MaxRows 500 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $script:DuneMarketSalesSql -ReadOnly $true -MaxRows 500 -TimeoutSec 30
    }
    if (-not $res.ok) { return @{ ok = $false; error = $res.error } }
    $sales = @()
    foreach ($r in (ConvertTo-DuneRowMaps -Result $res)) {
        $isNpc = Test-DuneTruthy $r['is_npc_order']
        $sales += [ordered]@{
            order_id    = [string]$r['order_id']
            template_id = [string]$r['template_id']
            seller_type = if ($isNpc) { 'bot' } else { 'player' }
            seller_name = [string]$r['seller_name']
            price       = (ConvertTo-DuneInt $r['item_price']) * 10
            quantity    = (ConvertTo-DuneInt $r['stack_size'])
        }
    }
    return @{ ok = $true; sales = $sales }
}

function Get-DuneMarketStatsLive {
    param([string]$Ip, [string]$World)
    $res = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $script:DuneMarketStatsSql -MaxRows 1 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $script:DuneMarketStatsSql -ReadOnly $true -MaxRows 1 -TimeoutSec 30
    }
    if (-not $res.ok) { return @{ ok = $false; error = $res.error } }
    $maps = ConvertTo-DuneRowMaps -Result $res
    if ($maps.Count -lt 1) {
        if ($World) { return @{ ok = $false; error = 'The selected market returned no totals.' } }
        return @{ ok = $true; stats = (Get-DuneMarketDemoStats) }
    }
    $r = $maps[0]
    return @{ ok = $true; stats = [ordered]@{
        total_listings  = (ConvertTo-DuneInt $r['total_listings'])
        bot_listings    = (ConvertTo-DuneInt $r['bot_listings'])
        player_listings = (ConvertTo-DuneInt $r['player_listings'])
        total_stock     = (ConvertTo-DuneInt $r['total_stock'])
        bot_stock       = (ConvertTo-DuneInt $r['bot_stock'])
        player_stock    = (ConvertTo-DuneInt $r['player_stock'])
        unique_items    = (ConvertTo-DuneInt $r['unique_items'])
    } }
}

# Category tree derived from the bundled item catalog.
function Get-DuneMarketCategories {
    Initialize-DuneGameplayItemData
    $seen = @{}
    foreach ($k in $script:DuneGameplayItemRules.Keys) {
        $rule = $script:DuneGameplayItemRules[$k]
        if (-not $rule.category) { continue }
        $cat = Get-DuneSchematicCategory -TemplateId $k -BaseCategory $rule.category
        $seen[$cat] = $true
    }
    return @($seen.Keys | Sort-Object)
}

# Flat catalog (template_id + display_name) for autocomplete / disabled-items.
function Get-DuneMarketCatalog {
    Initialize-DuneGameplayItemData
    $out = @()
    $seen = @{}
    foreach ($k in $script:DuneGameplayItemRules.Keys) {
        $rule = $script:DuneGameplayItemRules[$k]
        $name = if ($rule.name) { $rule.name } else { $k }
        $seen[$k.ToLower()] = $true
        $out += [ordered]@{ template_id = $k; display_name = $name }
    }
    foreach ($k in $script:DuneGameplayItemNames.Keys) {
        if (-not $seen.ContainsKey($k.ToLower())) {
            $out += [ordered]@{ template_id = $k; display_name = $script:DuneGameplayItemNames[$k] }
        }
    }
    return $out
}

# ----------------------------------------------------------------------------
# In-Go filtering / pagination for the aggregated items list (handleMarketItems).
# ----------------------------------------------------------------------------
function Select-DuneMarketItems {
    param(
        [object[]]$Items,
        [string]$Search, [string]$Category, [string]$Tier, [string]$Rarity, [string]$Owner,
        [string]$SortBy, [string]$SortDir,
        [int]$Page = 0, [int]$Limit = 100
    )
    # NB: PowerShell variable names are case-insensitive, so a local named
    # $search would alias (and clobber) the $Search parameter. Use a distinct
    # name so the incoming term survives.
    $searchLc = ''
    if ($Search) { $searchLc = $Search.ToLower() }
    $filtered = @()
    foreach ($it in $Items) {
        if ($searchLc) {
            if (-not ([string]$it.display_name).ToLower().Contains($searchLc) -and
                -not ([string]$it.template_id).ToLower().Contains($searchLc)) { continue }
        }
        if ($Category -and -not ([string]$it.category).StartsWith($Category)) { continue }
        if ($Tier) {
            $t = 0; if ([int]::TryParse($Tier, [ref]$t) -and $it.tier -ne $t) { continue }
        }
        if ($Rarity -and -not ([string]$it.rarity -ieq $Rarity)) { continue }
        if ($Owner -eq 'bot' -and $it.bot_stock -eq 0) { continue }
        if ($Owner -eq 'player' -and ($it.total_stock - $it.bot_stock) -eq 0) { continue }
        $filtered += $it
    }

    # Optional sort across the full filtered set (before pagination so it
    # orders every match, not just the current page).
    $valid = @('display_name','category','tier','rarity','lowest_price','total_stock','listing_count')
    if ($SortBy -and ($valid -contains $SortBy)) {
        $desc = ($SortDir -ieq 'desc')
        if ($SortBy -eq 'rarity') {
            $rank = @{ common = 1; uncommon = 2; rare = 3; epic = 4; legendary = 5 }
            $filtered = @($filtered | Sort-Object -Descending:$desc -Property @{ Expression = {
                $k = ([string]$_.rarity).ToLower(); if ($rank.ContainsKey($k)) { $rank[$k] } else { 0 } } })
        }
        elseif (@('tier','lowest_price','total_stock','listing_count') -contains $SortBy) {
            $key = $SortBy
            $filtered = @($filtered | Sort-Object -Descending:$desc -Property @{ Expression = { [double]$_.$key } })
        }
        else {
            $key = $SortBy
            $filtered = @($filtered | Sort-Object -Descending:$desc -Property @{ Expression = { ([string]$_.$key).ToLower() } })
        }
    }

    if ($Limit -le 0 -or $Limit -gt 500) { $Limit = 100 }
    if ($Page -lt 0) { $Page = 0 }
    $total = $filtered.Count
    $start = $Page * $Limit
    if ($start -ge $total) { $start = $total }
    $end = [Math]::Min($start + $Limit, $total)
    $pageItems = if ($end -gt $start) { $filtered[$start..($end - 1)] } else { @() }
    return @{ items = @($pageItems); total = $total; page = $Page; limit = $Limit }
}

# ----------------------------------------------------------------------------
# Demo datasets — used when the live DB is unreachable or ?demo=1 is requested.
# Crafted to look like a real Duke-run exchange so the showcase is meaningful.
# ----------------------------------------------------------------------------
function Get-DuneMarketDemoItems {
    @(
        [ordered]@{ template_id='Stillsuit_T4'; quality=3; display_name='Stillsuit Mk4'; category='items/garment/utilitywearables'; tier=4; rarity='rare'; lowest_price=42000; total_stock=18; bot_stock=12; listing_count=5; icon='' }
        [ordered]@{ template_id='Radiation_Suit'; quality=2; display_name='Radiation Suit Mk4'; category='items/garment/utilitywearables'; tier=4; rarity='uncommon'; lowest_price=121400; total_stock=7; bot_stock=7; listing_count=2; icon='' }
        [ordered]@{ template_id='Maula_Pistol'; quality=4; display_name='Maula Pistol'; category='items/weapons/sidearm'; tier=5; rarity='epic'; lowest_price=287500; total_stock=4; bot_stock=2; listing_count=3; icon='' }
        [ordered]@{ template_id='Spice_Melange'; quality=0; display_name='Spice Melange'; category='items/resources/refined'; tier=3; rarity='common'; lowest_price=950; total_stock=12400; bot_stock=8200; listing_count=14; icon='' }
        [ordered]@{ template_id='Plasteel_Plate'; quality=1; display_name='Plasteel Plate'; category='items/resources/components'; tier=2; rarity='common'; lowest_price=320; total_stock=5600; bot_stock=3100; listing_count=9; icon='' }
        [ordered]@{ template_id='Compactor_Schematic'; quality=0; display_name='Compactor (Schematic)'; category='schematics/utility'; tier=3; rarity='rare'; lowest_price=64000; total_stock=3; bot_stock=3; listing_count=1; icon='' }
        [ordered]@{ template_id='Cutteray'; quality=3; display_name='Cutteray'; category='items/tools/mining'; tier=4; rarity='uncommon'; lowest_price=58800; total_stock=9; bot_stock=4; listing_count=4; icon='' }
        [ordered]@{ template_id='Hagal_Crystal'; quality=0; display_name='Hagal Crystal'; category='items/resources/raw'; tier=5; rarity='legendary'; lowest_price=4200; total_stock=860; bot_stock=600; listing_count=7; icon='' }
    )
}

function Get-DuneMarketDemoListings {
    param([string]$TemplateId)
    $all = @(
        [ordered]@{ order_id='demo-1001'; template_id='Stillsuit_T4'; owner_type='bot'; owner_name='Duke'; price=42000; stock=12; quality=3 }
        [ordered]@{ order_id='demo-1002'; template_id='Stillsuit_T4'; owner_type='player'; owner_name='Duncan Idaho'; price=45500; stock=6; quality=2 }
        [ordered]@{ order_id='demo-1003'; template_id='Maula_Pistol'; owner_type='bot'; owner_name='Duke'; price=287500; stock=2; quality=4 }
        [ordered]@{ order_id='demo-1004'; template_id='Maula_Pistol'; owner_type='player'; owner_name='Gurney Halleck'; price=310000; stock=2; quality=4 }
        [ordered]@{ order_id='demo-1005'; template_id='Spice_Melange'; owner_type='bot'; owner_name='Duke'; price=950; stock=8200; quality=0 }
        [ordered]@{ order_id='demo-1006'; template_id='Spice_Melange'; owner_type='player'; owner_name='Stilgar'; price=1010; stock=4200; quality=0 }
        [ordered]@{ order_id='demo-1007'; template_id='Plasteel_Plate'; owner_type='bot'; owner_name='Duke'; price=320; stock=3100; quality=1 }
    )
    if ($TemplateId) { return @($all | Where-Object { $_.template_id -eq $TemplateId }) }
    return $all
}

function Get-DuneMarketDemoSales {
    @(
        [ordered]@{ order_id='demo-sale-9007'; template_id='Spice_Melange'; seller_type='bot'; seller_name='Duke'; price=950; quantity=500 }
        [ordered]@{ order_id='demo-sale-9006'; template_id='Stillsuit_T4'; seller_type='bot'; seller_name='Duke'; price=42000; quantity=1 }
        [ordered]@{ order_id='demo-sale-9005'; template_id='Plasteel_Plate'; seller_type='bot'; seller_name='Duke'; price=320; quantity=200 }
        [ordered]@{ order_id='demo-sale-9004'; template_id='Maula_Pistol'; seller_type='bot'; seller_name='Duke'; price=287500; quantity=1 }
        [ordered]@{ order_id='demo-sale-9003'; template_id='Cutteray'; seller_type='bot'; seller_name='Duke'; price=58800; quantity=1 }
    )
}

function Get-DuneMarketDemoStats {
    [ordered]@{
        total_listings  = 45
        bot_listings    = 31
        player_listings = 14
        total_stock     = 18883
        bot_stock       = 12914
        player_stock    = 5969
        unique_items    = 8
    }
}

# ----------------------------------------------------------------------------
# Market Bot (Duke) — HTTP proxy to the external bot service.
# ----------------------------------------------------------------------------
function Get-DuneMarketBotConfig {
    $cfg = Read-DuneConfig
    $addr = if ($cfg.Contains('MarketBotAddr')) { [string]$cfg['MarketBotAddr'] } else { '' }
    $token = if ($cfg.Contains('MarketBotToken')) { [string]$cfg['MarketBotToken'] } else { '' }
    return @{ addr = $addr.TrimEnd('/'); token = $token }
}

function Invoke-DuneMarketBot {
    param(
        [ValidateSet('GET','PUT','POST')][string]$Method = 'GET',
        [string]$Path,
        $Body
    )
    $bot = Get-DuneMarketBotConfig
    if (-not $bot.addr) { return @{ ok = $false; status = 503; error = 'market_bot_addr not configured' } }
    $headers = @{}
    if ($bot.token) { $headers['Authorization'] = "Bearer $($bot.token)" }
    $uri = "$($bot.addr)$Path"
    try {
        $params = @{ Uri = $uri; Method = $Method; Headers = $headers; TimeoutSec = 10 }
        if ($null -ne $Body -and $Method -ne 'GET') {
            $params['Body'] = ($Body | ConvertTo-Json -Depth 12 -Compress)
            $params['ContentType'] = 'application/json'
        }
        $resp = Invoke-RestMethod @params
        return @{ ok = $true; data = $resp }
    } catch {
        return @{ ok = $false; status = 503; error = $_.Exception.Message }
    }
}

function Get-DuneMarketBotDemoStatus {
    [ordered]@{
        running       = $true
        uptime        = 48213
        last_list_tick = (Get-Date).ToUniversalTime().AddSeconds(-42).ToString('o')
        last_buy_tick  = (Get-Date).ToUniversalTime().AddSeconds(-117).ToString('o')
        listing_count = 31
        balance       = 18430000
        error_count   = 0
        error         = ''
        source        = 'demo'
    }
}

function Get-DuneMarketBotDemoConfig {
    [ordered]@{
        enabled            = $true
        list_tick_interval = 60
        buy_tick_interval  = 120
        buy_threshold      = 0.85
        max_buys_per_tick  = 25
        listings_per_grade = 3
        rarity_multipliers = [ordered]@{ common = 1.0; uncommon = 1.15; rare = 1.4; epic = 1.8; legendary = 2.5 }
        vendor_multipliers = [ordered]@{ default = 0.9 }
        grade_multipliers  = @(1.0, 1.1, 1.25, 1.45, 1.7)
        disabled_items     = @('Spice_Melange_Raw', 'Test_Item')
    }
}

# ----------------------------------------------------------------------------
# Top-level status: is the live game DB reachable, is the bot reachable.
# ----------------------------------------------------------------------------
function Get-DuneGameplayStatus {
    param([string]$World)
    if ($World) {
        $available = $false
        $message = 'PostgreSQL is unavailable in the selected NextGen guest.'
        try {
            $probe = Invoke-DuneWorldListQuery -World $World -Sql 'SELECT 1;' -MaxRows 1 -TimeoutSec 5
            $available = [bool]($probe.ok -and $probe.rowCount -eq 1)
            if ($available) { $message = 'Connected to the selected NextGen game database.' }
        } catch {}
        $enabled = [bool](Read-DuneBotConfig -World $World).enabled
        return @{db_available=$available;db_message=$message;bot_configured=$true;bot_reachable=($available -and $enabled);source='live'}
    }
    $ctx = Get-DuneDbContext
    $botEnabled = $false
    try { if (Get-Command Read-DuneBotConfig -ErrorAction SilentlyContinue) { $botEnabled = [bool](Read-DuneBotConfig).enabled } } catch {}
    return [ordered]@{
        db_available   = [bool]$ctx.ok
        db_message     = if ($ctx.ok) { 'Connected to live game database.' } else { [string]$ctx.message }
        bot_configured = $true
        bot_reachable  = $botEnabled
        source         = if ($ctx.ok) { 'live' } else { 'demo' }
    }
}
