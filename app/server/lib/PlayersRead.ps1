# PlayersRead.ps1 — v11.5.9 read endpoints ported from the reference implementation §1.
# Each Get-Dune* returns @{ ok=$true|$false; <payload-key>=...; error?=... }.
# Routes wrap with Invoke-DunePlayerReadRoute (live + demo fallback).
#
# Catalogs (keystones, tags, presets) come from app/data/dune-*.json,
# loaded lazily and cached for the life of the process.

# ----- Catalog loaders -----------------------------------------------------

$script:DuneKeystoneCatalog   = $null  # hashtable game row name -> reward definition
$script:DuneTagsData          = $null  # @{ContractTags=@{}; ContractAliases=@{}; ...}
$script:DuneProgressionPresetCatalog = $null  # array of preset hashtables

function _Resolve-DuneCatalog {
    param([string]$Filename)
    foreach ($cand in @(
        (Join-Path $PSScriptRoot "..\..\data\$Filename"),
        (Join-Path (Split-Path -Parent $PSScriptRoot) "..\data\$Filename")
    )) {
        $resolved = $null
        try { $resolved = (Resolve-Path -LiteralPath $cand -ErrorAction Stop).Path } catch {}
        if ($resolved) { return $resolved }
    }
    return $null
}

function _Load-DuneKeystoneCatalog {
    if ($null -ne $script:DuneKeystoneCatalog) { return }
    $script:DuneKeystoneCatalog = @{}
    $p = _Resolve-DuneCatalog 'dune-keystones.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        foreach ($prop in $json.PSObject.Properties) {
            $v = $prop.Value
            $script:DuneKeystoneCatalog[$prop.Name] = @{
                track = [string]$v.track
                name  = [string]$v.name
                level = [int]$v.level
                cost  = [int]$v.cost
                player_tags = @($v.player_tags | Where-Object { $_ } | ForEach-Object { [string]$_ })
                recipes = @($v.recipes | Where-Object { $_ } | ForEach-Object { @{ id = [string]$_.id; quality = [int]$_.quality; uses = [int]$_.uses } })
            }
        }
    } catch {}
}

function _Load-DuneTagsData {
    if ($null -ne $script:DuneTagsData) { return }
    $script:DuneTagsData = @{
        contractTags         = @{}
        contractAliases      = @{}
        contractNames        = @{}
        contractChains       = @{}
        contractSkillGrants  = @{}
        contractRemoveTags   = @{}
        jobSkillBlocks       = @{}
        jobAllModules        = @{}
        journeyNodeTags      = @{}
    }
    $p = _Resolve-DuneCatalog 'dune-tags.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        $map = @{
            'contract_tags'         = 'contractTags'
            'contract_aliases'      = 'contractAliases'
            'contract_names'        = 'contractNames'
            'contract_chains'       = 'contractChains'
            'contract_skill_grants' = 'contractSkillGrants'
            'contract_remove_tags'  = 'contractRemoveTags'
            'job_skill_blocks'      = 'jobSkillBlocks'
            'job_all_modules'       = 'jobAllModules'
            'journey_node_tags'     = 'journeyNodeTags'
        }
        foreach ($srcKey in $map.Keys) {
            $dstKey = $map[$srcKey]
            if ($json.PSObject.Properties[$srcKey]) {
                foreach ($prop in $json.$srcKey.PSObject.Properties) {
                    $val = $prop.Value
                    if ($val -is [string]) {
                        $script:DuneTagsData[$dstKey][$prop.Name] = [string]$val
                    } else {
                        $script:DuneTagsData[$dstKey][$prop.Name] = @($val)
                    }
                }
            }
        }
    } catch {}
}

function _Load-DuneProgressionPresetCatalog {
    if ($null -ne $script:DuneProgressionPresetCatalog) { return }
    $script:DuneProgressionPresetCatalog = @()
    $p = _Resolve-DuneCatalog 'dune-progression-presets.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
        $list = @()
        foreach ($entry in $json) {
            $list += @{
                id          = [string]$entry.id
                name        = [string]$entry.name
                description = [string]$entry.description
                node_count  = [int]$entry.node_count
                nodes       = @($entry.nodes)
                contracts   = @($entry.contracts | Where-Object { $_ })
            }
        }
        $script:DuneProgressionPresetCatalog = $list
    } catch {}
}

function Get-DuneKeystoneCatalog {
    _Load-DuneKeystoneCatalog
    return $script:DuneKeystoneCatalog
}

function Get-DuneProgressionPresetCatalog {
    _Load-DuneProgressionPresetCatalog
    return $script:DuneProgressionPresetCatalog
}

# Convert Funcom's persisted House Swatch IDs back to the grant-token template
# exposed by the catalog. These IDs use four prefix families and retain several
# shipped spelling inconsistencies.
function ConvertFrom-DuneHouseSwatchCustomizationId {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    if ($Value -notmatch '^(?<prefix>HArmCharDyepack|LArmCharDyepack|StillSCharDyepack|PlaceableDyePack)(?<house>[A-Za-z0-9]+)$') {
        return ''
    }

    $prefix = [string]$Matches['prefix']
    $house = [string]$Matches['house']
    if ($house -ieq 'Talgari') { $house = 'Taligari' }
    if ($prefix -ieq 'PlaceableDyePack' -and $house -ieq 'Wayku') { $house = 'Wakyu' }

    $kind = switch -Regex ($prefix) {
        '^HArmCharDyepack$'   { 'HeavyArmor'; break }
        '^LArmCharDyepack$'   { 'LightArmor'; break }
        '^StillSCharDyepack$' { 'Stillsuit'; break }
        '^PlaceableDyePack$'  { 'Placeables'; break }
        default               { return '' }
    }
    return "${house}_${kind}_Swatch"
}

