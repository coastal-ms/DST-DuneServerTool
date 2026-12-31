# PlayersWrites.ps1 — v11.5.9 player write actions ported from the reference implementation.
# Covers Phases C, D, E, F of the v11.5.9 port (37 endpoints across):
#   §3 items, §4 vehicles, §5 teleport (offline), §6 progression/journey/
#   contracts/jobs/codex, §10 storage owner debug.
#
# Style mirrors lib/PlayersAdmin.ps1: every Invoke-Dune* takes -Ip and returns
# @{ ok=$true|$false; message; ... }. Routes wrap via Invoke-DunePlayerWriteRoute
# from routes/GameplayPlayers.ps1.
#
# Schema notes (verified against the reference implementation db.go):
#   * fgl_entities is keyed by `entity_id` (NOT id), and game components live in
#     the `components` jsonb column (NOT properties).
#   * actor_fgl_entities joins via `entity_id` (NOT fgl_entity_id).
#   * FLevelComponent is an array — access via `->'FLevelComponent'->1->...`.
# Anywhere PlayersAdmin.ps1 uses the older `properties` / `fgl_entity_id` form
# it is a pre-existing bug; the canonical form here matches GameplayWorld.ps1.

# Extract rows-affected count from an Invoke-DuneSqlQuery result. Psql with -A
# emits "UPDATE 5" / "INSERT 0 3" / "DELETE 12" as the message tag for DML
# statements; this helper parses the trailing integer. Returns 0 for SELECTs
# or any unparseable tag.
function Get-DuneSqlAffected {
    param($Result)
    if (-not $Result -or -not $Result.ok) { return 0 }
    $msg = [string]$Result.message
    if (-not $msg) { return 0 }
    $m = [regex]::Match($msg, '^(INSERT|UPDATE|DELETE|MERGE|SELECT|COPY)\s+(?:\d+\s+)?(\d+)\s*$')
    if ($m.Success) { return [int]$m.Groups[2].Value }
    return 0
}

# ---------------------------------------------------------------------------
# Catalog: progression nodes (climb-the-ranks + landsraad + starter abilities)
# ---------------------------------------------------------------------------

$script:DuneProgressionNodesCatalog = $null

function _Load-DuneProgressionNodesCatalog {
    if ($null -ne $script:DuneProgressionNodesCatalog) { return }
    $empty = @{
        climbTheRanksNodes              = @()
        climbTheRanksStoryNodes         = @()
        climbTheRanksStoryNodesAtreides = @()
        climbTheRanksStoryNodesHarkonnen= @()
        landsraadMissionNodesAtreides   = @()
        landsraadMissionNodesHarkonnen  = @()
        starterAbilityByJob             = @{}
        repairGearInventoryTypes        = @(0, 1, 15)
    }
    $p = _Resolve-DuneCatalog 'dune-progression-nodes.json'
    if (-not $p) { $script:DuneProgressionNodesCatalog = $empty; return }
    try {
        $json = Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $cat = @{
            climbTheRanksNodes              = @($json.climb_the_ranks_nodes              | ForEach-Object { [string]$_ })
            climbTheRanksStoryNodes         = @($json.climb_the_ranks_story_nodes         | ForEach-Object { [string]$_ })
            climbTheRanksStoryNodesAtreides = @($json.climb_the_ranks_story_nodes_atreides | ForEach-Object { [string]$_ })
            climbTheRanksStoryNodesHarkonnen= @($json.climb_the_ranks_story_nodes_harkonnen | ForEach-Object { [string]$_ })
            landsraadMissionNodesAtreides   = @($json.landsraad_mission_nodes_atreides   | ForEach-Object { [string]$_ })
            landsraadMissionNodesHarkonnen  = @($json.landsraad_mission_nodes_harkonnen  | ForEach-Object { [string]$_ })
            starterAbilityByJob             = @{}
            repairGearInventoryTypes        = @(0, 1, 15)
        }
        if ($json.starter_ability_by_job) {
            foreach ($prop in $json.starter_ability_by_job.PSObject.Properties) {
                $cat.starterAbilityByJob[$prop.Name] = [string]$prop.Value
            }
        }
        if ($json.repair_gear_inventory_types) {
            $cat.repairGearInventoryTypes = @($json.repair_gear_inventory_types | ForEach-Object { [int]$_ })
        }
        $script:DuneProgressionNodesCatalog = $cat
    } catch {
        $script:DuneProgressionNodesCatalog = $empty
    }
}

function Get-DuneNodesForPreset {
    param([string]$Faction, [string]$Preset)
    _Load-DuneProgressionNodesCatalog
    $c = $script:DuneProgressionNodesCatalog
    $nodes = @()
    $nodes += $c.climbTheRanksNodes
    $nodes += $c.climbTheRanksStoryNodes
    switch ($Faction) {
        'atreides'  { $nodes += $c.climbTheRanksStoryNodesAtreides }
        'harkonnen' { $nodes += $c.climbTheRanksStoryNodesHarkonnen }
    }
    if ($Preset -eq 'rank19_eligible') {
        switch ($Faction) {
            'atreides'  { $nodes += $c.landsraadMissionNodesAtreides }
            'harkonnen' { $nodes += $c.landsraadMissionNodesHarkonnen }
        }
    }
    return @($nodes)
}

# ---------------------------------------------------------------------------
# Helpers — pawn / account / faction lookups (matching the reference implementation behaviour)
# ---------------------------------------------------------------------------

function Invoke-DuneProgressionQuery {
    param([string]$Ip, [string]$World, [long]$AccountId, [long]$CharacterId, [string]$Sql,
        [bool]$ReadOnly, [int]$MaxRows, [int]$TimeoutSec, [switch]$Bulk)
    if (-not $World) {
        if ($Bulk) { return Invoke-DuneSqlQuery -Ip $Ip -Sql $Sql -ReadOnly $ReadOnly -MaxRows $MaxRows -TimeoutSec $TimeoutSec -Bulk }
        return Invoke-DuneSqlQuery -Ip $Ip -Sql $Sql -ReadOnly $ReadOnly -MaxRows $MaxRows -TimeoutSec $TimeoutSec
    }
    $request = @{sql=$Sql; readOnly=$ReadOnly; maxRows=$MaxRows; timeoutSec=$TimeoutSec}
    if (-not $ReadOnly) {
        if ($CharacterId -gt 0) { $request.offlineCharacter = $CharacterId }
        elseif ($AccountId -gt 0) { $request.offlineAccount = $AccountId }
        else { throw 'An offline character is required for a progression change.' }
        if ($Bulk) {
            $script = [regex]::Match($Sql.Trim(), '\ABEGIN;\s*(?<body>[\s\S]+)\s*COMMIT;\z')
            $delimiter = '$dst_progression$'
            if (-not $script.Success -or $script.Groups['body'].Value.Contains($delimiter)) {
                throw 'Invalid NextGen progression transaction.'
            }
            $request.sql = "DO $delimiter BEGIN $($script.Groups['body'].Value) END; $delimiter;"
        }
    }
    $result = (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload $request).query
    if (-not $result) { return @{ok=$false;error='NextGen did not return a progression result.'} }
    return $result
}

function Invoke-DuneNextGenProgressionReceipt {
    param([string]$World, [string]$Sql, [string]$ReceiptLine, [string]$CountVariable, [string]$DatabaseScope)
    # The server owns the transaction. Keep the shared offline lock and all
    # post-write checks inside its original single DO block.
    $operation = [regex]::Match($Sql, '(?m)^DO \$dst\$\r?$[\s\S]+?^END(?:\r?\n| )\$dst\$;\r?$')
    if (-not $operation.Success -or -not $operation.Value.Contains($ReceiptLine)) {
        throw 'The progression transaction is missing its write receipt.'
    }
    $block = $operation.Value.Replace($ReceiptLine, "PERFORM set_config('dst.reviewed_grant_added', ${CountVariable}::text, true);")
    $guard = "BEGIN`n    PERFORM set_config('lock_timeout', '5s', true);"
    if ($DatabaseScope) {
        if ($DatabaseScope -cnotmatch '^[a-f0-9]{64}$') { throw 'A verified database backup is required.' }
        $scope = Get-DuneReserveNextGenScopeSql -World $World
        $guard += "`n    IF $scope IS DISTINCT FROM '$DatabaseScope' THEN RAISE EXCEPTION 'The selected database changed after backup.'; END IF;"
    }
    $block = [regex]::new('(?m)^BEGIN\r?$').Replace($block, $guard, 1)
    return (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload @{
        sql=$block; readOnly=$false; maxRows=1; timeoutSec=45; grantReceipt=$true
    }).query
}

function Get-DunePlayerPawnFromAccount {
    param([string]$Ip, [long]$AccountId, [string]$World)
    $sql = "SELECT player_pawn_id::text AS pid FROM dune.player_state WHERE account_id = $AccountId::bigint LIMIT 1;"
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $r.ok) { return 0L }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) { return 0L }
    return [int64](ConvertTo-DuneInt $maps[0]['pid'])
}

function Get-DunePlayerControllerFromAccount {
    param([string]$Ip, [long]$AccountId, [string]$World)
    $sql = "SELECT player_controller_id::text AS cid FROM dune.player_state WHERE account_id = $AccountId::bigint LIMIT 1;"
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $r.ok) { return 0L }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) { return 0L }
    return [int64](ConvertTo-DuneInt $maps[0]['cid'])
}

function Get-DuneAccountIdFromActor {
    param([string]$Ip, [long]$ActorId, [string]$World)
    $sql = "SELECT COALESCE(owner_account_id, 0)::text AS aid FROM dune.actors WHERE id = $ActorId::bigint;"
    $r = Invoke-DuneWorldListQuery -Ip $Ip -World $World -Sql $sql -MaxRows 1 -TimeoutSec 10
    if (-not $r.ok) { return 0L }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) { return 0L }
    return [int64](ConvertTo-DuneInt $maps[0]['aid'])
}

function Resolve-DuneFactionIdByName {
    param([string]$Name)
    switch ($Name) {
        'Atreides'  { return 1 }
        'Harkonnen' { return 2 }
        'None'      { return 3 }
        'Smuggler'  { return 4 }
        default     { return 0 }
    }
}

# Postgres text[] literal: ARRAY[$1, $2, ...]::text[]
function ConvertTo-DunePgTextArray {
    param([string[]]$Values)
    if (-not $Values -or $Values.Count -eq 0) { return "ARRAY[]::text[]" }
    $parts = @()
    foreach ($v in $Values) {
        $safe = ConvertTo-DuneSqlString ([string]$v)
        $parts += "'$safe'"
    }
    return "ARRAY[" + ($parts -join ',') + "]::text[]"
}

# ---------------------------------------------------------------------------
# Tags helpers (port of applyTagsWithTierBump / tierBumpFromTags /
# tagsForJourneyNodeSubtree / allJourneyTags / resolveContractTags)
# ---------------------------------------------------------------------------

function Get-DuneTagsForJourneyNodeSubtree {
    param([string]$NodeId)
    _Load-DuneTagsData
    $jn = $script:DuneTagsData.journeyNodeTags
    $out = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    $prefix = $NodeId + '.'

    $add = {
        param($arr)
        if ($null -eq $arr) { return }
        foreach ($t in $arr) {
            $s = [string]$t
            if (-not $seen.ContainsKey($s)) { $seen[$s] = $true; [void]$out.Add($s) }
        }
    }

    if ($jn.ContainsKey($NodeId)) { & $add $jn[$NodeId] }
    foreach ($id in $jn.Keys) {
        if ($id.StartsWith($prefix)) { & $add $jn[$id] }
    }
    return @($out)
}

function Get-DuneAllJourneyTags {
    _Load-DuneTagsData
    $jn = $script:DuneTagsData.journeyNodeTags
    $out = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    foreach ($tags in $jn.Values) {
        foreach ($t in $tags) {
            $s = [string]$t
            if (-not $seen.ContainsKey($s)) { $seen[$s] = $true; [void]$out.Add($s) }
        }
    }
    return @($out)
}

function Resolve-DuneContractTagsForId {
    param([string]$ContractId, [switch]$AllowRemovalOnly)
    _Load-DuneTagsData
    $name = $ContractId
    if ($script:DuneTagsData.contractAliases.ContainsKey($ContractId)) {
        $name = [string]$script:DuneTagsData.contractAliases[$ContractId]
    }
    if (-not $script:DuneTagsData.contractTags.ContainsKey($name)) {
        return @{ ok = $false; error = "unknown contract '$ContractId' (check dune-tags.json)" }
    }
    $tags = @($script:DuneTagsData.contractTags[$name] | ForEach-Object { [string]$_ })
    if ($tags.Count -eq 0 -and -not ($AllowRemovalOnly -and $script:DuneTagsData.contractRemoveTags[$name])) {
        return @{ ok = $false; error = "contract '$name' has no AddedFlagsOnCompletion" }
    }
    return @{ ok = $true; name = $name; tags = $tags }
}

# Returns hashtable: faction-name -> highest implied rep value.
function Get-DuneTierBumpFromTags {
    param([string[]]$Tags)
    $out = @{}
    foreach ($t in $Tags) {
        if (-not $t.StartsWith('Faction.')) { continue }
        $rest = $t.Substring(8)
        $dot = $rest.IndexOf('.')
        if ($dot -le 0) { continue }
        $faction = $rest.Substring(0, $dot)
        $tail = $rest.Substring($dot + 1)
        if (-not $tail.StartsWith('Tier')) { continue }
        $nStr = $tail.Substring(4)
        $n = 0
        if (-not [int]::TryParse($nStr, [ref]$n)) { continue }
        if ($n -lt 0 -or $n -gt 5) { continue }
        $rep = $script:DuneFactionTierThresholds[$n]
        if ($n -gt 0) { $rep++ }
        if (-not $out.ContainsKey($faction) -or $rep -gt $out[$faction]) {
            $out[$faction] = $rep
        }
    }
    return $out
}

# Writes tags via dune.update_player_tags + tier-bump cascade. Returns
# @{ ok=$true; extra="<message fragment>" }.
function Invoke-DuneApplyTagsWithTierBump {
    param([string]$Ip, [long]$AccountId, [string[]]$Tags, [string[]]$RemoveTags, [string]$World, [switch]$PreserveFactionStanding)
    if ($PreserveFactionStanding) {
        $Tags = @($Tags | Where-Object { $_ -and $_ -notlike 'Faction.*' })
        $RemoveTags = @($RemoveTags | Where-Object { $_ -and $_ -notlike 'Faction.*' })
    }
    $addCount = if ($Tags) { @($Tags).Count } else { 0 }
    $remCount = if ($RemoveTags) { @($RemoveTags).Count } else { 0 }
    if ($addCount -eq 0 -and $remCount -eq 0) { return @{ ok = $true; extra = '' } }

    $tagsArr = if ($addCount -gt 0) { ConvertTo-DunePgTextArray $Tags } else { 'ARRAY[]::text[]' }
    $remArr  = if ($remCount -gt 0) { ConvertTo-DunePgTextArray $RemoveTags } else { 'ARRAY[]::text[]' }
    $sql = "SELECT dune.update_player_tags($AccountId::bigint, $tagsArr, $remArr);"
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "apply tags: $($r.error)" } }

    $extra = ''
    if ($addCount -gt 0) { $extra += ", +$addCount tag(s)" }
    if ($remCount -gt 0) { $extra += ", -$remCount tag(s)" }

    if ($PreserveFactionStanding) { return @{ ok = $true; extra = $extra } }
    $bumps = Get-DuneTierBumpFromTags -Tags $Tags
    if ($bumps.Count -eq 0) { return @{ ok = $true; extra = $extra } }

    $controllerSql = "SELECT player_controller_id::text AS cid FROM dune.player_state WHERE account_id = $AccountId::bigint LIMIT 1;"
    $cr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $controllerSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    $controllerID = 0L
    if ($cr.ok) {
        $maps = ConvertTo-DuneRowMaps -Result $cr
        if ($maps.Count -ge 1) { $controllerID = [int64](ConvertTo-DuneInt $maps[0]['cid']) }
    }
    if ($controllerID -le 0) {
        return @{ ok = $true; extra = ($extra + ', rep bump skipped (no controller yet)') }
    }

    $bumped = 0
    foreach ($faction in $bumps.Keys) {
        $fid = Resolve-DuneFactionIdByName $faction
        if ($fid -eq 0) { continue }
        $rep = [int]$bumps[$faction]
        $curSql = "SELECT COALESCE(reputation_amount, 0)::text AS rep FROM dune.player_faction_reputation WHERE actor_id = $controllerID::bigint AND faction_id = $fid::smallint;"
        $cur = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $curSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
        if (-not $cur.ok) { return @{ ok = $false; error = "read $faction reputation: $($cur.error)" } }
        $cmaps = ConvertTo-DuneRowMaps -Result $cur
        $current = if ($cmaps.Count -ge 1) { [int](ConvertTo-DuneInt $cmaps[0]['rep']) } else { 0 }
        if ($current -ge $rep) { continue }

        $sql1 = "SELECT dune.set_player_faction_reputation($controllerID::bigint, $fid::smallint, $rep::integer);"
        $r1 = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql1 -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $r1.ok) { return @{ ok = $false; error = "bump $faction rep: $($r1.error)" } }

        $safeName = ConvertTo-DuneSqlString $faction
        $sql2 = [string]::Format($script:DuneFactionComponentRepSqlTpl, $controllerID, $safeName, $rep)
        $r2 = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql2 -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $r2.ok) { return @{ ok = $false; error = "bump $faction FactionPlayerComponent: $($r2.error)" } }

        $bumped++
    }
    if ($bumped -gt 0) { $extra += ", bumped rep for $bumped faction(s)" }
    return @{ ok = $true; extra = $extra }
}

# ---------------------------------------------------------------------------
# Skill blocks (port of grantSkillBlocks)
# ---------------------------------------------------------------------------

function Invoke-DuneGrantSkillBlocks {
    param([string]$Ip, [long]$AccountId, [string[]]$SkillKeys, [string]$World)
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $true; extra = ', skill grants skipped (no pawn yet)' } }

    $granted = 0
    foreach ($sk in $SkillKeys) {
        $key = "(TagName=`"$sk`")"
        $safeKey = ConvertTo-DuneSqlString $key
        $sql = @"
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    fe.components,
    ARRAY['FLevelComponent','1','ModuleData','$safeKey'],
    '{"SkillPointsSpent": 1}'::jsonb,
    true)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
)
AND COALESCE(
    (fe.components->'FLevelComponent'->1->'ModuleData'->'$safeKey'->>'SkillPointsSpent')::int,
    0
) < 1;
"@
        $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $r.ok) { return @{ ok = $false; error = "grant $sk : $($r.error)" } }
        if ((Get-DuneSqlAffected $r) -gt 0) { $granted++ }
    }
    if ($granted -eq 0) {
        return @{ ok = $true; extra = ', no skill blocks needed (all already unlocked)' }
    }
    return @{ ok = $true; extra = ", unlocked $granted skill block(s)" }
}

# Port of dismissActiveContracts.
function Invoke-DuneDismissActiveContracts {
    param([string]$Ip, [long]$AccountId, [string[]]$ShortNames, [string]$World)
    if (-not $ShortNames -or $ShortNames.Count -eq 0) { return @{ ok = $true; extra = '' } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $true; extra = '' } }

    $arr = ConvertTo-DunePgTextArray $ShortNames
    $sql = @"
DELETE FROM dune.items
WHERE template_id = 'ContractItem'
  AND inventory_id IN (
      SELECT id FROM dune.inventories
      WHERE actor_id = $pawnID::bigint AND inventory_type = 29
  )
  AND stats->'FContractItemStats'->1->'ContractName'->>'Name' = ANY($arr);
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "dismiss active contracts: $($r.error)" } }
    $n = (Get-DuneSqlAffected $r)
    if ($n -le 0) { return @{ ok = $true; extra = '' } }
    return @{ ok = $true; extra = ", dismissed $n active contract(s)" }
}

# ---------------------------------------------------------------------------
# §3 — Items / inventory
# ---------------------------------------------------------------------------

# Bulk give. Online default-quality entries with forced overflow share one
# broker session; guarded-capacity, custom-quality, and offline writes retain
# their existing per-item paths.
function Invoke-DuneNextGenGiveItems {
    param([string]$World, [long]$PawnId, $Items, [bool]$AllowOverflow=$true, [long]$OnlineAccount)
    $entries = [Collections.Generic.List[object]]::new()
    foreach ($item in @($Items)) {
        $template = [string](Get-DuneBodyValue -Body $item -Name 'template')
        $valid = Test-DuneValidGiveTemplate -TemplateId $template
        if (-not $valid.ok) { return @{ok=$false;status=400;message=$valid.error} }
        if (Test-DuneNextGenProtectedBuildable -Template $template) {
            return @{ok=$false;status=400;message="'$template' is reserved for in-game progression or has no supported building token. No package items were sent."}
        }
        $quantity = Get-DuneBodyInt -Body $item -Name 'qty'
        if ($null -eq $quantity -or $quantity -le 0) { $quantity = 1L }
        $quality = [long](Get-DuneBodyInt -Body $item -Name 'quality')
        $entries.Add((New-DuneNextGenGrantEntry -Template $template -Quantity $quantity -Quality $quality))
    }
    if (-not $entries.Count) { return @{ok=$false;status=400;message='items[] is required.'} }
    $payload = @{pawn=$PawnId;items=$entries.ToArray();volumes=(Get-DuneNextGenGrantVolumes);overflow=$AllowOverflow}
    if ($OnlineAccount -gt 0) { $payload.onlineAccount = $OnlineAccount }
    return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action 'player-give-items' -Payload $payload
}

function Invoke-DunePlayerGiveItemsBulk {
    param([string]$Ip, [long]$PawnId, $Items, [string]$FlsId, [bool]$AllowOverflow = $true)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    if (-not $Items -or @($Items).Count -eq 0) {
        return @{ ok = $false; error = 'items[] is required.' }
    }
    # Route each item the same way the single give-item endpoint does: an online
    # player keeps their inventory in memory, so a direct SQL write is ignored and
    # overwritten on the next save (the item never appears, or vanishes on relog).
    # Default-quality gives to an online player use RMQ. Grade overrides require
    # an offline player, just like the single-item route. Preflight the whole
    # package before granting anything so a Grade rejection cannot partly apply it.
    $off = Test-DunePlayerOffline -Ip $Ip -PawnId $PawnId
    $isOnline = -not $off.ok
    if ($isOnline) {
        foreach ($it in @($Items)) {
            if ((Get-DuneBodyInt -Body $it -Name 'quality') -gt 0) {
                return @{ ok = $false; error = 'Changing the Grade requires the player to be offline. No package items were sent. Ask the player to log out, then retry.' }
            }
        }
    }
    $fls = $FlsId
    if ($isOnline -and [string]::IsNullOrWhiteSpace($fls)) {
        $fr = Resolve-DuneFlsIdOrError -Ip $Ip -ActorId $PawnId
        if (-not $fr.ok) { return @{ ok = $false; error = $fr.error } }
        $fls = [string]$fr.fls_id
    }
    if ($isOnline -and [string]::IsNullOrWhiteSpace($fls)) {
        return @{ ok = $false; error = 'Cannot resolve the online player for live package delivery. No package items were sent.' }
    }
    $sourceItems = @($Items)
    $results = [object[]]::new($sourceItems.Count)
    $batchEntries = [System.Collections.Generic.List[object]]::new()
    $batchIndices = [System.Collections.Generic.List[int]]::new()
    $rmqSpacingMs = 0
    for ($index = 0; $index -lt $sourceItems.Count; $index++) {
        $it = $sourceItems[$index]
        $tmpl = [string](Get-DuneBodyValue -Body $it -Name 'template')
        $qty = [int64](Get-DuneBodyInt -Body $it -Name 'qty')
        $qlevel = Get-DuneBodyInt -Body $it -Name 'quality'
        if ($null -eq $qlevel) { $qlevel = 0L }
        if (-not $tmpl) {
            $results[$index] = @{ ok = $false; error = 'template missing' }
            continue
        }
        if ($qty -le 0) { $qty = 1 }
        if ($isOnline -and $qlevel -le 0 -and -not [string]::IsNullOrWhiteSpace($fls)) {
            if ($AllowOverflow) {
                $tv = Test-DuneValidGiveTemplate -TemplateId $tmpl
                if (-not $tv.ok) {
                    $results[$index] = @{ ok = $false; error = $tv.error }
                    continue
                }
                $batchEntries.Add([pscustomobject]@{
                    ItemName = $tmpl
                    Quantity = [int]$qty
                    Durability = 1.0
                })
                $batchIndices.Add($index)
                continue
            }
            # Capacity-guarded gives remain sequential because each deposit changes
            # the available-space calculation for the next package entry.
            $r = Invoke-DunePlayerGiveItemLive -Ip $Ip -ActorId $PawnId -FlsId $fls `
                -Template $tmpl -Quantity ([int]$qty) -Durability 1.0 -AllowOverflow $false
            if ($r.ok -and -not $r.path) { $r['path'] = 'rmq' }
        } else {
            # Only offline players may receive SQL inventory writes.
            $r = Invoke-DunePlayerGiveItem -Ip $Ip -PawnId $PawnId -Template $tmpl -Qty $qty -Quality ([int64]$qlevel)
            if ($r.ok) {
                $r['path'] = 'sql'
            }
        }
        $results[$index] = $r
    }

    if ($batchEntries.Count -gt 0) {
        $batchResult = Invoke-DuneRmqAddItemEntriesToInventoryBatch -FlsId $fls `
            -Items $batchEntries.ToArray() -SpacingMilliseconds $rmqSpacingMs
        foreach ($index in $batchIndices) {
            $results[$index] = if ($batchResult.ok) {
                @{ ok = $true; path = 'rmq'; message = 'Accepted in live item batch.' }
            } else {
                @{ ok = $false; error = $batchResult.message }
            }
        }
    }

    $failures = @($results | Where-Object { -not $_.ok }).Count
    $total = $sourceItems.Count
    $ok = $failures -lt $total
    $msg = if ($failures -eq 0) {
        "Gave $total item template(s) to pawn $PawnId."
    } else {
        "$($total - $failures)/$total item templates gave OK; $failures failed."
    }
    return @{ ok = $ok; message = $msg; error = $msg; results = $results; failures = $failures; total = $total }
}

function Invoke-DunePlayerGrantHouseSwatches {
    param([string]$Ip, [long]$PawnId, [long]$AccountId, [ValidateSet('all','placeables')][string]$Kind = 'all', [string]$World)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }

    if ($World) {
        $swatchKind = if ($Kind -eq 'placeables') { 'buildable-house-swatches' } else { 'house-swatches' }
        return Invoke-DunePlayerGrantUnlockTokens -World $World -PawnId $PawnId -AccountId $AccountId -Kind $swatchKind
    }
    $off = Test-DunePlayerOffline -Ip $Ip -PawnId $PawnId
    if ($off.ok) {
        return @{ ok = $false; error = 'Player must be online so House Swatch tokens can be delivered through the live game.' }
    }
    $fls = Resolve-DuneFlsIdOrError -Ip $Ip -ActorId $PawnId
    if (-not $fls.ok) { return @{ ok = $false; error = $fls.error } }

    $label = if ($Kind -eq 'placeables') { 'Buildable House Swatches' } else { 'House Swatches' }
    $houseSwatches = @(Get-DuneHouseSwatchCatalog -Kind $Kind)
    if ($houseSwatches.Count -eq 0) {
        return @{ ok = $false; error = "$label catalog is empty." }
    }

    $before = Get-DunePlayerOwnedCosmeticsLive -Ip $Ip -AccountId $AccountId
    if (-not $before.ok) {
        return @{ ok = $false; error = "read current House Swatch ownership: $($before.error)" }
    }
    $ownedBefore = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in @($before.owned)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$id)) { [void]$ownedBefore.Add([string]$id) }
    }
    $missing = @($houseSwatches | Where-Object { -not $ownedBefore.Contains([string]$_.template) })
    $alreadyOwned = $houseSwatches.Count - $missing.Count
    if ($missing.Count -eq 0) {
        return @{
            ok = $true
            message = "All $($houseSwatches.Count) $label are already owned."
            total = $houseSwatches.Count
            already_owned = $alreadyOwned
            requested = 0
            granted = 0
            failed = @()
        }
    }

    $missingTemplates = @($missing | ForEach-Object { [string]$_.template })
    $result = Invoke-DuneRmqAddItemsToInventoryBatch -FlsId ([string]$fls.fls_id) `
        -ItemNames $missingTemplates -SpacingMilliseconds 200
    if (-not $result.ok) {
        return @{
            ok = $false
            error = "$label token batch failed: $($result.message)"
            total = $houseSwatches.Count
            already_owned = $alreadyOwned
            requested = $missing.Count
            granted = 0
            failed = $missingTemplates
            delivery = 'tokens'
            overflow = $true
        }
    }

    $granted = $missing.Count
    return @{
        ok = $true
        message = "Delivered $granted missing $label token$(if ($granted -eq 1) { '' } else { 's' }) through the live game. Delivery starts immediately; the player must remain online until the activation cascade starts and completely stops. This usually takes about a minute. Overflow drops beside the player."
        total = $houseSwatches.Count
        already_owned = $alreadyOwned
        requested = $missing.Count
        granted = $granted
        failed = @()
        delivery = 'tokens'
        overflow = $true
    }
}

