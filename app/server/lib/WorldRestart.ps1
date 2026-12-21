# Reversible same-battlegroup world restart.
#
# The operation preserves the BattleGroup custom resource and all config. It
# replaces only the PostgreSQL StatefulSet storage, after creating and verifying
# a Funcom logical backup. Any failure after storage removal triggers an
# automatic import of that exact backup.

$script:DuneWorldRestartConfirm = 'RESTART WORLD'
$script:DuneWorldRollbackConfirm = 'ROLL BACK WORLD'
$script:DuneWorldRestartResearchRollbackConfirm = 'ROLL BACK RESEARCH RECOVERY'
$script:DuneWorldRestartLockName = 'world-restart-admission'
$script:DuneWorldRestartMarkerPath = '/tmp/dst-world-restart-active'
$script:DuneWorldRestartRecoveryMarkerPath = '/var/lib/dune-server/dst-world-restart-recovery-required'
$script:DuneWorldRestartResearchBundleGroups = @{
    'RCP_T2_Vehicle(Ground)_SandBikeBodyHull_Recipe' = 'DA_GRP_SandbikePack'
    'RCP_T2_Vehicle(Ground)_SandBikeChassis_Recipe' = 'DA_GRP_SandbikePack'
    'RCP_T2_SandbikeEngine_Recipe' = 'DA_GRP_SandbikePack'
    'RCP_T2_Vehicle(Ground)_SandBikeTreads_Recipe' = 'DA_GRP_SandbikePack'
    'RCP_PowerUnitVeryLightRecipe' = 'DA_GRP_SandbikePack'
    'RCP_RepairToolRecipe' = 'DA_GRP_SandbikePack'
    'RCP_WeldingMaterialRecipe' = 'DA_GRP_SandbikePack'
    'RCP_T2_Vehicle(Ground)_SandBikeInventoryModule_Recipe' = 'DA_GRP_SandbikePack'
    'RCP_ScavengerRags_Boots_Recipe' = 'DA_GRP_ScavengerRagsArmor'
    'RCP_ScavengerRags_Bottom_Recipe' = 'DA_GRP_ScavengerRagsArmor'
    'RCP_ScavengerRags_Gloves_Recipe' = 'DA_GRP_ScavengerRagsArmor'
    'RCP_ScavengerRags_Helmet_Recipe' = 'DA_GRP_ScavengerRagsArmor'
    'RCP_ScavengerRags_Top_Recipe' = 'DA_GRP_ScavengerRagsArmor'
}

function Get-DuneWorldRestartStatePath {
    Join-Path $env:APPDATA 'DuneServer\world-restart-state.json'
}

function New-DuneWorldRestartIdleState {
    @{
        phase = 'idle'; running = $false; steps = @(); rollbackAvailable = $false
        recoveryRequired = $false
        updated = (Get-Date).ToUniversalTime().ToString('o')
    }
}

function Get-DuneWorldRestartProcessIdentity {
    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    return @{ pid = $process.Id; startedTicks = $process.StartTime.ToUniversalTime().Ticks }
}

function Read-DuneWorldRestartState {
    $path = Get-DuneWorldRestartStatePath
    if (-not (Test-Path -LiteralPath $path)) { return (New-DuneWorldRestartIdleState) }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return (New-DuneWorldRestartIdleState) }
        return ($raw | ConvertFrom-Json)
    } catch {
        return (New-DuneWorldRestartIdleState)
    }
}

function Save-DuneWorldRestartState {
    param([Parameter(Mandatory)]$State)
    $path = Get-DuneWorldRestartStatePath
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $State.updated = (Get-Date).ToUniversalTime().ToString('o')
    $json = $State | ConvertTo-Json -Depth 10
    $tmp = "$path.tmp"
    Set-Content -LiteralPath $tmp -Value $json -Encoding UTF8 -Force
    Move-Item -LiteralPath $tmp -Destination $path -Force
}

function Get-DuneWorldRestartStatus {
    $state = Read-DuneWorldRestartState
    try {
        if ([bool]$state.running) {
            $identity = Get-DuneWorldRestartProcessIdentity
            if ([int]$state.ownerPid -ne $identity.pid -or [long]$state.ownerStartedTicks -ne $identity.startedTicks) {
                $state.running = $false
                $state.phase = 'error'
                $state.error = 'The DST process that owned this World Restart is no longer running.'
                Save-DuneWorldRestartState -State $state
            }
        }
    } catch {}
    return $state
}

function Test-DuneWorldRestartMaintenanceActive {
    $state = Get-DuneWorldRestartStatus
    $recoveryRequired = $false
    if ($state.PSObject.Properties['recoveryRequired']) {
        $recoveryRequired = [bool]$state.recoveryRequired
    }
    return ([bool]$state.running -or $recoveryRequired)
}

function Get-DuneWorldRestartContext {
    $ctx = Get-DuneBackupContext
    if (-not $ctx.ok) { return $ctx }

    $bash = @'
set -e
NS=$(sudo kubectl get ns --no-headers -o custom-columns=N:.metadata.name | grep -E '^funcom-seabass-sh-' || true)
[ "$(printf '%s\n' "$NS" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one self-hosted battlegroup namespace."; exit 2; }
WORLD=${NS#funcom-seabass-}
DBDEP="$WORLD-db-dbdepl"
sudo kubectl get battlegroup "$WORLD" -n "$NS" >/dev/null
sudo kubectl get databasedeployment "$DBDEP" -n "$NS" >/dev/null
STS=$(sudo kubectl get sts -n "$NS" -o jsonpath='{range .items[?(@.metadata.ownerReferences[0].name=="'"$DBDEP"'")]}{.metadata.name}{"\n"}{end}')
[ "$(printf '%s\n' "$STS" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one database StatefulSet owned by $DBDEP."; exit 3; }
case "$STS" in "$WORLD-db-dbdepl-sts") ;; *) echo "__WR_ERROR:Unexpected database StatefulSet name: $STS"; exit 4;; esac
PVCS=$(sudo kubectl get sts "$STS" -n "$NS" -o jsonpath='{range .spec.template.spec.volumes[*]}{.persistentVolumeClaim.claimName}{"\n"}{end}' | sed '/^$/d')
[ "$(printf '%s\n' "$PVCS" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one database PVC mounted by $STS."; exit 5; }
PVC=$(printf '%s\n' "$PVCS" | head -1)
[ "$PVC" = "$WORLD-db-pvc" ] || { echo "__WR_ERROR:Unexpected database PVC name: $PVC"; exit 6; }
PHASE=$(sudo kubectl get pvc "$PVC" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
[ "$PHASE" = "Bound" ] || { echo "__WR_ERROR:Expected Bound database PVC $PVC; got ${PHASE:-missing}."; exit 7; }
PVCOWNER=$(sudo kubectl get pvc "$PVC" -n "$NS" -o jsonpath='{.metadata.ownerReferences[0].kind}|{.metadata.ownerReferences[0].name}' 2>/dev/null || true)
[ "$PVCOWNER" = "BattleGroup|$WORLD" ] || { echo "__WR_ERROR:Database PVC ownership did not match the current battlegroup."; exit 8; }
DBOP=$(sudo kubectl get deploy -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name --no-headers | awk 'tolower($2) ~ /database.*operator|operator.*database/ {print $1 "/" $2}')
[ "$(printf '%s\n' "$DBOP" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one database operator deployment."; exit 9; }
BGPHASE=$(sudo kubectl get battlegroup "$WORLD" -n "$NS" -o jsonpath='{.status.phase}')
DBPHASE=$(sudo kubectl get databasedeployment "$DBDEP" -n "$NS" -o jsonpath='{.status.phase}')
echo "__WR_CONTEXT:$NS|$WORLD|$DBDEP|$STS|$PVC|$DBOP|$BGPHASE|$DBPHASE"
'@
    $result = Invoke-DuneBackupShell -Ip $ctx.ip -Script $bash -TimeoutSec 40
    if ($result.rc -ne 0) {
        $message = if ($result.out -match '__WR_ERROR:([^\r\n]+)') { $Matches[1] } else { "World restart preflight failed (rc=$($result.rc))." }
        return @{ ok = $false; status = 409; message = $message }
    }
    $match = [regex]::Match([string]$result.out, '__WR_CONTEXT:([^|]+)\|([^|]+)\|([^|]+)\|([^|]+)\|([^|]+)\|([^|]+)\|([^|]*)\|([^\r\n]*)')
    if (-not $match.Success) {
        return @{ ok = $false; status = 502; message = 'Could not parse world restart preflight.' }
    }
    @{
        ok = $true; ip = $ctx.ip; namespace = $match.Groups[1].Value
        world = $match.Groups[2].Value; databaseDeployment = $match.Groups[3].Value
        statefulSet = $match.Groups[4].Value; pvcs = @($match.Groups[5].Value -split ',' | Where-Object { $_ })
        databaseOperator = $match.Groups[6].Value; battlegroupPhase = $match.Groups[7].Value
        databasePhase = $match.Groups[8].Value
    }
}