# Convert both persisted customization IDs and grant-wrapper catalog entries to
# the same semantic key. Funcom changes word order, abbreviates vehicle names,
# stores armor slots instead of set wrappers, and occasionally ships typos.
function Get-DuneCosmeticCanonicalKey {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }

    $houseSwatchTemplate = ConvertFrom-DuneHouseSwatchCustomizationId -Value $Value
    if ($houseSwatchTemplate) { $Value = $houseSwatchTemplate }

    $expanded = $Value -replace '^(?i:MTX)_B\d+C\d+_', 'MTX_'
    $expanded = $expanded -creplace '([a-z0-9])([A-Z])', '$1_$2'
    $tokens = @($expanded.ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_ })
    $isMtx = $tokens -contains 'mtx'
    $normalized = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($token in $tokens) {
        if ($token -match '^(?<word>[a-z]+)\d+$') { $token = $Matches['word'] }
        if ($token -match '^\d+$') { continue }
        if ($token -in @(
            'all', 'customization', 'd', 'dyepack', 'free', 'mesh', 'mtx',
            'set', 'swatch', 'variant',
            'boots', 'bottom', 'footwear', 'gloves', 'headwear', 'helmet',
            'mask', 'shoes', 'top'
        )) { continue }
        if ($isMtx -and $token -match '^b\d+c\d+$') { continue }

        $canonical = switch ($token) {
            'artreides' { 'atreides' }
            'atre'      { 'atreides' }
            'hark'      { 'harkonnen' }
            'light'     { 'scout' }
            'medium'    { 'assault' }
            'nomad'     { 'raider' }
            'orni'      { 'ornithopter' }
            'smug'      { 'smuggler' }
            'smuggler'  { 'contraband' }
            default     { $token }
        }
        [void]$normalized.Add($canonical)
    }
    return (@($normalized | Sort-Object) -join '|')
}

function Get-DuneCosmeticSlot {
    param([string]$Value)
    if ($Value -match '_(Top|Torso|Bottom|Boots|Footwear|Gloves|Helmet|Head)(?:_MeshVariant)?$') {
        switch ($Matches[1].ToLowerInvariant()) {
            'torso' { return 'top' }; 'footwear' { return 'boots' }; 'head' { return 'helmet' }
            default { return $Matches[1].ToLowerInvariant() }
        }
    }
    return ''
}

function Add-DuneCosmeticCatalogOwnership {
    param(
        [Parameter(Mandatory)]$Owned,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$CustomizationIds
    )
    if (-not (Get-Command Get-DuneCosmeticsCatalog -ErrorAction SilentlyContinue)) { return }
    $catalog = Get-DuneCosmeticsCatalog
    $aliases = (Get-DuneCosmeticGrantMetadata).customization_aliases
    $persisted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in $CustomizationIds) { [void]$persisted.Add($id) }
    foreach ($property in $aliases.PSObject.Properties) {
        $required = @($property.Value)
        if ($required.Count -gt 0 -and @($required | Where-Object { -not $persisted.Contains([string]$_) }).Count -eq 0) {
            [void]$Owned.Add([string]$property.Name)
        }
    }
    $byKey = @{}
    foreach ($entry in @($catalog.templates)) {
        if ($entry.grant_method -eq 'character') {
            $required = @($entry.customization_ids)
            if ($required.Count -gt 0 -and @($required | Where-Object { -not $persisted.Contains([string]$_) }).Count -eq 0) { [void]$Owned.Add([string]$entry.template) }
            continue
        }
        # Explicit set aliases require every slot, never just one matching slot.
        if ($aliases.PSObject.Properties.Name -contains [string]$entry.template) { continue }
        foreach ($source in @([string]$entry.template, [string]$entry.name)) {
            $key = Get-DuneCosmeticCanonicalKey -Value $source
            if (-not $key) { continue }
            $slot = Get-DuneCosmeticSlot -Value ([string]$entry.template)
            if ($slot) { $key += "|slot:$slot" }
            if (-not $byKey.ContainsKey($key)) {
                $byKey[$key] = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            }
            [void]$byKey[$key].Add([string]$entry.template)
        }
    }
    foreach ($id in $CustomizationIds) {
        $key = Get-DuneCosmeticCanonicalKey -Value $id
        if (-not $key) { continue }
        $keys = @($key)
        $slot = Get-DuneCosmeticSlot -Value $id
        if ($slot) { $keys += "${key}|slot:$slot" }
        foreach ($candidate in $keys) {
            if (-not $byKey.ContainsKey($candidate)) { continue }
            foreach ($template in $byKey[$candidate]) { [void]$Owned.Add([string]$template) }
        }
    }
}

# Read every cosmetic/building unlock already associated with a character.
# Appearance customizations persist on the pawn actor, building unlocks persist
# on building_progression, and newly granted unlock items can remain in inventory
# until the game consumes them. Returning their union prevents duplicate grants.
function Get-DunePlayerOwnedCosmeticsLive {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }

    $sql = @"
SELECT
  COALESCE((
    SELECT jsonb_agg(DISTINCT elem->>'m_CustomizationId')
    FROM dune.actors a
    CROSS JOIN LATERAL jsonb_array_elements(
      COALESCE(a.properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList,m_UnlockedCustomizationIds}', '[]'::jsonb)
    ) elem
    WHERE a.id = ps.player_pawn_id
  ), '[]'::jsonb)::text AS customizations,
  COALESCE(to_jsonb(bp.learned_building_sets), '[]'::jsonb)::text AS building_sets,
  COALESCE(to_jsonb(bp.new_buildable_pieces), '[]'::jsonb)::text AS buildable_pieces,
  COALESCE((
    SELECT jsonb_agg(DISTINCT i.template_id)
    FROM dune.inventories inv
    JOIN dune.items i ON i.inventory_id = inv.id
    WHERE inv.actor_id = ps.player_pawn_id
  ), '[]'::jsonb)::text AS pending_items