# Uses the same paced live token delivery as House Swatches; never writes unlock
# arrays directly or falls back to offline inventory insertion.
function Invoke-DunePlayerGrantUnlockTokens {
    param([string]$Ip, [long]$PawnId, [long]$AccountId, [ValidateSet('building-sets','armor','weapon','vehicle','dyes','house-swatches','buildable-house-swatches')][string]$Kind, [string]$World)
    $label = switch ($Kind) { 'armor' { 'armor skin' }; 'weapon' { 'weapon skin' }; 'vehicle' { 'vehicle skin' }; 'dyes' { 'dye' }; 'house-swatches' { 'House Swatch' }; 'buildable-house-swatches' { 'Buildable House Swatch' }; default { 'building set' } }
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }

    # Match both identities and an exact Online state; unknown status and
    # LoggingOut must not turn into a live grant to a different character.
    $players = if ($World) {
        $roster = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action players-list
        @{ok=$true;players=@($roster.players)}
    } else { Get-DunePlayersLive -Ip $Ip }
    if (-not $players.ok) { return @{ ok = $false; error = "Player status could not be verified: $($players.error)" } }
    $target = @($players.players | Where-Object { [long]$_.id -eq $PawnId -and [long]$_.account_id -eq $AccountId })
    if ($target.Count -ne 1 -or [string]$target[0].online_status -ne 'Online') {
        return @{ ok = $false; error = "The matching player must be online to receive $label tokens." }
    }

    $sets = @(switch ($Kind) {
        'building-sets' { Get-DuneBuildingSetGrantCatalog -NextGen:([bool]$World) }
        'house-swatches' { Get-DuneHouseSwatchCatalog -Kind 'all' }
        'buildable-house-swatches' { Get-DuneHouseSwatchCatalog -Kind 'placeables' }
        default { Get-DuneSkinGrantCatalog -Kind $Kind }
    })
    if ($sets.Count -eq 0) { return @{ ok = $false; error = "Grantable $label catalog is empty." } }
    $before = Get-DunePlayerOwnedCosmeticsLive -Ip $Ip -World $World -AccountId $AccountId
    if (-not $before.ok) { return @{ ok = $false; error = "Read current $label ownership: $($before.error)" } }
    $owned = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in @($before.owned)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$id)) { [void]$owned.Add([string]$id) }
    }
    $missing = @($sets | Where-Object { -not $owned.Contains([string]$_.template) } |
        ForEach-Object { [string]$_.template } | Select-Object -Unique)
    $result = @{
        ok = $true; total = $sets.Count; already_owned = $sets.Count - $missing.Count
        requested = $missing.Count; granted = 0; submitted = 0; failed = @(); delivery = 'tokens'; overflow = $true
    }
    if ($missing.Count -eq 0) {
        $result.message = "No new $label requests: existing unlocks and held tokens were skipped. Held tokens do not confirm activation."
        return $result
    }
    if ($World) {
        $entries = @(foreach ($template in $missing) {
            New-DuneNextGenGrantEntry -Template $template -Quantity 1 -Quality 0
        })
        $batch = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action player-give-items -Payload @{
            pawn=$PawnId; items=$entries; volumes=(Get-DuneNextGenGrantVolumes); overflow=$true; onlineAccount=$AccountId
        }
        for ($i=0; $i -lt $missing.Count; $i++) {
            if ($i -lt $batch.results.Count -and $batch.results[$i].ok) { $result.submitted++ }
            else { $result.failed += $missing[$i] }
        }
    } else {
        $fls = Resolve-DuneFlsIdOrError -Ip $Ip -ActorId $PawnId
        if (-not $fls.ok) { return @{ ok = $false; error = $fls.error } }
        $batch = Invoke-DuneRmqAddItemsToInventoryBatch -FlsId ([string]$fls.fls_id) -ItemNames $missing -SpacingMilliseconds 200
        if ($batch.ok) { $result.submitted = $missing.Count }
        else { $result.failed = $missing }
    }
    if ($result.failed.Count) {
        $result.ok = $false
        $result.error = "$label delivery was not confirmed: $($batch.message). Some tokens may have arrived. Check unlocks, inventory and dropped tokens before retrying."
        return $result
    }
    # RMQ acceptance is a submitted request, not proof of delivery or activation.
    $result.message = "Submitted $($missing.Count) missing $label token requests to the live game. This does not confirm every unlock activated. Check the unlocked and held-token counts; pick up any overflow. Tokens without a working research action cannot be activated by this delivery process."
    return $result
}

function Invoke-DunePlayerGrantBuildingSets {
    param([string]$Ip, [long]$PawnId, [long]$AccountId, [string]$World)
    Invoke-DunePlayerGrantUnlockTokens -Ip $Ip -World $World -PawnId $PawnId -AccountId $AccountId -Kind 'building-sets'
}

function Invoke-DunePlayerGrantSkins {
    param([string]$Ip, [long]$PawnId, [long]$AccountId, [ValidateSet('armor','weapon','vehicle','dyes')][string]$Kind, [string]$World)
    Invoke-DunePlayerGrantUnlockTokens -Ip $Ip -World $World -PawnId $PawnId -AccountId $AccountId -Kind $Kind
}

# Repair equipped gear — OFFLINE only. Sets every durability item in the gear
# inventory types to GREATEST(catalog.max_durability, item.MaxDurability,
# item.CurrentDurability, item.DecayedMaxDurability), so a buggy/decayed
# MaxDurability can never leave repair below the factory-spec cap, but
# stat/perk-buffed ceilings (the item's own MaxDurability after equip-time
# bonuses) are preserved. Catalog miss => GREATEST of the item's three fields.
function Invoke-DunePlayerRepairGear {
    param([string]$Ip, [long]$PawnId)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    $off = Test-DunePlayerOffline -Ip $Ip -PawnId $PawnId
    if (-not $off.ok) { return @{ ok = $false; error = $off.reason } }

    _Load-DuneProgressionNodesCatalog
    $invTypes = $script:DuneProgressionNodesCatalog.repairGearInventoryTypes
    $invTypesArr = '(' + (($invTypes | ForEach-Object { "$_::int" }) -join ',') + ')'

    $listSql = @"
SELECT i.id, i.template_id,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'MaxDurability')::float8, 0)        AS m,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'CurrentDurability')::float8, 0)    AS c,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'DecayedMaxDurability')::float8, 0) AS d,
       (i.stats->'FItemStackAndDurabilityStats'->1 ? 'CurrentDurability') AS has_c
FROM dune.items i
JOIN dune.inventories inv ON inv.id = i.inventory_id
WHERE inv.actor_id = $PawnId::bigint
  AND inv.inventory_type IN $invTypesArr
  AND i.stats ? 'FItemStackAndDurabilityStats';
"@
    $listRes = Invoke-DuneSqlQuery -Ip $Ip -Sql $listSql -ReadOnly $true -MaxRows 5000 -TimeoutSec 60
    if (-not $listRes.ok) { return @{ ok = $false; error = "repair gear (lookup): $($listRes.error)" } }

    $values = New-Object System.Collections.Generic.List[string]
    foreach ($r in (ConvertTo-DuneRowMaps -Result $listRes)) {
        $tmpl = [string]$r['template_id']
        $iMax = [double]([string]$r['m'])
        $iCur = [double]([string]$r['c'])
        $iDec = [double]([string]$r['d'])
        $cMax = Get-DuneItemCatalogMaxDurability -TemplateId $tmpl
        $hasCur = ConvertTo-DuneBool $r['has_c']
        $target = Resolve-DuneRepairDurabilityTarget -CatalogMax $cMax -CatalogKnown ([bool](Get-DuneGameplayItemRule -TemplateId $tmpl).durability_known) -ItemMax $iMax -ItemCurrent $iCur -ItemDecayedMax $iDec -HasCurrent $hasCur
        if ($target -gt 0) {
            $iid  = [long]$r['id']
            $tval = Format-DuneFloatForSql -Value $target
            $values.Add("($iid::bigint, $tval::float8)")
        }
    }
    if ($values.Count -eq 0) {
        return @{ ok = $true; message = 'No gear with durability stats — nothing to repair.'; repaired = 0 }
    }

    $valuesClause = ($values -join ', ')
    $sql = @"
UPDATE dune.items i
SET stats = jsonb_set(jsonb_set(jsonb_set(i.stats,
        '{FItemStackAndDurabilityStats,1,MaxDurability}',        to_jsonb(tgt.val), true),
        '{FItemStackAndDurabilityStats,1,CurrentDurability}',    to_jsonb(tgt.val), true),
        '{FItemStackAndDurabilityStats,1,DecayedMaxDurability}', to_jsonb(tgt.val), true)
FROM (VALUES $valuesClause) AS tgt(item_id, val)
WHERE i.id = tgt.item_id
RETURNING i.id::text AS item_id;
"@
    $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 5000 -TimeoutSec 60
    if (-not $r.ok) { return @{ ok = $false; error = "repair gear: $($r.error)" } }
    $repaired = @(ConvertTo-DuneRowMaps -Result $r).Count
    if ($repaired -eq 0) {
        return @{ ok = $true; message = 'No gear with durability stats — nothing to repair.'; repaired = 0 }
    }
    return @{
        ok = $true
        message = "Repaired $repaired item(s) to full durability on pawn $PawnId."
        repaired = $repaired
    }
}

# BUG FIXED 2026-09-22: a same-day Funcom patch orphaned six pre-existing
# Gunner/Sentinel building-set piece ids. Any character that unlocked that
# set before the patch still carries them in building_progression.
# new_buildable_pieces, and the live client's entitlement check fails for
# them every time - confirmed live via a player's crash log, which showed
# LogPlayerRewards spamming "Entitlement check failed" for these exact six
# ids hundreds of times within the same millisecond right where the log
# cut off. Opening the construction tool re-evaluates every unlocked piece,
# so any character carrying these hangs/crashes on that tight loop. The
# umbrella patents (MTX_Neut_GunnerSet_Patent / _Patent_02, which grant the
# legitimate, still-working parts of the set) are untouched - only these
# six dead component ids are ever removed. Extend this list if a future
# Funcom patch orphans further ids the same way.
$script:DuneOrphanedBuildingPieceIds = @(
    'MTX_Neut_Gunner_Column',
    'MTX_Neut_Gunner_Floor',
    'MTX_Neut_Gunner_Foundation',
    'MTX_Neut_Gunner_Railing_01',
    'MTX_Neut_Gunner_Railing_02',
    'MTX_Neut_Gunner_Railing_Round_Corner'
)

function Invoke-DunePlayerRepairOrphanedBuildingPieces {
    param([string]$Ip, [long]$PawnId, [string]$World)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    # -RequireVerifiedStatus: without it, Test-DunePlayerOffline fails OPEN
    # (treats an unverifiable status query as "offline") - fine for most of
    # this file's actions, but this one directly edits building_progression
    # array contents rather than re-seeding stats, so a write that lands
    # while the player is actually online would get silently overwritten on
    # logout (the exact failure mode Restore-Builds/building_progression
    # writes elsewhere in this file guard against). Require a verified
    # status here rather than assuming offline on a DB hiccup.
    if ($World) {
        $target = Get-DuneNextGenProgressionTarget -World $World -PawnId $PawnId
        if (-not $target.ok) { return $target }
        if ($target.status -cne 'Offline') { return @{ok=$false;error='The selected character must be offline to repair building pieces.'} }
        $charID = $target.character_id
    } else {
        $off = Test-DunePlayerOffline -Ip $Ip -PawnId $PawnId -RequireVerifiedStatus
        if (-not $off.ok) { return @{ ok = $false; error = $off.reason } }

        $idSql = "SELECT id::text AS cid FROM dune.player_state WHERE player_pawn_id = $PawnId::bigint LIMIT 1;"
        $ir = Invoke-DuneSqlQuery -Ip $Ip -Sql $idSql -ReadOnly $true -MaxRows 1 -TimeoutSec 15
        if (-not $ir.ok) { return @{ ok = $false; error = "resolve character: $($ir.error)" } }
        $imaps = ConvertTo-DuneRowMaps -Result $ir
        if ($imaps.Count -eq 0) { return @{ ok = $false; error = "no character found for pawn $PawnId." } }
        $charID = [int64](ConvertTo-DuneInt $imaps[0]['cid'])
    }

    $idsArr = ConvertTo-DunePgTextArray $script:DuneOrphanedBuildingPieceIds
    $beforeSql = "SELECT COALESCE(array_length(new_buildable_pieces,1),0) AS cnt FROM dune.building_progression WHERE character_id=$charID::bigint;"
    $br = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $beforeSql -MaxRows 1 -TimeoutSec 15
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $beforeSql -ReadOnly $true -MaxRows 1 -TimeoutSec 15
    }
    if (-not $br.ok) { return @{ ok = $false; error = "read building_progression: $($br.error)" } }
    $bmaps = ConvertTo-DuneRowMaps -Result $br
    if ($bmaps.Count -eq 0) { return @{ ok = $true; message = 'No building_progression row for this character — nothing to repair.'; repaired = 0 } }
    $beforeCount = [int](ConvertTo-DuneInt $bmaps[0]['cnt'])

    $removeExpr = 'new_buildable_pieces'
    foreach ($bad in $script:DuneOrphanedBuildingPieceIds) {
        $safe = ConvertTo-DuneSqlString ([string]$bad)
        $removeExpr = "array_remove($removeExpr, '$safe')"
    }
    $sql = "UPDATE dune.building_progression SET new_buildable_pieces = $removeExpr WHERE character_id=$charID::bigint;"
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $charID -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "repair orphaned building pieces: $($r.error)" } }

    # Verify: read back rather than trusting the UPDATE's own success response.
    $vSql = "SELECT COALESCE(array_length(new_buildable_pieces,1),0) AS cnt, (new_buildable_pieces && $idsArr) AS still_has FROM dune.building_progression WHERE character_id=$charID::bigint;"
    $vr = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $vSql -MaxRows 1 -TimeoutSec 15
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $vSql -ReadOnly $true -MaxRows 1 -TimeoutSec 15
    }
    if (-not $vr.ok) { return @{ ok = $false; error = "verify repair: $($vr.error)" } }
    $vmaps = ConvertTo-DuneRowMaps -Result $vr
    $afterCount = if ($vmaps.Count -gt 0) { [int](ConvertTo-DuneInt $vmaps[0]['cnt']) } else { $beforeCount }
    $stillHas = if ($vmaps.Count -gt 0) { ConvertTo-DuneBool $vmaps[0]['still_has'] } else { $true }
    if ($stillHas) { return @{ ok = $false; error = 'Repair committed but verification still shows orphaned pieces present.' } }

    $removed = $beforeCount - $afterCount
    if ($removed -le 0) {
        return @{ ok = $true; message = 'No orphaned building pieces found — nothing to repair.'; repaired = 0 }
    }
    return @{
        ok = $true
        message = "Removed $removed orphaned building piece id(s) from pawn $PawnId's unlocked pieces."
        repaired = $removed
    }
}

# Max every non-zero roll on augment items owned by one player. Zero entries
# are structural placeholders and must remain zero. The roll ceiling comes from
# the confirmed in-game script; scoping through inventories.actor_id prevents
# another player's augments or world inventories from being changed.
function Invoke-DunePlayerMaxAugmentAttributes {
    param([string]$Ip, [long]$PawnId, [string]$World)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    if ($World) {
        $target = Get-DuneNextGenProgressionTarget -World $World -PawnId $PawnId
        if (-not $target.ok) { return $target }
        if ($target.status -cne 'Offline') { return @{ok=$false;error='The selected character must be offline before editing saved inventory.'} }
    }

    $scope = if ($World) { "AND EXISTS (SELECT 1 FROM dune.player_state WHERE id=$($target.character_id)::bigint AND player_pawn_id=inv.actor_id)" }
    $sql = @"
UPDATE dune.items i
SET stats = jsonb_set(
    i.stats,
    '{FAugmentItemStats,1,StatRolls}',
    (
        SELECT jsonb_agg(
            CASE
                WHEN jsonb_typeof(roll.value) <> 'number' OR roll.value::numeric = 0 THEN roll.value
                ELSE to_jsonb(1.003398::numeric)
            END
            ORDER BY roll.ordinality
        )
        FROM jsonb_array_elements(
            i.stats #> '{FAugmentItemStats,1,StatRolls}'
        ) WITH ORDINALITY AS roll(value, ordinality)
    ),
    false
)
FROM dune.inventories inv
WHERE inv.id = i.inventory_id
  AND inv.actor_id = $PawnId::bigint
  $scope
  AND i.template_id ILIKE '%Augment%'
  AND jsonb_typeof(i.stats #> '{FAugmentItemStats,1,StatRolls}') = 'array'
  AND jsonb_array_length(i.stats #> '{FAugmentItemStats,1,StatRolls}') > 0;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $target.character_id -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 60
    if (-not $r.ok) { return @{ ok = $false; error = "max augment attributes: $($r.error)" } }

    $updated = Get-DuneSqlAffected $r
    if ($updated -eq 0) {
        return @{ ok = $true; message = 'No augments with attribute rolls found for this player.'; updated = 0 }
    }
    return @{
        ok = $true
        message = "Maximized attributes on $updated augment(s). The player must relog before changes appear in-game."
        updated = $updated
    }
}

# Restore destroyed gear — OFFLINE only. Targets ONLY items that already have an
# FItemStackAndDurabilityStats block and whose CurrentDurability is 0 or NULL
# (Chopper's "completely dead" case the standard Repair didn't obviously cover).
# Same inventory_type scope as RepairGear. Each match is re-seeded to
# GREATEST(catalog.max_durability, item.MaxDurability, item.CurrentDurability,
# item.DecayedMaxDurability). It deliberately does NOT graft a durability block
# onto items that lack one — resources, consumables, and contract items
# legitimately have no durability and must be left alone.
function Invoke-DunePlayerRestoreDestroyedGear {
    param([string]$Ip, [long]$PawnId, [string]$World)
    if ($PawnId -le 0) { return @{ ok = $false; error = 'pawn_id is required.' } }
    if ($World) {
        $character = Get-DuneNextGenProgressionTarget -World $World -PawnId $PawnId
        if (-not $character.ok) { return $character }
        if ($character.status -cne 'Offline') { return @{ok=$false;error='The selected character must be offline before editing saved inventory.'} }
    }
    if (-not $World) {
        $off = Test-DunePlayerOffline -Ip $Ip -PawnId $PawnId
        if (-not $off.ok) { return @{ ok = $false; error = $off.reason } }
    }

    _Load-DuneProgressionNodesCatalog
    $invTypes = $script:DuneProgressionNodesCatalog.repairGearInventoryTypes
    $invTypesArr = '(' + (($invTypes | ForEach-Object { "$_::int" }) -join ',') + ')'

    $listSql = @"
SELECT i.id, i.template_id,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'MaxDurability')::float8, 0)        AS m,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'CurrentDurability')::float8, 0)    AS c,
       COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'DecayedMaxDurability')::float8, 0) AS d,
       (i.stats->'FItemStackAndDurabilityStats'->1 ? 'CurrentDurability') AS has_c
FROM dune.items i
JOIN dune.inventories inv ON inv.id = i.inventory_id
WHERE inv.actor_id = $PawnId::bigint
  AND inv.inventory_type IN $invTypesArr
  AND i.stats ? 'FItemStackAndDurabilityStats'
  AND COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'CurrentDurability')::float8, 0) <= 0;