function Get-DuneWorldRollbackContext {
    $ctx = Get-DuneBackupContext
    if (-not $ctx.ok) { return $ctx }

    $bash = @'
set -e
NS=$(sudo kubectl get ns --no-headers -o custom-columns=N:.metadata.name | grep -E '^funcom-seabass-sh-' || true)
[ "$(printf '%s\n' "$NS" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one self-hosted battlegroup namespace."; exit 70; }
WORLD=${NS#funcom-seabass-}
sudo kubectl get battlegroup "$WORLD" -n "$NS" >/dev/null
DBOP=$(sudo kubectl get deploy -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name --no-headers | awk 'tolower($2) ~ /database.*operator|operator.*database/ {print $1 "/" $2}')
[ "$(printf '%s\n' "$DBOP" | sed '/^$/d' | wc -l)" -eq 1 ] || { echo "__WR_ERROR:Expected exactly one database operator deployment."; exit 71; }
BGPHASE=$(sudo kubectl get battlegroup "$WORLD" -n "$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
echo "__WR_ROLLBACK_CONTEXT:$NS|$WORLD|$DBOP|$BGPHASE"
'@
    $result = Invoke-DuneBackupShell -Ip $ctx.ip -Script $bash -TimeoutSec 40
    if ($result.rc -ne 0) {
        $match = [regex]::Match([string]$result.out, '__WR_ERROR:([^\r\n]+)')
        $message = if ($match.Success) { $match.Groups[1].Value } else { "World rollback preflight failed (rc=$($result.rc))." }
        return @{ ok=$false; status=409; message=$message }
    }
    $match = [regex]::Match([string]$result.out, '__WR_ROLLBACK_CONTEXT:([^|]+)\|([^|]+)\|([^|]+)\|([^\r\n]*)')
    if (-not $match.Success) {
        return @{ ok=$false; status=502; message='Could not parse world rollback preflight.' }
    }
    return @{
        ok=$true; ip=$ctx.ip; namespace=$match.Groups[1].Value
        world=$match.Groups[2].Value; databaseOperator=$match.Groups[3].Value.Trim()
        battlegroupPhase=$match.Groups[4].Value.Trim()
    }
}

function Set-DuneWorldRestartStep {
    param(
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][ValidateSet('pending','running','done','failed','warning')][string]$Status,
        [string]$Detail = ''
    )
    $step = $State.steps | Where-Object { $_.id -eq $Id } | Select-Object -First 1
    if ($step) { $step.status = $Status; $step.detail = $Detail }
    Save-DuneWorldRestartState -State $State
}

function Get-DuneWorldRestartOnlinePlayerCount {
    param([Parameter(Mandatory)][string]$Ip)
    $sql = @"
SELECT COUNT(*)::bigint AS online_count
FROM encrypted_player_state eps
WHERE eps.online_status::text <> 'Offline'
  AND (
    to_regclass('dune.active_server_ids') IS NULL
    OR (eps.server_id IS NOT NULL
        AND eps.server_id IN (SELECT * FROM dune.active_server_ids))
  );
"@
    $raw = Invoke-DuneSqlRaw -Ip $Ip -Sql $sql -Csv -TimeoutSec 60
    $rows = @($raw | ConvertFrom-Csv)
    $count = [long]0
    if ($rows.Count -ne 1 -or -not [long]::TryParse(([string]$rows[0].online_count).Trim(), [ref]$count)) {
        throw "Could not verify that all players are offline: $raw"
    }
    return $count
}

function ConvertTo-DuneWorldRestartSqlString {
    param([AllowEmptyString()][string]$Value)
    return ([string]$Value).Replace("'", "''")
}

function Assert-DuneWorldRestartCsvOutput {
    param(
        [AllowEmptyString()][string]$Output,
        [Parameter(Mandatory)][string]$ExpectedHeader,
        [Parameter(Mandatory)][string]$Operation
    )
    if (Test-DunePsqlError -Output $Output) {
        throw "$Operation failed: $(Get-DunePsqlErrorMessage -Output $Output)"
    }
    $firstLine = @(([string]$Output -split "\r?\n") | Where-Object { $_ -ne '' } | Select-Object -First 1)
    if ($firstLine.Count -ne 1 -or [string]$firstLine[0] -cne $ExpectedHeader) {
        throw "$Operation returned an unexpected result shape."
    }
}

function Invoke-DuneWorldResearchRead {
    param([string]$World, [string]$Ip, [string]$Sql, [string]$Header, [string]$Operation)
    if ($World) {
        $result = Invoke-DuneWorldListQuery -World $World -Sql $Sql -MaxRows 35000 -TimeoutSec 60
        if (-not $result.ok) { throw "$Operation failed. $($result.error)" }
        return @(ConvertTo-DuneRowMaps -Result $result)
    }
    $raw = Invoke-DuneSqlRaw -Ip $Ip -Sql $Sql -Csv -TimeoutSec 60
    Assert-DuneWorldRestartCsvOutput -Output $raw -ExpectedHeader $Header -Operation $Operation
    return @($raw | ConvertFrom-Csv)
}

function Invoke-DuneNextGenWorldRestart {
    param([string]$World, [ValidateSet('world-restart','world-rollback')][string]$Action, [string]$Confirmation)
    Assert-DuneActiveBackupLane -World $World
    $payload = @{confirm=$Confirmation}
    if ($Action -ceq 'world-restart') {
        $payload.researchSql = Get-DuneWorldRestartResearchSnapshot -QueryOnly
    }
    Invoke-WithDuneLock -Name "nextgen-world-restart-$World" -TimeoutSec 5 -Script {
        Invoke-DuneNextGenRequest -ExpectedWorld $World -Action $Action -Payload $payload
    }
}

function Get-DuneWorldRestartResearchSnapshot {
    param([string]$Ip, [switch]$QueryOnly)
    $sql = @'
WITH characters AS (
    SELECT ps.character_name, ps.account_id, ac.funcom_id, ps.player_pawn_id, a.properties
    FROM dune.player_state ps
    JOIN dune.actors a ON a.id = ps.player_pawn_id
    JOIN dune.accounts ac ON ac.id = ps.account_id
    WHERE COALESCE(ac.funcom_id, '') <> ''
),
purchased AS (
    SELECT c.character_name, c.account_id, c.funcom_id, c.properties,
           e->>'ItemKey' AS item_key,
           substring(e->>'ItemKey' FROM 5) AS base_recipe_id
    FROM characters c
    CROSS JOIN LATERAL jsonb_array_elements(
        COALESCE(c.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}', '[]'::jsonb)
    ) e
    WHERE left(e->>'ItemKey', 4) = 'RCP_'
      AND e->>'UnlockedState' = 'Purchased'
)
SELECT p.character_name,
       p.account_id::text AS account_id,
       p.funcom_id,
       p.item_key,
       p.base_recipe_id
FROM purchased p
WHERE EXISTS (
    SELECT 1
    FROM jsonb_array_elements(
        COALESCE(p.properties #> '{CraftingRecipesLibraryActorComponent,m_KnownItemRecipes}', '[]'::jsonb)
    ) known
    WHERE known->'BaseRecipeId'->>'Name' = p.base_recipe_id
)
ORDER BY p.character_name, p.item_key;
'@
    if ($QueryOnly) { return $sql }
    $rows = @(Invoke-DuneWorldResearchRead -Ip $Ip -Sql $sql -Header 'character_name,account_id,funcom_id,item_key,base_recipe_id' -Operation 'Pre-restart research integrity snapshot')
    ConvertTo-DuneWorldResearchSnapshot -Rows $rows
}

function ConvertTo-DuneWorldResearchSnapshot {
    param([object[]]$Rows)
    $characters = @()
    foreach ($group in @($rows | Group-Object { "$($_.funcom_id)`0$($_.character_name)" })) {
        $first = $group.Group | Select-Object -First 1
        $pairs = @($group.Group | ForEach-Object {
            $itemKey = [string]$_.item_key
            [pscustomobject]@{
                itemKey = $itemKey
                baseRecipeId = [string]$_.base_recipe_id
                groupKey = if ($script:DuneWorldRestartResearchBundleGroups.ContainsKey($itemKey)) {
                    [string]$script:DuneWorldRestartResearchBundleGroups[$itemKey]
                } else {
                    ''
                }
            }
        })
        $characters += [pscustomobject]@{
            characterName = [string]$first.character_name
            accountId = [long]$first.account_id
            funcomId = [string]$first.funcom_id
            pairs = $pairs
        }
    }
    return [pscustomobject]@{
        capturedAt = (Get-Date).ToUniversalTime().ToString('o')
        characters = @($characters)
        pairCount = @($rows).Count
    }
}

function Get-DuneWorldRestartResearchAudit {
    param([string]$World)
    $state = if ($World) {
        $guest = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action world-research-snapshot
        if ($guest.snapshot) {
            [pscustomobject]@{world=$World;researchSnapshot=(ConvertTo-DuneWorldResearchSnapshot -Rows @(ConvertTo-DuneRowMaps -Result $guest.snapshot))}
        }
    } else { Read-DuneWorldRestartState }
    $snapshotProperty = $state.PSObject.Properties['researchSnapshot']
    if (-not $snapshotProperty -or -not $state.researchSnapshot) {
        return [pscustomobject]@{
            available = $false
            message = 'No pre-restart research integrity snapshot is available for this World Restart.'
            capturedCharacters = 0
            rehydratedCharacters = 0
            pendingCharacters = @()
            mismatches = @()
        }
    }

    $ctx = if ($World) { @{ok=$true;world=$World} } else { Get-DuneWorldRestartContext }
    if (-not $ctx.ok) { throw $ctx.message }
    if ($state.world -and [string]$state.world -ne [string]$ctx.world) {
        throw 'Saved research integrity data belongs to a different battlegroup.'
    }

    $sql = @'
WITH characters AS (
    SELECT ps.character_name, ps.account_id, ac.funcom_id, ps.player_pawn_id, a.properties
    FROM dune.player_state ps
    JOIN dune.actors a ON a.id = ps.player_pawn_id
    JOIN dune.accounts ac ON ac.id = ps.account_id
    WHERE COALESCE(ac.funcom_id, '') <> ''
)
SELECT c.character_name,
       c.account_id::text AS account_id,
       c.funcom_id,
       '' AS item_key,
       '' AS unlocked_state,
       '' AS base_recipe_id,
       '' AS runtime_present
FROM characters c
UNION ALL
SELECT c.character_name,
       c.account_id::text AS account_id,
       c.funcom_id,
       e->>'ItemKey' AS item_key,
       COALESCE(e->>'UnlockedState', '') AS unlocked_state,
       substring(e->>'ItemKey' FROM 5) AS base_recipe_id,
       CASE WHEN EXISTS (
           SELECT 1
           FROM jsonb_array_elements(
               COALESCE(c.properties #> '{CraftingRecipesLibraryActorComponent,m_KnownItemRecipes}', '[]'::jsonb)
           ) known
           WHERE known->'BaseRecipeId'->>'Name' = substring(e->>'ItemKey' FROM 5)
       ) THEN 'true' ELSE 'false' END AS runtime_present
FROM characters c
CROSS JOIN LATERAL jsonb_array_elements(
    COALESCE(c.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}', '[]'::jsonb)
) e
WHERE left(e->>'ItemKey', 4) = 'RCP_'
ORDER BY character_name, item_key;
'@
    $rows = @(Invoke-DuneWorldResearchRead -World $World -Ip $ctx.ip -Sql $sql -Header 'character_name,account_id,funcom_id,item_key,unlocked_state,base_recipe_id,runtime_present' -Operation 'Post-restart research integrity audit')
    $currentCharacters = @($rows | Where-Object { -not $_.item_key } | ForEach-Object {
        [pscustomobject]@{
            characterName = [string]$_.character_name
            accountId = [long]$_.account_id
            funcomId = [string]$_.funcom_id
        }
    })
    $mismatches = @()
    $pending = @()
    $rehydratedCount = 0

    foreach ($captured in @($state.researchSnapshot.characters)) {
        $current = $currentCharacters | Where-Object {
            [string]$_.funcomId -ceq [string]$captured.funcomId -and
            [string]$_.characterName -ceq [string]$captured.characterName
        } | Select-Object -First 1
        if (-not $current) {
            $pending += [string]$captured.characterName
            continue
        }
        $rehydratedCount++
        $currentRows = @($rows | Where-Object {
            $_.item_key -and
            [string]$_.funcom_id -ceq [string]$current.funcomId -and
            [string]$_.character_name -ceq [string]$current.characterName
        })
        foreach ($pair in @($captured.pairs)) {
            $row = $currentRows | Where-Object { [string]$_.item_key -ceq [string]$pair.itemKey } | Select-Object -First 1
            if ($row -and [string]$row.unlocked_state -ceq 'Purchased' -and [string]$row.runtime_present -ceq 'false') {
                $mismatches += [pscustomobject]@{
                    characterName = [string]$current.characterName
                    accountId = [long]$current.accountId
                    funcomId = [string]$current.funcomId
                    itemKey = [string]$pair.itemKey
                    baseRecipeId = [string]$pair.baseRecipeId
                    groupKey = [string]$pair.groupKey
                }
            }
        }
    }

    return [pscustomobject]@{
        available = $true
        message = if ($mismatches.Count -gt 0) {
            "$($mismatches.Count) purchased research item(s) are missing their pre-restart runtime recipe."
        } elseif ($pending.Count -gt 0) {
            'No mismatches found among characters that have reconnected; some pre-restart characters have not returned yet.'
        } else {
            'All rehydrated characters match their captured pre-restart research/runtime pairs.'
        }
        capturedCharacters = @($state.researchSnapshot.characters).Count
        rehydratedCharacters = $rehydratedCount
        pendingCharacters = @($pending)
        mismatches = @($mismatches)
    }
}

function Invoke-DuneNextGenWorldResearchRecovery {
    param([string]$World, [string]$CharacterName, [string]$FuncomId, [string[]]$ItemKeys)
    Assert-DuneActiveBackupLane -World $World
    Invoke-WithDuneLock -Name "nextgen-world-restart-$World" -TimeoutSec 5 -Script {
        $audit = Get-DuneWorldRestartResearchAudit -World $World
        if (-not $audit.available) { throw $audit.message }
        $keys = @($ItemKeys | Where-Object { $_ } | Select-Object -Unique)
        $matches = @($audit.mismatches | Where-Object {
            $_.funcomId -ceq $FuncomId -and $_.characterName -ceq $CharacterName -and $keys -ccontains $_.itemKey
        })
        $accounts = @($matches | Select-Object -ExpandProperty accountId -Unique)
        if (-not $keys.Count -or $matches.Count -ne $keys.Count -or $accounts.Count -ne 1 -or $accounts[0] -le 0) {
            throw 'The selected research entries changed. Refresh the research audit.'
        }
        $payload = @{
            confirm='RESET RESEARCH';accountId=[long]$accounts[0];name=$CharacterName;funcomId=$FuncomId
            recipes=$keys;groups=@($matches | Where-Object groupKey | Select-Object -ExpandProperty groupKey -Unique)
        }
        Invoke-DuneNextGenRequest -ExpectedWorld $World -Action world-research-recover -Payload $payload
    }
}

function Invoke-DuneWorldRestartResearchRecovery {
    param(
        [Parameter(Mandatory)][string]$CharacterName,
        [Parameter(Mandatory)][string]$FuncomId,
        [Parameter(Mandatory)][string[]]$ItemKeys
    )
    $requested = @($ItemKeys | Where-Object { $_ } | Select-Object -Unique)
    if ($requested.Count -eq 0) { throw 'At least one research item is required.' }
    if (Test-DuneWorldRestartMaintenanceActive) {
        throw 'Another World Restart maintenance or recovery operation is already active.'
    }

    $audit = Get-DuneWorldRestartResearchAudit
    if (-not $audit.available) { throw $audit.message }
    $allowed = @($audit.mismatches | Where-Object {
        [string]$_.funcomId -ceq $FuncomId -and
        [string]$_.characterName -ceq $CharacterName
    })
    $allowedKeys = @($allowed | ForEach-Object { [string]$_.itemKey })
    foreach ($itemKey in $requested) {
        if ($allowedKeys -cnotcontains $itemKey) {
            throw "Research item '$itemKey' is not a current captured World Restart mismatch for $CharacterName."
        }
    }
    $groupKeys = @($allowed | Where-Object {
        $requested -ccontains [string]$_.itemKey -and [string]$_.groupKey
    } | ForEach-Object { [string]$_.groupKey } | Select-Object -Unique)
    $mutationKeys = @($requested + $groupKeys | Select-Object -Unique)

    $ctx = Get-DuneWorldRestartContext
    if (-not $ctx.ok) { throw $ctx.message }
    $safeName = ConvertTo-DuneWorldRestartSqlString $CharacterName
    $safeFuncomId = ConvertTo-DuneWorldRestartSqlString $FuncomId
    $playerSql = @"
SELECT ps.player_pawn_id::text AS pawn_id
FROM dune.player_state ps
JOIN dune.accounts ac ON ac.id = ps.account_id
WHERE ac.funcom_id = '$safeFuncomId'
  AND ps.character_name = '$safeName'
LIMIT 1;
"@
    $playerRaw = Invoke-DuneSqlRaw -Ip $ctx.ip -Sql $playerSql -Csv -TimeoutSec 30
    Assert-DuneWorldRestartCsvOutput -Output $playerRaw `
        -ExpectedHeader 'pawn_id' `
        -Operation 'Research recovery player lookup'
    $playerRows = @($playerRaw | ConvertFrom-Csv)
    if ($playerRows.Count -ne 1) { throw "Could not resolve character '$CharacterName'." }
    $pawnId = [long]$playerRows[0].pawn_id
    $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
    if ($onlineCount -ne 0) {
        throw "$onlineCount player(s) are still online. Have everyone log out before research recovery."
    }

    $guard = Invoke-DuneBackupShell -Ip $ctx.ip -Script "mkdir -p /var/lib/dune-server; touch $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
    if ($guard.rc -ne 0) {
        throw 'Could not establish the research recovery maintenance guard.'
    }
    $guardSet = $true
    $mutationStarted = $false
    $safeToReleaseMaintenance = $false
    $priorPhase = ''

    try {
    $activeState = Read-DuneWorldRestartState
    $priorPhase = [string]$activeState.phase
    $activeState | Add-Member -NotePropertyName phase -NotePropertyValue 'research-recovery-backup' -Force
    $activeState | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $true -Force
    $activeState | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $false -Force
    $activeState | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $true -Force
    Save-DuneWorldRestartState -State $activeState

    $backupStem = 'dst-world-restart-research-recovery-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
    $backupScript = @"
set -e
/home/dune/.dune/bin/battlegroup backup '$backupStem'
FILE=`$(find '$script:DuneBackupDumpDir/$($ctx.world)' -maxdepth 1 -type f \( -name '$backupStem' -o -name '$backupStem.backup' \) -size +1024c | head -1)
[ -n "`$FILE" ] || { echo '__WR_ERROR:Research recovery backup was not created or is too small.'; exit 80; }
echo "__WR_RESEARCH_BACKUP:`$FILE|`$(wc -c < "`$FILE")"
"@
    $backup = Invoke-DuneBackupShell -Ip $ctx.ip -Script $backupScript -TimeoutSec 900
    $backupMatch = [regex]::Match([string]$backup.out, '__WR_RESEARCH_BACKUP:([^|]+)\|(\d+)')
    if ($backup.rc -ne 0 -or -not $backupMatch.Success) {
        throw "Research recovery backup verification failed. $($backup.out.Trim())"
    }

    $state = Read-DuneWorldRestartState
    $state | Add-Member -NotePropertyName researchRecoveryBackupPath -NotePropertyValue $backupMatch.Groups[1].Value -Force
    $state | Add-Member -NotePropertyName researchRecoveryBackupSizeBytes -NotePropertyValue ([long]$backupMatch.Groups[2].Value) -Force
    $state | Add-Member -NotePropertyName researchRecoveryCharacter -NotePropertyValue $CharacterName -Force
    $state | Add-Member -NotePropertyName researchRecoveryItems -NotePropertyValue @($mutationKeys) -Force
    $state | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $true -Force
    $state | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $true -Force
    $state | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $true -Force
    Save-DuneWorldRestartState -State $state

    $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
    if ($onlineCount -ne 0) {
        throw "$onlineCount player(s) reconnected during the recovery backup. No research data was changed."
    }

    $sqlKeys = @($mutationKeys | ForEach-Object { "'" + (ConvertTo-DuneWorldRestartSqlString $_) + "'" }) -join ','
    $baseRecipeIds = @($allowed | Where-Object { $requested -ccontains [string]$_.itemKey } | ForEach-Object {
        "'" + (ConvertTo-DuneWorldRestartSqlString ([string]$_.baseRecipeId)) + "'"
    }) -join ','
    $itemCount = $mutationKeys.Count
    $mutationSql = @"
BEGIN;
DO `$research`$ BEGIN
  IF EXISTS (
      SELECT 1
      FROM dune.player_state ps
      JOIN dune.accounts ac ON ac.id = ps.account_id
      WHERE ac.funcom_id = '$safeFuncomId'
        AND ps.character_name = '$safeName'
        AND ps.online_status::text <> 'Offline'
        AND (
          to_regclass('dune.active_server_ids') IS NULL
          OR (ps.server_id IS NOT NULL
              AND ps.server_id IN (SELECT * FROM dune.active_server_ids))
        )
  ) THEN
    RAISE EXCEPTION 'Player reconnected before research recovery.';
  END IF;
  IF (
      SELECT COUNT(*)
      FROM dune.actors a
      CROSS JOIN LATERAL jsonb_array_elements(
          a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}'
      ) e
      WHERE a.id = $pawnId::bigint
        AND e->>'ItemKey' IN ($sqlKeys)
        AND e->>'UnlockedState' = 'Purchased'
  ) <> $itemCount THEN
    RAISE EXCEPTION 'Research mismatch state changed before recovery.';
  END IF;
  IF EXISTS (
      SELECT 1
      FROM dune.actors a
      CROSS JOIN LATERAL jsonb_array_elements(
          COALESCE(a.properties #> '{CraftingRecipesLibraryActorComponent,m_KnownItemRecipes}', '[]'::jsonb)
      ) known
      WHERE a.id = $pawnId::bigint
        AND known->'BaseRecipeId'->>'Name' IN ($baseRecipeIds)
  ) THEN
    RAISE EXCEPTION 'A runtime recipe returned before recovery.';
  END IF;
END `$research`$;
WITH rewritten AS (
  SELECT jsonb_agg(
      CASE WHEN e->>'ItemKey' IN ($sqlKeys)
           THEN jsonb_set(e, '{UnlockedState}', '"NotPurchased"'::jsonb, true)
           ELSE e END
      ORDER BY ord
  ) AS data
  FROM dune.actors a
  CROSS JOIN LATERAL jsonb_array_elements(
      a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}'
  ) WITH ORDINALITY t(e, ord)
  WHERE a.id = $pawnId::bigint
)
UPDATE dune.actors a
SET properties = jsonb_set(
    a.properties,
    '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}',
    rewritten.data,
    true
)
FROM rewritten
WHERE a.id = $pawnId::bigint;
COMMIT;
"@
    $verifySql = @"
SELECT e->>'ItemKey' AS item_key, e->>'UnlockedState' AS unlocked_state
FROM dune.actors a
CROSS JOIN LATERAL jsonb_array_elements(
    a.properties #> '{TechKnowledgePlayerComponent,m_TechKnowledge,m_TechKnowledgeData}'
) e
WHERE a.id = $pawnId::bigint
  AND e->>'ItemKey' IN ($sqlKeys)
ORDER BY item_key;
"@
    $stopped = $false
    try {
        $stop = Invoke-DuneBackupShell -Ip $ctx.ip -Script '/home/dune/.dune/bin/battlegroup stop' -TimeoutSec 600
        if ($stop.rc -ne 0) { throw "Battlegroup stop failed before research recovery: $($stop.out.Trim())" }
        $stopped = $true

        $mutationState = Read-DuneWorldRestartState
        $mutationState | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $true -Force
        $mutationState | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $true -Force
        $mutationState | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $true -Force
        Save-DuneWorldRestartState -State $mutationState
        $mutationStarted = $true
        $mutationRaw = Invoke-DuneSqlRaw -Ip $ctx.ip -Sql $mutationSql -TimeoutSec 60
        if (Test-DunePsqlError -Output $mutationRaw) {
            throw "Research recovery SQL failed: $(Get-DunePsqlErrorMessage -Output $mutationRaw)"
        }
        $verifyRaw = Invoke-DuneSqlRaw -Ip $ctx.ip -Sql $verifySql -Csv -TimeoutSec 30
        Assert-DuneWorldRestartCsvOutput -Output $verifyRaw `
            -ExpectedHeader 'item_key,unlocked_state' `
            -Operation 'Research recovery verification'
        $verifyRows = @($verifyRaw | ConvertFrom-Csv)
        if ($verifyRows.Count -ne $itemCount -or @($verifyRows | Where-Object { $_.unlocked_state -cne 'NotPurchased' }).Count -ne 0) {
            throw 'Research recovery write did not verify exactly. Restore the recorded recovery backup before continuing.'
        }
    } finally {
        if ($stopped) {
            $startScript = @"
set -e
/home/dune/.dune/bin/battlegroup start
for i in `$(seq 1 120); do
  PHASE=`$(sudo kubectl get battlegroup '$($ctx.world)' -n '$($ctx.namespace)' -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "`$PHASE" = 'Healthy' ] && { echo '__WR_RESEARCH_HEALTH:Healthy'; exit 0; }
  sleep 5
done
exit 81
"@
            $start = Invoke-DuneBackupShell -Ip $ctx.ip -Script $startScript -TimeoutSec 900
            if ($start.rc -ne 0 -or [string]$start.out -notmatch '__WR_RESEARCH_HEALTH:Healthy') {
                throw 'Battlegroup did not return to Healthy after research recovery. The verified recovery backup is recorded.'
            }
        }
    }
    $safeToReleaseMaintenance = $true

    return [pscustomobject]@{
        ok = $true
        characterName = $CharacterName
        funcomId = $FuncomId
        itemKeys = @($mutationKeys)
        backupPath = $backupMatch.Groups[1].Value
        backupSizeBytes = [long]$backupMatch.Groups[2].Value
        message = "Reset $itemCount purchased research item(s), including captured parent bundles, for $CharacterName. Repurchase the bundle(s) normally in game to rebuild runtime recipes."
    }
    } finally {
        if ($guardSet -and ($safeToReleaseMaintenance -or -not $mutationStarted)) {
            $clear = Invoke-DuneBackupShell -Ip $ctx.ip -Script "rm -f $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
            if ($clear.rc -ne 0) {
                $cleanupFailure = Read-DuneWorldRestartState
                $cleanupFailure | Add-Member -NotePropertyName phase -NotePropertyValue 'error' -Force
                $cleanupFailure | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $true -Force
                $cleanupFailure | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $false -Force
                $cleanupFailure | Add-Member -NotePropertyName error -NotePropertyValue 'Research recovery finished safely, but its maintenance guard could not be cleared.' -Force
                Save-DuneWorldRestartState -State $cleanupFailure
                throw 'Research recovery finished safely, but its maintenance guard could not be cleared.'
            }
            $clearState = Read-DuneWorldRestartState
            $clearState | Add-Member -NotePropertyName phase -NotePropertyValue $(if ($safeToReleaseMaintenance) { 'done' } elseif ($priorPhase) { $priorPhase } else { 'done' }) -Force
            $clearState | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $false -Force
            $clearState | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $false -Force
            $clearState | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $false -Force
            Save-DuneWorldRestartState -State $clearState
        } elseif ($guardSet) {
            $failedState = Read-DuneWorldRestartState
            $failedState | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $true -Force
            $failedState | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $false -Force
            $failedState | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $true -Force
            Save-DuneWorldRestartState -State $failedState
        }
    }
}

function Invoke-DuneWorldRestartResearchRollback {
    $state = Read-DuneWorldRestartState
    if (-not $state.PSObject.Properties['researchRecoveryRequired'] -or -not [bool]$state.researchRecoveryRequired) {
        throw 'No unresolved research recovery rollback is required.'
    }
    if (-not $state.researchRecoveryBackupPath) {
        throw 'The research recovery backup path is missing.'
    }
    $ctx = Get-DuneWorldRollbackContext
    if (-not $ctx.ok) { throw $ctx.message }
    if ([string]$state.world -ne [string]$ctx.world) {
        throw "The recorded research recovery belongs to world '$($state.world)', not current world '$($ctx.world)'."
    }
    $onlineCount = 0
    try {
        $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
    } catch {
        if ([string]$ctx.battlegroupPhase -ne 'Stopped') {
            throw 'Could not verify players are offline because the database is unavailable and the battlegroup is not stopped.'
        }
    }
    if ($onlineCount -ne 0) {
        throw "$onlineCount player(s) are still online. Have everyone log out before rolling back research recovery."
    }

    $guard = Invoke-DuneBackupShell -Ip $ctx.ip -Script "mkdir -p /var/lib/dune-server; touch $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
    if ($guard.rc -ne 0) { throw 'Could not establish the research rollback recovery guard.' }
    Invoke-DuneWorldRestartRollbackInternal -Ip $ctx.ip -BackupPath ([string]$state.researchRecoveryBackupPath) -ExpectedWorld $ctx.world

    $clear = Invoke-DuneBackupShell -Ip $ctx.ip -Script "rm -f $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
    if ($clear.rc -ne 0) {
        throw 'Research recovery backup was restored, but its maintenance guard could not be cleared.'
    }
    $state | Add-Member -NotePropertyName researchRecoveryRequired -NotePropertyValue $false -Force
    $state | Add-Member -NotePropertyName researchRecoveryRunning -NotePropertyValue $false -Force
    $state | Add-Member -NotePropertyName recoveryRequired -NotePropertyValue $false -Force
    Save-DuneWorldRestartState -State $state
    return [pscustomobject]@{
        ok = $true
        backupPath = [string]$state.researchRecoveryBackupPath
        message = 'Restored the verified research recovery backup and returned the battlegroup to Healthy.'
    }
}

function Invoke-DuneWorldRestartRollbackInternal {
    param(
        [Parameter(Mandatory)][string]$Ip,
        [Parameter(Mandatory)][string]$BackupPath,
        [string]$ExpectedWorld = ''
    )
    $backupName = $BackupPath.Substring($BackupPath.LastIndexOf('/') + 1)
    if ($backupName -notmatch '^[A-Za-z0-9._-]+$') { throw 'Saved rollback backup name is invalid.' }
    if ($ExpectedWorld -notmatch '^sh-[A-Za-z0-9-]+$') { throw 'Saved rollback world identity is invalid.' }
    if ($ExpectedWorld -and $BackupPath -notlike "$script:DuneBackupDumpDir/$ExpectedWorld/*") {
        throw "Rollback backup does not belong to the current world '$ExpectedWorld'."
    }
    $bash = @"
set -e
mkdir -p /var/lib/dune-server
touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath
/home/dune/.dune/bin/battlegroup stop
[ -s '$script:DuneBackupDumpDir/$ExpectedWorld/$backupName' ] || { echo '__WR_ERROR:Recorded rollback backup is missing or empty.'; exit 59; }
DBOP=`$(sudo kubectl get deploy -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name --no-headers | awk 'tolower(`$2) ~ /database.*operator|operator.*database/ {print `$1 "/" `$2}')
[ "`$(printf '%s\n' "`$DBOP" | sed '/^`$/d' | wc -l)" -eq 1 ] || { echo '__WR_ERROR:Could not identify the database operator before rollback.'; exit 60; }
OPNS=`${DBOP%/*}
OPNAME=`${DBOP#*/}
WEBHOOK=`$(sudo kubectl get svc -n "`$OPNS" -o custom-columns=NAME:.metadata.name --no-headers | awk 'tolower(`$1) ~ /database.*webhook/ {print `$1}')
[ "`$(printf '%s\n' "`$WEBHOOK" | sed '/^`$/d' | wc -l)" -eq 1 ] || { echo '__WR_ERROR:Could not identify the database webhook before rollback.'; exit 61; }
REPLICAS=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.spec.replicas}' 2>/dev/null || true)
if [ "`${REPLICAS:-0}" -lt 1 ]; then
  sudo kubectl scale deploy "`$OPNAME" -n "`$OPNS" --replicas=1 >/dev/null
fi
for i in `$(seq 1 120); do
  AVAILABLE=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)
  ENDPOINTS=`$(sudo kubectl get endpoints "`$WEBHOOK" -n "`$OPNS" -o jsonpath='{range .subsets[*].addresses[*]}{.ip}{"\n"}{end}' 2>/dev/null | sed '/^`$/d' | wc -l)
  [ "`${AVAILABLE:-0}" -ge 1 ] && [ "`${ENDPOINTS:-0}" -ge 1 ] && break
  sleep 2
done
[ "`${AVAILABLE:-0}" -ge 1 ] && [ "`${ENDPOINTS:-0}" -ge 1 ] || { echo '__WR_ERROR:Database operator webhook did not become ready for rollback.'; exit 62; }
printf 'yes\n' | /home/dune/.dune/bin/battlegroup import '$backupName'
/home/dune/.dune/bin/battlegroup start
NS='funcom-seabass-$ExpectedWorld'
for i in `$(seq 1 120); do
  PHASE=`$(sudo kubectl get battlegroup '$ExpectedWorld' -n "`$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "`$PHASE" = 'Healthy' ] && { echo '__WR_ROLLBACK_HEALTH:Healthy'; exit 0; }
  touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath
  sleep 5
done
echo '__WR_ERROR:Battlegroup did not become Healthy after rollback.'
exit 63
"@
    $result = Invoke-DuneBackupShell -Ip $Ip -Script $bash -TimeoutSec 1800
    if ($result.rc -ne 0 -or [string]$result.out -notmatch '__WR_ROLLBACK_HEALTH:Healthy') {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
            Write-DuneLog "World Restart rollback import failed (rc=$($result.rc)): $($result.out.Trim())" 'ERROR'
        }
        throw "World rollback failed health verification (rc=$($result.rc))."
    }
}

function Invoke-DuneWorldRestart {
    $identity = Get-DuneWorldRestartProcessIdentity
    $steps = @(
        [pscustomobject]@{ id='preflight'; label='Validate resources and players offline'; status='running'; detail='' }
        [pscustomobject]@{ id='research'; label='Capture research/runtime integrity'; status='pending'; detail='' }
        [pscustomobject]@{ id='backup'; label='Create and verify rollback backup'; status='pending'; detail='' }
        [pscustomobject]@{ id='stop'; label='Stop battlegroup'; status='pending'; detail='' }
        [pscustomobject]@{ id='reset'; label='Regenerate database storage'; status='pending'; detail='' }
        [pscustomobject]@{ id='database'; label='Wait for fresh database'; status='pending'; detail='' }
        [pscustomobject]@{ id='start'; label='Start same battlegroup'; status='pending'; detail='' }
        [pscustomobject]@{ id='verify'; label='Verify empty world and health'; status='pending'; detail='' }
    )
    $state = @{
        phase='running'; running=$true; operation='restart'; steps=$steps
        rollbackAvailable=$false; started=(Get-Date).ToUniversalTime().ToString('o')
        finished=$null; error=''; automaticRollback=$false
        recoveryRequired=$false
        ownerPid=$identity.pid; ownerStartedTicks=$identity.startedTicks
    }
    Save-DuneWorldRestartState -State $state

    $wiped = $false
    $maintenanceMarkerSet = $false
    $safeToReleaseMaintenance = $false
    $ctx = $null
    try {
        $ctx = Get-DuneWorldRestartContext
        if (-not $ctx.ok) { throw $ctx.message }
        $state.namespace = $ctx.namespace
        $state.world = $ctx.world
        $marker = Invoke-DuneBackupShell -Ip $ctx.ip -Script "mkdir -p /var/lib/dune-server; touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath" -TimeoutSec 30
        if ($marker.rc -ne 0) { throw 'Could not establish the World Restart maintenance guard.' }
        $maintenanceMarkerSet = $true
        $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
        if ($onlineCount -ne 0) {
            throw "$onlineCount player(s) are still online. Have everyone return from Deep Desert, log out, and retry."
        }
        Set-DuneWorldRestartStep -State $state -Id 'preflight' -Status done -Detail "World $($ctx.world); database resources matched and all players are offline."

        Set-DuneWorldRestartStep -State $state -Id 'research' -Status running -Detail 'Capturing purchased research items that have working runtime recipes.'
        $state.researchSnapshot = Get-DuneWorldRestartResearchSnapshot -Ip $ctx.ip
        Set-DuneWorldRestartStep -State $state -Id 'research' -Status done -Detail "Captured $($state.researchSnapshot.pairCount) working research/runtime pair(s) across $(@($state.researchSnapshot.characters).Count) character(s)."

        Set-DuneWorldRestartStep -State $state -Id 'backup' -Status running -Detail 'Running Funcom logical backup.'
        $backupStem = 'dst-pre-world-restart-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
        $backupScript = @"
set -e
touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath
/home/dune/.dune/bin/battlegroup backup '$backupStem'
FILE=`$(find '$script:DuneBackupDumpDir/$($ctx.world)' -maxdepth 1 -type f \( -name '$backupStem' -o -name '$backupStem.backup' \) -size +1024c | head -1)
[ -n "`$FILE" ] || { echo '__WR_ERROR:Backup file was not created or is too small.'; exit 20; }
sudo kubectl get battlegroup,databasedeployment,sts,pvc -n '$($ctx.namespace)' -o yaml > "`$FILE.world-restart-resources.yaml"
[ -s "`$FILE.world-restart-resources.yaml" ] || { echo '__WR_ERROR:Resource metadata snapshot was not created.'; exit 21; }
echo "__WR_BACKUP:`$FILE|`$(wc -c < "`$FILE")"
"@
        $backup = Invoke-DuneBackupShell -Ip $ctx.ip -Script $backupScript -TimeoutSec 900
        $backupMatch = [regex]::Match([string]$backup.out, '__WR_BACKUP:([^|]+)\|(\d+)')
        if ($backup.rc -ne 0 -or -not $backupMatch.Success) {
            throw "Rollback backup verification failed. $($backup.out.Trim())"
        }
        $state.backupPath = $backupMatch.Groups[1].Value
        $state.backupName = $state.backupPath.Substring($state.backupPath.LastIndexOf('/') + 1)
        $state.backupSizeBytes = [long]$backupMatch.Groups[2].Value
        $state.rollbackAvailable = $true
        Set-DuneWorldRestartStep -State $state -Id 'backup' -Status done -Detail "Verified rollback backup $($state.backupPath) ($($state.backupSizeBytes) bytes)."

        Set-DuneWorldRestartStep -State $state -Id 'stop' -Status running -Detail 'Confirming players remained offline before storage replacement.'
        $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
        if ($onlineCount -ne 0) {
            throw "$onlineCount player(s) reconnected during backup. Have everyone log out and retry."
        }
        Set-DuneWorldRestartStep -State $state -Id 'stop' -Status running -Detail 'Stopping gameplay workloads before storage replacement.'
        $stop = Invoke-DuneBackupShell -Ip $ctx.ip -Script "touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath; /home/dune/.dune/bin/battlegroup stop" -TimeoutSec 600
        if ($stop.rc -ne 0) { throw "Battlegroup stop failed: $($stop.out.Trim())" }
        Set-DuneWorldRestartStep -State $state -Id 'stop' -Status done -Detail 'Battlegroup stopped.'

        Set-DuneWorldRestartStep -State $state -Id 'reset' -Status running -Detail 'Pausing database operator and replacing only database PVC storage.'
        $pvcArgs = ($ctx.pvcs | ForEach-Object { "'$_'" }) -join ' '
        $resetScript = @"
set -e
touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath
NS='$($ctx.namespace)'
STS='$($ctx.statefulSet)'
DBOP='$($ctx.databaseOperator)'
OPNS=`${DBOP%/*}
OPNAME=`${DBOP#*/}
OLDUID=`$(sudo kubectl get sts "`$STS" -n "`$NS" -o jsonpath='{.metadata.uid}')
REPLICAS=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.spec.replicas}')
[ "`$REPLICAS" -ge 1 ] || { echo '__WR_ERROR:Database operator is not running.'; exit 30; }
restore_operator() { sudo kubectl scale deploy "`$OPNAME" -n "`$OPNS" --replicas="`$REPLICAS"; }
trap 'restore_operator >/dev/null 2>&1 || true' EXIT
sudo kubectl scale deploy "`$OPNAME" -n "`$OPNS" --replicas=0 >/dev/null
for i in `$(seq 1 60); do
  AVAILABLE=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)
  [ "`${AVAILABLE:-0}" -eq 0 ] && break
  sleep 2
done
AVAILABLE=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.status.availableReplicas}' 2>/dev/null || true)
[ "`${AVAILABLE:-0}" -eq 0 ] || { echo '__WR_ERROR:Database operator did not stop.'; exit 31; }
mkdir -p /var/lib/dune-server
touch $script:DuneWorldRestartRecoveryMarkerPath
sudo kubectl delete sts "`$STS" -n "`$NS" --wait=true --timeout=180s
sudo kubectl delete pvc -n "`$NS" $pvcArgs --wait=true --timeout=180s
restore_operator >/dev/null
SPECREPLICAS=`$(sudo kubectl get deploy "`$OPNAME" -n "`$OPNS" -o jsonpath='{.spec.replicas}' 2>/dev/null || true)
[ "`${SPECREPLICAS:-0}" -ge 1 ] || { echo '__WR_ERROR:Database operator scale-up was not accepted.'; exit 32; }
trap - EXIT
echo "__WR_RESET:`$OLDUID"
"@
        # From this point onward, any ambiguous failure is rollback-worthy. The
        # SSH channel can disappear after PVC deletion but before its sentinel
        # reaches DST, so do not rely on the sentinel alone to decide whether
        # old storage may already be gone.
        $wiped = $true
        $state.recoveryRequired = $true
        Save-DuneWorldRestartState -State $state
        $reset = Invoke-DuneBackupShell -Ip $ctx.ip -Script $resetScript -TimeoutSec 600
        $resetMatch = [regex]::Match([string]$reset.out, '__WR_RESET:([^\r\n]+)')
        if ($reset.rc -ne 0 -or -not $resetMatch.Success) {
            throw "Database storage replacement failed. $($reset.out.Trim())"
        }
        $oldUid = $resetMatch.Groups[1].Value.Trim()
        Set-DuneWorldRestartStep -State $state -Id 'reset' -Status done -Detail 'Old database storage removed; operator resumed.'

        Set-DuneWorldRestartStep -State $state -Id 'database' -Status running -Detail 'Waiting for operator migrations on fresh storage.'
        $waitScript = @"
set -e
touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath
NS='$($ctx.namespace)'
STS='$($ctx.statefulSet)'
DBDEP='$($ctx.databaseDeployment)'
OLDUID='$oldUid'
for i in `$(seq 1 120); do
  STSUID=`$(sudo kubectl get sts "`$STS" -n "`$NS" -o jsonpath='{.metadata.uid}' 2>/dev/null || true)
  PHASE=`$(sudo kubectl get databasedeployment "`$DBDEP" -n "`$NS" -o jsonpath='{.status.phase}' 2>/dev/null || true)
  READY=`$(sudo kubectl get sts "`$STS" -n "`$NS" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  if [ -n "`$STSUID" ] && [ "`$STSUID" != "`$OLDUID" ] && [ "`$PHASE" = 'Ready' ] && [ "`$READY" = '1' ]; then
    echo "__WR_DATABASE:`$STSUID"
    exit 0
  fi
  sleep 5
done
echo '__WR_ERROR:Fresh database did not become Ready within 10 minutes.'
exit 40
"@
        $wait = Invoke-DuneBackupShell -Ip $ctx.ip -Script $waitScript -TimeoutSec 660
        $databaseMatch = [regex]::Match([string]$wait.out, '__WR_DATABASE:([^\r\n]+)')
        if ($wait.rc -ne 0 -or -not $databaseMatch.Success) {
            throw "Fresh database readiness failed. $($wait.out.Trim())"
        }
        Set-DuneWorldRestartStep -State $state -Id 'database' -Status done -Detail 'Fresh database initialized and Ready.'

        Set-DuneWorldRestartStep -State $state -Id 'start' -Status running -Detail 'Starting preserved battlegroup configuration.'
        $start = Invoke-DuneBackupShell -Ip $ctx.ip -Script "touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath; /home/dune/.dune/bin/battlegroup start" -TimeoutSec 900
        if ($start.rc -ne 0) { throw "Battlegroup start failed: $($start.out.Trim())" }
        Set-DuneWorldRestartStep -State $state -Id 'start' -Status done -Detail "Same battlegroup $($ctx.world) started."

        Set-DuneWorldRestartStep -State $state -Id 'verify' -Status running -Detail 'Checking battlegroup health, database connectivity, and zero player records before reconnect.'
        $healthScript = @"
set -e
touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath
for i in `$(seq 1 120); do
  PHASE=`$(sudo kubectl get battlegroup '$($ctx.world)' -n '$($ctx.namespace)' -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "`$PHASE" = 'Healthy' ] && { echo '__WR_HEALTH:Healthy'; exit 0; }
  touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath
  sleep 5
done
echo '__WR_ERROR:Battlegroup did not become Healthy within 10 minutes.'
exit 50
"@
        $health = Invoke-DuneBackupShell -Ip $ctx.ip -Script $healthScript -TimeoutSec 660
        if ($health.rc -ne 0 -or [string]$health.out -notmatch '__WR_HEALTH:Healthy') {
            throw "Battlegroup health verification failed. $($health.out.Trim())"
        }
        $verifySql = "SELECT COUNT(*)::bigint AS player_count FROM dune.actors WHERE class ILIKE '%PlayerCharacter%';"
        $verify = Invoke-DuneSqlRaw -Ip $ctx.ip -Sql $verifySql -Csv -TimeoutSec 60
        $verifyRows = @($verify | ConvertFrom-Csv)
        $playerCount = [long]0
        if ($verifyRows.Count -ne 1 -or -not [long]::TryParse(([string]$verifyRows[0].player_count).Trim(), [ref]$playerCount)) {
            throw "Could not verify fresh player count: $verify"
        }
        if ($playerCount -ne 0) { throw "Fresh database verification found $playerCount player rows; expected 0." }
        Set-DuneWorldRestartStep -State $state -Id 'verify' -Status done -Detail 'Database connected with zero player records before anyone reconnects.'

        $state.phase = 'done'; $state.running = $false
        $state.finished = (Get-Date).ToUniversalTime().ToString('o')
        $safeToReleaseMaintenance = $true
        Save-DuneWorldRestartState -State $state
    } catch {
        $errorText = $_.Exception.Message
        $active = $state.steps | Where-Object { $_.status -eq 'running' } | Select-Object -First 1
        if ($active) { $active.status = 'failed'; $active.detail = $errorText }
        if ($wiped -and $state.backupPath -and $ctx -and $ctx.ip) {
            try {
                $state.phase = 'rollback'; $state.automaticRollback = $true
                Save-DuneWorldRestartState -State $state
                Invoke-DuneWorldRestartRollbackInternal -Ip $ctx.ip -BackupPath $state.backupPath -ExpectedWorld $ctx.world
                $state.rollbackAvailable = $false
                $safeToReleaseMaintenance = $true
                $errorText += ' Automatic rollback completed using the pre-restart backup.'
            } catch {
                $errorText += " Automatic rollback also failed: $($_.Exception.Message)"
            }
        }
        $state.phase = 'error'; $state.running = $false; $state.error = $errorText
        if (-not $wiped) {
            $safeToReleaseMaintenance = $true
        }
        $state.finished = (Get-Date).ToUniversalTime().ToString('o')
        Save-DuneWorldRestartState -State $state
    } finally {
        if ($maintenanceMarkerSet -and $safeToReleaseMaintenance -and $ctx -and $ctx.ip) {
            $clear = Invoke-DuneBackupShell -Ip $ctx.ip -Script "rm -f $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
            if ($clear.rc -eq 0) {
                $state.recoveryRequired = $false
            } else {
                $state.phase = 'error'
                $state.recoveryRequired = $true
                $state.error = (([string]$state.error).Trim() + ' World Restart finished, but its maintenance markers could not be cleared.').Trim()
            }
            Save-DuneWorldRestartState -State $state
        }
    }
}

function Invoke-DuneWorldRollback {
    $state = Read-DuneWorldRestartState
    if ($state.PSObject.Properties['researchRecoveryRequired'] -and [bool]$state.researchRecoveryRequired) {
        throw 'Research recovery is unresolved. Use Roll back research recovery; do not restore the pre-World-Restart backup.'
    }
    if (-not $state.backupPath) { throw 'No world-restart rollback backup is recorded.' }
    $ctx = Get-DuneWorldRollbackContext
    if (-not $ctx.ok) { throw $ctx.message }
    if ([string]$state.world -ne [string]$ctx.world) {
        throw "The recorded rollback belongs to world '$($state.world)', not current world '$($ctx.world)'."
    }
    $onlineCount = 0
    try {
        $onlineCount = Get-DuneWorldRestartOnlinePlayerCount -Ip $ctx.ip
    } catch {
        if ([string]$ctx.battlegroupPhase -ne 'Stopped') {
            throw 'Could not verify players are offline because the database is unavailable and the battlegroup is not stopped.'
        }
    }
    if ($onlineCount -ne 0) {
        throw "$onlineCount player(s) are still online. Have everyone log out before rolling back the world."
    }
    $state.recoveryRequired = $true
    Save-DuneWorldRestartState -State $state
    $marker = Invoke-DuneBackupShell -Ip $ctx.ip -Script "mkdir -p /var/lib/dune-server; touch /tmp/dst-restart-active $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
    if ($marker.rc -ne 0) {
        throw 'Could not establish the World Rollback recovery guard.'
    }
    Invoke-DuneWorldRestartRollbackInternal -Ip $ctx.ip -BackupPath ([string]$state.backupPath) -ExpectedWorld $ctx.world
    $clear = Invoke-DuneBackupShell -Ip $ctx.ip -Script "rm -f $script:DuneWorldRestartMarkerPath $script:DuneWorldRestartRecoveryMarkerPath" -TimeoutSec 30
    if ($clear.rc -ne 0) {
        $state.phase = 'error'; $state.running = $false; $state.recoveryRequired = $true
        $state | Add-Member -NotePropertyName error -NotePropertyValue 'World rollback completed, but its maintenance markers could not be cleared.' -Force
        Save-DuneWorldRestartState -State $state
        throw $state.error
    }
    $state.phase = 'rolled-back'; $state.running = $false; $state.rollbackAvailable = $false
    $state.recoveryRequired = $false
    $state.finished = (Get-Date).ToUniversalTime().ToString('o')
    Save-DuneWorldRestartState -State $state
}

function Start-DuneWorldRestartWorker {
    param([Parameter(Mandatory)][ValidateSet('restart','rollback')][string]$Operation, [string]$ServerDir)
    if (-not $ServerDir) { $ServerDir = $script:DuneServerDir }
    if (-not $ServerDir -or -not (Test-Path -LiteralPath $ServerDir)) {
        return @{ ok=$false; running=$false; error='Server directory is unavailable.' }
    }
    $claimLaunch = {
        $current = Get-DuneWorldRestartStatus
        if ([bool]$current.running) { return @{ ok=$false; running=$true; error='A world restart operation is already running.' } }
        if ($Operation -eq 'restart' -and $current.PSObject.Properties['recoveryRequired'] -and [bool]$current.recoveryRequired) {
            return @{ ok=$false; running=$false; error='A World Restart recovery operation is unresolved.' }
        }
        $identity = Get-DuneWorldRestartProcessIdentity
        Save-DuneWorldRestartState -State @{
            phase='starting'; running=$true; operation=$Operation; steps=@()
            rollbackAvailable=if ($Operation -eq 'rollback') { [bool]$current.rollbackAvailable } else { $false }
            recoveryRequired=if ($Operation -eq 'rollback' -and $current.PSObject.Properties['recoveryRequired']) { [bool]$current.recoveryRequired } else { $false }
            backupPath=if ($Operation -eq 'rollback') { $current.backupPath } else { $null }
            world=if ($Operation -eq 'rollback') { $current.world } else { $null }
            ownerPid=$identity.pid; ownerStartedTicks=$identity.startedTicks
            started=(Get-Date).ToUniversalTime().ToString('o'); finished=$null; error=''
        }
        return @{ ok=$true }
    }
    $claimCompleted = $false
    try {
        $claimed = if (Get-Command Invoke-WithDuneLock -ErrorAction SilentlyContinue) {
            Invoke-WithDuneLock -Name $script:DuneWorldRestartLockName -TimeoutSec 5 -Script $claimLaunch
        } else {
            & $claimLaunch
        }
        $claimCompleted = $true
        if (-not $claimed.ok) { return $claimed }

        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        $script:DuneWorldRestartRunspace = @{ ps=$ps; rs=$rs; handle=$null }
        [void]$ps.AddScript({
            param($ServerDir, $Operation)
            try {
                $boot = Join-Path $ServerDir 'lib\Bootstrap.ps1'
                if (Test-Path $boot) { . $boot }
                $http = Join-Path $ServerDir 'HttpServer.ps1'
                if (Test-Path $http) { . $http }
                Get-ChildItem (Join-Path $ServerDir 'lib') -Filter '*.ps1' | Sort-Object Name | ForEach-Object {
                    if ($_.Name -ieq 'Bootstrap.ps1') { return }
                    . $_.FullName
                }
                if ($Operation -eq 'restart') { Invoke-DuneWorldRestart } else { Invoke-DuneWorldRollback }
            } catch {
                try {
                    $st = Read-DuneWorldRestartState
                    $st.phase='error'; $st.running=$false; $st.error="World restart worker crashed: $($_.Exception.Message)"
                    Save-DuneWorldRestartState -State $st
                } catch {}
            }
        }).AddArgument($ServerDir).AddArgument($Operation)
        $script:DuneWorldRestartRunspace.handle = $ps.BeginInvoke()
        return @{ ok=$true; running=$true; operation=$Operation }
    } catch {
        if ($claimCompleted) {
            $failedState = Read-DuneWorldRestartState
            $failedState | Add-Member -NotePropertyName phase -NotePropertyValue 'error' -Force
            $failedState | Add-Member -NotePropertyName running -NotePropertyValue $false -Force
            $failedState | Add-Member -NotePropertyName error -NotePropertyValue "Could not start world restart worker: $($_.Exception.Message)" -Force
            $failedState | Add-Member -NotePropertyName finished -NotePropertyValue (Get-Date).ToUniversalTime().ToString('o') -Force
            Save-DuneWorldRestartState -State $failedState
        }
        return @{ ok=$false; running=$false; error="Could not start world restart worker: $($_.Exception.Message)" }
    }
}