FROM dune.player_state ps
LEFT JOIN dune.building_progression bp ON bp.character_id = ps.id
WHERE ps.account_id = $AccountId::bigint
LIMIT 1;
"@
    $r = if ($World) {
        (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload @{
            sql=$sql; readOnly=$true; maxRows=1; timeoutSec=20
        }).query
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows 1 -TimeoutSec 20
    }
    if (-not $r.ok) { return @{ ok = $false; error = "read cosmetic ownership: $($r.error)" } }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) {
        return @{ ok = $true; account_id = $AccountId; owned = @(); unlocked = @(); pending = @(); total = 0 }
    }

    $owned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $customizationIds = [System.Collections.Generic.List[string]]::new()
    $unlocked = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $pending = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($column in @('customizations', 'building_sets', 'buildable_pieces', 'pending_items')) {
        try {
            $values = @(([string]$maps[0][$column] | ConvertFrom-Json) | ForEach-Object { [string]$_ })
            foreach ($id in $values) {
                if ([string]::IsNullOrWhiteSpace($id)) { continue }
                [void]$owned.Add($id)
                if ($column -eq 'pending_items') { [void]$pending.Add($id) } else { [void]$unlocked.Add($id) }
                if ($column -eq 'customizations') {
                    $customizationIds.Add($id)
                }
                # Some progression rows use the learned set id while the grant
                # catalog exposes its consumable Patent item form.
                if ($column -in @('building_sets', 'buildable_pieces') -and $id -notmatch '_Patent$') {
                    [void]$owned.Add("${id}_Patent")
                    [void]$unlocked.Add("${id}_Patent")
                }
            }
        } catch {
            return @{ ok = $false; error = "parse cosmetic ownership column '$column': $($_.Exception.Message)" }
        }
    }
    Add-DuneCosmeticCatalogOwnership -Owned $owned -CustomizationIds $customizationIds.ToArray()
    Add-DuneCosmeticCatalogOwnership -Owned $unlocked -CustomizationIds $customizationIds.ToArray()
    $list = @($owned | Sort-Object)
    return @{ ok = $true; account_id = $AccountId; owned = $list; total = $list.Count; unlocked = @($unlocked | Sort-Object); pending = @($pending | Sort-Object) }
}

# NPE (tutorial) completion nodes — the full DA_MQ_ANewBeginning* +
# DA_MQ_NPEAutocompleted* subtree captured live from a completed character.
# Setting complete_condition_state + reveal_condition_state to true on every
# node in this list, PLUS applying the NPE.HasCompletedNPE tag, matches the
# state the game writes when a player picks "Skip Tutorial" at character
# creation (unlocks Advanced_*_Fabricator patents + tutorial-gated tech).
$script:DuneNpeCompletionNodes = $null

function _Load-DuneNpeCompletionNodes {
    if ($null -ne $script:DuneNpeCompletionNodes) { return }
    $script:DuneNpeCompletionNodes = @()
    $p = _Resolve-DuneCatalog 'dune-npe-completion-nodes.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($json.nodes) {
            $script:DuneNpeCompletionNodes = @($json.nodes | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
    } catch {}
}

function Get-DuneNpeCompletionNodes {
    _Load-DuneNpeCompletionNodes
    return $script:DuneNpeCompletionNodes
}

# Skills catalog — every skill ModuleData key (Skills.Ability.* / Skills.Key.* /
# Skills.Passive.* etc.) captured live from a fully-unlocked reference character.
# Applied by Grant All Skills as {"SkillPointsSpent": 1} onto
# FLevelComponent[1].ModuleData. Static content — same set for every character
# in Dune Awakening.
$script:DuneSkillsCatalog = $null

function _Load-DuneSkillsCatalog {
    if ($null -ne $script:DuneSkillsCatalog) { return }
    $script:DuneSkillsCatalog = @()
    $p = _Resolve-DuneCatalog 'dune-skills-catalog.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($json.keys) {
            $script:DuneSkillsCatalog = @($json.keys | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
    } catch {}
}

function Get-DuneSkillsCatalog {
    _Load-DuneSkillsCatalog
    return $script:DuneSkillsCatalog
}

# Tech catalog — every ItemKey (BLD_* / RCP_* / DA_GRP_*) that appears in
# m_TechKnowledgeData on a fully-unlocked reference character. Applied by
# Grant All Tech Recipes as UnlockedState=Purchased entries. Static content.
$script:DuneTechCatalog = $null

function _Load-DuneTechCatalog {
    if ($null -ne $script:DuneTechCatalog) { return }
    $script:DuneTechCatalog = @()
    $p = _Resolve-DuneCatalog 'dune-tech-catalog.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($json.item_keys) {
            $script:DuneTechCatalog = @($json.item_keys | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
    } catch {}
}

function Get-DuneTechCatalog {
    _Load-DuneTechCatalog
    return $script:DuneTechCatalog
}

function Get-DuneTagsData {
    _Load-DuneTagsData
    return $script:DuneTagsData
}

# Full gameplay-tag universe extracted from the live server's
# DuneSandbox/Config/DefaultGameplayTags.ini (~4000 tags). Bundled so the Tags
# editor typeahead can search every real tag, not just the curated subset.
function _Load-DuneGameplayTagCatalog {
    if ($null -ne $script:DuneGameplayTagCatalog) { return }
    $script:DuneGameplayTagCatalog = @()
    $p = _Resolve-DuneCatalog 'dune-gameplay-tags.json'
    if (-not $p) { return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        if ($json.PSObject.Properties['tags']) {
            $script:DuneGameplayTagCatalog = @($json.tags | ForEach-Object { [string]$_ } | Where-Object { $_ })
        }
    } catch {}
}

function Get-DuneGameplayTagCatalog {
    _Load-DuneGameplayTagCatalog
    return $script:DuneGameplayTagCatalog
}