"@
    $listRes = if ($World) {
        Invoke-DuneWorldListQuery -World $World -Sql $listSql -MaxRows 5000 -TimeoutSec 60
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $listSql -ReadOnly $true -MaxRows 5000 -TimeoutSec 60
    }
    if (-not $listRes.ok) { return @{ ok = $false; error = "restore destroyed (lookup): $($listRes.error)" } }

    $values = New-Object System.Collections.Generic.List[string]
    foreach ($r in (ConvertTo-DuneRowMaps -Result $listRes)) {
        $tmpl = [string]$r['template_id']
        $iMax = [double]([string]$r['m'])
        $iCur = [double]([string]$r['c'])
        $iDec = [double]([string]$r['d'])
        $cMax = Get-DuneItemCatalogMaxDurability -TemplateId $tmpl
        $hasCur = ConvertTo-DuneBool $r['has_c']
        $target = Resolve-DuneRepairDurabilityTarget -CatalogMax $cMax -CatalogKnown ([bool](Get-DuneGameplayItemRule -TemplateId $tmpl).durability_known) -ItemMax $iMax -ItemCurrent $iCur -ItemDecayedMax $iDec -HasCurrent $hasCur
        if ($target -gt 0) {
            $iid  = [long]$r['id']
            $tval = Format-DuneFloatForSql -Value $target
            $values.Add("($iid::bigint, $tval::float8)")
        }
    }
    if ($values.Count -eq 0) {
        return @{ ok = $true; message = 'No destroyed items with a durability block — nothing to restore.'; restored = 0 }
    }

    $valuesClause = ($values -join ', ')
    $scope = if ($World) {
        @"
AND EXISTS (
    SELECT 1 FROM dune.inventories inv JOIN dune.player_state ps ON ps.player_pawn_id=inv.actor_id
    WHERE inv.id=i.inventory_id AND ps.id=$($character.character_id)::bigint AND inv.actor_id=$PawnId::bigint
      AND inv.inventory_type IN $invTypesArr
)
AND i.stats ? 'FItemStackAndDurabilityStats'
AND COALESCE((i.stats #>> '{FItemStackAndDurabilityStats,1,CurrentDurability}')::float8,0) <= 0
"@
    }
    $sql = @"
UPDATE dune.items i
SET stats = jsonb_set(jsonb_set(jsonb_set(i.stats,
        '{FItemStackAndDurabilityStats,1,MaxDurability}',        to_jsonb(tgt.val), true),
        '{FItemStackAndDurabilityStats,1,CurrentDurability}',    to_jsonb(tgt.val), true),
        '{FItemStackAndDurabilityStats,1,DecayedMaxDurability}', to_jsonb(tgt.val), true)
FROM (VALUES $valuesClause) AS tgt(item_id, val)
WHERE i.id = tgt.item_id
$scope
RETURNING i.id::text AS item_id;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $character.character_id -Sql $sql -ReadOnly $false -MaxRows 5000 -TimeoutSec 60
    if (-not $r.ok) { return @{ ok = $false; error = "restore destroyed: $($r.error)" } }
    $restored = if ($World) { [int]$r.rowCount } else { @(ConvertTo-DuneRowMaps -Result $r).Count }
    if ($restored -eq 0) {
        return @{ ok = $true; message = 'No destroyed items with a durability block — nothing to restore.'; restored = 0 }
    }
    return @{
        ok = $true
        message = "Restored $restored destroyed item(s) to full durability on pawn $PawnId."
        restored = $restored
    }
}

# ---------------------------------------------------------------------------
# §4 — Vehicles
# ---------------------------------------------------------------------------

function Invoke-DuneVehicleRepair {
    param([string]$Ip, [long]$VehicleId, [string]$World)
    if ($VehicleId -le 0) { return @{ ok = $false; error = 'vehicle_id is required.' } }

    $defaultsJson = (Get-DuneVehicleModuleRepairDefaults | ConvertTo-Json -Compress).Replace("'", "''")
    $sql = @"
WITH defaults AS (
    SELECT key AS template_id, value::float8 AS target_durability
    FROM jsonb_each_text('$defaultsJson'::jsonb)
),
target AS (
    SELECT vm.id AS module_id,
           CASE WHEN COALESCE(to_jsonb(vm)->>'quality_level', '0') = '0' THEN d.target_durability
                WHEN jsonb_typeof(vm.stats #> '{FVehicleModuleDurabilityStats,1,MaxDurability}') = 'number'
                  THEN (vm.stats #>> '{FVehicleModuleDurabilityStats,1,MaxDurability}')::float8
           END AS target_durability
    FROM dune.vehicle_modules vm
    LEFT JOIN defaults d ON d.template_id = vm.template_id
    WHERE vm.vehicle_id = $VehicleId::bigint
),
updated AS (
UPDATE dune.vehicle_modules
SET stats = jsonb_set(
    jsonb_set(
        jsonb_set(vehicle_modules.stats,
            '{FVehicleModuleDurabilityStats,1,CurrentDurability}',
            to_jsonb(target.target_durability)),
        '{FVehicleModuleDurabilityStats,1,MaxDurability}',
        to_jsonb(target.target_durability)),
    '{FVehicleModuleDurabilityStats,1,DecayedMaxDurability}',
    to_jsonb(target.target_durability))
FROM target
WHERE vehicle_modules.id = target.module_id
  AND vehicle_modules.vehicle_id = $VehicleId::bigint
  AND target.target_durability > 0
RETURNING vehicle_modules.id
)
SELECT count(*)::text AS repaired,
       ((SELECT count(*) FROM dune.vehicle_modules WHERE vehicle_id = $VehicleId::bigint) - count(*))::text AS skipped
FROM updated;
"@
    if ($World) {
        $ur = (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload @{
            sql=$sql; readOnly=$false; maxRows=1; timeoutSec=30
        }).query
    } else {
        $ur = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30 -Bulk
        if (-not $ur.ok -and [string]$ur.error -match '(?i)connection .*closed by remote host') {
            Start-Sleep -Seconds 2
            $ur = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30 -Bulk
        }
    }
    if (-not $ur.ok) { return @{ ok = $false; error = "repair vehicle modules: $($ur.error)" } }
    $updated = ConvertTo-DuneRowMaps -Result $ur
    $repaired = if ($updated.Count -eq 1) { [int](ConvertTo-DuneInt $updated[0]['repaired']) } else { 0 }
    $skipped = if ($updated.Count -eq 1) { [int](ConvertTo-DuneInt $updated[0]['skipped']) } else { 0 }
    return @{
        ok = $true
        message = "Repaired $repaired vehicle module(s) on vehicle $VehicleId (skipped $skipped without a known durability cap)."
        repaired = $repaired; skipped = $skipped
    }
}

function Invoke-DuneVehicleRefuel {
    param([string]$Ip, [long]$VehicleId, [string]$World)
    if ($VehicleId -le 0) { return @{ ok = $false; error = 'vehicle_id is required.' } }
    if ($World) {
        $sql = @"
WITH vehicle AS (
    SELECT a.id, regexp_replace(a.class::text, '^.*[.]', '') AS component
    FROM dune.actors a
    WHERE a.id = $VehicleId::bigint
      AND (EXISTS (SELECT 1 FROM dune.permission_actor pa WHERE pa.actor_id = a.id AND pa.actor_type = 2)
           OR EXISTS (SELECT 1 FROM dune.backup_vehicles bv WHERE bv.vehicle_id = a.id))
    FOR UPDATE OF a
)
UPDATE dune.actors a
SET properties = jsonb_set(a.properties, ARRAY[vehicle.component, 'm_InitialFuel'], to_jsonb(1.0::float8), true)
FROM vehicle
WHERE a.id = vehicle.id AND jsonb_typeof(a.properties -> vehicle.component) = 'object'
RETURNING (a.properties #>> ARRAY[vehicle.component, 'm_InitialFuel'])::float8 = 1.0 AS refuelled;
"@
        $result = (Invoke-DuneNextGenRequest -ExpectedWorld $World -Action db-query -Payload @{
            sql=$sql; readOnly=$false; maxRows=1; timeoutSec=15
        }).query
        if (-not $result.ok) { return @{ok=$false; error="Refuel failed: $($result.error)"} }
        $rows = ConvertTo-DuneRowMaps -Result $result
        if ($rows.Count -ne 1 -or -not (Test-DuneTruthy $rows[0].refuelled)) {
            return @{ok=$false; error="Vehicle $VehicleId does not have a confirmed fuel component in this world."}
        }
        return @{ok=$true; message="Refuelled vehicle $VehicleId."}
    }

    $clsSql = "SELECT class::text AS cls FROM dune.actors WHERE id = $VehicleId::bigint;"
    $cr = Invoke-DuneSqlQuery -Ip $Ip -Sql $clsSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $cr.ok) { return @{ ok = $false; error = "lookup vehicle class: $($cr.error)" } }
    $cmaps = ConvertTo-DuneRowMaps -Result $cr
    if ($cmaps.Count -eq 0) {
        return @{ ok = $false; error = "vehicle $VehicleId not found." }
    }
    $cls = [string]$cmaps[0]['cls']
    if (-not $cls) { return @{ ok = $false; error = "vehicle $VehicleId has no class." } }
    # bpClass = basename after last "." — strip any leading "/Game/.../"
    $bp = $cls
    $idx = $bp.LastIndexOf('.')
    if ($idx -ge 0) { $bp = $bp.Substring($idx + 1) }
    $safeBp = ConvertTo-DuneSqlString $bp

    $upd = @"
UPDATE dune.actors
SET properties = jsonb_set(
    properties,
    ARRAY['$safeBp', 'm_InitialFuel'],
    to_jsonb(1.0::float8),
    true)
WHERE id = $VehicleId::bigint;
"@
    $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $upd -ReadOnly $false -MaxRows 1 -TimeoutSec 15
    if (-not $r.ok) { return @{ ok = $false; error = "refuel: $($r.error)" } }
    return @{ ok = $true; message = "Refuelled vehicle $VehicleId ($bp -> m_InitialFuel = 1.0)." }
}

# ---------------------------------------------------------------------------
# §5 — Teleport (offline path)
# ---------------------------------------------------------------------------

function Invoke-DunePlayerTeleportToPlayer {
    param(
        [string]$Ip,
        [long]$SourcePawnId,
        [long]$TargetPawnId,
        [Nullable[long]]$PartitionId = $null
    )
    if ($SourcePawnId -le 0) { return @{ ok = $false; error = 'source_pawn_id is required.' } }
    if ($TargetPawnId -le 0) { return @{ ok = $false; error = 'target_pawn_id is required.' } }

    # target pawn coords (needed for both online and offline paths). Coords live in
    # the `transform` composite (transform.location.x/y/z), NOT a `location` column.
    $tgtSql = @"
SELECT (transform).location.x AS x,
       (transform).location.y AS y,
       (transform).location.z AS z
FROM dune.actors WHERE id = $TargetPawnId::bigint;
"@
    $tr = Invoke-DuneSqlQuery -Ip $Ip -Sql $tgtSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $tr.ok) { return @{ ok = $false; error = "lookup target coords: $($tr.error)" } }
    $tmaps = ConvertTo-DuneRowMaps -Result $tr
    if ($tmaps.Count -eq 0) { return @{ ok = $false; error = "target pawn $TargetPawnId not found." } }
    $tx = [double]$tmaps[0]['x']; $ty = [double]$tmaps[0]['y']; $tz = [double]$tmaps[0]['z']

    # Online path -> RMQ TeleportToExact. Offline path -> admin_move_offline_player_to_partition.
    $off = Test-DunePlayerOffline -Ip $Ip -PawnId $SourcePawnId
    if (-not $off.ok) {
        # Online: send TeleportToExact via RMQ to the source player's FLS id.
        $flsResolve = Resolve-DuneFlsIdFromActorId -Ip $Ip -ActorId $SourcePawnId
        if (-not $flsResolve.ok) { return @{ ok = $false; error = "resolve source fls id: $($flsResolve.error)" } }
        $res = Invoke-DuneRmqTeleportToExact -FlsId $flsResolve.fls_id -X $tx -Y $ty -Z $tz
        if (-not $res.ok) { return $res }
        $res.message = "Sent TeleportToExact to online pawn $SourcePawnId -> ($tx, $ty, $tz) via RMQ."
        $res.path = 'rmq'; $res.x = $tx; $res.y = $ty; $res.z = $tz
        return $res
    }

    # Offline: source must resolve to an account/FLS id.
    $srcAcct = 0L
    $srcSql = "SELECT owner_account_id::text AS aid FROM dune.actors WHERE id = $SourcePawnId::bigint LIMIT 1;"
    $sr = Invoke-DuneSqlQuery -Ip $Ip -Sql $srcSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if ($sr.ok) {
        $maps = ConvertTo-DuneRowMaps -Result $sr
        if ($maps.Count -ge 1) { $srcAcct = [int64](ConvertTo-DuneInt $maps[0]['aid']) }
    }
    if ($srcAcct -le 0) { return @{ ok = $false; error = "source pawn $SourcePawnId has no account row." } }
    $fls = Get-DuneRawFuncomId -Ip $Ip -AccountId $srcAcct
    if (-not $fls.ok) { return @{ ok = $false; error = $fls.error } }
    $safeFls = ConvertTo-DuneSqlString $fls.funcom_id

    # resolve partition ($partId, not $pid — $PID is a read-only automatic var)
    $partId = 0L
    if ($PartitionId -and $PartitionId.HasValue) { $partId = [int64]$PartitionId.Value }
    if ($partId -le 0) {
        $pSql = "SELECT id::text AS pid FROM dune.world_partition WHERE COALESCE(is_blocked, false) = false ORDER BY id LIMIT 1;"
        $pr = Invoke-DuneSqlQuery -Ip $Ip -Sql $pSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
        if ($pr.ok) {
            $pmaps = ConvertTo-DuneRowMaps -Result $pr
            if ($pmaps.Count -ge 1) { $partId = [int64](ConvertTo-DuneInt $pmaps[0]['pid']) }
        }
        if ($partId -le 0) { return @{ ok = $false; error = 'no unblocked world_partition rows found.' } }
    }

    $sql = "SELECT dune.admin_move_offline_player_to_partition('$safeFls'::text, $partId::bigint, ROW($tx::float8, $ty::float8, $tz::float8)::dune.Vector);"
    $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "admin_move_offline_player_to_partition: $($r.error)" } }
    return @{
        ok = $true
        message = "Teleported offline pawn $SourcePawnId -> ($tx, $ty, $tz) on partition $partId."
        path = 'offline'
        partition = $partId; x = $tx; y = $ty; z = $tz
    }
}

# ---------------------------------------------------------------------------
# Named teleport / respawn destinations. Each entry is a navigable map or hub
# with a verified world-partition id + an anchor coordinate (pulled from real
# actors on that map). `partition` drives admin_move_offline_player_to_partition
# for teleport; `respawnMap` is the dune.actors.map-style name written into a
# respawn row. Coords/partitions verified live 2026-06-23 against build 23654991.
# ---------------------------------------------------------------------------
$script:DuneTeleportDestinations = @(
    [ordered]@{ id = 'hagga_basin';   label = 'Hagga Basin';     respawnMap = 'HaggaBasin';       partition = 1;  x = 163939;  y = 316397;  z = 2939  }
    [ordered]@{ id = 'deep_desert';   label = 'Deep Desert';     respawnMap = 'DeepDesert';       partition = 8;  x = -265065; y = -35981;  z = 2720  }
    [ordered]@{ id = 'arrakeen';      label = 'Arrakeen';        respawnMap = 'Arrakeen';         partition = 3;  x = 6038;    y = 417;     z = 52228 }
    [ordered]@{ id = 'harko_village'; label = 'Harko Village';   respawnMap = 'HarkoVillage';     partition = 4;  x = 3630;    y = 1876;    z = 13794 }
    [ordered]@{ id = 'ruins_tsimpo';  label = 'Ruins of Tsimpo'; respawnMap = 'TheRuinsOfTsimpo'; partition = 28; x = 13393;   y = 16955;   z = 1710  }
)

function Get-DuneTeleportDestinations {
    $list = @()
    foreach ($d in $script:DuneTeleportDestinations) {
        $list += [ordered]@{ id = [string]$d.id; label = [string]$d.label; map = [string]$d.respawnMap; partition = [int64]$d.partition }
    }
    return $list
}

function Get-DuneTeleportDestinationById {
    param([string]$Id)
    $key = ([string]$Id).Trim()
    foreach ($d in $script:DuneTeleportDestinations) { if ($d.id -eq $key) { return $d } }
    return $null
}

# Teleport a player to a named map/hub destination. Offline-only at the route
# layer: this writes the player's partition + location, which the game caches in
# RAM while connected. Resolves the source by account -> FLS id, then calls the
# same admin_move_offline_player_to_partition primitive the teleport-to-player
# offline path uses.
function Invoke-DunePlayerTeleportToLocation {
    param([string]$Ip, [long]$AccountId, [string]$Destination, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $dest = Get-DuneTeleportDestinationById -Id $Destination
    if (-not $dest) { return @{ ok = $false; error = "unknown destination '$Destination'." } }

    $fls = Get-DuneRawFuncomId -Ip $Ip -AccountId $AccountId -World $World
    if (-not $fls.ok) { return @{ ok = $false; error = $fls.error } }
    $safeFls = ConvertTo-DuneSqlString $fls.funcom_id
    $x = [double]$dest.x; $y = [double]$dest.y; $z = [double]$dest.z; $part = [int64]$dest.partition

    $sql = "SELECT dune.admin_move_offline_player_to_partition('$safeFls'::text, $part::bigint, ROW($x::float8, $y::float8, $z::float8)::dune.vector);"
    if ($World) {
        if (-not $fls.funcom_id) { return @{ ok=$false; error='The account has no game identity.' } }
        $sql = $sql.TrimEnd(';') + " FROM dune.world_partition WHERE partition_id=$part::bigint AND NOT COALESCE(blocked, false);"
        $r = Invoke-DuneProgressionQuery -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if ($r.ok -and @($r.rows).Count -ne 1) {
            return @{ ok=$false; error='The destination partition is unavailable on the selected server.' }
        }
    } else {
        $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = "teleport to location: $($r.error)" } }
    return @{
        ok = $true
        message = "Teleported to $($dest.label) (partition $part) - takes effect on next login."
        destination = [string]$dest.id; partition = $part; x = $x; y = $y; z = $z
    }
}

# Add a respawn point at a named destination for a player. NON-DESTRUCTIVE: this
# INSERTs a new Transform respawn row and leaves the player's existing respawn
# points intact. We deliberately do NOT call dune.update_respawn_locations(),
# which DELETES any existing rows not present in its input array. last_used set
# to now so the new point sorts as the most recent. Offline-only at the route.
function Invoke-DunePlayerSetRespawn {
    param([string]$Ip, [long]$AccountId, [string]$Destination, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $dest = Get-DuneTeleportDestinationById -Id $Destination
    if (-not $dest) { return @{ ok = $false; error = "unknown destination '$Destination'." } }

    $x = [double]$dest.x; $y = [double]$dest.y; $z = [double]$dest.z
    $safeMap = ConvertTo-DuneSqlString ([string]$dest.respawnMap)
    $safeGroup = ConvertTo-DuneSqlString ("Admin: " + [string]$dest.label)

    $sql = @"
INSERT INTO dune.player_respawn_locations
    (id, character_id, "group", locator_transform, locator_actor_id, locator_name, locator_name_index, map, dimension, last_used_timestamp)
VALUES (
    gen_random_uuid(), (SELECT id FROM dune.player_state WHERE account_id = $AccountId::bigint LIMIT 1), '$safeGroup',
    ROW(ROW($x::float8, $y::float8, $z::float8)::dune.vector, ROW(0,0,0,1)::dune.quaternion)::dune.transform,
    NULL, NULL, 0, '$safeMap', 0,
    (extract(epoch from now()) * 1000)::bigint
);
"@
    if ($World) {
        $r = Invoke-DuneProgressionQuery -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    } else {
        $r = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = "set respawn: $($r.error)" } }
    return @{
        ok = $true
        message = "Added a respawn point at $($dest.label) - takes effect on next login."
        destination = [string]$dest.id
    }
}

# ---------------------------------------------------------------------------
# §6 — Progression / journey / contracts / jobs / codex / tutorials
# ---------------------------------------------------------------------------

# Recruitment dialogue / contract-tracking tags per faction (Atreides=1, Harkonnen=2).
# Returns $null for unsupported factions (only houses have a recruitment questline).
function Get-DuneFactionRecruitTags {
    param([int]$FactionId)
    switch ($FactionId) {
        1 { @{ dialogue='DialogueFlags.Factions.SentToMeetHawat';      aligned='DialogueFlags.Factions.AlignedAtreides';  metRec='DialogueFlags.Factions.MetHawat';        factionUnlocked='Contract.Tracking.AtreidesFactionUnlocked';  recruitmentDone='Contract.Tracking.AtreidesRecruitmentCompleted' } }
        2 { @{ dialogue='DialogueFlags.Factions.SentToPiterDeVries';   aligned='DialogueFlags.Factions.AlignedHarkonnen'; metRec='DialogueFlags.Factions.MetPiterDeVries';  factionUnlocked='Contract.Tracking.HarkonnenFactionUnlocked'; recruitmentDone='Contract.Tracking.HarkonnenRecruitmentCompleted' } }
        default { $null }
    }
}

# UPSERT for the controller actor's FactionPlayerComponent.m_FactionDataArray entry.
# Unlike $script:DuneFactionComponentRepSqlTpl (which only UPDATEs an existing entry
# and silently no-ops when the array entry is missing), this creates the
# FactionPlayerComponent / appends the faction entry / updates it in place, matching
# the exact shape the game writes for a recruited member:
#   { "Faction": { "Name": <name> }, "timestamp": <epoch>, "ReputationAmount": <int> }
# Validated live (BEGIN/ROLLBACK) for create-from-nothing, append, and update.
function Get-DuneFactionComponentUpsertSql {
    param([long]$ActorId, [string]$FactionName, [int]$Rep)
    $safe = ($FactionName -replace "'", "''")
    return @"
UPDATE dune.actors a SET properties = jsonb_set(
    COALESCE(a.properties, '{}'::jsonb), '{FactionPlayerComponent}',
    COALESCE(a.properties->'FactionPlayerComponent', '{}'::jsonb) || jsonb_build_object('m_FactionDataArray',
      COALESCE((SELECT jsonb_agg(e) FROM jsonb_array_elements(
                  COALESCE(a.properties->'FactionPlayerComponent'->'m_FactionDataArray', '[]'::jsonb)) e
                WHERE e->'Faction'->>'Name' <> '$safe'), '[]'::jsonb)
      || jsonb_build_array(jsonb_build_object('Faction', jsonb_build_object('Name', '$safe'),
           'timestamp', to_jsonb(extract(epoch from now())), 'ReputationAmount', to_jsonb($($Rep)::int)))), true)
  WHERE a.id = $($ActorId)::bigint;
"@
}

# Returns the faction_id the controller is currently aligned to, or 0 if unaligned.
# (change_player_faction(->neutral) deletes the player_faction row, so a present row
# means the character is currently a faction member.)
function Get-DunePlayerAlignedFaction {
    param([string]$Ip, [long]$ControllerId, [string]$World)
    $sql = "SELECT faction_id::text AS fid FROM dune.player_faction WHERE actor_id = $ControllerId::bigint LIMIT 1;"
    $r = Invoke-DuneWorldListQuery -Ip $Ip -World $World -Sql $sql -MaxRows 1 -TimeoutSec 10
    if (-not $r.ok) { throw 'The selected faction alignment could not be verified.' }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) { return 0 }
    $alignment = [int](ConvertTo-DuneInt $maps[0]['fid'])
    if ($World -and $alignment -eq 3) { return 0 }
    return $alignment
}

# Establishes FULL faction membership for an OFFLINE, currently-UNALIGNED player so
# the game honours it after a battlegroup restart: alignment + the recruitment /
# ClimbTheRanks journey nodes + faction tags + the FactionPlayerComponent entry +
# reputation. This mirrors a real recruited member (the trader unlocks and the
# recruiter quest stops re-offering), closing the gap where rep-only writes landed
# on rows the game ignores. Atreides/Harkonnen only.
function Invoke-DuneEstablishFactionMembership {
    param([string]$Ip, [long]$ControllerId, [long]$AccountId, [int]$FactionId, [int]$Rep, [string]$World, [switch]$RequireUnaligned)
    if ($ControllerId -le 0) { return @{ ok = $false; error = 'controller id is required.' } }
    if ($AccountId   -le 0) { return @{ ok = $false; error = 'account id is required.' } }
    $recruit = Get-DuneFactionRecruitTags $FactionId
    if (-not $recruit) { return @{ ok = $false; error = 'establish-membership supports Atreides or Harkonnen only.' } }
    if ($Rep -lt 0) { $Rep = 0 }
    if ($Rep -gt $script:DuneFactionRepCap) { $Rep = $script:DuneFactionRepCap }

    $factionName  = Get-DuneFactionDisplayName $FactionId
    $factionLower = $factionName.ToLowerInvariant()
    $tier   = Convert-DuneRepToTier $Rep
    $preset = if ($tier -ge 19) { 'rank19_eligible' } else { 'ch3_start' }

    $fls = Get-DuneRawFuncomId -Ip $Ip -World $World -AccountId $AccountId
    if (-not $fls.ok) { return @{ ok = $false; error = $fls.error } }
    $safeFls = ConvertTo-DuneSqlString $fls.funcom_id

    $nodes = Get-DuneNodesForPreset -Faction $factionLower -Preset $preset
    if ($nodes.Count -eq 0) { return @{ ok = $false; error = 'progression-nodes catalog empty (data file missing?).' } }
    $nodesArr = ConvertTo-DunePgTextArray $nodes

    $allTags = @(
        $recruit.dialogue, $recruit.aligned, $recruit.metRec,
        $recruit.factionUnlocked, $recruit.recruitmentDone,
        'DialogueFlags.Factions.FactionIntro',
        'DialogueFlags.Factions.FactionRank1',
        'DialogueFlags.Factions.FactionRank3',
        'DialogueFlags.Factions.MetARecruiter',
        'DialogueFlags.Factions.PlayedAllegianceCinematic',
        'DialogueFlags.Factions.SeenAnvilCinematic'
    )
    if ($tier -ge 19) { $allTags += 'Journey.LandsraadContractsUnlocked' }
    $changes = Get-DuneFactionTierTagChanges -FactionName $factionName -Tier $tier
    $tagsArr = ConvertTo-DunePgTextArray ($allTags + $changes.add)
    $removeArr = ConvertTo-DunePgTextArray $changes.remove

    $compSql = Get-DuneFactionComponentUpsertSql -ActorId $ControllerId -FactionName $factionName -Rep $Rep

    # Single transaction: complete recruitment nodes, align, write tags, set rep on
    # the table, and upsert the FactionPlayerComponent entry the game reads at login.
    $scopeCheck = if ($RequireUnaligned) {
        "IF EXISTS (SELECT 1 FROM dune.player_faction WHERE actor_id=$ControllerId::bigint AND faction_id NOT IN (0,3)) THEN RAISE EXCEPTION 'The selected faction membership changed. Refresh and retry.'; END IF;"
    }
    $body = @"
IF NOT EXISTS (SELECT 1 FROM dune.player_state ps JOIN dune.accounts a ON a.id=ps.account_id WHERE ps.account_id=$AccountId::bigint AND ps.player_controller_id=$ControllerId::bigint AND a."user"='$safeFls') THEN RAISE EXCEPTION 'The selected character changed.'; END IF;
$scopeCheck
PERFORM dune.complete_journey_story_nodes_for_player('$safeFls'::text, $nodesArr);
PERFORM dune.change_player_faction($ControllerId::bigint, $FactionId::smallint, 3::smallint, NOW()::timestamp);
PERFORM dune.update_player_tags($AccountId::bigint, $tagsArr, $removeArr);
PERFORM dune.set_player_faction_reputation($ControllerId::bigint, $FactionId::smallint, $Rep::integer);
$compSql
"@
    $tx = New-DuneFactionTransaction -World $World -AccountId $AccountId -ControllerId $ControllerId -Body $body
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $tx -ReadOnly $false -MaxRows 1 -TimeoutSec 90 -Bulk:([bool]$World)
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "establish-membership tx: $($r.error)" }
    }

    $tierName = Get-DuneFactionTierName $FactionId $tier
    return @{
        ok = $true
        faction = $factionName; faction_id = $FactionId; rep = $Rep; tier = $tier; tier_name = $tierName
        nodes = $nodes.Count; controller_id = $ControllerId
        message = "Established $factionName membership at tier $tier ($tierName), rep $Rep - $($nodes.Count) recruitment nodes completed + faction tags + standing. Takes effect on next login."
    }
}

function Invoke-DunePlayerProgressionUnlock {
    param([string]$Ip, [long]$ActorId, [string]$Faction, [string]$Preset, [string]$World)
    if ($ActorId -le 0) { return @{ ok = $false; error = 'actor_id is required.' } }
    $factionLower = $Faction.ToLowerInvariant()
    $factionID = switch ($factionLower) {
        'atreides'  { 1 }
        'harkonnen' { 2 }
        default     { 0 }
    }
    if ($factionID -eq 0) { return @{ ok = $false; error = 'faction must be atreides or harkonnen' } }
    $presetLower = $Preset.ToLowerInvariant()
    $targetTier = 0
    switch ($presetLower) {
        'ch3_start'        { $targetTier = 5 }
        'rank19_eligible'  { $targetTier = 19 }
        'rank20'           { $targetTier = 20 }
        default { return @{ ok = $false; error = 'preset must be ch3_start, rank19_eligible, or rank20' } }
    }

    # actor -> account + controller
    $accCtlSql = @"
SELECT COALESCE(a.owner_account_id, 0)::text AS aid,
       COALESCE(ps.player_controller_id, 0)::text AS cid
FROM dune.actors a
LEFT JOIN dune.player_state ps ON ps.account_id = a.owner_account_id
WHERE a.id = $ActorId::bigint
LIMIT 1;
"@
    $acr = Invoke-DuneWorldListQuery -Ip $Ip -World $World -Sql $accCtlSql -MaxRows 1 -TimeoutSec 10
    if (-not $acr.ok) { return @{ ok = $false; error = "lookup account: $($acr.error)" } }
    $acmaps = ConvertTo-DuneRowMaps -Result $acr
    if ($acmaps.Count -eq 0) { return @{ ok = $false; error = "actor $ActorId not found." } }
    $accountID = [int64](ConvertTo-DuneInt $acmaps[0]['aid'])
    $controllerID = [int64](ConvertTo-DuneInt $acmaps[0]['cid'])
    if ($accountID -le 0) { return @{ ok = $false; error = "actor $ActorId has no owner_account_id." } }
    if ($controllerID -le 0) { return @{ ok = $false; error = "actor $ActorId has no controller (player_state row missing)." } }

    $factionName = Get-DuneFactionDisplayName $factionID
    if ($targetTier -eq 20) {
        return Invoke-DunePlayerSetFactionTier -Ip $Ip -World $World -ActorId $controllerID -FactionId $factionID -Tier $targetTier
    }
    $targetRep = $script:DuneFactionTierThresholds[$targetTier]
    if ($targetTier -gt 0) { $targetRep++ }

    $res = Invoke-DuneEstablishFactionMembership -Ip $Ip -World $World -ControllerId $controllerID -AccountId $accountID -FactionId $factionID -Rep $targetRep
    if ($res.ok) {
        $res.message = ("Progression unlock ($presetLower/$factionLower): $($res.nodes) journey nodes completed + " +
                        "$factionName tier tags 0-5 + rep tier $($res.tier) on controller $controllerID - takes effect on next login.")
    }
    return $res
}

function Invoke-DunePlayerProgressionReverse {
    param([string]$Ip, [long]$ActorId, [string]$Faction, [string]$Preset, [string]$World)
    if ($ActorId -le 0) { return @{ ok = $false; error = 'actor_id is required.' } }
    $factionLower = $Faction.ToLowerInvariant()
    $presetLower = $Preset.ToLowerInvariant()
    if ($factionLower -ne 'atreides' -and $factionLower -ne 'harkonnen') {
        return @{ ok = $false; error = 'faction must be atreides or harkonnen' }
    }
    if ($presetLower -ne 'ch3_start' -and $presetLower -ne 'rank19_eligible') {
        return @{ ok = $false; error = 'preset must be ch3_start or rank19_eligible' }
    }

    $accountID = Get-DuneAccountIdFromActor -Ip $Ip -World $World -ActorId $ActorId
    if ($accountID -le 0) { return @{ ok = $false; error = "actor $ActorId has no owner_account_id." } }

    $factionID = if ($factionLower -eq 'atreides') { 1 } else { 2 }
    $factionName = Get-DuneFactionDisplayName $factionID
    $nodes = Get-DuneNodesForPreset -Faction $factionLower -Preset $presetLower

    # Tags to remove = baseline + faction + Tier0..5 (matches the forward set,
    # minus things we never want to roll back like Aligned/Recruited which would
    # break re-attempts).
    $removeTags = @(
        'DialogueFlags.Factions.FactionIntro',
        'DialogueFlags.Factions.FactionRank1',
        'DialogueFlags.Factions.FactionRank3',
        'DialogueFlags.Factions.MetARecruiter',
        'DialogueFlags.Factions.PlayedAllegianceCinematic',
        'DialogueFlags.Factions.SeenAnvilCinematic'
    )
    for ($t = 0; $t -le 5; $t++) { $removeTags += "Faction.$factionName.Tier$t" }
    if ($presetLower -eq 'rank19_eligible') {
        $removeTags += 'Journey.LandsraadContractsUnlocked'
    }
    $tagsArr = ConvertTo-DunePgTextArray $removeTags

    if ($nodes.Count -eq 0) { return @{ ok = $false; error = 'progression-nodes catalog empty.' } }

    $nodeUpdates = ''
    foreach ($n in $nodes) {
        $safe = ConvertTo-DuneSqlString $n
        $nodeUpdates += "UPDATE dune.journey_story_node SET complete_condition_state='false'::jsonb, has_pending_reward=false WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id=$accountID::bigint) AND (story_node_id='$safe' OR story_node_id LIKE '$safe.%');`n"
    }

    $call = if ($World) { 'PERFORM' } else { 'SELECT' }
    $tx = @"
BEGIN;
$call dune.update_player_tags($accountID::bigint, ARRAY[]::text[], $tagsArr);
$nodeUpdates
COMMIT;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $tx -ReadOnly $false -MaxRows 1 -TimeoutSec 120 -Bulk
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "progression-reverse tx: $($r.error)" }
    }
    return @{
        ok = $true
        message = ("Progression reverse ($presetLower/$factionLower): reset $($nodes.Count) journey node(s) " +
                   "+ removed $($removeTags.Count) tag(s). Rep + faction alignment untouched.")
        nodes = $nodes.Count; tags = $removeTags.Count; faction = $factionName
    }
}

# Completely wipe a player's faction progression so they can start fresh.
# Removes ALL Atreides/Harkonnen journey nodes (DA_FQ_ClimbTheRanks*), zeroes
# faction reputation + alignment, and deletes every faction/rank/recruitment tag
# for the chosen faction (or both). Offline-only — the game holds this state in
# RAM while connected. $Faction = 'atreides' | 'harkonnen' | 'both'.
function Get-DuneFactionFortressContracts {
    param([ValidateSet('Atre','Hark','Both')][string]$Faction, $Catalog)
    $chains = @(
        if ($Faction -in 'Atre','Both') { 'The Absent Colonel'; 'Payload'; 'The Tisiphone' }
        if ($Faction -in 'Hark','Both') { 'Cleanup Detail'; 'Counter Agent'; 'Pinching Spice' }
    )
    foreach ($id in $Catalog.contractChains.Keys) {
        if (@($Catalog.contractChains[$id] | Where-Object { $_ -in $chains }).Count) { $id }
    }
}

function Invoke-DunePlayerResetFaction {
    param([string]$Ip, [long]$AccountId, [string]$Faction, [bool]$Deep = $false, [switch]$BuildOnly, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $fl = ([string]$Faction).ToLowerInvariant()
    if ($fl -ne 'atreides' -and $fl -ne 'harkonnen' -and $fl -ne 'both') {
        return @{ ok = $false; error = 'faction must be atreides, harkonnen, or both' }
    }
    $controllerID = Get-DunePlayerControllerFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($controllerID -le 0) { return @{ ok = $false; error = "no player_controller for account $AccountId." } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($World -and $pawnID -le 0) { return @{ ok = $false; error = 'The character could not be verified for faction contract reset.' } }

    $factions = if ($fl -eq 'both') { @('Atreides','Harkonnen') } else { @((Get-Culture).TextInfo.ToTitleCase($fl)) }
    $charScope = "character_id IN (SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint)"
    $isBoth = ($fl -eq 'both')
    $catalog = Get-DuneTagsData
    $fortressFaction = switch ($fl) { 'atreides' { 'Atre' }; 'harkonnen' { 'Hark' }; default { 'Both' } }
    $fortressContracts = @(Get-DuneFactionFortressContracts -Faction $fortressFaction -Catalog $catalog)
    $fortressNames = ConvertTo-DunePgTextArray @($fortressContracts | ForEach-Object { $_.Substring('DA_CT_'.Length) })
    $fortressTags = ConvertTo-DunePgTextArray @($fortressContracts | ForEach-Object { $catalog.contractTags[$_] } | Sort-Object -Unique)
    $factionJourney = @"
(story_node_id='DA_FQ_ClimbTheRanks'
 OR left(story_node_id,length('DA_FQ_ClimbTheRanks.'))='DA_FQ_ClimbTheRanks.'
 OR story_node_id IN ('DA_SQ_OverlandMap.AtreLandsraadMission','DA_SQ_OverlandMap.HarkLandsraadMission')
 OR left(story_node_id,length('DA_SQ_OverlandMap.AtreLandsraadMission.'))='DA_SQ_OverlandMap.AtreLandsraadMission.'
 OR left(story_node_id,length('DA_SQ_OverlandMap.HarkLandsraadMission.'))='DA_SQ_OverlandMap.HarkLandsraadMission.')
"@
    $factionContract = @"
template_id='ContractItem'
  AND inventory_id IN (SELECT id FROM dune.inventories WHERE actor_id=$pawnID::bigint AND inventory_type=29)
  AND (
      left(stats->'FContractItemStats'->1->'ContractName'->>'Name',9) IN ('Fac_Atre_','Fac_Hark_')
      OR stats->'FContractItemStats'->1->'ContractName'->>'Name'=ANY($fortressNames)
  )
"@

    # Build the tag LIKE patterns for the wipe. The wildcard %Atreides%/%Harkonnen%/
    # %Atre%/%Hark% patterns handle per-faction suffixed tags (e.g.
    # R*C*Completed_Atreides, Fac_Atre_*, DialogueFlags.*Atre*).
    # Single-faction scope: only wipe tags that clearly belong to that faction.
    # 'both' scope: also wipe the shared / neutral faction-storyline markers below.
    $likes = [System.Collections.Generic.List[string]]::new()
    [void]$likes.Add("tag LIKE 'Faction.%'")
    [void]$likes.Add("tag LIKE 'FactionStoryline%'")
    [void]$likes.Add("tag LIKE 'DialogueFlags.Faction.%'")
    [void]$likes.Add("tag LIKE 'DialogueFlags.Factions.%'")
    [void]$likes.Add("tag LIKE 'Contract.Faction.%'")
    [void]$likes.Add("tag = 'Journey.LandsraadContractsUnlocked'")
    [void]$likes.Add("tag LIKE 'Contract.Tracking.%FactionUnlocked'")
    [void]$likes.Add("tag LIKE 'Contract.Tracking.%RecruitmentCompleted'")
    if ($isBoth) {
        [void]$likes.Add("tag LIKE '%Atreides%'")
        [void]$likes.Add("tag LIKE '%Harkonnen%'")
        [void]$likes.Add("tag LIKE '%Atre%'")
        [void]$likes.Add("tag LIKE '%Hark%'")
    } else {
        # single-faction: match the specific faction's tag variants
        if ($fl -eq 'atreides') {
            [void]$likes.Add("tag LIKE '%Atreides%'")
            [void]$likes.Add("tag LIKE '%Atre%'")
        } else {
            [void]$likes.Add("tag LIKE '%Harkonnen%'")
            [void]$likes.Add("tag LIKE '%Hark%'")
        }
    }
    # --- FactionStory rank grid + milestones (R*C*Completed, SentToMeetAndreaGanan,
    #     TalkedToDeserter, TestOfLoyaltyCompleted, etc.). Per-faction rows are
    #     suffixed (R*C*Completed_Atreides / _Harkonnen) and already covered above;
    #     the un-suffixed neutral shared markers here are only safe on 'both'.
    [void]$likes.Add("tag LIKE 'Contract.Tracking.FactionStory.%'")
    # --- Named faction storyline beats (FindSkorda, RecoverSpyReport). A player is on
    #     only one faction path at a time, so these are safe to wipe on any scope.
    [void]$likes.Add("tag LIKE 'Contract.Tracking.Completed.FactionStoryline.%'")
    # --- MaasKharet faction-agent contracts + dialogue + locations + lore.
    [void]$likes.Add("tag LIKE 'Contract.Tracking.Completed.MaasKharet%'")
    [void]$likes.Add("tag LIKE 'Contract.Target.Dialogue.FactionRank%'")
    [void]$likes.Add("tag LIKE 'Contract.Target.Location.MaasKharet%'")
    [void]$likes.Add("tag LIKE 'Contract.Target.Lore.MaasKharet%'")
    # --- Rank 4 Arrakeen Social Hub banquet sub-state (BlackMarketVendorInterrogated,
    #     WarehouseInvestigated). Shared faction-milestone dialogue.
    [void]$likes.Add("tag LIKE 'Contract.Target.Dialogue.Arrakeen_Social_Hub.Banquet.%'")
    # --- Faction-recruiter introduction flags. Atreides = ThufirHawat; Harkonnen =
    #     PiterDeVries. MaasKharet is the shared cross-faction agent. Match by name
    #     so single-faction scope only clears the matching recruiter.
    if ($isBoth -or $fl -eq 'atreides') {
        [void]$likes.Add("tag = 'DialogueFlags.IntroductionDone.ThufirHawat'")
    }
    if ($isBoth -or $fl -eq 'harkonnen') {
        [void]$likes.Add("tag = 'DialogueFlags.IntroductionDone.PiterDeVries'")
    }
    [void]$likes.Add("tag = 'DialogueFlags.IntroductionDone.MaasKharet'")
    [void]$likes.Add("tag = 'Contract.Tracking.FactionsKytheriaInvestigationCompleted'")
    [void]$likes.Add("tag = ANY($fortressTags)")
    $likesJoined = ($likes -join ' OR ')
    if ($BuildOnly) {
        # Name wildcards such as %Hark% must not remove Harko POI discoveries
        # or character bonuses when composing the post-NPE reset.
        $likesJoined = "($likesJoined) AND tag NOT LIKE 'Character.%' AND tag NOT LIKE 'Skills.%' AND tag NOT LIKE 'Exploration.%' AND tag NOT LIKE 'DialogueFlags.Caste.%' AND tag NOT LIKE 'DialogueFlags.Mentor.%'"
    }

    # Reset ClimbTheRanks journey nodes to incomplete (NOT delete — deleting stops
    # the game re-offering them, so the recruiter quest can't be replayed). Also
    # clear reveal_condition_state — otherwise the STORY tab still renders every
    # previously-revealed chapter as an active quest card (root cause of the stuck
    # "Hunting Skorda" and similar cards observed on live characters).
    # Deep reset — optional. Wipe faction-related Dunipedia lore fragments so the
    # character reads as if the faction storyline was never encountered. Neutral
    # world lore (ManualOfTheFriendlyDesert, WarForArrakis.Bandits) is preserved.
    $deepPatterns = [System.Collections.Generic.List[string]]::new()
    if ($Deep) {
        if ($isBoth -or $fl -eq 'atreides') {
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_KnownUniverse.TheRiseOfHouseAtreides%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Ariste Atreides%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.House Atreides%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Leto Atreides%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Paul Atreides%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Jessica%'")
        }
        if ($isBoth -or $fl -eq 'harkonnen') {
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Baron Vladimir Harkonnen%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Feyd Rautha Harkonnen%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.Glossu Rabban Harkonnen%'")
            [void]$deepPatterns.Add("story_node_id LIKE 'DA_Dunipedia_WarForArrakis.House Harkonnen%'")
        }
    }
    $hasDeep = ($Deep -and $deepPatterns.Count -gt 0)
    $deepJoined = if ($hasDeep) { ($deepPatterns -join ' OR ') } else { '' }

    # --- Pre-count what will change, for a useful success message. Character
    #     name too, so the toast reads naturally.
    $loreCountSql = if ($hasDeep) {
        "(SELECT COUNT(*) FROM dune.journey_story_node WHERE $charScope AND ($deepJoined))"
    } else { '0::bigint' }
    $countSql = @"
SELECT
  (SELECT COALESCE(properties->'CharacterProfileComponent'->>'m_CharacterName','account '||$AccountId::text) FROM dune.actors WHERE id=$controllerID::bigint) AS name,
  (SELECT COUNT(*) FROM dune.player_tags WHERE $charScope AND ($likesJoined)) AS tag_n,
  (SELECT COUNT(*) FROM dune.journey_story_node WHERE $charScope AND $factionJourney) AS node_n,
  (SELECT COUNT(*) FROM dune.items WHERE $factionContract) AS contract_n,
  $loreCountSql AS lore_n
"@
    $cr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $countSql -ReadOnly $true -MaxRows 1 -TimeoutSec 30
    $tagN = 0; $nodeN = 0; $contractN = 0; $loreN = 0; $playerName = "account $AccountId"
    if ($World -and -not $cr.ok) { return @{ok=$false;error="read faction reset scope: $($cr.error)"} }
    if ($cr.ok -and $cr.rows -and $cr.rows.Count -gt 0) {
        $row0 = if ($World) { (ConvertTo-DuneRowMaps -Result $cr)[0] } else { $cr.rows[0] }
        if ($row0.name) { $playerName = [string]$row0.name }
        $tagN  = [int]$row0.tag_n
        $nodeN = [int]$row0.node_n
        $contractN = [int]$row0.contract_n
        $loreN = [int]$row0.lore_n
    }

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('BEGIN;')
    $call = if ($World) { 'PERFORM' } else { 'SELECT' }
    # zero rep + reset alignment to None (3) so the recruiter funnel re-triggers.
    # Faction reputation is dual-written: the player_faction_reputation TABLE *and*
    # the pawn's FactionPlayerComponent (actors.properties). The game reads the
    # component at runtime, so zeroing only the table leaves a stale maxed value
    # that reappears on login — we must zero BOTH (mirrors give-rep / progression).
    [void]$sb.AppendLine("$call dune.set_player_faction_reputation($controllerID::bigint, 1::smallint, 0::integer);")
    [void]$sb.AppendLine("$call dune.set_player_faction_reputation($controllerID::bigint, 2::smallint, 0::integer);")
    [void]$sb.AppendLine([string]::Format($script:DuneFactionComponentRepSqlTpl, $controllerID, 'Atreides', 0))
    [void]$sb.AppendLine([string]::Format($script:DuneFactionComponentRepSqlTpl, $controllerID, 'Harkonnen', 0))
    [void]$sb.AppendLine("$call dune.change_player_faction($controllerID::bigint, 3::smallint, 3::smallint, NOW()::timestamp);")
    [void]$sb.AppendLine("DELETE FROM dune.player_tags WHERE $charScope AND ($likesJoined);")
    [void]$sb.AppendLine("UPDATE dune.journey_story_node SET complete_condition_state='false'::jsonb, reveal_condition_state='false'::jsonb, has_pending_reward=false WHERE $charScope AND $factionJourney;")
    if ($hasDeep) {
        [void]$sb.AppendLine("UPDATE dune.journey_story_node SET complete_condition_state='false'::jsonb, reveal_condition_state='false'::jsonb, has_pending_reward=false WHERE $charScope AND ($deepJoined);")
    }
    # Remove lingering faction-storyline contract ITEMS (Fac_Atre_* / Fac_Hark_*) from
    # the pawn's contract inventory (inventory_type 29). The rep/tag/journey reset above
    # does NOT touch these item rows, so without this the completed-but-uncleared faction
    # contract cards keep showing in the Arrakeen Contract tab after a wipe (e.g. a stuck
    # "Skorda's Last Stand: Report to Hawat" or "The Last Beacon"). Then clear the pawn's
    # tracked-contract pointer if it now dangles (points at a row we just deleted).
    # Non-faction contracts (Survival/Trainer/Landsraad) are intentionally left alone.
    if ($pawnID -gt 0) {
        [void]$sb.AppendLine("DELETE FROM dune.items WHERE $factionContract;")
        [void]$sb.AppendLine("UPDATE dune.actors a SET properties = jsonb_set(a.properties, '{ContractsCoordinatorComponent,m_TrackedContractItemUid}', to_jsonb('!!itm#0'::text)) WHERE a.id=$pawnID::bigint AND a.properties ? 'ContractsCoordinatorComponent' AND COALESCE(a.properties->'ContractsCoordinatorComponent'->>'m_TrackedContractItemUid','!!itm#0') <> '!!itm#0' AND NOT EXISTS (SELECT 1 FROM dune.items it WHERE ('!!itm#'||it.id::text) = a.properties->'ContractsCoordinatorComponent'->>'m_TrackedContractItemUid');")
    }
    [void]$sb.AppendLine('COMMIT;')

    if ($BuildOnly) { return @{ ok = $true; sql = $sb.ToString() } }

    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sb.ToString() -ReadOnly $false -MaxRows 1 -TimeoutSec 120 -Bulk:([bool]$World)
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "reset-faction tx: $($r.error)" }
    }
    $lorePart = if ($hasDeep) { ", cleared $loreN Dunipedia lore node(s)" } else { '' }
    $msg = "Reset faction for '$playerName' ($fl): removed $tagN tag(s), reset $nodeN faction journey node(s), and cleared $contractN contract(s)$lorePart. Takes effect on next login."
    return @{ ok = $true; message = $msg; faction = $fl; deep = [bool]$Deep; tags = $tagN; nodes = $nodeN; contracts = $contractN; lore = $loreN }
}

function Invoke-DuneBloodAndIce {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { throw 'A selected account is required.' }
    # A single statement keeps story, research, construction and Elara's contract atomic.
    $sql = @'
DO $dst_polar$
DECLARE
 selected dune.encrypted_player_state%ROWTYPE;
 pawn dune.actors%ROWTYPE;
 additions text[]; removals text[]; expected_tags text[]; actual_tags text[];
 short_names text[]; expected_pawn jsonb; tracked text;
 requested jsonb := '{
  "add": [
    "Contract.Tracking.Completed.PolarCap_Funnel_ElaraWaterWars",
    "Journey.WaterWars.Completed",
    "Journey.WaterWars.FabricatorUnlocked",
    "Journey.WaterWars.Facility.BrokenDoors",
    "Journey.FacilityDungeon.Progression.Completed",
    "Journey.WaterWars.LingarsOffice.ShowItems"
  ],
  "remove": [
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
  ],
  "short_names": [
    "PolarCap_Funnel_ElaraWaterWars"
  ]
}'::jsonb;
BEGIN
 SELECT * INTO STRICT selected FROM dune.encrypted_player_state
 WHERE account_id=__ACCOUNT__::bigint AND character_state='Active' FOR UPDATE;
 IF selected.online_status IS DISTINCT FROM 'Offline' THEN RAISE EXCEPTION 'The character must finish logging out and show Offline before changing contracts.'; END IF;
 SELECT * INTO STRICT pawn FROM dune.actors WHERE id=selected.player_pawn_id AND owner_account_id=selected.account_id FOR UPDATE;
   -- Use the same offline character and transaction as the contract and tag writes.
  IF NOT EXISTS (SELECT 1 FROM dune.journey_story_node WHERE character_id=selected.id AND story_node_id='DA_SQ_WaterWars')
     OR NOT EXISTS (SELECT 1 FROM dune.journey_story_node WHERE character_id=selected.id AND story_node_id='DA_SQ_WaterWars.TheEnd.Reconvene.TalkToTekna') THEN
   RAISE EXCEPTION 'Blood and Ice is missing or incomplete in this save. No changes were made.';
  END IF;
  UPDATE dune.journey_story_node
   SET complete_condition_state='true'::jsonb, reveal_condition_state='true'::jsonb
   WHERE character_id=selected.id AND (story_node_id='DA_SQ_WaterWars' OR starts_with(story_node_id,'DA_SQ_WaterWars.'));
  IF EXISTS (SELECT 1 FROM dune.journey_story_node WHERE character_id=selected.id
     AND (story_node_id='DA_SQ_WaterWars' OR starts_with(story_node_id,'DA_SQ_WaterWars.'))
     AND (complete_condition_state IS DISTINCT FROM 'true'::jsonb OR reveal_condition_state IS DISTINCT FROM 'true'::jsonb)) THEN
   RAISE EXCEPTION 'Blood and Ice completion failed verification.';
  END IF;
  -- Only the four buildables gated by the Water Wars journey. Preserve
  -- unrelated research, Intel, and any additional fields on existing entries.
  DECLARE
   tech_path text[] := ARRAY['TechKnowledgePlayerComponent','m_TechKnowledge','m_TechKnowledgeData'];
   devices text[] := ARRAY['BLD_PolarFabricator_Patent','BLD_IceRefinery_Patent','BLD_IsotopeGenerator_Patent','BLD_WaterTower_Patent'];
   knowledge jsonb := pawn.properties #> tech_path;
   learned text[];
   pieces text[];
   had_builds boolean;
   patent text;
   piece text;
   device text;
   slot integer;
   matches integer;
  BEGIN
   IF jsonb_typeof(knowledge) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Could not verify the saved research list. No changes were made.';
   END IF;
   -- Purchased research disables buying the tech again. Construction uses
   -- the character's separate, unprefixed building patents.
   SELECT learned_building_sets,new_buildable_pieces INTO learned,pieces
    FROM dune.building_progression WHERE character_id=selected.id FOR UPDATE;
   had_builds:=FOUND;
   FOREACH device IN ARRAY devices LOOP
    patent:=substr(device,5);
    piece:=replace(patent,'_Patent','_Placeable');
    IF array_position(learned,patent) IS NULL THEN
     learned:=array_append(learned,patent);
     IF array_position(pieces,piece) IS NULL THEN
      pieces:=array_append(pieces,piece);
     END IF;
    END IF;
    SELECT count(*), min(ordinality)-1 INTO matches,slot
     FROM jsonb_array_elements(knowledge) WITH ORDINALITY WHERE value->>'ItemKey'=device;
    IF matches>1 THEN RAISE EXCEPTION 'Duplicate Polar device research entry.'; END IF;
    IF matches=0 THEN
     knowledge:=knowledge||jsonb_build_array(jsonb_build_object('ItemKey',device,'UnlockedState','Purchased','bIsNewEntry',false));
    ELSE
     knowledge:=jsonb_set(knowledge,ARRAY[slot::text,'UnlockedState'],'"Purchased"'::jsonb,true);
    END IF;
   END LOOP;
   IF had_builds THEN
    UPDATE dune.building_progression SET learned_building_sets=learned,new_buildable_pieces=pieces
     WHERE character_id=selected.id AND learned_building_sets IS DISTINCT FROM learned;
   ELSE
    INSERT INTO dune.building_progression(character_id,learned_building_sets,new_buildable_pieces)
     VALUES(selected.id,learned,pieces);
   END IF;
   IF NOT EXISTS(SELECT 1 FROM dune.building_progression WHERE character_id=selected.id
      AND learned_building_sets=learned AND new_buildable_pieces IS NOT DISTINCT FROM pieces) THEN
    RAISE EXCEPTION 'Could not verify the character building grants. No changes were made.';
   END IF;
   UPDATE dune.actors SET properties=jsonb_set(properties,tech_path,knowledge,false) WHERE id=pawn.id;
   IF NOT EXISTS(SELECT 1 FROM dune.actors WHERE id=pawn.id AND properties #> tech_path=knowledge) THEN
    RAISE EXCEPTION 'Could not verify the Polar device unlocks.';
   END IF;
  END;
 SELECT COALESCE(array_agg(value),ARRAY[]::text[]) INTO additions FROM jsonb_array_elements_text(requested->'add');
 SELECT COALESCE(array_agg(value),ARRAY[]::text[]) INTO removals FROM jsonb_array_elements_text(requested->'remove');
 SELECT COALESCE(array_agg(tag ORDER BY tag),ARRAY[]::text[]) INTO expected_tags FROM (
  SELECT tag FROM dune.player_tags WHERE character_id=selected.id
  UNION SELECT unnest(additions)
  EXCEPT SELECT unnest(removals)
 ) wanted;
 PERFORM dune.update_player_tags(selected.account_id,additions,removals);
 SELECT COALESCE(array_agg(tag ORDER BY tag),ARRAY[]::text[]) INTO actual_tags FROM dune.player_tags WHERE character_id=selected.id;
 IF actual_tags IS DISTINCT FROM expected_tags THEN RAISE EXCEPTION 'The contract tags could not be verified. No changes were saved.'; END IF;
 SELECT COALESCE(array_agg(value),ARRAY[]::text[]) INTO short_names FROM jsonb_array_elements_text(requested->'short_names');
 PERFORM 1 FROM dune.inventories WHERE actor_id=pawn.id AND inventory_type=29 FOR SHARE;
 DELETE FROM dune.items i USING dune.inventories inv WHERE inv.id=i.inventory_id AND inv.actor_id=pawn.id AND inv.inventory_type=29
  AND i.template_id='ContractItem' AND i.stats #>> '{FContractItemStats,1,ContractName,Name}'=ANY(short_names);
 IF EXISTS(SELECT 1 FROM dune.items i JOIN dune.inventories inv ON inv.id=i.inventory_id WHERE inv.actor_id=pawn.id AND inv.inventory_type=29
  AND i.template_id='ContractItem' AND i.stats #>> '{FContractItemStats,1,ContractName,Name}'=ANY(short_names)) THEN
  RAISE EXCEPTION 'The completed contract items could not be verified. No changes were saved.';
 END IF;
 SELECT properties INTO expected_pawn FROM dune.actors WHERE id=pawn.id;
 tracked:=expected_pawn #>> '{ContractsCoordinatorComponent,m_TrackedContractItemUid}';
 IF tracked IS NOT NULL AND tracked<>'!!itm#0' AND NOT EXISTS(SELECT 1 FROM dune.items WHERE '!!itm#'||id::text=tracked) THEN
  expected_pawn:=jsonb_set(expected_pawn,'{ContractsCoordinatorComponent,m_TrackedContractItemUid}',to_jsonb('!!itm#0'::text),false);
  UPDATE dune.actors SET properties=expected_pawn WHERE id=pawn.id;
  IF NOT EXISTS(SELECT 1 FROM dune.actors WHERE id=pawn.id AND properties=expected_pawn) THEN
   RAISE EXCEPTION 'The completed contract card cleanup could not be verified. No changes were saved.';
  END IF;
 END IF;
END;
$dst_polar$;
'@
    $reply = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql ($sql.Replace('__ACCOUNT__',[string]$AccountId)) -Bulk:(!$World) -ReadOnly $false -MaxRows 1 -TimeoutSec 60
    if (-not $reply.ok) { return @{ok=$false;error="Blood and Ice failed: $($reply.error)"} }
    return @{ok=$true;message='Completed Blood and Ice and verified all four Polar research and building grants. Changes take effect at next login.';contracts=1;completed=2;total=2;recipes=4;npe_nodes=0}
}

# War Profiteer has two mutually exclusive finales. The accepted item disappears
# on completion, so consult the saved decision and completion flags as well.
$script:WarProfiteerStart = 'DA_CT_Fac_Atre_Rank03_07_Ambrose_P1'
$script:WarProfiteerEndings = @{
    'no-poison' = 'DA_CT_Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison'
    'poison' = 'DA_CT_Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison'
}

function Resolve-DuneWarProfiteerEnding {
    param([string]$Ip, [string]$World, [long]$AccountId, [string]$Choice)
    $noPoison = $script:WarProfiteerEndings['no-poison']
    $poison = $script:WarProfiteerEndings['poison']
    $sql = @"
SELECT 'DA_CT_' || (i.stats->'FContractItemStats'->1->'ContractName'->>'Name') AS contract_id
FROM dune.items i JOIN dune.inventories inv ON inv.id=i.inventory_id
JOIN dune.player_state ps ON ps.player_pawn_id=inv.actor_id
WHERE ps.account_id=$AccountId::bigint AND inv.inventory_type=29 AND i.template_id='ContractItem'
  AND i.stats->'FContractItemStats'->1->'ContractName'->>'Name' IN ('$($noPoison.Substring(6))', '$($poison.Substring(6))')
UNION
SELECT CASE WHEN t.tag IN ('DialogueFlags.Factions.UsedPoison', 'Contract.Tracking.Completed.$($poison.Substring(6))',
                           'Contract.Tracking.FactionStory.HideAmbroseLucifera')
            THEN '$poison' ELSE '$noPoison' END AS contract_id
FROM dune.player_tags t JOIN dune.player_state ps ON ps.id=t.character_id
WHERE ps.account_id=$AccountId::bigint AND t.tag IN (
    'Contract.Tracking.Completed.$($noPoison.Substring(6))', 'Contract.Tracking.Completed.$($poison.Substring(6))',
    'DialogueFlags.Factions.DidNotUsePoison', 'DialogueFlags.Factions.DidNotUsePoisonComplete',
    'DialogueFlags.Factions.UsedPoison', 'Contract.Tracking.FactionStory.HideAmbroseLucifera');
"@
    $read = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $true -MaxRows 2 -TimeoutSec 10
    if (-not $read.ok -or $read.truncated -or 'contract_id' -notin $read.columns) {
        return @{ok=$false;error="Could not check The War Profiteer ending. $($read.error)"}
    }
    $rows = ConvertTo-DuneRowMaps -Result $read
    if ($rows.Count -gt 1) { return @{ok=$false;error='The character has conflicting War Profiteer endings.'} }
    $ending = $script:WarProfiteerEndings[$Choice]
    if ($rows.Count -eq 1) {
        $saved = $rows[0]['contract_id']
        if ($saved -notin $script:WarProfiteerEndings.Values -or ($ending -and $saved -ne $ending)) {
            return @{ok=$false;error='The War Profiteer already has a different ending. Keep the recorded choice.'}
        }
        $ending = $saved
    }
    return @{ok=$true;contract=$ending}
}

# The journal reads the six completion tags separately from the no-poison
# dialogue, Journey nodes and R3C milestones. Never change the story to hide a card.
function Invoke-DuneWarProfiteerJournal {
    param([string]$Ip, [string]$World, [long]$AccountId, [switch]$Restore)
    $history = @(
        foreach ($n in 1..4) { "Contract.Tracking.Completed.FactionStoryline.Atreides.Rank3.Contract$n" }
        'Contract.Tracking.Completed.Fac_Atre_Rank03_10_MeetThufir'
        'Contract.Tracking.Completed.Fac_Atre_Rank03_08_Ambrose_P2_DidNotUsePoison'
    )
    $entries = ConvertTo-DunePgTextArray $history
    $required = ConvertTo-DunePgTextArray @(
        'DialogueFlags.Factions.DidNotUsePoison','DialogueFlags.Factions.DidNotUsePoisonComplete',
        'Faction.Atreides.Tier4','Contract.Tracking.FactionStory.R3C4Completed'
    )
    $excluded = ConvertTo-DunePgTextArray @(
        'DialogueFlags.Factions.UsedPoison','Contract.Tracking.FactionStory.HideAmbroseLucifera',
        'Contract.Tracking.Completed.Fac_Atre_Rank03_07_Ambrose_P1',
        'Contract.Tracking.Completed.Fac_Atre_Rank03_09_Ambrose_P2_UsedPoison'
    )
    $scopeSql = if ($World) { Get-DuneReserveNextGenScopeSql -World $World } else { "''::text" }
    $lookup = "SELECT id::text AS cid, online_status::text AS status, $scopeSql AS db_scope FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 2;"
    $before = Invoke-DuneWorldListQuery -Ip $Ip -World $World -Sql $lookup -MaxRows 2 -TimeoutSec 15
    $rows = ConvertTo-DuneRowMaps -Result $before
    if (-not $before.ok -or $rows.Count -ne 1 -or $rows[0].status -cne 'Offline' -or [long]$rows[0].cid -le 0) {
        return @{ok=$false;error='Log the selected character out before changing the journal.'}
    }
    $character = [long]$rows[0].cid
    $scope = if ($World) { [string]$rows[0].db_scope } else { (Get-DuneVehicleHostScope -Ip $Ip).key }
    if ($World -and $scope -cnotmatch '^[a-f0-9]{64}$') { throw 'Unable to verify the selected world.' }
    $backup = Invoke-DuneReserveSafetyBackup -Ip $Ip -World $World -StemPrefix 'dst-war-profiteer' -DatabaseScope $scope
    if (-not $backup.ok -or -not $backup.path -or $backup.database_scope -cne $scope) {
        return @{ok=$false;error='Could not verify the safety backup for this world. No journal changes made.'}
    }
    $scopeGuard = if ($World) {
        "IF $scopeSql IS DISTINCT FROM '$scope' THEN RAISE EXCEPTION 'World changed after backup.'; END IF;"
    } elseif ((Get-DuneVehicleHostScope -Ip $Ip).key -cne $scope) { throw 'World changed after backup.' }
    $action = if ($Restore) {
        "INSERT INTO dune.player_tags(character_id,tag) SELECT $character,unnest(entries) ON CONFLICT DO NOTHING;"
    } else {
        "DELETE FROM dune.player_tags WHERE character_id=$character AND tag=ANY(entries);"
    }
    $targetCount = if ($Restore) { 6 } else { 0 }
    $sql = @"
DO `$journal`$
DECLARE
    entries text[] := $entries;
    saved text[];
    selected_pawn bigint;
BEGIN
    $scopeGuard
    SELECT ps.player_pawn_id INTO STRICT selected_pawn FROM dune.player_state ps
    JOIN dune.player_faction f ON f.actor_id=ps.player_controller_id AND f.faction_id=1
    WHERE ps.id=$character AND ps.account_id=$AccountId AND ps.online_status::text='Offline'
    FOR UPDATE OF ps;
    SELECT array_agg(tag ORDER BY tag) INTO saved FROM dune.player_tags WHERE character_id=$character;
    IF selected_pawn IS NULL OR saved IS NULL OR NOT (saved @> $required) OR saved && $excluded
       OR NOT EXISTS (SELECT 1 FROM dune.journey_story_node WHERE character_id=$character
          AND story_node_id='DA_FQ_ClimbTheRanks.PoisonedSpice_Atreides.PunishTraitor.CompleteWarProfiteerContract'
          AND complete_condition_state='true'::jsonb)
       OR EXISTS (SELECT 1 FROM dune.items i JOIN dune.inventories inv ON inv.id=i.inventory_id
          WHERE inv.actor_id=selected_pawn AND i.template_id='ContractItem'
          AND starts_with(i.stats->'FContractItemStats'->1->'ContractName'->>'Name','Fac_Atre_Rank03_'))
       THEN RAISE EXCEPTION 'Only a finished no-poison chain with no active stages can be changed.'; END IF;
    IF saved && entries AND NOT (saved @> entries) THEN
        RAISE EXCEPTION 'The chain has partial history. No entries changed.';
    END IF;
    $action
    IF (SELECT count(*) FROM dune.player_tags WHERE character_id=$character AND tag=ANY(entries)) <> $targetCount
       OR (SELECT array_agg(tag ORDER BY tag) FROM dune.player_tags WHERE character_id=$character AND NOT(tag=ANY(entries)))
          IS DISTINCT FROM (SELECT array_agg(t ORDER BY t) FROM unnest(saved) t WHERE NOT(t=ANY(entries)))
       THEN RAISE EXCEPTION 'Journal verification failed. Changes rolled back.'; END IF;
END;
`$journal`$;
"@
    $result = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $character -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $result.ok) { return @{ok=$false;error=$result.error} }
    $verb = if ($Restore) { 'Restored' } else { 'Cleared' }
    return @{ok=$true;message="$verb Contractual Obligations history. Your no-poison choice is unchanged. Check the journal after login.";backup=$backup.path}
}