# ----- §1.0b GET /tags/catalog --------------------------------------------
# The full player-relevant gameplay-tag universe, from the bundled catalog
# (dune-gameplay-tags.json, ~3600 tags extracted from the live image's
# DefaultGameplayTags.ini, engine-internal namespaces dropped). Falls back to
# the curated journey_node_tags + contract_tags subset if the file is absent.
# Used by the player Tags editor typeahead; the frontend derives a friendly
# label + category from each raw tag. `completable` flags the DA_* journey
# nodes that can actually be completed via the journey API.
function Get-DuneTagCatalog {
    $full = Get-DuneGameplayTagCatalog
    if ($full -and $full.Count -gt 0) {
        $list = @($full | Sort-Object)
    } else {
        $tags = Get-DuneTagsData
        $set = @{}
        foreach ($k in $tags.journeyNodeTags.Keys) {
            foreach ($t in @($tags.journeyNodeTags[$k])) { $s = [string]$t; if ($s) { $set[$s] = $true } }
        }
        foreach ($k in $tags.contractTags.Keys) {
            foreach ($t in @($tags.contractTags[$k])) { $s = [string]$t; if ($s) { $set[$s] = $true } }
        }
        $list = @($set.Keys | Sort-Object)
    }
    $tagsData = Get-DuneTagsData
    $completable = @($tagsData.journeyNodeTags.Keys | Sort-Object)
    return @{ ok = $true; tags = $list; total = $list.Count; completable = $completable }
}

# ----- §1.1 GET /players/online -------------------------------------------
function Get-DunePlayersOnlineLive {
    param([string]$Ip)
    $sql = @'
SELECT ps.player_controller_id::text AS pid,
       COALESCE(ps.character_name, '') AS name,
       COALESCE(a.map, '') AS map,
       ps.online_status::text AS status,
       COALESCE(to_char(ps.last_avatar_activity AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS'), '') AS last_seen
FROM dune.player_state ps
LEFT JOIN dune.actors a ON a.id = ps.player_controller_id
ORDER BY ps.online_status DESC, ps.last_avatar_activity DESC;
'@
    $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows 5000 -TimeoutSec 20
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $list += @{
            player_id = [int64](ConvertTo-DuneInt $row['pid'])
            name      = [string]$row['name']
            map       = [string]$row['map']
            status    = [string]$row['status']
            last_seen = [string]$row['last_seen']
        }
    }
    return @{ ok = $true; players = $list; total = $list.Count }
}

# ----- §1.2 GET /players/factions -----------------------------------------
function Get-DunePlayerFactionsLive {
    param([string]$Ip, [string]$World)
    $scripId = if ($World) { 'HouseCredit' } else { Resolve-DuneScripCurrencyId -Ip $Ip }
    $scripCurrencySql = if ($World) { "'HouseCredit'::dune.virtualwallettype" } else { Get-DuneScripCurrencySqlExpression -Ip $Ip }
    if ($null -eq $scripCurrencySql) { return @{ ok = $false; error = 'Could not resolve the Scrip currency on this server.' } }
    $sql = @"
SELECT pfr.actor_id::text AS aid,
       pfr.faction_id::int AS fid,
       f.name AS fname,
       pfr.reputation_amount AS rep,
       COALESCE(vcb.balance, 0) AS scrips
FROM dune.player_faction_reputation pfr
JOIN dune.factions f ON f.id = pfr.faction_id
LEFT JOIN dune.player_virtual_currency_balances vcb
    ON vcb.player_controller_id = pfr.actor_id
   AND vcb.currency_id = $scripCurrencySql
ORDER BY pfr.actor_id, pfr.faction_id;
"@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 5000 -TimeoutSec 20
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 5000 -TimeoutSec 20
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $list += @{
            actor_id     = [int64](ConvertTo-DuneInt $row['aid'])
            faction_id   = [int](ConvertTo-DuneInt $row['fid'])
            faction_name = [string]$row['fname']
            reputation   = [int](ConvertTo-DuneInt $row['rep'])
            scrips       = [int64](ConvertTo-DuneInt $row['scrips'])
        }
    }
    return @{ ok = $true; factions = $list; scrip_currency_id = $scripId }
}

# ----- §1.3 GET /players/specs --------------------------------------------
function Get-DunePlayerSpecsLive {
    param([string]$Ip, [string]$World)
    $sql = @'
SELECT player_id::text AS pid, track_type::text AS track, xp_amount AS xp, level AS lvl
FROM dune.specialization_tracks
ORDER BY player_id, track_type;
'@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 20000 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 20000 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $lvl = 0.0
        [void][double]::TryParse([string]$row['lvl'], [ref]$lvl)
        $list += @{
            player_id  = [int64](ConvertTo-DuneInt $row['pid'])
            track_type = [string]$row['track']
            xp         = [int](ConvertTo-DuneInt $row['xp'])
            level      = $lvl
        }
    }
    return @{ ok = $true; specs = $list }
}

# ----- §1.4 GET /players/{id}/journey -------------------------------------
function Get-DunePlayerJourneyLive {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    # journey_story_node was rekeyed account_id -> character_id in Funcom 1.4.10.0
    # (character_id = dune.player_state.id). The write paths were updated in
    # v12.13.5; this read must resolve the account to its character the same way.
    $sql = @"
SELECT story_node_id AS node_id,
       (complete_condition_state = 'true'::jsonb) AS is_complete,
       (reveal_condition_state   = 'true'::jsonb) AS is_revealed,
       has_pending_reward
FROM dune.journey_story_node
WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id = $AccountId::bigint)
ORDER BY story_node_id;
"@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 5000 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 5000 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $list += @{
            node_id            = [string]$row['node_id']
            is_complete        = ([string]$row['is_complete']).ToLower() -eq 't' -or ([string]$row['is_complete']).ToLower() -eq 'true'
            is_revealed        = ([string]$row['is_revealed']).ToLower() -eq 't' -or ([string]$row['is_revealed']).ToLower() -eq 'true'
            has_pending_reward = ([string]$row['has_pending_reward']).ToLower() -eq 't' -or ([string]$row['has_pending_reward']).ToLower() -eq 'true'
        }
    }
    return @{ ok = $true; nodes = $list; total = $list.Count }
}