function Invoke-DunePlayerApplyProgressionPreset {
    param([string]$Ip, [long]$AccountId, [string]$PresetId, [string]$World, [switch]$IncludeContracts, [string]$WarProfiteer = 'auto')
    if ($WarProfiteer -cin 'clear-journal','restore-journal' -and $IncludeContracts -and $PresetId -ceq 'faction_atreides_complete' -and $AccountId -gt 0) {
        return Invoke-DuneWarProfiteerJournal -Ip $Ip -World $World -AccountId $AccountId -Restore:($WarProfiteer -ceq 'restore-journal')
    }
    if ($WarProfiteer -cne 'auto' -and (-not $IncludeContracts -or $PresetId -ne 'faction_atreides_complete' -or $WarProfiteer -cnotin $script:WarProfiteerEndings.Keys)) {
        return @{ok=$false;error='Choose a valid War Profiteer ending with Atreides contracts.'}
    }
    $endingOpen = $false
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $PresetId) { return @{ ok = $false; error = 'preset_id is required.' } }
    $cat = Get-DuneProgressionPresetCatalog
    $preset = $null
    foreach ($p in $cat) { if ($p.id -eq $PresetId) { $preset = $p; break } }
    if (-not $preset) { return @{ ok = $false; error = "unknown preset_id '$PresetId'." } }

    if ($PresetId -ceq 'blood_and_ice_complete') {
        if ($IncludeContracts) { return @{ok=$false;error='Faction contracts require a faction journey preset.'} }
        return Invoke-DuneBloodAndIce -Ip $Ip -AccountId $AccountId -World $World
    }

    $faction = switch ($PresetId) {
        'faction_atreides_complete' { 'Atre' }
        'faction_harkonnen_complete' { 'Hark' }
    }
    $contracts = @($preset.contracts | Where-Object { $_ })
    if ($IncludeContracts) {
        if (-not $faction) {
            return @{ ok = $false; error = 'Include faction contracts requires a faction journey preset.' }
        }
        $catalog = Get-DuneTagsData
        $factionContractPattern = "^DA_CT_Fac_${faction}_Rank[0-9]{2}(?:_|$)"
        $contracts = @($catalog.contractTags.Keys | Where-Object {
            $_ -match $factionContractPattern -and $_ -notmatch '_Betrayal|_Ambrose_P2_' -and
            $_ -ne $script:WarProfiteerStart -and
            ($catalog.contractTags[$_] -or $catalog.contractRemoveTags[$_])
        } | Sort-Object)
        if (-not $contracts.Count) { return @{ ok = $false; error = 'Faction contract catalog is unavailable.' } }
        $contracts = @($contracts + @(Get-DuneFactionFortressContracts -Faction $faction -Catalog $catalog) | Sort-Object -Unique)

        # The Janus Deception in either House requires Elara's shared Polar Sink contract.
        $contracts += 'DA_CT_PolarCap_Funnel_ElaraWaterWars'

        if ($faction -eq 'Atre') {
            $decision = Resolve-DuneWarProfiteerEnding -Ip $Ip -World $World -AccountId $AccountId -Choice $WarProfiteer
            if (-not $decision.ok) { return $decision }
            if ($decision.contract) { $contracts += $decision.contract }
            else { $endingOpen = $true }
        }
    }

    $completed = 0
    $totalRecipes = 0
    $npeNodes = 0
    $errs = @()

    # The old quick presets completed only one root row. On a fresh character,
    # the game then granted early research such as Karpov 38 at zero Intel while
    # leaving its live Wreck of the Alcyon objective unresolved. Use the exact
    # retail NPE completion catalog for every preset that contains an NPE
    # root, matching Reset Journey and Fresh Start.
    $npeRoots = @('DA_MQ_NPEAutocompleted', 'DA_MQ_ANewBeginning')
    $usesNpeCompletion = @($preset.nodes | Where-Object { $_ -in $npeRoots }).Count -gt 0
    if ($usesNpeCompletion) {
        $charSql = "SELECT id::text AS character_id FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1;"
        $charResult = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $charSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
        if (-not $charResult.ok) {
            return @{ ok = $false; error = "NPE character lookup failed: $($charResult.error)" }
        }
        $charRows = ConvertTo-DuneRowMaps -Result $charResult
        if ($charRows.Count -ne 1) {
            return @{ ok = $false; error = 'NPE character lookup returned no result.' }
        }
        $characterId = [int64](ConvertTo-DuneInt $charRows[0]['character_id'])
        if ($characterId -le 0) {
            return @{ ok = $false; error = 'NPE character lookup returned an invalid id.' }
        }
        $npe = Invoke-DunePlayerMarkNpeCompleted -Ip $Ip -World $World -CharacterId $characterId
        if (-not $npe.ok) {
            return @{ ok = $false; error = "NPE completion failed: $($npe.error)" }
        }
        $npeNodes = [int]$npe.nodes_touched
    }

    foreach ($node in $preset.nodes) {
        if ($node -in $npeRoots) {
            $completed++
            continue
        }
        $r = Invoke-DunePlayerCompleteJourneyNode -Ip $Ip -World $World -AccountId $AccountId -NodeId $node -SkipMsg -PreserveFactionStanding:([bool]$faction)
        if ($r.ok) { $completed++; $totalRecipes += [int]$r.recipes }
        else { $errs += "$node : $($r.error)" }
    }
    $contractsCompleted = 0
    if ($contracts.Count -gt 0) {
        $contractResult = Invoke-DunePlayerCompleteContracts -Ip $Ip -World $World -AccountId $AccountId -ContractIds $contracts -PreserveFactionStanding:([bool]$faction)
        if ($contractResult.ok) { $contractsCompleted = $contracts.Count }
        else { $errs += "Contracts: $($contractResult.error)" }
    }
    $total = @($preset.nodes).Count + $contracts.Count
    $ok = $errs.Count -eq 0
    $msg = "Completed $completed/$(@($preset.nodes).Count) journey node(s), granted $totalRecipes recipe(s)."
    if ($endingOpen) {
        $msg = "The War Profiteer is still open. Choose an ending to finish it. $msg Completed $contractsCompleted other contract stages."
    } elseif ($contracts.Count) { $msg += " Completed $contractsCompleted/$($contracts.Count) contract(s)." }
    if ($npeNodes -gt 0) { $msg += " Applied the complete $npeNodes-node NPE skip state." }
    if ($errs.Count -gt 0) { $msg += " Failures: $($errs -join '; ')" }
    return @{
        ok = $ok
        message = $msg
        error = $(if ($ok) { $null } else { $errs -join '; ' })
        completed = $completed + $contractsCompleted
        total = $total
        recipes = $totalRecipes
        npe_nodes = $npeNodes
    }
}

function Invoke-DunePlayerCompleteJourneyNode {
    param([string]$Ip, [long]$AccountId, [string]$NodeId, [switch]$SkipMsg, [string]$World, [switch]$PreserveFactionStanding)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $NodeId) { return @{ ok = $false; error = 'node_id is required.' } }
    $safeNode = ConvertTo-DuneSqlString $NodeId

    # NOTE: the Funcom 1.4.10.0 patch rekeyed dune.journey_story_node from
    # account_id to character_id (= dune.player_state.id), so writes here resolve
    # the account to its character via a subquery, exactly as Funcom's own
    # save_journey_story_node()/delete_journey_story_node() stored functions do
    # internally. This keeps the existing subtree (story_node_id LIKE 'x.%') and
    # partial-field semantics that a single-node stored-function upsert can't.
    $upd = @"
UPDATE dune.journey_story_node
SET complete_condition_state = 'true'::jsonb,
    reveal_condition_state   = 'true'::jsonb
WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id = $AccountId::bigint)
  AND (story_node_id = '$safeNode' OR story_node_id LIKE '$safeNode.%');
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $upd -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "complete node: $($r.error)" } }
    $updated = (Get-DuneSqlAffected $r)
    if ($updated -eq 0) {
        $ins = @"
INSERT INTO dune.journey_story_node
    (character_id, story_node_id, has_pending_reward,
     complete_condition_state, reveal_condition_state,
     fail_condition_state, metadata_state, reset_group)
VALUES ((SELECT id FROM dune.player_state WHERE account_id = $AccountId::bigint LIMIT 1), '$safeNode', false,
    'true'::jsonb, 'true'::jsonb,
    '{}'::jsonb, '{}'::jsonb,
    'Default'::dune.JourneyStoryResetGroup);
"@
        $ir = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $ins -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $ir.ok) { return @{ ok = $false; error = "insert node: $($ir.error)" } }
        $updated = 1
    }

    $tags = @(Get-DuneTagsForJourneyNodeSubtree -NodeId $NodeId)
    # Reward-unblock tags (e.g. the Find the Fremen 3rd active-ability slot +
    # prescience) are gated by Journey.RewardsUnblocked, which the game sets via a
    # cutscene - NOT by journey-node completion - so it is not in the node->tag map.
    # Apply it here so EVERY completion path (Apply Quick Preset, Unlock Main Quest,
    # single Complete) grants it. See $script:DuneJourneyRewardUnblockRoots.
    $tags = @($tags + @(Get-DuneRewardUnblockTagsForJourneyNode -NodeId $NodeId) | Select-Object -Unique)
    $bumpRes = Invoke-DuneApplyTagsWithTierBump -Ip $Ip -World $World -AccountId $AccountId -Tags $tags -PreserveFactionStanding:$PreserveFactionStanding
    if (-not $bumpRes.ok) { return @{ ok = $false; error = $bumpRes.error } }

    # Grant any recipes this subtree awards. The recipe award (stored on the pawn
    # TechKnowledge) is what unlocks the related ability slot / gear - not a tag -
    # so every journey-completion path must grant it here. Best-effort: a missing
    # pawn TechKnowledge component must not fail the journey completion.
    $recipes = Get-DuneRecipesForJourneyNodeSubtree -NodeId $NodeId
    $recipeCount = 0
    foreach ($rcp in $recipes) {
        $rr = Invoke-DuneGrantRecipe -Ip $Ip -World $World -AccountId $AccountId -RecipeKey $rcp
        if ($rr.ok) { $recipeCount++ }
    }
    $recipeMsg = if ($recipeCount -gt 0) { ", +$recipeCount recipe(s)" } else { '' }

    # Enable SpiceVision (Prescience / 3rd active-ability slot) for the Find the
    # Fremen questline. Gated by an FGL component flag the game's 4th-Trial quest
    # script sets in-game - not the journey nodes, the tag, or the recipe - so it
    # must be applied explicitly here or the slot stays locked. Best-effort: a
    # failure (or a pawn with no spice component) never fails the completion.
    $spiceApplied = $false
    if (Test-DuneNodeTriggersSpiceVision -NodeId $NodeId) {
        $sv = Invoke-DuneGrantSpiceVision -Ip $Ip -World $World -AccountId $AccountId
        if ($sv.ok -and $sv.applied) { $spiceApplied = $true }
    }
    $spiceMsg = if ($spiceApplied) { ', enabled Prescience (3rd ability slot)' } else { '' }

    if ($SkipMsg) { return @{ ok = $true; recipes = $recipeCount; spiceVision = $spiceApplied } }
    return @{
        ok = $true
        message = "Completed $NodeId + $updated node(s)$($bumpRes.extra)$recipeMsg$spiceMsg - takes effect on next login"
        nodes = $updated; tags = $tags.Count; recipes = $recipeCount; spiceVision = $spiceApplied
    }
}

function Invoke-DunePlayerResetJourneyNode {
    param([string]$Ip, [long]$AccountId, [string]$NodeId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $NodeId) { return @{ ok = $false; error = 'node_id is required.' } }
    $safeNode = ConvertTo-DuneSqlString $NodeId

    $descendants = if ($World) { "left(story_node_id, length('$safeNode.')) = '$safeNode.'" } else { "story_node_id LIKE '$safeNode.%'" }
    $upd = @"
UPDATE dune.journey_story_node
SET complete_condition_state = 'false'::jsonb,
    has_pending_reward       = false
WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id = $AccountId::bigint)
  AND (story_node_id = '$safeNode' OR $descendants);
"@
    if ($World) {
        $removeTags = @(Get-DuneTagsForJourneyNodeSubtree -NodeId $NodeId)
        $tagSql = if ($removeTags.Count) {
            $arr = ConvertTo-DunePgTextArray $removeTags
            "PERFORM dune.update_player_tags($AccountId::bigint, ARRAY[]::text[], $arr);"
        }
        $tx = "BEGIN;`n$upd`n$tagSql`nCOMMIT;"
        $r = Invoke-DuneProgressionQuery -World $World -AccountId $AccountId -Sql $tx -ReadOnly $false -MaxRows 1 -TimeoutSec 30 -Bulk
        if (-not $r.ok) { return @{ok=$false;error="reset node: $($r.error)"} }
        return @{ok=$true;message="Reset $NodeId, removed $($removeTags.Count) tag(s)";tags_removed=$removeTags.Count}
    }
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $upd -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "reset node: $($r.error)" } }

    $removeTags = Get-DuneTagsForJourneyNodeSubtree -NodeId $NodeId
    $extra = ''
    if ($removeTags.Count -gt 0) {
        $arr = ConvertTo-DunePgTextArray $removeTags
        $rt = "SELECT dune.update_player_tags($AccountId::bigint, ARRAY[]::text[], $arr);"
        $rr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $rt -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $rr.ok) { return @{ ok = $false; error = "remove node tags: $($rr.error)" } }
        $extra = ", removed $($removeTags.Count) tag(s)"
    }
    return @{ ok = $true; message = "Reset $NodeId$extra"; tags_removed = $removeTags.Count }
}

function Invoke-DunePlayerResetJourneyNodes {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    # Reset post-tutorial story state, but keep the New Player Experience marked
    # complete. Veteran characters retain bases, skills, recipes, and equipment;
    # replaying the tutorial against that retained state repeatedly stalls on
    # one-time objectives (learn/equip a skill, place shelter pieces, etc.).
    $pawnId = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnId -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }
    $starterSql = @"
SELECT CASE jsonb_typeof(fe.components->'FLevelComponent'->1->'StarterSkillTreeTag')
           WHEN 'object' THEN fe.components->'FLevelComponent'->1->'StarterSkillTreeTag'->>'TagName'
           WHEN 'string' THEN fe.components->'FLevelComponent'->1->>'StarterSkillTreeTag'
       END AS starter_tag
FROM dune.fgl_entities fe
JOIN dune.actor_fgl_entities afe ON afe.entity_id=fe.entity_id
WHERE afe.actor_id=$pawnId::bigint AND afe.slot_name='DuneCharacter'
LIMIT 1;
"@
    $starterResult = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $starterSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $starterResult.ok) { return @{ ok = $false; error = "read starter skill tree: $($starterResult.error)" } }
    $starterRows = ConvertTo-DuneRowMaps -Result $starterResult
    if ($starterRows.Count -ne 1) { return @{ ok = $false; error = 'starter skill tree query returned no result.' } }
    $starterTag = [string]$starterRows[0]['starter_tag']
    if (-not $starterTag) {
        return @{ ok = $false; error = 'starter skill tree tag is missing. Use Set Starter Class while the player is offline, then retry Reset Journey.' }
    }
    if ($starterTag -notmatch '^Skills\.Key\.(.+)1$') {
        return @{ ok = $false; error = "unsupported starter skill tree tag '$starterTag'." }
    }
    $starterJob = [string]$Matches[1]
    _Load-DuneProgressionNodesCatalog
    if (-not $script:DuneProgressionNodesCatalog.starterAbilityByJob.ContainsKey($starterJob)) {
        return @{ ok = $false; error = "no starter ability mapping for '$starterJob'." }
    }
    $starterAbility = [string]$script:DuneProgressionNodesCatalog.starterAbilityByJob[$starterJob]

    $wipe = Invoke-DunePlayerWipeJourneyNodes -Ip $Ip -World $World -AccountId $AccountId
    if (-not $wipe.ok) { return $wipe }

    $stillOffline = Test-DunePlayerOfflineByAccount -Ip $Ip -World $World -AccountId $AccountId
    if (-not $stillOffline.ok) {
        return @{ ok = $false; error = "Journey was wiped, but starter-tree reset stopped because the player logged in: $($stillOffline.reason)" }
    }
    $skillReset = Invoke-DunePlayerResetJobSkills `
        -Ip $Ip `
        -World $World `
        -AccountId $AccountId `
        -Job $starterJob `
        -PreserveModules @($starterTag, $starterAbility)
    if (-not $skillReset.ok) { return @{ ok = $false; error = "Journey wiped, but $starterJob skill reset failed: $($skillReset.error)" } }
    $starterRestore = Invoke-DunePlayerSetStarterClass -Ip $Ip -World $World -AccountId $AccountId -Job $starterJob
    if (-not $starterRestore.ok) {
        return @{ ok = $false; error = "Journey and $starterJob skills were reset, but starter modules could not be restored: $($starterRestore.error)" }
    }

    $charSql = "SELECT id::text AS character_id FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1;"
    $cr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $charSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $cr.ok) { return @{ ok = $false; error = "Journey wiped, but character lookup failed: $($cr.error)" } }
    $charRows = ConvertTo-DuneRowMaps -Result $cr
    if ($charRows.Count -ne 1) { return @{ ok = $false; error = 'Journey wiped, but character lookup returned no result.' } }
    $characterId = [int64](ConvertTo-DuneInt $charRows[0]['character_id'])
    if ($characterId -le 0) { return @{ ok = $false; error = 'Journey wiped, but character id was invalid.' } }

    $stillOffline = Test-DunePlayerOfflineByAccount -Ip $Ip -World $World -AccountId $AccountId
    if (-not $stillOffline.ok) {
        return @{ ok = $false; error = "Journey and starter tree were reset, but NPE restoration stopped because the player logged in: $($stillOffline.reason)" }
    }
    $npe = Invoke-DunePlayerMarkNpeCompleted -Ip $Ip -World $World -CharacterId $characterId
    if (-not $npe.ok) { return @{ ok = $false; error = "Journey wiped, but NPE completion failed: $($npe.error)" } }
    return @{
        ok = $true
        message = "Reset post-NPE journey and contract state while preserving faction, research, and active loadout. Reset the chosen $starterJob skill tree and refunded $($skillReset.refunded_points) point(s). NPE remains completed; Find the Fremen can restart on next login."
        journey_rows = 0
        story_tags = 0
        contract_items = 0
        npe_marked = $true
        npe_nodes = [int]$npe.nodes_touched
        starter_job_reset = $starterJob
        starter_modules_restored = $true
        refunded_skill_points = [int]$skillReset.refunded_points
    }
}

function Invoke-DunePlayerWipeJourneyNodes {
    param([string]$Ip, [long]$AccountId, [switch]$KeepNpeCompleted, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }

    $off = Test-DunePlayerOfflineByAccount -Ip $Ip -World $World -AccountId $AccountId
    if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to wipe journey progress. $($off.reason)" } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    # Post-NPE mode never calls learned-skill, XP or point setters. Restore
    # the captured skip-tutorial state in the SAME transaction as the story wipe.
    $npeSql = ''
    $factionSql = ''
    $rewardSql = ''
    $moveSql = ''
    $noticeSql = ''
    $expectedNodes = 0
    $expectedTags = 0
    $call = if ($World) { 'PERFORM' } else { 'SELECT' }
    $deleteJourneySql = "$call dune.delete_all_journey_story_nodes($AccountId::bigint);"
    $verifyJourneyFilter = ''
    $additionalStoryTags = ''
    if ($KeepNpeCompleted) {
        $nodes = @(Get-DuneNpeCompletionNodes)
        if ($nodes.Count -eq 0) { return @{ ok = $false; error = 'NPE completion catalog is empty; story reset was not started.' } }
        $cr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql "SELECT id::text AS character_id FROM dune.player_state WHERE account_id=$AccountId::bigint;" -ReadOnly $true -MaxRows 2 -TimeoutSec 10
        if (-not $cr.ok) { return @{ ok = $false; error = "resolve story reset character: $($cr.error)" } }
        $characters = ConvertTo-DuneRowMaps -Result $cr
        if ($characters.Count -ne 1) { return @{ ok = $false; error = 'Story reset requires exactly one active character.' } }
        $characterId = [int64](ConvertTo-DuneInt $characters[0]['character_id'])
        if ($characterId -le 0) { return @{ ok = $false; error = 'Story reset character id is invalid.' } }
        # Faction onboarding/cinematic flags are story state, not allegiance or
        # reputation. AoK flags drive Act 3/4 scenes. Preserve Character.* bonuses,
        # background/mentor identity and exploration discoveries.
        $additionalStoryTags = " OR tag LIKE 'DialogueFlags.Factions.%' OR tag ILIKE 'DialogueFlags.AoK.%'"
        $deleteJourneySql = "DELETE FROM dune.journey_story_node WHERE character_id=$characterId::bigint AND story_node_id !~ '^DA_(ACH(_|$)|FQ_ClimbTheRanks($|\.))';"
        $verifyJourneyFilter = " AND story_node_id !~ '^DA_(ACH(_|$)|FQ_ClimbTheRanks($|\.))'"
        $factionReset = Invoke-DunePlayerResetFaction -Ip $Ip -World $World -AccountId $AccountId -Faction 'both' -BuildOnly
        if (-not $factionReset.ok) { return $factionReset }
        $factionSql = [regex]::Replace([string]$factionReset.sql, '(?s)^\s*BEGIN;|COMMIT;\s*$', '')
        $resetCatalogPath = _Resolve-DuneCatalog 'post-npe-reset.json'
        if (-not $resetCatalogPath) { return @{ ok = $false; error = 'Post-NPE reset catalog is missing; nothing was reset.' } }
        $resetCatalog = Get-Content -LiteralPath $resetCatalogPath -Raw | ConvertFrom-Json
        $destination = $resetCatalog.returnLocation
        if ($destination.map -cne 'HaggaBasin' -or [int]$destination.dimensionIndex -ne 0 -or @($resetCatalog.resetResearchItemKeys).Count -eq 0) { return @{ ok = $false; error = 'Post-NPE return destination or research catalog is invalid.' } }
        $partRead = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql "SELECT partition_id::text AS reset_partition FROM dune.world_partition WHERE dune.upgrade_map_name(map)='HaggaBasin' AND COALESCE(dimension_index,0)=0 AND NOT COALESCE(blocked,false);" -ReadOnly $true -MaxRows 2 -TimeoutSec 10
        if (-not $partRead.ok) { return @{ ok = $false; error = "Read Hagga return partition: $($partRead.error)" } }
        $parts = ConvertTo-DuneRowMaps -Result $partRead
        if ($parts.Count -ne 1 -or [long]$parts[0]['reset_partition'] -le 0) { return @{ ok = $false; error = 'A unique available main Hagga partition is required before resetting.' } }
        $part = [long]$parts[0]['reset_partition']
        $coords = @($destination.x, $destination.y, $destination.z) | ForEach-Object { ([double]$_).ToString('R', [Globalization.CultureInfo]::InvariantCulture) }
        $noticeSql = 'SET LOCAL client_min_messages = warning;'
        $moveSql = "$call dune.admin_move_offline_player_to_partition((SELECT a.`"user`"::text FROM dune.accounts a WHERE a.id=$AccountId::bigint), $part::bigint, ROW($($coords[0])::float8,$($coords[1])::float8,$($coords[2])::float8)::dune.vector);"
        $storyRecipes = ConvertTo-DunePgTextArray @($resetCatalog.resetResearchItemKeys)
        $rewardSql = @"
$call dune.delete_mnemonic_recall_lesson_all($AccountId::bigint);
UPDATE dune.actors a
SET properties=jsonb_set(a.properties, '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}',
    COALESCE((SELECT jsonb_agg(e.value ORDER BY e.ordinality)
      FROM jsonb_array_elements(a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}') WITH ORDINALITY e(value,ordinality)
      WHERE NOT (e.value->>'ItemKey' = ANY($storyRecipes))), '[]'::jsonb), false)
WHERE a.id=$pawnID::bigint AND jsonb_typeof(a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}')='array';
UPDATE dune.fgl_entities fe
SET components=jsonb_set(jsonb_set(fe.components,
    '{FSpiceAddictionComponent,1,SystemStatus}', '"AddictionDisabled"'::jsonb, false),
    '{FSpiceAddictionComponent,1,SpiceVisionEnabledStatus}', '"Disabled"'::jsonb, false)
WHERE fe.entity_id IN (SELECT entity_id FROM dune.actor_fgl_entities WHERE actor_id=$pawnID::bigint AND slot_name='DuneCharacter')
  AND jsonb_typeof(fe.components #> '{FSpiceAddictionComponent,1}')='object';
"@
        $nodeArr = ConvertTo-DunePgTextArray $nodes
        $npeSql = @"
INSERT INTO dune.player_tags (character_id, tag) VALUES ($characterId::bigint, 'NPE.HasCompletedNPE');
INSERT INTO dune.journey_story_node (character_id, story_node_id, has_pending_reward, complete_condition_state, reveal_condition_state, fail_condition_state, metadata_state, reset_group)
SELECT $characterId::bigint, unnest($nodeArr), false, 'true'::jsonb, 'true'::jsonb, '{}'::jsonb, '{}'::jsonb, 'Default'::dune.JourneyStoryResetGroup;
"@
        $expectedNodes = $nodes.Count
        $expectedTags = 1
    }

    # This is a full story restart, not merely a journey-row delete. Contract
    # progress also lives in player tags and ContractItem inventory rows; leaving
    # either behind caused a wiped character to retain completed/active quests.
    $sql = @"
BEGIN;
$noticeSql
$factionSql
$deleteJourneySql
DELETE FROM dune.player_tags
WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint)
  AND (
      tag LIKE 'Journey.%'
      OR tag LIKE 'JourneySets.%'
      OR tag LIKE 'Contract.%'
      OR tag LIKE 'BigMoments.%'
      OR tag LIKE 'DialogueFlags.Contracts.%'
      OR tag LIKE 'NPE.%'
      $additionalStoryTags
  );
DELETE FROM dune.items i
USING dune.inventories inv
WHERE inv.id=i.inventory_id
  AND inv.actor_id=$pawnID::bigint
  AND inv.inventory_type=29
  AND i.template_id='ContractItem';
UPDATE dune.actors
SET properties=jsonb_set(
    properties,
    '{ContractsCoordinatorComponent,m_TrackedContractItemUid}',
    to_jsonb('!!itm#0'::text),
    true
)
WHERE id=$pawnID::bigint
  AND properties ? 'ContractsCoordinatorComponent';
$rewardSql
$npeSql
$moveSql
COMMIT;
"@
    if ($KeepNpeCompleted) {
        $stillOffline = Test-DunePlayerOfflineByAccount -Ip $Ip -World $World -AccountId $AccountId
        if (-not $stillOffline.ok) { return @{ ok = $false; error = "Story reset cancelled before any write: $($stillOffline.reason)" } }
    }
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 120 -Bulk:($KeepNpeCompleted -or [bool]$World)
    if (-not $r.ok) { return @{ ok = $false; error = "wipe journey restart: $($r.error)" } }

    $verifySql = @"
SELECT
  (SELECT COUNT(*) FROM dune.journey_story_node
   WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint)$verifyJourneyFilter) AS journey_rows,
  (SELECT COUNT(*) FROM dune.player_tags
   WHERE character_id IN (SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint)
     AND (
         tag LIKE 'Journey.%'
         OR tag LIKE 'JourneySets.%'
         OR tag LIKE 'Contract.%'
         OR tag LIKE 'BigMoments.%'
         OR tag LIKE 'DialogueFlags.Contracts.%'
         OR tag LIKE 'NPE.%'
      $additionalStoryTags
     )) AS story_tags,
  (SELECT COUNT(*) FROM dune.items i JOIN dune.inventories inv ON inv.id=i.inventory_id
   WHERE inv.actor_id=$pawnID::bigint AND inv.inventory_type=29 AND i.template_id='ContractItem') AS contract_items;
"@
    $vr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $verifySql -ReadOnly $true -MaxRows 1 -TimeoutSec 30
    if (-not $vr.ok) { return @{ ok = $false; error = "wipe journey verification: $($vr.error)" } }
    $rows = ConvertTo-DuneRowMaps -Result $vr
    if ($rows.Count -ne 1) { return @{ ok = $false; error = 'wipe journey verification returned no result.' } }
    $journeyRows = [int64](ConvertTo-DuneInt $rows[0]['journey_rows'])
    $storyTags = [int64](ConvertTo-DuneInt $rows[0]['story_tags'])
    $contractItems = [int64](ConvertTo-DuneInt $rows[0]['contract_items'])
    if ($journeyRows -ne $expectedNodes -or $storyTags -ne $expectedTags -or $contractItems -ne 0) {
        return @{
            ok = $false
            error = "Journey wipe incomplete: $journeyRows journey row(s), $storyTags story tag(s), and $contractItems contract item(s) remain."
        }
    }
    if ($KeepNpeCompleted) {
        return @{
            ok = $true
            message = 'Reset story, contracts, faction progression, Codex, Find the Fremen rewards and Base Reconstruction Tool research to the skipped-tutorial starting point. NPE remains completed. Learned skills, skill points, tech points, other research, level, inventory and loadout were preserved. Returned to Griffin''s Reach in South Hagga. Check Across the Gap on login.'
            npe_marked = $true
            npe_nodes = $expectedNodes
            skills_preserved = $true
            point_balances_preserved = $true
            faction_reset = $true
            codex_reset = $true
            fremen_rewards_reset = $true
        }
    }
    return @{
        ok = $true
        message = 'Wiped journey, NPE/journey/dialogue-contract tags, and contract items. Faction state, skills, research, and active loadout were preserved.'
        journey_rows = 0
        story_tags = 0
        contract_items = 0
    }
}

# Clear a dangling "tracked contract" pointer on the player's pawn. An Arrakeen
# Contract-tab card is a `ContractItem` row in the pawn's contract inventory
# (inventory_type 29); the *active/tracked* one is whichever item the pawn's
# ContractsCoordinatorComponent.m_TrackedContractItemUid points at (format
# '!!itm#<items.id>', '!!itm#0' = nothing tracked). When a contract item is
# dismissed/deleted out-of-band (Complete Contract's dismiss-by-name, or the
# faction-item purge in Reset Faction) the pointer can be left referencing the
# now-deleted row, which the game still renders as a ghost card (and keeps Hawat
# gated on the "occupational hazard" line). Reset the pointer to '!!itm#0' ONLY
# when it points at an items.id that no longer exists - a valid, still-owned tracked
# contract is never touched, so this is a safe no-op on a healthy character.
#
# This (plus the item removal itself) - NOT any journey_story_node edit - is what
# actually clears the card: verified live on a reference server where a completed
# faction contract item + its tracked pointer kept a card visible even though the
# matching journey node was already fully consumed to '{}'.
function Invoke-DuneClearDanglingTrackedContract {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $true; cleared = 0 } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $true; cleared = 0 } }
    $sql = @"
UPDATE dune.actors a
SET properties = jsonb_set(a.properties, '{ContractsCoordinatorComponent,m_TrackedContractItemUid}', to_jsonb('!!itm#0'::text))
WHERE a.id = $pawnID::bigint
  AND a.properties ? 'ContractsCoordinatorComponent'
  AND COALESCE(a.properties->'ContractsCoordinatorComponent'->>'m_TrackedContractItemUid', '!!itm#0') <> '!!itm#0'
  AND NOT EXISTS (
      SELECT 1 FROM dune.items it
      WHERE ('!!itm#' || it.id::text) = a.properties->'ContractsCoordinatorComponent'->>'m_TrackedContractItemUid'
  );
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "clear tracked contract: $($r.error)" } }
    return @{ ok = $true; cleared = (Get-DuneSqlAffected $r) }
}

# ---------------------------------------------------------------------------
# Fresh Start (keep builds & cosmetics) -- snapshot + restore-by-name.
#
# A genuinely-fresh character can ONLY be produced by the game engine: the player
# deletes the character in-game, recreates it, and spawns. An in-place DB wipe
# does NOT work -- the engine rebuilds the journey journal, skill-tree scaffold
# and ability slots from the character's footprint on every login (verified live
# 2026-07-03: deleting all 1979 non-achievement journey rows just made the engine
# recreate them and reveal 1195). So Fresh Start does not wipe anything.
#
# Instead it preserves the two things a player is entitled to keep across a fresh
# restart -- their unlocked BUILDING SETS/pieces (dune.building_progression) and
# COSMETICS (actors.properties->CustomizationLibraryActorComponent). Character
# NAME is the stable key across delete+recreate (account_id / character_id change;
# the name does not). Flow:
#   1) Snapshot builds + cosmetics BEFORE the delete -> saved to
#      %APPDATA%\DuneServer\fresh-start-snapshots.json keyed by name.
#   2) Player deletes + recreates the character in-game with the SAME name, spawns.
#   3) Restore-by-name grants the snapshot's building sets + cosmetics onto the
#      new character (offline-only; unioned with the fresh character's starter set
#      so nothing is lost).
# ---------------------------------------------------------------------------

function Get-DuneFreshStartSnapshotPath {
    param([string]$World)
    $dir = Join-Path $env:APPDATA 'DuneServer'
    $name = 'fresh-start-snapshots.json'
    if ($World) {
        if ($World -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') { throw 'Invalid NextGen snapshot target.' }
        $dir = Join-Path $dir 'NextGen'
        $name = "fresh-start-snapshots-$World.json"
    }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    return (Join-Path $dir $name)
}

function Get-DuneFreshStartSnapshots {
    param([string]$World)
    $path = Get-DuneFreshStartSnapshotPath -World $World
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
        if (-not $raw) { return @() }
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        $list = if ($obj -is [System.Array]) { $obj } elseif ($obj.snapshots) { $obj.snapshots } else { @() }
        return @($list)
    } catch {
        if ($World) { throw 'The selected NextGen purchase snapshot file could not be read.' }
        return @()
    }
}