# ----- §1.5 GET /players/{id}/export --------------------------------------
function Get-DunePlayerExportLive {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if ($World) {
        $r = (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action player-export -Payload @{accountId=$AccountId}).query
        if (-not $r) { return @{ok=$false;error='NextGen did not return a character export.'} }
        if ($r.truncated) { return @{ok=$false;error='The character export exceeded the allowed response size.'} }
    } else {
        $resolve = Get-DuneRawFuncomId -Ip $Ip -AccountId $AccountId
        if (-not $resolve.ok) { return @{ ok = $false; error = $resolve.error } }
        $funcom = ConvertTo-DuneSqlString $resolve.funcom_id
        # Funcom's exporter creates session-local scratch tables. Keep one stable
        # snapshot and roll the entire transaction back after returning the JSON.
        $sql = "BEGIN ISOLATION LEVEL REPEATABLE READ;`nSET LOCAL statement_timeout='50s';`nSET LOCAL lock_timeout='3s';`nSET LOCAL client_min_messages=warning;`nSELECT dune.character_transfer_export('$funcom')::text AS export_json;`nROLLBACK;"
        $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 60
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    if ($rows.Count -eq 0) { return @{ ok = $false; error = "No export returned for account $AccountId." } }
    $exportJson = [string]$rows[0]['export_json']
    try { $export = $exportJson | ConvertFrom-Json -ErrorAction Stop }
    catch { return @{ ok = $false; error = 'The server returned invalid character export data.' } }
    if (-not $export -or -not $export.PSObject.Properties['entries'] -or @($export.entries).Count -eq 0) {
        return @{ ok = $false; error = 'The server returned an empty character export.' }
    }
    $funcomId = if ($World) { [string]$rows[0]['funcom_id'] } else { $resolve.funcom_id }
    return @{ ok = $true; export_json = $exportJson; account_id = $AccountId; funcom_id = $funcomId }
}

# ----- §1.6 GET /players/{id}/keystones -----------------------------------
function Get-DunePlayerKeystonesLive {
    param([string]$Ip, [long]$PlayerId, [string]$World)
    if ($PlayerId -le 0) { return @{ ok = $false; error = 'player_id is required.' } }
    $sql = "SELECT keystone_id::int AS kid, m.name AS reward_name FROM dune.purchased_specialization_keystones p LEFT JOIN dune.specialization_keystones_map m ON m.id = p.keystone_id WHERE p.player_id = $PlayerId::bigint ORDER BY keystone_id;"
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 1000 -TimeoutSec 15
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 1000 -TimeoutSec 15
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $cat = Get-DuneKeystoneCatalog
    $list = @()
    foreach ($row in $rows) {
        $id = [int](ConvertTo-DuneInt $row['kid'])
        $info = $cat[[string]$row['reward_name']]
        if ($null -ne $info) {
            $list += @{ id = $id; track = $info.track; name = $info.name; level = $info.level; cost = $info.cost }
        } else {
            $list += @{ id = $id; track = 'Unknown'; name = $(if ($row["reward_name"]) { [string]$row["reward_name"] } else { "keystone_$id" }); level = 0; cost = 0 }
        }
    }
    return @{ ok = $true; keystones = $list; total = $list.Count }
}

# ----- §1.7 GET /players/{id}/vehicles ------------------------------------
function Get-DunePlayerVehiclesLive {
    param([string]$Ip, [long]$ControllerId, [string]$World)
    if ($ControllerId -le 0) { return @{ ok = $false; error = 'controller_id is required.' } }
    # Resolve both the account_id and the character_id (player_state.id). Funcom's
    # 1.4.10.0 rekey moved recovered_vehicles/backup_vehicles to character_id.
    $accSql = "SELECT account_id::text AS aid, id::text AS cid FROM dune.player_state WHERE player_controller_id = $ControllerId::bigint LIMIT 1;"
    $query = {
        param($sql,$maxRows,$timeoutSec)
        if ($World) {
            return (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload @{
                sql=$sql; readOnly=$true; maxRows=$maxRows; timeoutSec=$timeoutSec
            }).query
        }
        return Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows $maxRows -TimeoutSec $timeoutSec
    }
    $acc = & $query $accSql 1 10
    if ($World -and -not $acc.ok) { return @{ok=$false; error="Vehicle owner lookup failed: $($acc.error)"} }
    $accountId = 0L
    $characterId = 0L
    if ($acc.ok) {
        $maps = ConvertTo-DuneRowMaps -Result $acc
        if ($maps.Count -ge 1) {
            $accountId = [int64](ConvertTo-DuneInt $maps[0]['aid'])
            $characterId = [int64](ConvertTo-DuneInt $maps[0]['cid'])
        }
    }
    $sql = @"
SELECT pa.actor_id::text AS vid, a.class AS class, COALESCE(a.map, '') AS map,
       COALESCE(rv.chassis_durability::float8, 1.0) AS dur,
       COALESCE(pa.actor_name, rv.vehicle_name, '') AS vname,
       (rv.vehicle_id IS NOT NULL) AS recovered,
       false AS backup
FROM dune.permission_actor pa
JOIN dune.permission_actor_rank par ON par.permission_actor_id = pa.actor_id
JOIN dune.actors a ON a.id = pa.actor_id
LEFT JOIN dune.recovered_vehicles rv ON rv.vehicle_id = pa.actor_id AND rv.character_id = $characterId::bigint
WHERE par.player_id = $ControllerId::bigint AND pa.actor_type = 2
UNION ALL
SELECT a.id::text AS vid, a.class AS class, '' AS map,
       1.0 AS dur, '' AS vname, false AS recovered, true AS backup
FROM dune.backup_vehicles bv
JOIN dune.actors a ON a.id = bv.vehicle_id
WHERE bv.character_id = $characterId::bigint
ORDER BY class;
"@
    $r = & $query $sql 1000 20
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $cls = [string]$row['class']
        $short = $cls
        $dot = $cls.LastIndexOf('.')
        if ($dot -ge 0 -and $dot -lt $cls.Length - 1) { $short = $cls.Substring($dot + 1) }
        $idx = $short.IndexOf("'")
        if ($idx -ge 0) { $short = $short.Substring(0, $idx) }
        $dur = 1.0
        [void][double]::TryParse([string]$row['dur'], [ref]$dur)
        $list += @{
            id                 = [int64](ConvertTo-DuneInt $row['vid'])
            class              = $short
            map                = [string]$row['map']
            chassis_durability = $dur
            vehicle_name       = [string]$row['vname']
            is_recovered       = ([string]$row['recovered']).ToLower() -eq 't' -or ([string]$row['recovered']).ToLower() -eq 'true'
            is_backup          = ([string]$row['backup']).ToLower() -eq 't' -or ([string]$row['backup']).ToLower() -eq 'true'
        }
    }
    return @{ ok = $true; vehicles = $list; total = $list.Count }
}