function Save-DuneFreshStartSnapshots {
    param($Snapshots,[string]$World)
    $path = Get-DuneFreshStartSnapshotPath -World $World
    $json = @{ snapshots = @($Snapshots) } | ConvertTo-Json -Depth 60
    $tmp = "$path.tmp"
    Set-Content -LiteralPath $tmp -Value $json -Encoding UTF8 -Force
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

# Metadata-only list of saved snapshots for the UI (no bulky cosmetics blob).
function Get-DuneFreshStartSnapshotList {
    param([string]$World)
    $out = @()
    foreach ($s in (Get-DuneFreshStartSnapshots -World $World)) {
        # Unwrap the pre-fix {value=[...]; Count=N} wrapper so the displayed
        # counts are accurate for both old and new snapshots.
        $setsList   = @($s.building_sets    | ForEach-Object { if ($_ -and ($_.PSObject.Properties.Name -contains 'value')) { $_.value } else { $_ } })
        $piecesList = @($s.buildable_pieces | ForEach-Object { if ($_ -and ($_.PSObject.Properties.Name -contains 'value')) { $_.value } else { $_ } })
        $out += [ordered]@{
            name      = [string]$s.name
            saved_at  = [string]$s.saved_at
            sets      = $setsList.Count
            pieces    = $piecesList.Count
            cosmetics = [bool]([string]$s.cosmetics)
        }
    }
    return @($out)
}

# Capture a character's unlocked building sets/pieces + cosmetics to the snapshot
# store, keyed by character name. Run this BEFORE the player deletes the character
# (the data is character-bound and is destroyed with the character).
function Invoke-DunePlayerSnapshotBuilds {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    $sql = @"
SELECT
  (SELECT character_name FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1) AS name,
  (SELECT id::text FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1) AS character_id,
  (SELECT to_json(learned_building_sets)::text FROM dune.building_progression WHERE character_id=(SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1)) AS sets,
  (SELECT to_json(new_buildable_pieces)::text FROM dune.building_progression WHERE character_id=(SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint LIMIT 1)) AS pieces,
  (SELECT (properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList}')::text FROM dune.actors WHERE id=$pawnID::bigint) AS cosmetics;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -Sql $sql -ReadOnly $true -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "snapshot read: $($r.error)" } }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0) { return @{ ok = $false; error = "no character for account $AccountId." } }
    $row = $maps[0]
    $name = [string]$row['name']
    if (-not $name) { return @{ ok = $false; error = 'character has no name.' } }

    # Parse the to_json arrays into FLAT string arrays. NOTE (Windows PowerShell
    # 5.1, the runtime DuneServer.exe compiles to): the form
    # `@([string]$x | ConvertFrom-Json)` collapses a multi-element JSON array into
    # a SINGLE {value=[...]; Count=N} wrapper object instead of N strings, so the
    # snapshot stored 1 "set" (the wrapper) and Restore's `-match` filter then saw
    # 1 non-matching object and restored 0. Parse WITHOUT the [string] cast prefix
    # and expand each element to a plain string so it serializes as a flat array.
    $sets = @(); $pieces = @()
    try { if ($row['sets']   -and [string]$row['sets'])   { $sets   = @(($row['sets']   | ConvertFrom-Json) | ForEach-Object { [string]$_ }) } } catch {}
    try { if ($row['pieces'] -and [string]$row['pieces']) { $pieces = @(($row['pieces'] | ConvertFrom-Json) | ForEach-Object { [string]$_ }) } } catch {}
    $cosmeticsJson = [string]$row['cosmetics']

    $snap = [ordered]@{
        name             = $name
        saved_at         = (Get-Date).ToUniversalTime().ToString('o')
        account_id       = $AccountId
        character_id     = [int64](ConvertTo-DuneInt $row['character_id'])
        building_sets    = @($sets)
        buildable_pieces = @($pieces)
        cosmetics        = $cosmeticsJson   # raw JSON string, reapplied verbatim
    }
    # Replace any existing snapshot for the same name (case-insensitive -ne).
    $others = @(Get-DuneFreshStartSnapshots -World $World | Where-Object { [string]$_.name -ne $name })
    Save-DuneFreshStartSnapshots -World $World -Snapshots (@($snap) + $others)

    $cosMsg = if ($cosmeticsJson) { 'cosmetics captured' } else { 'no cosmetics found' }
    return @{
        ok = $true
        message = "Snapshot saved for '$name' - $($sets.Count) building set(s), $($pieces.Count) piece(s), $cosMsg. Now delete + recreate the character with the SAME name in-game, spawn, then use Restore."
        name = $name; sets = $sets.Count; pieces = $pieces.Count; cosmetics = [bool]$cosmeticsJson
    }
}

# FreshStartWipe removed: after live comparison with the game's own delete
# flow (Funcom in-game delete -> confirm-purge on new character creation), we
# learned the game does only two things at purge time: sets the old
# encrypted_player_state row's character_state='Deleted' and wipes every
# rank=1 permission_actor_rank row the old character's controllers held.
# It doesn't rename accounts, doesn't touch physical totems/actors, doesn't
# strip co-owner rows. Everything DST used to do (detach, rename, Rule 1
# ACL wipes, sweeps) was fighting the pod cache and getting overwritten.
# So Fresh Start is now purely Snapshot + Restore: DST captures purchases,
# the operator does the delete in-game (which handles ownership correctly),
# then DST restores purchases onto the recreated character.

# Restore a saved snapshot's building sets/pieces + cosmetics onto the CURRENT
# live character with the given name (the freshly recreated one). Offline-only:
# building_progression and the pawn cosmetics component are RAM-authoritative
# while connected. Unions with whatever the fresh character already has so its
# starter unlocks are never lost.
function Invoke-DunePlayerRestoreBuilds {
    param([string]$Ip, [string]$Name, [bool]$SkipNpe = $false, [string]$World)
    if (-not $Name) { return @{ ok = $false; error = 'name is required.' } }
    $snap = @(Get-DuneFreshStartSnapshots -World $World | Where-Object { [string]$_.name -eq $Name })
    if ($snap.Count -eq 0) { return @{ ok = $false; error = "no saved snapshot for '$Name' - snapshot the character before deleting it." } }
    $s = $snap[0]

    # Resolve the LIVE recreated character. Prefer the snapshot's account_id -
    # the account is stable across the delete + recreate, whereas name matching
    # is fragile (a slightly different name, or a stale/duplicate row ordered
    # ahead by last_login_time, resolves the wrong pawn and the restore lands on
    # a character that no longer exists = silent no-op, which is exactly the
    # "restored, but nothing showed up" failure). dune.player_state is the
    # Active-only view, so there is one row per active account. Fall back to
    # name resolution for older snapshots that predate account_id capture.
    $acctId = [int64](ConvertTo-DuneInt $s.account_id)
    if ($World -and $acctId -le 0) { return @{ok=$false;error='This snapshot has no verified NextGen account.'} }
    if ($acctId -gt 0) {
        $idSql = "SELECT id::text AS cid, player_pawn_id::text AS pawn FROM dune.player_state WHERE account_id = $acctId::bigint ORDER BY last_login_time DESC NULLS LAST LIMIT 1;"
        $resolvedBy = "account $acctId"
    } else {
        $safeName = ConvertTo-DuneSqlString $Name
        $idSql = "SELECT id::text AS cid, player_pawn_id::text AS pawn FROM dune.player_state WHERE character_name = '$safeName' ORDER BY last_login_time DESC NULLS LAST LIMIT 1;"
        $resolvedBy = "name '$Name'"
    }
    $ir = Invoke-DuneProgressionQuery -Ip $Ip -World $World -Sql $idSql -ReadOnly $true -MaxRows 1 -TimeoutSec 15
    if (-not $ir.ok) { return @{ ok = $false; error = "resolve character: $($ir.error)" } }
    $imaps = ConvertTo-DuneRowMaps -Result $ir
    if ($imaps.Count -eq 0) { return @{ ok = $false; error = "no live character for $resolvedBy - recreate it (same name) and spawn in first, then restore." } }
    $charID = [int64](ConvertTo-DuneInt $imaps[0]['cid'])
    $pawnID = [int64](ConvertTo-DuneInt $imaps[0]['pawn'])
    if ($charID -le 0 -or $pawnID -le 0) { return @{ ok = $false; error = "character ($resolvedBy) has no pawn yet - spawn in first." } }

    # Offline-only guard (pawn cosmetics + building_progression are overwritten on
    # logout otherwise).
    if ($World -and $charID -eq [long]$s.character_id) { return @{ok=$false;error='Recreate the character and spawn in before restoring purchases.'} }
    $off = if ($World) {
        Test-DunePlayerOfflineByAccount -World $World -AccountId $acctId
    } else {
        Test-DunePlayerOffline -Ip $Ip -PawnId $pawnID
    }
    if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to restore builds. $($off.reason)" } }

    # Only restore what the player *paid for*: real-money MTX items (MTX_*) and
    # CHOAM-shop purchases (Choam_*). Faction-earned sets (Atre_*/Hark_*/Fremen_*/
    # AtreidesSet/HarkonnenSet) get re-earned by re-progressing faction rank, and
    # tutorial/base patents (Basic*/Advanced*/Large*/Deathstill/etc.) get re-granted
    # by the fresh character's starter tech tree. Verified live on 2026-07-04 - the
    # building_progression columns are a mixed bag of purchased + earned + tutorial
    # unlocks, so restoring the whole array over-grants faction perks to a Rank-0
    # character.
    $purchasedRx = '^(MTX_|Choam)'
    # Defensive unwrap: snapshots saved before the array-wrapping fix stored
    # sets/pieces as a single {value=[...]; Count=N} object (PS 5.1 quirk). If we
    # see that shape, pull the inner .value so those old snapshots still restore.
    $rawSets   = @($s.building_sets    | ForEach-Object { if ($_ -and ($_.PSObject.Properties.Name -contains 'value')) { $_.value } else { $_ } } | ForEach-Object { [string]$_ })
    $rawPieces = @($s.buildable_pieces | ForEach-Object { if ($_ -and ($_.PSObject.Properties.Name -contains 'value')) { $_.value } else { $_ } } | ForEach-Object { [string]$_ })
    $filteredSets   = @($rawSets   | Where-Object { $_ -match $purchasedRx })
    $filteredPieces = @($rawPieces | Where-Object { $_ -match $purchasedRx })
    $setsArr   = ConvertTo-DunePgTextArray ($filteredSets   | ForEach-Object { [string]$_ })
    $piecesArr = ConvertTo-DunePgTextArray ($filteredPieces | ForEach-Object { [string]$_ })
    $cosmetics = [string]$s.cosmetics

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('BEGIN;')
    if ($World) {
        [void]$sb.AppendLine("IF NOT EXISTS (SELECT 1 FROM dune.player_state WHERE id=$charID::bigint AND account_id=$acctId::bigint AND player_pawn_id=$pawnID::bigint) THEN RAISE EXCEPTION 'The selected character changed.'; END IF;")
    }
    # Building sets/pieces: union the snapshot into the current row (a fresh char
    # always has a building_progression row with its starter sets).
    [void]$sb.AppendLine("UPDATE dune.building_progression SET learned_building_sets = ARRAY(SELECT DISTINCT unnest(COALESCE(learned_building_sets,'{}'::text[]) || $setsArr)), new_buildable_pieces = ARRAY(SELECT DISTINCT unnest(COALESCE(new_buildable_pieces,'{}'::text[]) || $piecesArr)) WHERE character_id=$charID::bigint;")
    # If the fresh char somehow has no row yet, insert one.
    [void]$sb.AppendLine("INSERT INTO dune.building_progression (character_id, learned_building_sets, new_buildable_pieces) SELECT $charID::bigint, $setsArr, $piecesArr WHERE NOT EXISTS (SELECT 1 FROM dune.building_progression WHERE character_id=$charID::bigint);")
    # Cosmetics: shallow-merge the snapshot's unlock object into the pawn's
    # (snapshot is a superset, so its keys win).
    if ($cosmetics) {
        $safeCos = ConvertTo-DuneSqlString $cosmetics
        if ($World) {
            [void]$sb.AppendLine(@"
UPDATE dune.actors a
SET properties = jsonb_set(
    COALESCE(a.properties,'{}'::jsonb), '{CustomizationLibraryActorComponent}',
    COALESCE(a.properties->'CustomizationLibraryActorComponent','{}'::jsonb)
    || jsonb_build_object('m_UnlockedCustomizationSerializableList',
        COALESCE(a.properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList}','{}'::jsonb)
        || '$safeCos'::jsonb
        || jsonb_build_object('m_UnlockedCustomizationIds', COALESCE((
            SELECT jsonb_agg(id) FROM (
                SELECT id FROM jsonb_array_elements(COALESCE(a.properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList,m_UnlockedCustomizationIds}','[]'::jsonb)) existing(id)
                UNION
                SELECT id FROM jsonb_array_elements(COALESCE('$safeCos'::jsonb->'m_UnlockedCustomizationIds','[]'::jsonb)) snapshot(id)
            ) wanted
        ), '[]'::jsonb))
    ), true)
WHERE a.id=$pawnID::bigint;
"@)
        } else {
            [void]$sb.AppendLine("UPDATE dune.actors SET properties = jsonb_set(COALESCE(properties,'{}'::jsonb), '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList}', COALESCE(properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList}','{}'::jsonb) || '$safeCos'::jsonb, true) WHERE id=$pawnID::bigint;")
        }
    }
    [void]$sb.AppendLine('COMMIT;')

    # -Bulk: the restore payload carries the full building-set/piece arrays plus
    # the entire cosmetics unlock object inline, which for an established
    # character easily exceeds the Windows ~32 KB command-line limit that the
    # non-streaming path hits ("The filename or extension is too long"). Stream
    # it through ssh stdin instead, same as Grant All Skills/Tech.
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $charID -Sql $sb.ToString() -ReadOnly $false -MaxRows 1 -TimeoutSec 60 -Bulk
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "restore builds tx: $($r.error)" }
    }
    # Verification read-back: the write committed, but confirm it actually landed
    # on the resolved pawn/character instead of blindly reporting success (the old
    # "+ cosmetics" message fired even when the write hit the wrong/stale pawn and
    # nothing showed up in-game). Read the live counts and report them; warn if the
    # snapshot had cosmetics but they aren't present afterward.
    $expectedCos = 0
    if ($cosmetics) {
        try { $expectedCos = @(($cosmetics | ConvertFrom-Json).m_UnlockedCustomizationIds).Count } catch { $expectedCos = 0 }
    }
    $verifySql = @"
SELECT
  (SELECT jsonb_array_length(COALESCE(a.properties #> '{CustomizationLibraryActorComponent,m_UnlockedCustomizationSerializableList,m_UnlockedCustomizationIds}','[]'::jsonb)) FROM dune.actors a WHERE a.id=$pawnID::bigint) AS cos,
  (SELECT COALESCE(array_length(learned_building_sets,1),0) FROM dune.building_progression WHERE character_id=$charID::bigint) AS sets,
  (SELECT COALESCE(array_length(new_buildable_pieces,1),0) FROM dune.building_progression WHERE character_id=$charID::bigint) AS pieces;
"@
    $actualCos = $null; $actualSets = $null; $actualPieces = $null
    $vr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -Sql $verifySql -ReadOnly $true -MaxRows 1 -TimeoutSec 15
    if ($vr.ok) {
        $vmaps = ConvertTo-DuneRowMaps -Result $vr
        if ($vmaps.Count -ge 1) {
            $actualCos    = [int](ConvertTo-DuneInt $vmaps[0]['cos'])
            $actualSets   = [int](ConvertTo-DuneInt $vmaps[0]['sets'])
            $actualPieces = [int](ConvertTo-DuneInt $vmaps[0]['pieces'])
        }
    }

    # Optional: also mark the tutorial as complete on restore. Used by the
    # "Fresh Start + No NPE" variant. Best-effort: a failure here doesn't roll
    # back the successful build restore.
    $npeMsg = ''
    $npeMarked = $false
    if ($SkipNpe) {
        $npeRes = Invoke-DunePlayerMarkNpeCompleted -Ip $Ip -World $World -CharacterId $charID
        $npeMarked = [bool]$npeRes.ok
        $npeMsg = if ($npeRes.ok) { ' Also marked NPE as completed so Advanced buildables (Fabricator, etc.) unlock immediately.' } else { " (NPE mark skipped: $($npeRes.error))" }
    }

    # Cosmetics landed if the pawn now carries at least the snapshot's count
    # (the write REPLACES the list with the snapshot superset, so equality is
    # the expected outcome). A shortfall means the write missed - surface it.
    $cosLanded = ($expectedCos -le 0) -or ($null -ne $actualCos -and $actualCos -ge $expectedCos)
    $cosMsg = ''
    if ($expectedCos -gt 0) {
        if ($null -eq $actualCos) {
            $cosMsg = " Cosmetics: wrote $expectedCos (post-write verify unavailable)."
        } elseif ($cosLanded) {
            $cosMsg = " Cosmetics restored: $actualCos now on the character."
        } else {
            $cosMsg = " WARNING: cosmetics did NOT land - snapshot had $expectedCos but the character shows $actualCos. The restore targeted pawn $pawnID (resolved by $resolvedBy). Make sure the recreated character has spawned in at least once and is fully logged out, then retry."
        }
    }
    $verifyMsg = if ($null -ne $actualSets) { " Character now has $actualSets building set(s) / $actualPieces piece(s)." } else { '' }
    return @{
        ok = $true
        message = "Restored $($filteredSets.Count) purchased set(s) + $($filteredPieces.Count) purchased piece(s) onto '$Name' (pawn $pawnID, resolved by $resolvedBy).$cosMsg$verifyMsg Faction sets, tutorial patents, and tech-tree unlocks re-populate as the character progresses. Takes effect on next login.$npeMsg"
        sets = $filteredSets.Count; pieces = $filteredPieces.Count
        cosmetics_expected = $expectedCos; cosmetics_actual = $actualCos; cosmetics_landed = [bool]$cosLanded
        npe_marked = $npeMarked
    }
}

# Marks the New Player Experience (tutorial) as completed on the given character:
# sets the NPE.HasCompletedNPE tag and marks every node in the DA_MQ_ANewBeginning
# + DA_MQ_NPEAutocompleted subtrees complete + revealed, including Across the
# Gap's Base Reconstruction Tool objectives. This unlocks Advanced_*_Fabricator
# patents and the rest of the tutorial-gated buildables. The retail catalog
# (app/data/dune-npe-completion-nodes.json) gives us the exact IDs the game
# expects — a fresh character's journey_story_node rows for these subtrees
# don't exist yet (game creates them lazily), so UPDATE alone is insufficient.
# Offline-only. The pawn TechKnowledge / tag state is RAM-authoritative while
# connected, same reason as other tag/journey writes.
function Invoke-DunePlayerMarkNpeCompleted {
    param([string]$Ip, [long]$CharacterId, [string]$World)
    if ($CharacterId -le 0) { return @{ ok = $false; error = 'character_id is required.' } }

    $nodes = @(Get-DuneNpeCompletionNodes)
    if ($nodes.Count -eq 0) { return @{ ok = $false; error = 'NPE completion node catalog is empty (app/data/dune-npe-completion-nodes.json missing?).' } }
    $nodeArr = ConvertTo-DunePgTextArray $nodes

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('BEGIN;')
    # Tag: NPE.HasCompletedNPE. player_tags is keyed by (character_id, tag);
    # guard with NOT EXISTS so re-running is a no-op.
    [void]$sb.AppendLine("INSERT INTO dune.player_tags (character_id, tag) SELECT $CharacterId::bigint, 'NPE.HasCompletedNPE' WHERE NOT EXISTS (SELECT 1 FROM dune.player_tags WHERE character_id=$CharacterId::bigint AND tag='NPE.HasCompletedNPE');")
    # Journey nodes: UPDATE any that already exist.
    [void]$sb.AppendLine("UPDATE dune.journey_story_node SET complete_condition_state='true'::jsonb, reveal_condition_state='true'::jsonb, has_pending_reward=false WHERE character_id=$CharacterId::bigint AND story_node_id = ANY($nodeArr);")
    # Journey nodes: INSERT any missing. PK is (character_id, story_node_id) so
    # ON CONFLICT DO NOTHING skips ones the UPDATE already touched.
    [void]$sb.AppendLine("INSERT INTO dune.journey_story_node (character_id, story_node_id, has_pending_reward, complete_condition_state, reveal_condition_state, fail_condition_state, metadata_state, reset_group) SELECT $CharacterId::bigint, unnest($nodeArr), false, 'true'::jsonb, 'true'::jsonb, '{}'::jsonb, '{}'::jsonb, 'Default'::dune.JourneyStoryResetGroup ON CONFLICT (character_id, story_node_id) DO NOTHING;")
    [void]$sb.AppendLine('COMMIT;')

    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -CharacterId $CharacterId -Sql $sb.ToString() -ReadOnly $false -MaxRows 1 -TimeoutSec 60 -Bulk
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "mark NPE completed tx: $($r.error)" }
    }
    return @{
        ok = $true
        message = "Marked NPE completed on character $CharacterId - applied NPE.HasCompletedNPE tag and $($nodes.Count) tutorial journey node(s). Advanced buildable patents unlock on next login."
        tag_added = $true
        nodes_touched = $nodes.Count
    }
}

# Grant every skill in the bundled catalog on the target character, PARTIALLY.
# Writes {"SkillPointsSpent":<val>} onto the pawn's FLevelComponent[1].ModuleData
# for each catalog key. IMPORTANT: this uses an INTERMEDIATE value (7) on purpose,
# not a max value. The game reconciles SkillPointsSpent -> skill level on login and
# clamps it to each skill's real cap, so this value fills single-rank skills and
# brings multi-level skills up several levels but leaves MULTI-LEVEL skills BELOW
# max. That headroom is required: if every skill is maxed, the New Player Experience
# journey step "Learn a new Ability from the Skills menu" can never complete
# (nothing left to learn/upgrade) and the player is soft-stuck. Leaving multi-level
# skills unmaxed keeps that step completable. The action also grants a small
# spendable skill-point buffer (UnspentSkillPoints) plus an Intel floor so the
# player can finish the step and nothing gates on Intel. Offline-only.
$script:DuneGrantAllSkillsLevelValue = 7
$script:DuneGrantAllSkillsPointBuffer = 20
$script:DuneGrantAllSkillsIntelFloor = 100
# Ability tags Enable All Skills must NOT grant:
# - VoiceStop is the in-game Voice ability "Ignore".
# - Hypersprint is Bindu Sprint, deliberately left learnable so the
#   "Attitude of the Knife" quest can complete its learn-a-skill step.
# Exact-match the catalog key strings; existing progress is never lowered.
$script:DuneGrantAllSkillsExcludeKeys = @(
    '(TagName="Skills.Ability.VoiceStop")'
    '(TagName="Skills.Ability.Hypersprint")'
)
function Invoke-DunePlayerGrantAllSkills {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    $keys = @(Get-DuneSkillsCatalog)
    if ($keys.Count -eq 0) {
        return @{ ok = $false; error = 'skills catalog is empty (app/data/dune-skills-catalog.json missing?).' }
    }
    if ($script:DuneGrantAllSkillsExcludeKeys.Count -gt 0) {
        $keys = @($keys | Where-Object { $script:DuneGrantAllSkillsExcludeKeys -notcontains $_ })
    }
    $levelVal = [int]$script:DuneGrantAllSkillsLevelValue
    $buffer   = [int]$script:DuneGrantAllSkillsPointBuffer
    $intelFloor = [int]$script:DuneGrantAllSkillsIntelFloor
    # Target TotalSkillPoints so the grant's spend leaves ~$buffer unspent
    # regardless of whether the game trusts the stored UnspentSkillPoints or
    # recomputes it as Total - spent.
    $totalTarget = ($keys.Count * $levelVal) + $buffer

    # Build one transaction that jsonb_set each catalog key onto the character's
    # ModuleData at the low value. The guard `SkillPointsSpent < $levelVal` makes
    # each UPDATE idempotent and does not lower a skill already at/above it.
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('BEGIN;')
    foreach ($sk in $keys) {
        # Skill key on-disk shape is a full tag like `(TagName="Skills.Ability.X")`.
        # Catalog stores these verbatim, so no wrapping needed - just SQL-escape.
        $safeKey = ConvertTo-DuneSqlString $sk
        [void]$sb.AppendLine(@"
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    fe.components,
    ARRAY['FLevelComponent','1','ModuleData','$safeKey'],
    '{"SkillPointsSpent": $levelVal}'::jsonb,
    true)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
)
AND COALESCE(
    (fe.components->'FLevelComponent'->1->'ModuleData'->'$safeKey'->>'SkillPointsSpent')::int,
    0
) < $levelVal;
"@)
    }
    # Grant a spendable skill-point buffer: set UnspentSkillPoints to the buffer,
    # and raise TotalSkillPoints (never lower it) so the pool stays positive even
    # if the game recomputes unspent = total - spent on login.
    [void]$sb.AppendLine(@"
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    jsonb_set(
        fe.components,
        ARRAY['FLevelComponent','1','UnspentSkillPoints'],
        to_jsonb($buffer::int), true),
    ARRAY['FLevelComponent','1','TotalSkillPoints'],
    to_jsonb(GREATEST(
        COALESCE((fe.components #>> '{FLevelComponent,1,TotalSkillPoints}')::int, 0),
        $totalTarget::int)), true)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
);
"@)
    # Intel floor: raise the Intel balance (m_TechKnowledgePoints on the pawn
    # actor) to at least $intelFloor so nothing that gates on Intel blocks the
    # player. GREATEST never lowers a higher balance.
    [void]$sb.AppendLine(@"
UPDATE dune.actors
SET properties = jsonb_set(
    COALESCE(properties, '{}'::jsonb),
    '{TechKnowledgePlayerComponent}',
    COALESCE(properties -> 'TechKnowledgePlayerComponent', '{}'::jsonb)
        || jsonb_build_object('m_TechKnowledgePoints',
            to_jsonb(GREATEST(
                COALESCE((properties #>> '{TechKnowledgePlayerComponent,m_TechKnowledgePoints}')::int, 0),
                $intelFloor))))
WHERE id = $pawnID::bigint;
"@)
    [void]$sb.AppendLine('COMMIT;')

    # -Bulk streams SQL through ssh stdin so the ~60 KB payload (145 UPDATEs)
    # doesn't hit the Windows ~32 KB command-line limit that Start-Process
    # enforces ("The filename or extension is too long").
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sb.ToString() -ReadOnly $false -MaxRows 1 -TimeoutSec 120 -Bulk
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "grant all skills tx: $($r.error)" }
    }
    return @{
        ok = $true
        message = "Granted every skill ($($keys.Count) total) plus a $buffer skill-point buffer and topped Intel to at least $intelFloor. Multi-level skills are left below max on purpose so the 'Learn a new Ability' step stays completable; spend the granted points to finish leveling. Takes effect on next login."
        catalog_size = $keys.Count
        point_buffer = $buffer
        intel_floor = $intelFloor
    }
}

# Grant every tech ItemKey in the bundled catalog as Purchased on the target
# character's Intel terminal (TechKnowledgePlayerComponent.m_TechKnowledge.m_TechKnowledgeData).
# Existing entries are preserved verbatim (their UnlockedState is NOT downgraded).
# Missing keys are appended as {ItemKey, bIsNewEntry:true, UnlockedState:"Purchased"}.
# Offline-only. Same catalog for every character.
#
# Intel floor: the granted recipes are marked "Purchased" but the game charges
# Intel per recipe when the character redeems them on next login - with a 0
# Intel balance nothing actually unlocks (this is why the action used to look
# unverified/experimental). Live-verified that ~5000 Intel covers the full
# 449-recipe set with headroom. So this action now also tops the character's
# Intel up to a 5000 floor (raise-only; a higher existing balance is left
# untouched), written directly to m_TechKnowledgePoints in the same transaction.
# This bypasses the manual Award Intel feature's conservative 2779 clamp on
# purpose - 5000 is a live-verified working value.
$script:DuneGrantAllTechIntelFloor = 5000
function Invoke-DunePlayerGrantAllTech {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    $itemKeys = @(Get-DuneTechCatalog)
    if ($itemKeys.Count -eq 0) {
        return @{ ok = $false; error = 'tech catalog is empty (app/data/dune-tech-catalog.json missing?).' }
    }
    $catalogArr = ConvertTo-DunePgTextArray $itemKeys
    $path = "'{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}'"

    # Single UPDATE in a transaction: append every catalog ItemKey that is NOT
    # already present in the existing array as a Purchased entry. Nested
    # jsonb_set + COALESCE seeds any missing intermediate paths so this works
    # on a brand-new character too.
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('BEGIN;')
    [void]$sb.AppendLine(@"
UPDATE dune.actors a
SET properties = jsonb_set(
    jsonb_set(
        jsonb_set(
            COALESCE(a.properties, '{}'::jsonb),
            '{TechKnowledgePlayerComponent}',
            COALESCE(a.properties -> 'TechKnowledgePlayerComponent', '{}'::jsonb),
            true),
        '{TechKnowledgePlayerComponent,m_TechKnowledge}',
        COALESCE(a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge}', '{}'::jsonb),
        true),
    $path,
    COALESCE(a.properties #> $path, '[]'::jsonb) || COALESCE((
        SELECT jsonb_agg(jsonb_build_object('ItemKey', k, 'bIsNewEntry', true, 'UnlockedState', 'Purchased'))
        FROM unnest($catalogArr) AS k
        WHERE k NOT IN (
            SELECT e->>'ItemKey'
            FROM jsonb_array_elements(COALESCE(a.properties #> $path, '[]'::jsonb)) e
        )
    ), '[]'::jsonb),
    true)
WHERE a.id = $pawnID::bigint;
"@)
    # Intel floor: raise m_TechKnowledgePoints to at least the floor so the
    # character can actually redeem the just-granted recipes on login. GREATEST
    # keeps any higher existing balance untouched. Same component, different
    # subkey than the recipe grant above, so this doesn't clobber it.
    $intelFloor = [int]$script:DuneGrantAllTechIntelFloor
    [void]$sb.AppendLine(@"
UPDATE dune.actors
SET properties = jsonb_set(
    COALESCE(properties, '{}'::jsonb),
    '{TechKnowledgePlayerComponent}',
    COALESCE(properties -> 'TechKnowledgePlayerComponent', '{}'::jsonb)
        || jsonb_build_object('m_TechKnowledgePoints',
            to_jsonb(GREATEST(
                COALESCE((properties #>> '{TechKnowledgePlayerComponent,m_TechKnowledgePoints}')::int, 0),
                $intelFloor))))
WHERE id = $pawnID::bigint;
"@)
    [void]$sb.AppendLine('COMMIT;')

    # -Bulk for the ~40 KB payload (449 ItemKeys inline) - see grant-all-skills.
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sb.ToString() -ReadOnly $false -MaxRows 1 -TimeoutSec 120 -Bulk
    if (-not $r.ok) {
        if (-not $World) { Invoke-DuneSqlQuery -Ip $Ip -Sql 'ROLLBACK;' -ReadOnly $false -MaxRows 1 -TimeoutSec 5 | Out-Null }
        return @{ ok = $false; error = "grant all tech tx: $($r.error)" }
    }
    return @{
        ok = $true
        message = "Granted every tech recipe ($($itemKeys.Count) total) on the character (existing entries preserved) and topped Intel up to at least $intelFloor so the recipes can be redeemed. Takes effect on next login."
        catalog_size = $itemKeys.Count
        intel_floor = $intelFloor
    }
}

function Invoke-DunePlayerCompleteContracts {
    param([string]$Ip, [long]$AccountId, [string[]]$ContractIds, [string]$World, [switch]$PreserveFactionStanding)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $ContractIds -or $ContractIds.Count -eq 0) {
        return @{ ok = $false; error = 'contract_ids[] is required.' }
    }

    _Load-DuneTagsData
    # Selecting a finale directly also clears Part 1. Validate both aliases
    # and full IDs before changing tags or dismissing any contract.
    $selected = @($ContractIds | ForEach-Object {
        if ($script:DuneTagsData.contractAliases.ContainsKey($_)) { $script:DuneTagsData.contractAliases[$_] } else { $_ }
    })
    $finals = @($script:WarProfiteerEndings.Keys | Where-Object { $script:WarProfiteerEndings[$_] -in $selected })
    if ($finals.Count -gt 1) { return @{ok=$false;error='Choose only one ending for The War Profiteer.'} }
    if ($finals.Count -eq 1) {
        $decision = Resolve-DuneWarProfiteerEnding -Ip $Ip -World $World -AccountId $AccountId -Choice $finals[0]
        if (-not $decision.ok) { return $decision }
        # Part 1 is a temporary contract. A completed save has only the
        # chosen finale, even when a caller passes every stage of the chain.
        $ContractIds = @($selected | Where-Object { $_ -ne $script:WarProfiteerStart })
    } elseif ($script:WarProfiteerStart -in $selected) {
        $decision = Resolve-DuneWarProfiteerEnding -Ip $Ip -World $World -AccountId $AccountId -Choice auto
        if (-not $decision.ok) { return $decision }
        if ($decision.contract) {
            return @{ok=$false;error='The War Profiteer already has an ending. Reapply that ending instead of Part 1.'}
        }
    }
    $seenTag = @{}; $allTags = New-Object System.Collections.Generic.List[string]
    $seenSkill = @{}; $allSkills = New-Object System.Collections.Generic.List[string]
    $seenRem = @{}; $allRemove = New-Object System.Collections.Generic.List[string]
    $resolved = New-Object System.Collections.Generic.List[string]

    foreach ($id in $ContractIds) {
        $r = Resolve-DuneContractTagsForId -ContractId $id -AllowRemovalOnly
        if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
        [void]$resolved.Add($r.name)
        foreach ($t in $r.tags) {
            if (-not $seenTag.ContainsKey($t)) { $seenTag[$t] = $true; [void]$allTags.Add($t) }
        }
        if ($script:DuneTagsData.contractSkillGrants.ContainsKey($r.name)) {
            foreach ($sk in $script:DuneTagsData.contractSkillGrants[$r.name]) {
                if (-not $seenSkill.ContainsKey($sk)) { $seenSkill[$sk] = $true; [void]$allSkills.Add($sk) }
            }
        }
        if ($script:DuneTagsData.contractRemoveTags.ContainsKey($r.name)) {
            foreach ($rt in $script:DuneTagsData.contractRemoveTags[$r.name]) {
                $rs = [string]$rt
                if ($rs -and -not $seenRem.ContainsKey($rs)) { $seenRem[$rs] = $true; [void]$allRemove.Add($rs) }
            }
        }
    }

    $bumpRes = Invoke-DuneApplyTagsWithTierBump -Ip $Ip -World $World -AccountId $AccountId -Tags @($allTags) -RemoveTags @($allRemove) -PreserveFactionStanding:$PreserveFactionStanding
    if (-not $bumpRes.ok) { return @{ ok = $false; error = $bumpRes.error } }
    $extra = $bumpRes.extra

    if ($allSkills.Count -gt 0) {
        $gr = Invoke-DuneGrantSkillBlocks -Ip $Ip -World $World -AccountId $AccountId -SkillKeys @($allSkills)
        if (-not $gr.ok) { return @{ ok = $false; error = $gr.error } }
        $extra += $gr.extra
    }

    $shortNames = @($resolved | ForEach-Object { if ($_ -like 'DA_CT_*') { $_.Substring(6) } else { $_ } })
    if ($finals.Count -eq 1) { $shortNames += $script:WarProfiteerStart.Substring(6) }
    $dr = Invoke-DuneDismissActiveContracts -Ip $Ip -World $World -AccountId $AccountId -ShortNames $shortNames
    if (-not $dr.ok) { return @{ ok = $false; error = $dr.error } }
    $extra += $dr.extra

    # A dismissed contract item may still be referenced by the pawn's tracked-contract
    # pointer (ContractsCoordinatorComponent.m_TrackedContractItemUid), which the game
    # renders as a ghost card in the Arrakeen Contract tab even after the item row is
    # gone. Clear the pointer when it now dangles (no-op if it still points at a live
    # contract). This is the actual card-clearing step - see
    # Invoke-DuneClearDanglingTrackedContract.
    $tc = Invoke-DuneClearDanglingTrackedContract -Ip $Ip -World $World -AccountId $AccountId
    if (-not $tc.ok) { return @{ ok = $false; error = $tc.error } }
    if ($tc.cleared -gt 0) { $extra += ', cleared tracked contract card' }

    $summary = if ($resolved.Count -eq 1) { $resolved[0] } else { "$($resolved.Count) contracts" }
    if ($finals.Count -eq 1 -and $resolved.Count -eq 1) { $summary = 'The War Profiteer including the selected ending' }
    elseif ($resolved.Count -eq 1 -and $resolved[0] -eq $script:WarProfiteerStart) { $summary = 'The War Profiteer Part 1 only. Finish with one of the two endings' }
    return @{
        ok = $true
        message = "Applied $summary$extra - takes effect on next login"
        contracts = $resolved.Count; tags = $allTags.Count; skills = $allSkills.Count
    }
}

function Invoke-DunePlayerReverseContracts {
    param([string]$Ip, [long]$AccountId, [string[]]$ContractIds, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $ContractIds -or $ContractIds.Count -eq 0) {
        return @{ ok = $false; error = 'contract_ids[] is required.' }
    }

    _Load-DuneTagsData
    $seenTag = @{}; $removeTags = New-Object System.Collections.Generic.List[string]
    $seenSkill = @{}; $removeSkills = New-Object System.Collections.Generic.List[string]
    $resolved = New-Object System.Collections.Generic.List[string]

    foreach ($id in $ContractIds) {
        $r = Resolve-DuneContractTagsForId -ContractId $id
        if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
        [void]$resolved.Add($r.name)
        foreach ($t in $r.tags) {
            if (-not $seenTag.ContainsKey($t)) { $seenTag[$t] = $true; [void]$removeTags.Add($t) }
        }
        if ($script:DuneTagsData.contractSkillGrants.ContainsKey($r.name)) {
            foreach ($sk in $script:DuneTagsData.contractSkillGrants[$r.name]) {
                if (-not $seenSkill.ContainsKey($sk)) { $seenSkill[$sk] = $true; [void]$removeSkills.Add($sk) }
            }
        }
    }

    if ($removeTags.Count -gt 0) {
        $arr = ConvertTo-DunePgTextArray @($removeTags)
        $rt = "SELECT dune.update_player_tags($AccountId::bigint, ARRAY[]::text[], $arr);"
        $rr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $rt -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $rr.ok) { return @{ ok = $false; error = "remove tags: $($rr.error)" } }
    }

    $stripped = 0
    if ($removeSkills.Count -gt 0) {
        $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
        if ($pawnID -gt 0) {
            foreach ($sk in $removeSkills) {
                $key = "(TagName=`"$sk`")"
                $safeKey = ConvertTo-DuneSqlString $key
                $sql = @"
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    fe.components,
    ARRAY['FLevelComponent','1','ModuleData'],
    (fe.components->'FLevelComponent'->1->'ModuleData') - '$safeKey'::text)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
)
AND COALESCE(
    (fe.components->'FLevelComponent'->1->'ModuleData'->'$safeKey'->>'SkillPointsSpent')::int,
    0
) <= 1;
"@
                $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
                if (-not $r.ok) { return @{ ok = $false; error = "strip $sk : $($r.error)" } }
                if ((Get-DuneSqlAffected $r) -gt 0) { $stripped++ }
            }
        }
    }
    $summary = if ($resolved.Count -eq 1) { $resolved[0] } else { "$($resolved.Count) contracts" }
    return @{
        ok = $true
        message = "Reversed $summary : removed $($removeTags.Count) tag(s), stripped $stripped skill block(s) - takes effect on next login"
        contracts = $resolved.Count; tags = $removeTags.Count; stripped = $stripped
    }
}

function Invoke-DunePlayerGrantJobSkills {
    param([string]$Ip, [long]$AccountId, [string]$Job, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $Job) { return @{ ok = $false; error = 'job is required.' } }
    _Load-DuneTagsData
    if (-not $script:DuneTagsData.jobSkillBlocks.ContainsKey($Job)) {
        return @{ ok = $false; error = "unknown job '$Job' (check dune-tags.json job_skill_blocks)." }
    }
    $blocks = @($script:DuneTagsData.jobSkillBlocks[$Job] | ForEach-Object { [string]$_ })
    $r = Invoke-DuneGrantSkillBlocks -Ip $Ip -World $World -AccountId $AccountId -SkillKeys $blocks
    if (-not $r.ok) { return @{ ok = $false; error = $r.error } }
    return @{ ok = $true; message = "Unlocked $Job skill tree$($r.extra) - takes effect on next login" }
}

function Invoke-DunePlayerResetJobSkills {
    param(
        [string]$Ip,
        [long]$AccountId,
        [string]$Job,
        [string[]]$PreserveModules = @(),
        [string]$World
    )
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $Job) { return @{ ok = $false; error = 'job is required.' } }
    _Load-DuneTagsData
    if (-not $script:DuneTagsData.jobAllModules.ContainsKey($Job)) {
        return @{ ok = $false; error = "unknown job '$Job' (check dune-tags.json job_all_modules)." }
    }
    $modules = @($script:DuneTagsData.jobAllModules[$Job] | ForEach-Object { [string]$_ })
    if ($PreserveModules.Count -gt 0) {
        $preserved = @{}
        foreach ($module in $PreserveModules) {
            if ($module) { $preserved[[string]$module] = $true }
        }
        $modules = @($modules | Where-Object { -not $preserved.ContainsKey($_) })
    }
    if ($modules.Count -eq 0) {
        return @{
            ok = $true
            message = "Reset $Job skill tree - no purchased modules to remove"
            modules = 0
            refunded_points = 0
        }
    }

    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    $keys = @($modules | ForEach-Object { "(TagName=`"$_`")" })
    $keysArr = ConvertTo-DunePgTextArray $keys

    $sql = @"
WITH target AS (
    SELECT fe.entity_id,
           COALESCE((
               SELECT SUM(COALESCE((entry.value->>'SkillPointsSpent')::int, 0))
               FROM jsonb_each(COALESCE(fe.components->'FLevelComponent'->1->'ModuleData', '{}'::jsonb)) entry
               WHERE entry.key = ANY($keysArr)
           ), 0)::int AS refund
    FROM dune.fgl_entities fe
    JOIN dune.actor_fgl_entities afe ON afe.entity_id=fe.entity_id
    WHERE afe.actor_id=$pawnID::bigint AND afe.slot_name='DuneCharacter'
),
updated AS (
    UPDATE dune.fgl_entities fe
    SET components = jsonb_set(
        jsonb_set(
            fe.components,
            ARRAY['FLevelComponent','1','ModuleData'],
            COALESCE(fe.components->'FLevelComponent'->1->'ModuleData', '{}'::jsonb) - $keysArr),
        ARRAY['FLevelComponent','1','UnspentSkillPoints'],
        to_jsonb(
            COALESCE((fe.components->'FLevelComponent'->1->>'UnspentSkillPoints')::int, 0)
            + target.refund
        ),
        true)
    FROM target
    WHERE fe.entity_id=target.entity_id
    RETURNING target.refund
)
SELECT refund FROM updated;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "reset $Job tree: $($r.error)" } }
    $rows = ConvertTo-DuneRowMaps -Result $r
    if ($rows.Count -ne 1) { return @{ ok = $false; error = "reset $Job tree returned no refund result." } }
    $refund = [int](ConvertTo-DuneInt $rows[0]['refund'])
    return @{
        ok = $true
        message = "Reset $Job skill tree - removed $($modules.Count) module slot(s) and refunded $refund point(s)"
        modules = $modules.Count
        refunded_points = $refund
    }
}

# Unlock a skill-trainer quest line: completes every DA_CT_Trainer_<Job>* contract
# (applies their reward tags + skill grants, dismisses active contract items) and
# grants the full job skill tree. Offline-safe (DB writes; takes effect next login).
function Invoke-DunePlayerUnlockTrainer {
    param([string]$Ip, [long]$AccountId, [string]$Job, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $Job) { return @{ ok = $false; error = 'job is required.' } }
    _Load-DuneTagsData
    if (-not $script:DuneTagsData.jobSkillBlocks.ContainsKey($Job)) {
        return @{ ok = $false; error = "unknown trainer job '$Job'." }
    }

    $ids = @(Get-DuneTrainerContractIds -Job $Job)
    $parts = New-Object System.Collections.Generic.List[string]
    $contractsDone = 0

    if ($ids.Count -gt 0) {
        $cr = Invoke-DunePlayerCompleteContracts -Ip $Ip -World $World -AccountId $AccountId -ContractIds $ids
        if (-not $cr.ok) { return @{ ok = $false; error = "trainer contracts: $($cr.error)" } }
        $contractsDone = [int]$cr.contracts
        [void]$parts.Add("completed $contractsDone contract(s)")
    }

    $gr = Invoke-DunePlayerGrantJobSkills -Ip $Ip -World $World -AccountId $AccountId -Job $Job
    if (-not $gr.ok) { return @{ ok = $false; error = "grant skill tree: $($gr.error)" } }
    [void]$parts.Add('granted full skill tree')

    $label = $Job
    $summary = if ($parts.Count -gt 0) { " - $($parts -join ', ')" } else { '' }
    return @{
        ok = $true
        message = "Unlocked $label trainer$summary - takes effect on next login"
        contracts = $contractsDone
    }
}

# Unlock a main-quest story line: flips every DA_MQ_<Root>.* journey row complete
# and applies the union of subtree reward tags (reuses the journey-node engine).
function Invoke-DunePlayerUnlockMainQuest {
    param([string]$Ip, [long]$AccountId, [string]$Quest, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $Quest) { return @{ ok = $false; error = 'quest is required.' } }
    if (-not (Test-DuneMainQuestRoot -Root $Quest)) {
        return @{ ok = $false; error = "unknown main quest '$Quest'." }
    }
    $r = Invoke-DunePlayerCompleteJourneyNode -Ip $Ip -World $World -AccountId $AccountId -NodeId $Quest
    if (-not $r.ok) { return $r }
    # Journey.RewardsUnblocked (Find the Fremen 3rd ability slot + prescience) is now
    # applied centrally inside Invoke-DunePlayerCompleteJourneyNode, so no per-quest
    # special-case is needed here.
    return @{ ok = $true; message = "Unlocked main quest $Quest - $($r.nodes) node(s) completed - takes effect on next login"; nodes = $r.nodes }
}

# ---------------------------------------------------------------------------
# Recipe knowledge grant. Some progression rewards (e.g. completing an Aql
# trial) are an awarded crafting recipe stored on the player's pawn, in
#   TechKnowledgePlayerComponent.m_TechKnowledge.m_TechKnowledgeData[]
# as { ItemKey, bIsNewEntry, UnlockedState }. The game reads that recipe
# ownership directly, NOT a journey/player tag, so the Tags editor cannot
# reproduce the award. Completing the content in-game flips the recipe to
# "Purchased"; this helper does the same for a character a tag-only edit left
# stuck. ItemKeys are verified against live pawn TechKnowledge data.
# ---------------------------------------------------------------------------

# Flip a recipe to "Purchased" (or append it when absent) in a character's pawn
# TechKnowledge. Creates the TechKnowledge path if missing (e.g. fresh character
# that hasn't crafted yet). Offline-only at the route layer (pawn JSON is
# RAM-authoritative while connected); takes effect on next login.
function Invoke-DuneGrantRecipe {
    param([string]$Ip, [long]$AccountId, [string]$RecipeKey, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $RecipeKey) { return @{ ok = $false; error = 'recipe key is required.' } }

    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) {
        $err = "no pawn for account $AccountId."
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe FAIL: $err (recipe=$RecipeKey)" 'WARN' }
        return @{ ok = $false; error = $err }
    }

    $rk = ConvertTo-DuneSqlString $RecipeKey
    $path = "'{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}'"
    # Attempt 1: path exists — flip existing recipe or append to array.
    $sql = @"
UPDATE dune.actors a
SET properties = jsonb_set(a.properties, $path,
  CASE WHEN EXISTS (
         SELECT 1 FROM jsonb_array_elements(a.properties #> $path) e
         WHERE e->>'ItemKey' = '$rk')
       THEN (SELECT jsonb_agg(
                 CASE WHEN e->>'ItemKey' = '$rk'
                      THEN jsonb_set(e, '{UnlockedState}', '"Purchased"', true)
                      ELSE e END)
             FROM jsonb_array_elements(a.properties #> $path) e)
       ELSE COALESCE(a.properties #> $path, '[]'::jsonb)
            || jsonb_build_object('ItemKey', '$rk', 'bIsNewEntry', false, 'UnlockedState', 'Purchased')
  END, true)
WHERE a.id = $pawnID::bigint
  AND a.properties #> $path IS NOT NULL;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe FAIL: SQL error (recipe=$RecipeKey, pawn=$pawnID): $($r.error)" 'ERROR' }
        return @{ ok = $false; error = "grant recipe: $($r.error)" }
    }
    $updated = (Get-DuneSqlAffected $r)
    if ($updated -gt 0) {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe OK: $RecipeKey (pawn=$pawnID, account=$AccountId)" }
        return @{ ok = $true; message = "Granted recipe $RecipeKey - takes effect on next login"; recipe = $RecipeKey }
    }

    # Attempt 2: TechKnowledge path missing — create it with this recipe as the
    # sole entry. Uses nested jsonb_set + COALESCE to preserve any existing
    # intermediate keys while filling in missing levels.
    if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe: TechKnowledge path missing on pawn $pawnID — creating (recipe=$RecipeKey)" 'WARN' }
    $initSql = @"
UPDATE dune.actors a
SET properties = jsonb_set(
    jsonb_set(
        jsonb_set(
            COALESCE(a.properties, '{}'::jsonb),
            '{TechKnowledgePlayerComponent}',
            COALESCE(a.properties -> 'TechKnowledgePlayerComponent', '{}'::jsonb),
            true),
        '{TechKnowledgePlayerComponent,m_TechKnowledge}',
        COALESCE(a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge}', '{}'::jsonb),
        true),
    $path,
    jsonb_build_array(jsonb_build_object('ItemKey', '$rk', 'bIsNewEntry', false, 'UnlockedState', 'Purchased')),
    true)
WHERE a.id = $pawnID::bigint;
"@
    $r2 = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $initSql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r2.ok) {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe FAIL: init TechKnowledge SQL error (pawn=$pawnID): $($r2.error)" 'ERROR' }
        return @{ ok = $false; error = "init TechKnowledge: $($r2.error)" }
    }
    $updated2 = (Get-DuneSqlAffected $r2)
    if ($updated2 -eq 0) {
        $err = "pawn $pawnID not found in dune.actors."
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe FAIL: $err (recipe=$RecipeKey)" 'ERROR' }
        return @{ ok = $false; error = $err }
    }
    if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantRecipe OK: $RecipeKey (pawn=$pawnID, account=$AccountId, created TechKnowledge path)" }
    return @{ ok = $true; message = "Granted recipe $RecipeKey (created TechKnowledge) - takes effect on next login"; recipe = $RecipeKey; created = $true }
}

# ---------------------------------------------------------------------------
# Enable SpiceVision (Prescience) on a character's pawn. The 3rd active-ability
# slot + spice-vision buff are gated by the FSpiceAddictionComponent on the
# pawn's DuneCharacter FGL entity. In-game these flags are written by the 4th
# Trial of Aql quest script - NOT by journey-node completion, a journey tag, or
# the awarded recipe - so admin-completing Find the Fremen through the tool must
# set them explicitly or the slot stays locked.
#
# The component is a JSON array [ <int>, { ...statuses... } ]; the statuses live
# at index 1. BOTH flags must be FullyEnabled - verified by comparing a working
# vs a locked character on live DBs:
#   working (slot unlocked): {"SystemStatus":"FullyEnabled","SpiceVisionEnabledStatus":"FullyEnabled"}
#   locked  (slot locked):   {"SystemStatus":"AddictionDisabled","SpiceVisionEnabledStatus":"FullyEnabled"}
# i.e. SpiceVisionEnabledStatus alone is NOT enough - SystemStatus must also be
# FullyEnabled (the spice-addiction system being active, which is exactly what
# completing the 4th Trial turns on). We set both. The WHERE clause is idempotent
# (writes only if EITHER flag is not yet FullyEnabled) and safe (only when the
# FSpiceAddictionComponent[1] object exists). Offline-safe: FGL components are
# RAM-authoritative while connected, so it takes effect on next login - same
# caveat as the recipe grant.
# ---------------------------------------------------------------------------
function Invoke-DuneGrantSpiceVision {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }

    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) {
        $err = "no pawn for account $AccountId."
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantSpiceVision FAIL: $err" 'WARN' }
        return @{ ok = $false; error = $err }
    }

    $sql = @"
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    jsonb_set(
        fe.components,
        '{FSpiceAddictionComponent,1,SystemStatus}',
        '"FullyEnabled"'::jsonb,
        true),
    '{FSpiceAddictionComponent,1,SpiceVisionEnabledStatus}',
    '"FullyEnabled"'::jsonb,
    true)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
  )
  AND fe.components #> '{FSpiceAddictionComponent,1}' IS NOT NULL
  AND (
        COALESCE(fe.components #>> '{FSpiceAddictionComponent,1,SystemStatus}', '') <> 'FullyEnabled'
     OR COALESCE(fe.components #>> '{FSpiceAddictionComponent,1,SpiceVisionEnabledStatus}', '') <> 'FullyEnabled'
  );
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantSpiceVision FAIL: SQL error (pawn=$pawnID): $($r.error)" 'ERROR' }
        return @{ ok = $false; error = "grant spice vision: $($r.error)" }
    }
    $updated = (Get-DuneSqlAffected $r)
    if ($updated -gt 0) {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantSpiceVision OK: enabled (pawn=$pawnID, account=$AccountId)" }
        return @{ ok = $true; applied = $true; message = "Enabled Prescience / 3rd ability slot - takes effect on next login" }
    }
    # affected = 0: either already FullyEnabled, or the pawn has no
    # FSpiceAddictionComponent[1] object (a character that has never engaged the
    # spice/addiction system). Nothing to do; treat as success so a missing
    # component never fails the surrounding journey completion.
    if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) { Write-DuneLog "GrantSpiceVision: no change (pawn=$pawnID) - already enabled or no spice component" }
    return @{ ok = $true; applied = $false; message = "SpiceVision already enabled or not applicable" }
}

# ---------------------------------------------------------------------------
# Journey node -> awarded recipe map. Completing a journey node in-game grants a
# crafting recipe into the pawn's TechKnowledge, and that award (not a tag) is
# what unlocks the related ability slot / gear. This is the single source of
# truth so EVERY path that completes journey nodes (Apply Quick Preset, Unlock Main
# Quest, single Complete) grants the recipe via the shared
# Invoke-DunePlayerCompleteJourneyNode chokepoint. Mirrors the JourneySets.Fremkit.*
# tag map in dune-tags.json; recipe ItemKeys verified against live pawn data.
# ---------------------------------------------------------------------------
$script:DuneJourneyNodeRecipes = [ordered]@{
    'DA_MQ_FindTheFremen.FirstTest.FirstQuestion.CompleteFirstTest'      = 'RCP_LeakyStillsuit_Top_Recipe'
    'DA_MQ_FindTheFremen.SecondTest.SecondQuestion.CompleteSecondTest'   = 'RCP_ChoamStaticCompactorRecipe'
    'DA_MQ_FindTheFremen.FourthTest.FourthQuestion.CompleteFourthTest'   = 'RCP_Crysknife_Recipe'
    'DA_MQ_FindTheFremen.FifthTest.FifthQuestion.CompleteFifthTest'      = 'RCP_T4_Structure_Thumper1_Recipe'
    'DA_MQ_FindTheFremen.SeventhTest.SeventhQuestion.CompleteSeventhTest' = 'RCP_StilltentRecipe'
}

# Recipes awarded by a journey node and everything beneath it (subtree match),
# mirroring Get-DuneTagsForJourneyNodeSubtree. De-duplicated.
function Get-DuneRecipesForJourneyNodeSubtree {
    param([string]$NodeId)
    $out = New-Object System.Collections.Generic.List[string]
    $seen = @{}
    $prefix = $NodeId + '.'
    foreach ($node in $script:DuneJourneyNodeRecipes.Keys) {
        if ($node -eq $NodeId -or $node.StartsWith($prefix)) {
            $rcp = [string]$script:DuneJourneyNodeRecipes[$node]
            if ($rcp -and -not $seen.ContainsKey($rcp)) { $seen[$rcp] = $true; [void]$out.Add($rcp) }
        }
    }
    return @($out)
}

# ---------------------------------------------------------------------------
# Journey node -> reward-unblock tag. Some journey rewards (notably the Find the
# Fremen 3rd active-ability slot + prescience) are gated by a tag the game sets
# during a cutscene - Journey.RewardsUnblocked - NOT by journey-node completion.
# So completing the questline through the tool leaves those rewards stuck unless
# we also flip this tag. Single source of truth: any path that completes a node
# at or under one of these roots (Apply Quick Preset, Unlock Main Quest, single
# Complete) flips the tag via the shared Invoke-DunePlayerCompleteJourneyNode
# chokepoint. Add roots here as more cutscene-gated rewards are identified.
# ---------------------------------------------------------------------------
$script:DuneJourneyRewardUnblockRoots = @('DA_MQ_FindTheFremen')

# Returns the reward-unblock tags to apply when completing $NodeId, matched if the
# node is one of the roots, a descendant of a root, or an ancestor that contains a
# root (completing the whole questline). De-duplicated.
function Get-DuneRewardUnblockTagsForJourneyNode {
    param([string]$NodeId)
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($root in $script:DuneJourneyRewardUnblockRoots) {
        if ($NodeId -eq $root -or
            $NodeId.StartsWith($root + '.') -or
            $root.StartsWith($NodeId + '.')) {
            [void]$out.Add('Journey.RewardsUnblocked')
            break
        }
    }
    return @($out)
}

# True when completing $NodeId should also enable SpiceVision (Prescience / 3rd
# active-ability slot). Tied to the same Find the Fremen root(s) as the
# reward-unblock tag - it is the questline that contains the 4th Trial of Aql.
# Matches the root, a descendant, or an ancestor that contains a root (completing
# the whole questline).
function Test-DuneNodeTriggersSpiceVision {
    param([string]$NodeId)
    foreach ($root in $script:DuneJourneyRewardUnblockRoots) {
        if ($NodeId -eq $root -or
            $NodeId.StartsWith($root + '.') -or
            $root.StartsWith($NodeId + '.')) {
            return $true
        }
    }
    return $false
}

function Invoke-DunePlayerSetStarterClass {
    param([string]$Ip, [long]$AccountId, [string]$Job, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    if (-not $Job) { return @{ ok = $false; error = 'job is required.' } }
    $off = Test-DunePlayerOfflineByAccount -Ip $Ip -World $World -AccountId $AccountId
    if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to set starter class. $($off.reason)" } }
    _Load-DuneTagsData
    _Load-DuneProgressionNodesCatalog
    if (-not $script:DuneTagsData.jobSkillBlocks.ContainsKey($Job)) {
        return @{ ok = $false; error = "unknown job '$Job'." }
    }
    if (-not $script:DuneProgressionNodesCatalog.starterAbilityByJob.ContainsKey($Job)) {
        return @{ ok = $false; error = "no starter ability mapping for '$Job'." }
    }
    $newAbility = [string]$script:DuneProgressionNodesCatalog.starterAbilityByJob[$Job]

    $pawnID = Get-DunePlayerPawnFromAccount -Ip $Ip -World $World -AccountId $AccountId
    if ($pawnID -le 0) { return @{ ok = $false; error = "no pawn for account $AccountId." } }

    $oldSql = @"
SELECT CASE jsonb_typeof(fe.components->'FLevelComponent'->1->'StarterSkillTreeTag')
           WHEN 'object' THEN fe.components->'FLevelComponent'->1->'StarterSkillTreeTag'->>'TagName'
           WHEN 'string' THEN fe.components->'FLevelComponent'->1->>'StarterSkillTreeTag'
       END AS old_tag
FROM dune.fgl_entities fe
JOIN dune.actor_fgl_entities afe ON afe.entity_id = fe.entity_id
WHERE afe.actor_id = $pawnID::bigint AND afe.slot_name = 'DuneCharacter'
LIMIT 1;
"@
    $or = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $oldSql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if ($World -and -not $or.ok) { return @{ok=$false;error="read starter tag: $($or.error)"} }
    $oldTag = ''
    if ($or.ok) {
        $omaps = ConvertTo-DuneRowMaps -Result $or
        if ($omaps.Count -ge 1) { $oldTag = [string]$omaps[0]['old_tag'] }
    }

    $keysToRemove = @()
    if ($oldTag -and $oldTag.StartsWith('Skills.Key.') -and $oldTag.EndsWith('1')) {
        $oldJob = $oldTag.Substring(11)
        $oldJob = $oldJob.Substring(0, $oldJob.Length - 1)
        if ($oldJob -and $oldJob -ne $Job) {
            $keysToRemove += "(TagName=`"$oldTag`")"
            if ($script:DuneProgressionNodesCatalog.starterAbilityByJob.ContainsKey($oldJob)) {
                $oldAb = [string]$script:DuneProgressionNodesCatalog.starterAbilityByJob[$oldJob]
                $keysToRemove += "(TagName=`"$oldAb`")"
            }
        }
    }
    $removeArr = ConvertTo-DunePgTextArray $keysToRemove

    $newStarterTag = "Skills.Key.${Job}1"
    $newStarterKey = "(TagName=`"$newStarterTag`")"
    $newAbilityKey = "(TagName=`"$newAbility`")"
    $safeNewTag = ConvertTo-DuneSqlString $newStarterTag
    $safeNewKey = ConvertTo-DuneSqlString $newStarterKey
    $safeAbKey = ConvertTo-DuneSqlString $newAbilityKey

    $nextGenGuard = if ($World) {
        $safeOldTag = ConvertTo-DuneSqlString $oldTag
        @"
AND EXISTS (SELECT 1 FROM dune.player_state WHERE account_id=$AccountId::bigint AND player_pawn_id=$pawnID::bigint)
AND COALESCE(CASE jsonb_typeof(fe.components #> '{FLevelComponent,1,StarterSkillTreeTag}')
    WHEN 'object' THEN fe.components #>> '{FLevelComponent,1,StarterSkillTreeTag,TagName}'
    WHEN 'string' THEN fe.components #>> '{FLevelComponent,1,StarterSkillTreeTag}'
    END, '') = '$safeOldTag'
"@
    }
    $sql = @"
WITH updated AS (
UPDATE dune.fgl_entities fe
SET components = jsonb_set(
    jsonb_set(
        jsonb_set(
            jsonb_set(
                fe.components,
                ARRAY['FLevelComponent','1','ModuleData'],
                COALESCE(fe.components->'FLevelComponent'->1->'ModuleData', '{}'::jsonb) - $removeArr,
                true),
            ARRAY['FLevelComponent','1','StarterSkillTreeTag'],
            jsonb_build_object('TagName', '$safeNewTag'::text),
            true),
        ARRAY['FLevelComponent','1','ModuleData','$safeNewKey'],
        '{"SkillPointsSpent": 1}'::jsonb,
        true),
    ARRAY['FLevelComponent','1','ModuleData','$safeAbKey'],
    '{"SkillPointsSpent": 1}'::jsonb,
    true)
WHERE fe.entity_id = (
    SELECT entity_id FROM dune.actor_fgl_entities
    WHERE actor_id = $pawnID::bigint AND slot_name = 'DuneCharacter'
)
AND fe.components IS NOT NULL
AND jsonb_typeof(fe.components->'FLevelComponent'->1) = 'object'
$nextGenGuard
RETURNING 1
)
SELECT COUNT(*)::int AS updated FROM updated;
"@
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "set starter tag: $($r.error)" } }
    $updatedRows = ConvertTo-DuneRowMaps -Result $r
    if ($updatedRows.Count -ne 1 -or [int](ConvertTo-DuneInt $updatedRows[0]['updated']) -ne 1) {
        return @{ ok = $false; error = 'set starter tag found no writable FLevelComponent for the character.' }
    }

    $verifySql = @"
SELECT CASE jsonb_typeof(fe.components->'FLevelComponent'->1->'StarterSkillTreeTag')
           WHEN 'object' THEN fe.components->'FLevelComponent'->1->'StarterSkillTreeTag'->>'TagName'
           WHEN 'string' THEN fe.components->'FLevelComponent'->1->>'StarterSkillTreeTag'
       END AS starter_tag
FROM dune.fgl_entities fe
JOIN dune.actor_fgl_entities afe ON afe.entity_id = fe.entity_id
WHERE afe.actor_id = $pawnID::bigint AND afe.slot_name = 'DuneCharacter'
LIMIT 1;
"@
    $vr = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $verifySql -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $vr.ok) { return @{ ok = $false; error = "verify starter tag: $($vr.error)" } }
    $verifiedRows = ConvertTo-DuneRowMaps -Result $vr
    $persistedTag = if ($verifiedRows.Count -eq 1) { [string]$verifiedRows[0]['starter_tag'] } else { '' }
    if ($persistedTag -ne $newStarterTag) {
        return @{ ok = $false; error = "set starter tag verification failed: expected '$newStarterTag', found '$persistedTag'." }
    }
    $msg = "Starter class set to $Job ($newStarterTag + $newAbility active)"
    if ($keysToRemove.Count -gt 0) { $msg += ", cleared previous starter ($($keysToRemove.Count) module(s))" }
    return @{ ok = $true; message = $msg }
}