# ----- §1.8 GET /players/{id}/dungeons ------------------------------------
function Get-DunePlayerDungeonsLive {
    param([string]$Ip, [long]$PlayerId, [string]$World, [switch]$LatestReal)
    if ($PlayerId -le 0) { return @{ ok = $false; error = 'player_id is required.' } }
    $distinct = if ($LatestReal) { 'DISTINCT ON (dc.dungeon_id) ' } else { '' }
    $realOnly = if ($LatestReal) { 'AND NOT (dc.duration_ms = 2147483647 AND dc.players_num = 1)' } else { '' }
    # Funcom writes a row when LogDungeonScaling reports a clear. DST unlocks use a sentinel duration.
    # Completions have no timestamp. The completion ID gives the recorded order.
    $order = if ($LatestReal) { 'dc.dungeon_id, dc.completion_id DESC' } else { 'dc.completion_id DESC' }
    $sql = @"
SELECT ${distinct}dc.dungeon_id, dc.difficulty::text AS difficulty,
       dc.duration_ms::text AS duration_ms,
       dc.players_num::int AS players_num,
       dc.completion_id::text AS completion_id
FROM dune.dungeon_completion_players dcp
JOIN dune.dungeon_completion dc ON dc.completion_id = dcp.completion_id
WHERE dcp.player_id = $PlayerId::bigint $realOnly
ORDER BY $order
LIMIT 100;
"@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 100 -TimeoutSec 15
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 100 -TimeoutSec 15
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    $list = @()
    foreach ($row in $rows) {
        $list += @{
            dungeon_id    = [string]$row['dungeon_id']
            difficulty    = [string]$row['difficulty']
            duration_ms   = [int64](ConvertTo-DuneInt $row['duration_ms'])
            players_num   = [int](ConvertTo-DuneInt $row['players_num'])
            completion_id = [int64](ConvertTo-DuneInt $row['completion_id'])
        }
    }
    return @{ ok = $true; dungeons = $list; total = $list.Count }
}

# ----- §1.9 GET /players/{id}/player-ids ----------------------------------
function Get-DunePlayerIdsLive {
    param([string]$Ip, [long]$ActorId, [string]$World)
    if ($ActorId -le 0) { return @{ ok = $false; error = 'actor_id is required.' } }
    $displayNameSql = if ($World) { "COALESCE(ac.funcom_id::text, '')" } else { "convert_from(e.encrypted_funcom_id, 'UTF8')" }
    $sql = @"
SELECT $displayNameSql AS display_name,
       COALESCE(ac."user", '') AS hex_id,
       e.id::text AS account_id,
       ps.character_name AS char_name,
       ps.online_status::text AS status,
       ps.player_pawn_id::text AS pawn_id,
       ps.player_controller_id::text AS controller_id
FROM dune.encrypted_accounts e
JOIN dune.actors a ON a.owner_account_id = e.id
LEFT JOIN dune.accounts ac ON ac.id = e.id
LEFT JOIN dune.player_state ps ON ps.account_id = e.id
WHERE a.id = $ActorId::bigint
LIMIT 1;
"@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 1 -TimeoutSec 15
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 1 -TimeoutSec 15
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    if ($rows.Count -eq 0) { return @{ ok = $false; error = "No player found for actor $ActorId." } }
    $row = $rows[0]
    return @{
        ok = $true
        actor_id        = $ActorId
        display_name    = [string]$row['display_name']
        hex_id          = [string]$row['hex_id']
        player_id_field = [string]$row['hex_id']
        account_id      = [int64](ConvertTo-DuneInt $row['account_id'])
        character_name  = [string]$row['char_name']
        status          = [string]$row['status']
        pawn_id         = [int64](ConvertTo-DuneInt $row['pawn_id'])
        controller_id   = [int64](ConvertTo-DuneInt $row['controller_id'])
        publish_method  = 'rabbitmqctl eval (user_id=fls)'
    }
}

# ----- §1.10 GET /players/partitions (hardcoded teleport locations) ------

$script:DuneTeleportPartitions = @(
    @{ name = 'Windsack';      x = 974276.75; y = 20084.312;  z = 5112.283  },
    @{ name = 'EcoLabs';       x = 826879.3;  y = -925967.2;  z = 4974.4277 },
    @{ name = 'CrashSite';     x = 330284.22; y = 205236.98;  z = 2251.008  },
    @{ name = 'MediumStarter'; x = 268515.8;  y = 207559.39;  z = 5000.0    },
    @{ name = 'ConvoyAmbush';  x = -920080.0; y = 909620.0;   z = 300.0     },
    @{ name = 'SpiceRaid';     x = 271590.0;  y = -493122.0;  z = 8471.0    },
    @{ name = 'PS5_ESW_0';     x = -113881.4; y = -305252.1;  z = 20864.5   },
    @{ name = 'PS5_ESW_1';     x = -109861.8; y = -307020.0;  z = 21192.9   },
    @{ name = 'PS5_ESW_2';     x = -129029.6; y = -312757.8;  z = 21099.6   },
    @{ name = 'PS5_ESW_3';     x = -117312.0; y = -305453.9;  z = 21649.8   }
)

function Get-DunePartitionsCatalog {
    return @{ ok = $true; partitions = $script:DuneTeleportPartitions; total = $script:DuneTeleportPartitions.Count }
}

# ----- §1.11 GET /contracts (catalog from app/data/dune-tags.json) -------
function Get-DuneContractCatalog {
    $tags = Get-DuneTagsData
    $aliasReverse = @{}
    foreach ($k in $tags.contractAliases.Keys) {
        $full = $tags.contractAliases[$k]
        if (-not $aliasReverse.ContainsKey($full)) { $aliasReverse[$full] = $k }
    }
    $list = @()
    $ids = @($tags.contractTags.Keys | Sort-Object)
    foreach ($id in $ids) {
        $alias = if ($aliasReverse.ContainsKey($id)) { $aliasReverse[$id] } else { $id }
        $name = if ($tags.contractNames.ContainsKey($id)) { $tags.contractNames[$id] } else { $alias }
        $list += @{
            id        = [string]$id
            alias     = [string]$alias
            name      = [string]$name
            chains    = @($tags.contractChains[$id] | Where-Object { $_ })
            tag_count = @($tags.contractTags[$id]).Count
        }
    }
    return @{ ok = $true; contracts = $list; total = $list.Count }
}

# ----- §1.12 GET /progression/presets -------------------------------------
function Get-DuneProgressionPresetsCatalog {
    $cat = Get-DuneProgressionPresetCatalog
    return @{ ok = $true; presets = @($cat); total = @($cat).Count }
}

# ----- §1.13 GET /players/trainers ----------------------------------------
# Skill-trainer quest lines. Each job's starting quest line is a set of
# DA_CT_Trainer_<Job><tier>_<nn> contracts (transcribed into dune-tags.json).
# Completing them + granting the job skill tree = "unlock trainer".
$script:DuneTrainerJobOrder = @('Swordmaster', 'Trooper', 'Mentat', 'BeneGesserit', 'Planetologist')
$script:DuneTrainerJobLabels = @{
    Swordmaster   = 'Swordmaster'
    Trooper       = 'Trooper'
    Mentat        = 'Mentat'
    BeneGesserit  = 'Bene Gesserit'
    Planetologist = 'Planetologist'
}

function Get-DuneTrainerContractIds {
    param([string]$Job)
    $tags = Get-DuneTagsData
    $esc = [regex]::Escape($Job)
    # Funnel contracts lead players to trainers and are separate from trainer progression.
    $ids = @($tags.contractTags.Keys | Where-Object { $_ -match "^DA_CT_Trainer_$esc\d" -and $_ -notmatch '_Funnel_' } | Sort-Object)
    return $ids
}

function Get-DuneTrainerCatalog {
    $tags = Get-DuneTagsData
    $list = @()
    foreach ($job in $script:DuneTrainerJobOrder) {
        if (-not $tags.jobSkillBlocks.ContainsKey($job)) { continue }
        $ids = Get-DuneTrainerContractIds -Job $job
        $list += @{
            job            = [string]$job
            name           = [string]$script:DuneTrainerJobLabels[$job]
            contract_count = @($ids).Count
            skill_count    = @($tags.jobSkillBlocks[$job]).Count
        }
    }
    return @{ ok = $true; trainers = $list; total = $list.Count }
}

# ----- §1.13a GET /players/trainer-status?account_id=<id> -----------------
# Per-character skill-tree ownership. Reads the pawn's ModuleData
# (FLevelComponent.1.ModuleData, keyed by (TagName="...")) plus its
# StarterSkillTreeTag, then reports per trainer job how many of the trainer's
# skill blocks and how many of the full job module set the character already
# has - so the UI can show present values instead of a blind Unlock button.
# Offline-safe (pure DB read); reports everything locked when no pawn exists.
function Get-DunePlayerTrainerStatusLive {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $tags = Get-DuneTagsData

    $build = {
        param([hashtable]$Owned, [string]$StarterJob, [bool]$HasPawn)
        $jobs = @()
        foreach ($job in $script:DuneTrainerJobOrder) {
            if (-not $tags.jobSkillBlocks.ContainsKey($job)) { continue }
            $blocks = @($tags.jobSkillBlocks[$job] | ForEach-Object { [string]$_ })
            $modules = if ($tags.jobAllModules.ContainsKey($job)) { @($tags.jobAllModules[$job] | ForEach-Object { [string]$_ }) } else { @() }
            $blocksOwned = 0
            foreach ($b in $blocks) { if ($Owned.ContainsKey($b)) { $blocksOwned++ } }
            $modulesOwned = 0
            foreach ($mm in $modules) { if ($Owned.ContainsKey($mm)) { $modulesOwned++ } }
            $jobs += @{
                job           = [string]$job
                name          = [string]$script:DuneTrainerJobLabels[$job]
                blocks_owned  = $blocksOwned
                blocks_total  = $blocks.Count
                modules_owned = $modulesOwned
                modules_total = $modules.Count
                unlocked      = ($blocks.Count -gt 0 -and $blocksOwned -ge $blocks.Count)
                is_starter    = ($StarterJob -eq $job)
            }
        }
        return @{ ok = $true; account_id = $AccountId; has_pawn = $HasPawn; jobs = $jobs; total = $jobs.Count }
    }

    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return (& $build @{} '' $false) }

    # Fresh pawns contain zero-point ModuleData placeholders. Read the investment
    # as well as the tag; presence alone does not mean a skill was learned.
    $sql = @"