function Invoke-DunePlayerDeleteTutorials {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $sql = if ($World) {
        "SELECT dune.delete_all_tutorial_entries(player_controller_id) FROM dune.player_state WHERE account_id=$AccountId::bigint AND player_controller_id > 0;"
    } else {
        "SELECT dune.delete_all_tutorial_entries($AccountId::bigint);"
    }
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "delete_all_tutorial_entries: $($r.error)" } }
    if ($World -and $r.rowCount -ne 1) { return @{ok=$false;error='No matching character controller was found.'} }
    return @{ ok = $true; message = "Cleared tutorial flags for account $AccountId." }
}

function Invoke-DunePlayerWipeCodex {
    param([string]$Ip, [long]$AccountId, [string]$World)
    if ($AccountId -le 0) { return @{ ok = $false; error = 'account_id is required.' } }
    $sql = "SELECT dune.delete_mnemonic_recall_lesson_all($AccountId::bigint);"
    $r = Invoke-DuneProgressionQuery -Ip $Ip -World $World -AccountId $AccountId -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "delete_mnemonic_recall_lesson_all: $($r.error)" } }
    return @{ ok = $true; message = "Wiped codex / mnemonic recall for account $AccountId." }
}

# ---------------------------------------------------------------------------
# §10 — Storage owner debug (read-only)
# ---------------------------------------------------------------------------

function Get-DuneStorageOwnerDebug {
    param([string]$Ip, [long]$PlaceableId)
    if ($PlaceableId -le 0) { return @{ ok = $false; error = 'placeable_id is required.' } }

    $out = [ordered]@{ placeable_id = $PlaceableId }

    $sql1 = "SELECT owner_entity_id::text AS eid FROM dune.placeables WHERE id = $PlaceableId::bigint LIMIT 1;"
    $r1 = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql1 -ReadOnly $true -MaxRows 1 -TimeoutSec 10
    if (-not $r1.ok) { return @{ ok = $false; error = "placeables: $($r1.error)" } }
    $m1 = ConvertTo-DuneRowMaps -Result $r1
    if ($m1.Count -eq 0) { $out['placeable_found'] = $false; return @{ ok = $true; result = $out } }
    $out['placeable_found'] = $true
    $entityId = [int64](ConvertTo-DuneInt $m1[0]['eid'])
    $out['owner_entity_id'] = $entityId

    if ($entityId -gt 0) {
        $sql2 = "SELECT actor_id::text AS aid, slot_name AS slot FROM dune.actor_fgl_entities WHERE entity_id = $entityId::bigint LIMIT 1;"
        $r2 = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql2 -ReadOnly $true -MaxRows 1 -TimeoutSec 10
        if ($r2.ok) {
            $m2 = ConvertTo-DuneRowMaps -Result $r2
            if ($m2.Count -ge 1) {
                $aid = [int64](ConvertTo-DuneInt $m2[0]['aid'])
                $out['actor_id'] = $aid
                $out['slot_name'] = [string]$m2[0]['slot']

                if ($aid -gt 0) {
                    $sql3 = "SELECT COALESCE(owner_account_id,0)::text AS oacc, class::text AS cls FROM dune.actors WHERE id = $aid::bigint LIMIT 1;"
                    $r3 = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql3 -ReadOnly $true -MaxRows 1 -TimeoutSec 10
                    if ($r3.ok) {
                        $m3 = ConvertTo-DuneRowMaps -Result $r3
                        if ($m3.Count -ge 1) {
                            $out['actor_class'] = [string]$m3[0]['cls']
                            $out['owner_account_id'] = [int64](ConvertTo-DuneInt $m3[0]['oacc'])
                        }
                    }
                }
            }
        }
    }

    # fallback chain via permission_actor_rank if no owner_account_id resolved
    if (-not $out.Contains('owner_account_id') -or [int64]$out['owner_account_id'] -le 0) {
        $sql4 = @"
SELECT par.player_id::text AS pid FROM dune.permission_actor_rank par
WHERE par.actor_id = $PlaceableId::bigint
ORDER BY par.rank DESC NULLS LAST
LIMIT 1;
"@
        $r4 = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql4 -ReadOnly $true -MaxRows 1 -TimeoutSec 10
        if ($r4.ok) {
            $m4 = ConvertTo-DuneRowMaps -Result $r4
            if ($m4.Count -ge 1) {
                # $permPid, not $pid — $PID is a read-only automatic variable.
                $permPid = [int64](ConvertTo-DuneInt $m4[0]['pid'])
                $out['permission_player_id'] = $permPid
                if ($permPid -gt 0) {
                    $sql5 = "SELECT account_id::text AS aid FROM dune.player_state WHERE player_pawn_id = $permPid::bigint OR player_controller_id = $permPid::bigint LIMIT 1;"
                    $r5 = Invoke-DuneSqlQuery -Ip $Ip -Sql $sql5 -ReadOnly $true -MaxRows 1 -TimeoutSec 10
                    if ($r5.ok) {
                        $m5 = ConvertTo-DuneRowMaps -Result $r5
                        if ($m5.Count -ge 1) {
                            $out['fallback_owner_account_id'] = [int64](ConvertTo-DuneInt $m5[0]['aid'])
                        }
                    }
                }
            }
        }
    }

    return @{ ok = $true; result = $out }
}