SELECT 'module'::text AS kind, entry.key AS val,
       entry.value->>'SkillPointsSpent' AS points
FROM (
    SELECT fe.components->'FLevelComponent'->1->'ModuleData' AS md
    FROM dune.fgl_entities fe
    JOIN dune.actor_fgl_entities afe ON afe.entity_id = fe.entity_id
    WHERE afe.actor_id = $pawnID::bigint AND afe.slot_name = 'DuneCharacter'
    LIMIT 1
) s CROSS JOIN LATERAL jsonb_each(COALESCE(md, '{}'::jsonb)) entry
WHERE md IS NOT NULL
UNION ALL
SELECT 'starter'::text AS kind,
       CASE jsonb_typeof(fe.components->'FLevelComponent'->1->'StarterSkillTreeTag')
           WHEN 'object' THEN fe.components->'FLevelComponent'->1->'StarterSkillTreeTag'->>'TagName'
           WHEN 'string' THEN fe.components->'FLevelComponent'->1->>'StarterSkillTreeTag'
       END AS val, NULL::text AS points
FROM dune.fgl_entities fe
JOIN dune.actor_fgl_entities afe ON afe.entity_id = fe.entity_id
WHERE afe.actor_id = $pawnID::bigint AND afe.slot_name = 'DuneCharacter';
"@
    $r = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $sql -MaxRows 5000 -TimeoutSec 30
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -ReadOnly $true -Sql $sql -MaxRows 5000 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    $rows = ConvertTo-DuneRowMaps -Result $r

    # ModuleData keys look like (TagName="Skills.Key.Swordmaster1"); strip to the
    # inner tag name so they can be matched against the job block / module lists.
    $owned = @{}
    $starterTag = ''
    foreach ($row in $rows) {
        $kind = [string]$row['kind']
        $val = [string]$row['val']
        if ($kind -eq 'starter') { if ($val) { $starterTag = $val }; continue }
        if (-not $val) { continue }
        $points = 0L
        if (-not [long]::TryParse([string]$row['points'], [ref]$points) -or $points -le 0) { continue }
        $m = [regex]::Match($val, '"([^"]+)"')
        $tag = if ($m.Success) { $m.Groups[1].Value } else { $val }
        $owned[$tag] = $true
    }

    $starterJob = ''
    if ($starterTag -and $starterTag.StartsWith('Skills.Key.') -and $starterTag.EndsWith('1')) {
        $sj = $starterTag.Substring(11)
        $starterJob = $sj.Substring(0, $sj.Length - 1)
    }

    return (& $build $owned $starterJob $true)
}

# ----- §1.14 GET /players/main-quests -------------------------------------
# Main-quest story lines. Each is a DA_MQ_<Root> subtree in journey_node_tags;
# completing the root node flips every DA_MQ_<Root>.* journey row complete and
# applies the union of subtree reward tags.
$script:DuneMainQuestOrder = @(
    'DA_MQ_ANewBeginning',
    'DA_MQ_FindTheFremen',
    'DA_MQ_AssassinsHandbook',
    'DA_MQ_TheGreatConvention',
    'DA_MQ_TheGreatConventionPt2',
    'DA_MQ_TheGreatConventionPt3',
    'DA_DLC_LostHarvest'
    'DA_SQ_WaterWars'
)
$script:DuneMainQuestLabels = @{
    DA_MQ_ANewBeginning         = 'A New Beginning'
    DA_MQ_FindTheFremen         = 'Find the Fremen'
    DA_MQ_AssassinsHandbook     = "Assassin's Handbook"
    DA_MQ_TheGreatConvention    = 'The Great Convention'
    DA_MQ_TheGreatConventionPt2 = 'Chapter 3 - The Great Convention (Pt. 2)'
    DA_MQ_TheGreatConventionPt3 = 'The Great Convention — Part III (Act 4)'
    DA_DLC_LostHarvest = 'Lost Harvest'
    DA_SQ_WaterWars = 'Blood and Ice'
}

function Get-DuneMainQuestRoots {
    $tags = Get-DuneTagsData
    $counts = @{}
    foreach ($k in $tags.journeyNodeTags.Keys) {
        if ($k -notlike 'DA_MQ_*' -and $k -ne 'DA_DLC_LostHarvest' -and $k -notlike 'DA_DLC_LostHarvest.*' -and $k -ne 'DA_SQ_WaterWars' -and $k -notlike 'DA_SQ_WaterWars.*') { continue }
        $dot = $k.IndexOf('.')
        $root = if ($dot -gt 0) { $k.Substring(0, $dot) } else { $k }
        if ($counts.ContainsKey($root)) { $counts[$root]++ } else { $counts[$root] = 1 }
    }
    return $counts
}

function Get-DuneMainQuestCatalog {
    $counts = Get-DuneMainQuestRoots
    $list = @()
    $seen = @{}
    foreach ($root in $script:DuneMainQuestOrder) {
        $seen[$root] = $true
        $name = if ($script:DuneMainQuestLabels.ContainsKey($root)) { $script:DuneMainQuestLabels[$root] } else { $root }
        $n = if ($counts.ContainsKey($root)) { [int]$counts[$root] } else { 0 }
        $list += @{ id = [string]$root; name = [string]$name; node_count = $n }
    }
    foreach ($root in ($counts.Keys | Sort-Object)) {
        if ($seen.ContainsKey($root)) { continue }
        $name = ($root -replace '^DA_MQ_', '') -creplace '(?<!^)([A-Z])', ' $1'
        $list += @{ id = [string]$root; name = [string]$name.Trim(); node_count = [int]$counts[$root] }
    }
    return @{ ok = $true; main_quests = $list; total = $list.Count }
}

function Test-DuneMainQuestRoot {
    param([string]$Root)
    $counts = Get-DuneMainQuestRoots
    return $counts.ContainsKey($Root)
}
