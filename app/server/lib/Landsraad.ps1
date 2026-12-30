# Landsraad.ps1 — Landsraad house-contribution admin (#224).
#
# Lets an operator read the live Landsraad competition state (current term, the
# 25 Houses, a player's present per-House contributions) and SET a player's
# contribution to any House to an arbitrary amount. Reads from BOTH the DB
# (terms/tasks/contributions) and the server UserGame.ini
# ([/Script/DuneSandbox.LandsraadSettings]).
#
# Style mirrors lib/PlayersAdmin.ps1: every Invoke/Get/Set takes -Ip and returns
# @{ ok=$true|$false; ... }. SQL via Invoke-DuneSqlQuery + ConvertTo-DuneRowMaps.
#
# KEY FACTS (verified on the live DB):
#   landsraad_task_player_contributions(player_id, faction_id, task_id, amount real)
#   landsraad_task_faction_contributions(faction_id, task_id, amount int)  = SUM(player) per faction
#   landsraad_task_guild_contributions(guild_id, faction_id, task_id, amount real) = SUM(player) per guild
#   landsraad_tasks(id, term_id, board_index, house_name, goal_amount, completed, ...)
#   player_id == player CONTROLLER id (matches guild_members.player_id, player_faction.actor_id)
#   House display name = strip the "DA_House" prefix.

# Strip the "DA_House" prefix for display (DA_HouseEcaz -> Ecaz). Leaves anything
# that doesn't match untouched.
function Get-DuneLandsraadHouseDisplay {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    if ($Name -match '^DA_House(.+)$') { return $matches[1] }
    return $Name
}

# Resolve the current Landsraad term id (0/null when the system isn't running).
function Invoke-DuneLandsraadQuery {
    param([string]$Ip, [string]$World, [string]$Sql, [int]$MaxRows, [int]$TimeoutSec, [bool]$ReadOnly=$true)
    if ($World) {
        return Invoke-DuneWorldListQuery -World $World -Sql $Sql -ReadOnly $ReadOnly -MaxRows $MaxRows -TimeoutSec $TimeoutSec
    }
    return Invoke-DuneSqlQuery -Ip $Ip -Sql $Sql -ReadOnly $ReadOnly -MaxRows $MaxRows -TimeoutSec $TimeoutSec
}

function Get-DuneLandsraadCurrentTermId {
    param([string]$Ip, [string]$World)
    $sql = 'SELECT term_id FROM dune.landsraad_load_current_term();'
    $r = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 1 -TimeoutSec 15
    if (-not $r.ok) { return @{ ok = $false; error = "current term: $($r.error)" } }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0 -or $null -eq $maps[0]['term_id']) {
        return @{ ok = $true; term_id = 0 }
    }
    return @{ ok = $true; term_id = [long](ConvertTo-DuneInt $maps[0]['term_id']) }
}

# Parse a handful of scalar settings out of the single-line LandsraadSettings
# Data=(...) blob in the server UserGame.ini. The blob nests parens for messages /
# curves / widget paths, so we extract a curated set of flat scalar sub-keys by
# targeted regex rather than fully parsing the struct. Returns @{ ok; settings }.
$script:DuneLandsraadIniKeys = @(
    @{ Key='m_TaskGoalAmount';                 Label='Task Goal Amount';            Help='Contribution target per House task.' }
    @{ Key='m_NumberOfWeeksTermRetention';     Label='Term Retention (weeks)';      Help='How many weeks of term history are kept.' }
    @{ Key='m_NumberOfDecreesToNominate';      Label='Decrees to Nominate';         Help='Number of decrees nominated for voting.' }
    @{ Key='m_NumberOfGuildsInHighscoreList';  Label='Guilds in Highscore List';    Help='How many guilds appear on the highscore list.' }
    @{ Key='m_ControlPointsPerCycle';          Label='Control Points per Cycle';    Help='Territory control points awarded per cycle.' }
    @{ Key='m_VotingPeriodDurationInSec';      Label='Legacy Voting Period (sec)';  Help='Legacy member retained for existing servers and rollback.' }
    @{ Key='m_VotingPeriodStartBeforeCoriolisCycleInSec'; Label='Legacy Voting Starts Before Cycle (sec)'; Help='Legacy member retained without automatic mapping.' }
    @{ Key='m_LandsraadVotingPeriodDurationInSec'; Label='Voting Period (sec)';     Help='Length of the Landsraad voting window.' }
    @{ Key='LandsraadMinimumTermDurationInSeconds'; Label='Minimum Landsraad Term (sec)'; Help='Minimum term duration, not a fixed cycle length.' }
    @{ Key='m_LandsraadSuspendedPeriodDurationInSeconds'; Label='Suspended Period (sec)'; Help='Gap between Landsraad terms.' }
    @{ Key='m_LandsraadContractsMaxActiveAmount'; Label='Max Active Contracts';     Help='Maximum simultaneously-active Landsraad contracts.' }
    @{ Key='m_bIsPlayerVotingEnabled';         Label='Player Voting Enabled';       Help='Whether players can vote on decrees.' }
    @{ Key='m_bIsTerritoryControlEnabled';     Label='Territory Control Enabled';   Help='Whether territory control is active.' }
)

function Get-DuneLandsraadIniSettings {
    param([string]$Ip, [string]$World)
    $settings = New-Object 'System.Collections.Generic.List[object]'
    try {
        if ($World) {
            $snapshot = Invoke-DuneNextGenRequest -Action ini-read -ExpectedWorld $World
            $raw = [string]$snapshot.files.game
        } else {
            $paths = Resolve-DuneGameConfigPaths -Ip $Ip
            $raw = (Invoke-V6Ssh -Ip $Ip -Cmd "sudo cat '$($paths.game)' 2>/dev/null") -join "`n"
        }
    } catch {
        return @{ ok = $false; error = "read UserGame.ini: $($_.Exception.Message)"; settings = @() }
    }
    # Read the current server box, falling back to the legacy format in-section.
    $doc = ConvertFrom-DuneIniDoc -Raw $raw
    $structKey = Get-DuneLandsraadStructKey -Doc $doc
    $blob = Get-DuneStructBlobFromDoc -Doc $doc -Section '/Script/DuneSandbox.LandsraadSettings' -StructKey $structKey
    foreach ($def in $script:DuneLandsraadIniKeys) {
        $val = $null
        if ($blob -and $blob -match ($def.Key + '\s*=\s*([^,()]+)')) {
            $val = $matches[1].Trim()
        }
        $settings.Add([ordered]@{
            key   = $def.Key
            label = $def.Label
            help  = $def.Help
            value = $val
        })
    }
    return @{ ok = $true; settings = $settings.ToArray() }
}

# Overview: current term + every House (task) for that term + the INI settings.
function Get-DuneLandsraadOverview {
    param([string]$Ip, [string]$World)
    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }
    $houses = @()
    if ($term.term_id -gt 0) {
        $sql = @"
SELECT id, board_index, house_name, COALESCE(goal_amount, 0) AS goal_amount, completed,
       COALESCE(winning_faction_id, 0) AS winning_faction_id
FROM dune.landsraad_tasks
WHERE term_id = $($term.term_id)::bigint
ORDER BY board_index;
"@
        $r = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 200 -TimeoutSec 20
        if (-not $r.ok) { return @{ ok = $false; error = "houses: $($r.error)" } }
        foreach ($row in (ConvertTo-DuneRowMaps -Result $r)) {
            $hn = [string]$row['house_name']
            $houses += [ordered]@{
                task_id      = [long](ConvertTo-DuneInt $row['id'])
                board_index  = [int](ConvertTo-DuneInt $row['board_index'])
                house_name   = $hn
                display_name = (Get-DuneLandsraadHouseDisplay $hn)
                goal_amount  = [long](ConvertTo-DuneInt $row['goal_amount'])
                completed    = ([string]$row['completed'] -match '^(t|true|1)$')
                winning_faction_id = [int](ConvertTo-DuneInt $row['winning_faction_id'])
            }
        }
    }
    $ini = Get-DuneLandsraadIniSettings -Ip $Ip -World $World
    return @{
        ok       = $true
        term_id  = $term.term_id
        houses   = $houses
        settings = $ini.settings
        settings_error = if ($ini.ok) { $null } else { $ini.error }
    }
}

# A player's PRESENT per-House contribution for the current term, keyed by task_id.
function Get-DuneLandsraadPlayerContributions {
    param([string]$Ip, [long]$ControllerId, [string]$World)
    if ($ControllerId -le 0) { return @{ ok = $false; error = 'controller_id is required.' } }
    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }
    if ($term.term_id -le 0) { return @{ ok = $true; term_id = 0; contributions = @() } }
    $sql = @"
SELECT pc.task_id, t.house_name, pc.amount
FROM dune.landsraad_task_player_contributions pc
JOIN dune.landsraad_tasks t ON t.id = pc.task_id
WHERE t.term_id = $($term.term_id)::bigint AND pc.player_id = $ControllerId::bigint
ORDER BY t.board_index;
"@
    $r = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 200 -TimeoutSec 20
    if (-not $r.ok) { return @{ ok = $false; error = "contributions: $($r.error)" } }
    $out = @()
    foreach ($row in (ConvertTo-DuneRowMaps -Result $r)) {
        $out += [ordered]@{
            task_id      = [long](ConvertTo-DuneInt $row['task_id'])
            house_name   = [string]$row['house_name']
            display_name = (Get-DuneLandsraadHouseDisplay ([string]$row['house_name']))
            amount       = [double]([string]$row['amount'])
        }
    }
    return @{ ok = $true; term_id = $term.term_id; contributions = $out }
}

# Resolve a player's faction id from player_faction (actor_id == controller id).
function Get-DuneLandsraadPlayerFactionId {
    param([string]$Ip, [long]$ControllerId, [string]$World)
    $sql = "SELECT faction_id FROM dune.player_faction WHERE actor_id = $ControllerId::bigint;"
    $r = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 1 -TimeoutSec 10
    if (-not $r.ok) { return @{ ok = $false; error = "faction: $($r.error)" } }
    $maps = ConvertTo-DuneRowMaps -Result $r
    if ($maps.Count -eq 0 -or $null -eq $maps[0]['faction_id']) {
        return @{ ok = $false; error = 'player has no faction (player_faction row missing) - cannot contribute.' }
    }
    return @{ ok = $true; faction_id = [int](ConvertTo-DuneInt $maps[0]['faction_id']) }
}

# Set a player's contribution to one House (task) to an arbitrary amount.
#
# Routes through the GAME's own contribution cascade so the live board updates
# exactly like real gameplay: landsraad_insert_task_progress (resolves the
# player's guild + guild_faction and links the player/guild) then
# landsraad_process_task_progress (upserts the player/guild/faction contribution
# totals AND fires the guild_vote_changed pg_notify the map pod listens for to
# refresh VOTING POWER). Writing the contribution tables directly - as this
# used to - fills the leaderboard but never fires that notify, so guild voting
# power stays 0; it can also stamp the wrong faction. The cascade is ADDITIVE,
# so we feed it the DELTA (target - current) to land on the requested amount.
#
# Players NOT in a faction-aligned guild cannot go through the cascade (it
# raises, and they have no guild voting power to refresh anyway), so those fall
# back to a direct player-row write + faction/guild aggregate rebuild.
function Invoke-DuneNextGenContributionWrite {
    param([string]$World, [long]$ControllerId, [long]$TaskId, [long]$TermId, [double]$Current,
          [long]$GuildId, [int]$GuildFaction, [string]$Statements)
    $priorAmount = Format-DuneFloatForSql -Value $Current
    $delimiter = '$dst_' + [guid]::NewGuid().ToString('N') + '$'
    if ($Statements.Contains($delimiter)) { return @{ok=$false;error='Reload the Landsraad before saving.'} }
    $sql = @"
DO $delimiter
BEGIN
    SET LOCAL search_path TO pg_catalog, dune;
    SET LOCAL lock_timeout TO '5s';
    PERFORM 1 FROM dune.landsraad_tasks
    WHERE id=$TaskId AND term_id=$TermId AND term_id=(SELECT term_id FROM dune.landsraad_load_current_term())
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'The Landsraad term changed. Reload before saving.'; END IF;
    PERFORM 1 FROM dune.player_state WHERE player_controller_id=$ControllerId FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'The selected player no longer exists.'; END IF;
    IF (SELECT COALESCE(SUM(amount),0) FROM dune.landsraad_task_player_contributions
        WHERE player_id=$ControllerId AND task_id=$TaskId)::real <> $priorAmount::real THEN
        RAISE EXCEPTION 'The contribution changed. Reload before saving.';
    END IF;
    IF COALESCE((SELECT g.guild_id FROM dune.guild_members gm JOIN dune.guilds g ON g.guild_id=gm.guild_id
                 WHERE gm.player_id=$ControllerId LIMIT 1),0) <> $GuildId OR
       COALESCE((SELECT g.guild_faction FROM dune.guild_members gm JOIN dune.guilds g ON g.guild_id=gm.guild_id
                 WHERE gm.player_id=$ControllerId LIMIT 1),0) <> $GuildFaction THEN
        RAISE EXCEPTION 'The player''s guild changed. Reload before saving.';
    END IF;
    $Statements
END;
$delimiter;
"@
    return Invoke-DuneWorldListQuery -World $World -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
}

function Set-DuneLandsraadPlayerContribution {
    param([string]$Ip, [long]$ControllerId, [long]$TaskId, [double]$Amount, [string]$World)
    if ($ControllerId -le 0) { return @{ ok = $false; error = 'controller_id is required.' } }
    if ($TaskId -le 0) { return @{ ok = $false; error = 'task_id is required.' } }
    if ([double]::IsNaN($Amount) -or [double]::IsInfinity($Amount)) { return @{ ok = $false; error = 'amount must be a finite number.' } }
    if ($Amount -lt 0) { return @{ ok = $false; error = 'amount must be >= 0.' } }

    # Validate the task exists + grab its term + (full) house name.
    $tsql = "SELECT term_id, house_name FROM dune.landsraad_tasks WHERE id = $TaskId::bigint;"
    $tr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $tsql -MaxRows 1 -TimeoutSec 10
    if (-not $tr.ok) { return @{ ok = $false; error = "task lookup: $($tr.error)" } }
    $tmaps = ConvertTo-DuneRowMaps -Result $tr
    if ($tmaps.Count -eq 0) { return @{ ok = $false; error = "No Landsraad task with id $TaskId." } }
    $termId    = [long](ConvertTo-DuneInt $tmaps[0]['term_id'])
    if ($World) {
        $term = Get-DuneLandsraadCurrentTermId -World $World
        if (-not $term.ok) { return $term }
        if ($term.term_id -ne $termId) { return @{ok=$false;error='This House belongs to a past Landsraad term. Reload the board.'} }
    }
    $houseFull = [string]$tmaps[0]['house_name']
    $house     = Get-DuneLandsraadHouseDisplay $houseFull

    # The player's CURRENT contribution to this task (for the additive delta).
    $csql = "SELECT COALESCE(SUM(amount), 0) AS amt FROM dune.landsraad_task_player_contributions WHERE player_id = $ControllerId::bigint AND task_id = $TaskId::bigint;"
    $cr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $csql -MaxRows 1 -TimeoutSec 10
    if (-not $cr.ok) { return @{ ok = $false; error = "current contribution: $($cr.error)" } }
    $cmaps = ConvertTo-DuneRowMaps -Result $cr
    $current = if ($cmaps.Count -gt 0 -and $null -ne $cmaps[0]['amt']) { [double]([string]$cmaps[0]['amt']) } else { 0.0 }
    $delta = $Amount - $current

    # Is the player in a guild aligned to a real faction? (faction id 3 = None.)
    $gsql = @"
SELECT g.guild_id, COALESCE(g.guild_faction, 0) AS fac
FROM dune.guild_members gm
JOIN dune.guilds g ON g.guild_id = gm.guild_id
WHERE gm.player_id = $ControllerId::bigint
LIMIT 1;
"@
    $gr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $gsql -MaxRows 1 -TimeoutSec 10
    if (-not $gr.ok) { return @{ ok = $false; error = "guild lookup: $($gr.error)" } }
    $gmaps = ConvertTo-DuneRowMaps -Result $gr
    $guildId = [long]0; $guildFac = 0
    if ($gmaps.Count -gt 0) {
        $guildId  = [long](ConvertTo-DuneInt $gmaps[0]['guild_id'])
        $guildFac = [int](ConvertTo-DuneInt $gmaps[0]['fac'])
    }
    $aligned = ($guildId -gt 0 -and $guildFac -ne 0 -and $guildFac -ne 3)

    if ($aligned) {
        if ([math]::Abs($delta) -lt 0.0000001) {
            $fName = Get-DuneFactionDisplayName $guildFac
            return @{ ok = $true; message = "House $house already at $Amount for player $ControllerId; no change."; task_id = $TaskId; amount = $Amount; faction = $fName; house = $house }
        }
        $deltaReal = Format-DuneFloatForSql -Value $delta
        if ($World -and ([math]::Abs($delta) -gt [int]::MaxValue)) {
            return @{ok=$false;error='The contribution change exceeds the game limit.'}
        }
        $facDelta  = [int][math]::Round($delta, [System.MidpointRounding]::AwayFromZero)
        # Drive the game's real cascade: insert the progress row (resolves guild +
        # guild_faction, links player + guild) then process it (upserts the
        # player/guild/faction totals + fires guild_vote_changed so the pod
        # refreshes voting power).
        $houseValue = if ($World) { ConvertTo-DuneSqlString $houseFull } else { $houseFull }
        $sql = @"
SET search_path = dune;
SELECT landsraad_insert_task_progress($termId::bigint, $ControllerId::bigint, $guildId::bigint, '$houseValue', $facDelta::int, $deltaReal::real, $deltaReal::real, (now() AT TIME ZONE 'UTC'));
SELECT landsraad_process_task_progress(1000);
"@
        $r = if ($World) {
            $statements = $sql.Replace('SET search_path = dune;', '').Replace('SELECT landsraad_', 'PERFORM landsraad_')
            Invoke-DuneNextGenContributionWrite -World $World -ControllerId $ControllerId -TaskId $TaskId -TermId $termId -Current $current -GuildId $guildId -GuildFaction $guildFac -Statements $statements
        } else {
            Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        }
        if (-not $r.ok) { return @{ ok = $false; error = "set contribution (cascade): $($r.error)" } }
        $fName = Get-DuneFactionDisplayName $guildFac
        return @{
            ok = $true
            message = "Set $($fName) contribution to House $house = $Amount for player $ControllerId via the game cascade (voting power refreshed)."
            task_id = $TaskId
            amount  = $Amount
            faction = $fName
            house   = $house
        }
    }

    # Fallback: player not in a faction-aligned guild. No guild voting power to
    # refresh, so write the player row directly and rebuild faction + guild
    # aggregates for the task from the (now updated) player rows.
    $fac = Get-DuneLandsraadPlayerFactionId -World $World -Ip $Ip -ControllerId $ControllerId
    if (-not $fac.ok) { return @{ ok = $false; error = $fac.error } }
    $fid = $fac.faction_id
    $amtSql = Format-DuneFloatForSql -Value $Amount
    $sql = @"
DELETE FROM dune.landsraad_task_player_contributions WHERE player_id = $ControllerId::bigint AND task_id = $TaskId::bigint;
INSERT INTO dune.landsraad_task_player_contributions (player_id, faction_id, task_id, amount)
VALUES ($ControllerId::bigint, $fid::smallint, $TaskId::bigint, $amtSql::real);

DELETE FROM dune.landsraad_task_faction_contributions WHERE task_id = $TaskId::bigint;
INSERT INTO dune.landsraad_task_faction_contributions (faction_id, task_id, amount)
SELECT faction_id, $TaskId::bigint, FLOOR(SUM(amount))::int
FROM dune.landsraad_task_player_contributions WHERE task_id = $TaskId::bigint
GROUP BY faction_id;

DELETE FROM dune.landsraad_task_guild_contributions WHERE task_id = $TaskId::bigint;
INSERT INTO dune.landsraad_task_guild_contributions (guild_id, faction_id, task_id, amount)
SELECT gm.guild_id, pc.faction_id, $TaskId::bigint, SUM(pc.amount)
FROM dune.landsraad_task_player_contributions pc
JOIN dune.guild_members gm ON gm.player_id = pc.player_id
WHERE pc.task_id = $TaskId::bigint
GROUP BY gm.guild_id, pc.faction_id;
"@
    $r = if ($World) {
        Invoke-DuneNextGenContributionWrite -World $World -ControllerId $ControllerId -TaskId $TaskId -TermId $termId -Current $current -GuildId $guildId -GuildFaction $guildFac -Statements $sql
    } else {
        Invoke-DuneSqlQuery -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    }
    if (-not $r.ok) { return @{ ok = $false; error = "set contribution: $($r.error)" } }

    $fName = Get-DuneFactionDisplayName $fid
    return @{
        ok = $true
        message = "Set $($fName) contribution to House $house = $amtSql for player $ControllerId; faction + guild totals recomputed (player not in an aligned guild - no voting power)."
        task_id = $TaskId
        amount  = $Amount
        faction = $fName
        house   = $house
    }
}

# ---------------------------------------------------------------------------
# Landsraad task rewards admin — read + edit the milestone items/thresholds.
# ---------------------------------------------------------------------------

# Read ALL reward rows (landsraad_task_rewards) for the current term's tasks,
# grouped by task (house). Returns @{ ok; term_id; houses=@( @{ task_id; house_name;
# display_name; tiers=@( @{ threshold; template_id; amount } ) } ) }.
function Get-DuneLandsraadRewards {
    param([string]$Ip, [string]$World)
    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }
    if ($term.term_id -le 0) { return @{ ok = $true; term_id = 0; houses = @() } }
    
    # Join rewards -> tasks for the current term, order by task (board_index) then threshold.
    $sql = @"
SELECT t.id AS task_id, t.house_name, t.board_index,
       r.threshold, r.template_id, r.amount
FROM dune.landsraad_task_rewards r
JOIN dune.landsraad_tasks t ON t.id = r.task_id
WHERE t.term_id = $($term.term_id)::bigint
ORDER BY t.board_index, r.threshold;
"@
    $res = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 500 -TimeoutSec 20
    if (-not $res.ok) { return @{ ok = $false; error = "rewards: $($res.error)" } }
    
    $rows = ConvertTo-DuneRowMaps -Result $res
    # Group by task_id into house -> tiers structure.
    $houseMap = @{}
    foreach ($row in $rows) {
        $tid = [long](ConvertTo-DuneInt $row['task_id'])
        if (-not $houseMap.ContainsKey($tid)) {
            $hn = [string]$row['house_name']
            $houseMap[$tid] = [ordered]@{
                task_id      = $tid
                house_name   = $hn
                display_name = (Get-DuneLandsraadHouseDisplay $hn)
                board_index  = [int](ConvertTo-DuneInt $row['board_index'])
                tiers        = New-Object 'System.Collections.Generic.List[object]'
            }
        }
        $houseMap[$tid].tiers.Add([ordered]@{
            threshold   = [int](ConvertTo-DuneInt $row['threshold'])
            template_id = [string]$row['template_id']
            amount      = [int](ConvertTo-DuneInt $row['amount'])
        })
    }
    
    $houses = @($houseMap.Values | Sort-Object board_index)
    return @{ ok = $true; term_id = $term.term_id; houses = $houses }
}

# Bulk-set reward thresholds across ALL tasks for the current term using a CASE
# mapping (Discord pattern). Takes an array of @{ old; new } mappings. Example:
# @( @{old=700;new=250}, @{old=3500;new=1250}, @{old=7000;new=2500},
#    @{old=10500;new=3750}, @{old=14000;new=5000} )
# Updates every row where threshold matches an 'old' value to its 'new' value.
# Returns @{ ok; message; updated_count; thresholds=@(distinct new thresholds) }.
function Set-DuneLandsraadRewardThresholds {
    param([string]$Ip, [array]$Mappings, [string]$World)
    if ($null -eq $Mappings -or $Mappings.Count -eq 0) {
        return @{ ok = $false; error = 'mappings array is required (e.g. @( @{old=700;new=250}, ... )).' }
    }
    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }
    if ($term.term_id -le 0) { return @{ ok = $false; error = 'No active Landsraad term — cannot update reward thresholds.' } }
    
    # Build CASE threshold WHEN <old> THEN <new> ... ELSE threshold END
    $whenClauses = @()
    foreach ($m in $Mappings) {
        $old = [int]$m.old
        $new = [int]$m.new
        if ($old -le 0 -or $new -le 0) { continue }
        $whenClauses += "WHEN $old THEN $new"
    }
    if ($whenClauses.Count -eq 0) {
        return @{ ok = $false; error = 'No valid mappings (each must have old>0 and new>0).' }
    }
    $caseExpr = "CASE threshold " + ($whenClauses -join ' ') + " ELSE threshold END"
    
    # UPDATE only rows for the current term's tasks. WITH t AS subquery ensures we
    # touch only this term's rewards even if task_id values from older terms exist.
    # NOTE: Must be two separate queries — compound "UPDATE; SELECT" returns only the
    # UPDATE's empty rowset through the SQL proxy.
    $currentTermGuard = if ($World) { " AND $($term.term_id)::bigint = (SELECT term_id FROM dune.landsraad_load_current_term())" } else { '' }
    $returning = if ($World) { ' RETURNING r.threshold' } else { '' }
    $updateSql = @"
WITH current_term_tasks AS (
    SELECT id FROM dune.landsraad_tasks WHERE term_id = $($term.term_id)::bigint
)
UPDATE dune.landsraad_task_rewards r
SET threshold = $caseExpr
FROM current_term_tasks t
WHERE r.task_id = t.id$currentTermGuard$returning;
"@
    if ($World) {
        $checkedSql = "WITH changed AS ($($updateSql.Trim().TrimEnd(';'))) SELECT count(*) AS updated, string_agg(DISTINCT threshold::text, ',') AS thresholds FROM changed;"
        $upd = Invoke-DuneWorldListQuery -World $World -Sql $checkedSql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
        if (-not $upd.ok) { return @{ok=$false;error=$upd.error} }
        $row = (ConvertTo-DuneRowMaps -Result $upd) | Select-Object -First 1
        if ([int]$row.updated -eq 0) { return @{ok=$false;error='No rewards changed. Reload the current Landsraad term.'} }
        $thresholds = @($row.thresholds.Split(',') | ForEach-Object { [int]$_ } | Sort-Object)
        return @{ok=$true;updated_count=[int]$row.updated;thresholds=$thresholds
            message="Updated reward thresholds for term $($term.term_id). New thresholds: $($thresholds -join ', ')."}
    }
    $upd = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $updateSql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $upd.ok) { return @{ ok = $false; error = "set thresholds: $($upd.error)" } }

    # Fetch the new distinct thresholds for the response message.
    $selectSql = @"
SELECT DISTINCT threshold FROM dune.landsraad_task_rewards r
JOIN dune.landsraad_tasks t ON t.id = r.task_id
WHERE t.term_id = $($term.term_id)::bigint
ORDER BY threshold;
"@
    $res = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $selectSql -MaxRows 100 -TimeoutSec 15
    if (-not $res.ok) { return @{ ok = $false; error = "fetch thresholds: $($res.error)" } }

    $maps = ConvertTo-DuneRowMaps -Result $res
    $thresholds = @($maps | ForEach-Object { [int](ConvertTo-DuneInt $_['threshold']) } | Sort-Object)
    
    return @{
        ok             = $true
        message        = "Updated reward thresholds for term $($term.term_id). New thresholds: $($thresholds -join ', ')."
        updated_count  = $upd.rowCount
        thresholds     = $thresholds
    }
}

# Set a single reward tier's item (template_id) and/or amount for one house (task).
# Finds the row matching (task_id, threshold) and updates template_id and/or amount.
# Pass $TemplateId and/or $Amount (at least one required). Returns @{ ok; message; house }.
function Set-DuneLandsraadRewardTier {
    param([string]$Ip, [long]$TaskId, [int]$Threshold, [string]$TemplateId, [int]$Amount, [string]$World)
    if ($TaskId -le 0) { return @{ ok = $false; error = 'task_id is required.' } }
    if ($Threshold -le 0) { return @{ ok = $false; error = 'threshold is required.' } }
    if ([string]::IsNullOrWhiteSpace($TemplateId) -and $Amount -le 0) {
        return @{ ok = $false; error = 'At least one of template_id or amount must be provided.' }
    }
    
    # Validate task exists + grab house name for the message.
    $tsql = "SELECT house_name FROM dune.landsraad_tasks WHERE id = $TaskId::bigint;"
    $tr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $tsql -MaxRows 1 -TimeoutSec 10
    if (-not $tr.ok) { return @{ ok = $false; error = "task lookup: $($tr.error)" } }
    $tmaps = ConvertTo-DuneRowMaps -Result $tr
    if ($tmaps.Count -eq 0) { return @{ ok = $false; error = "No Landsraad task with id $TaskId." } }
    $house = Get-DuneLandsraadHouseDisplay ([string]$tmaps[0]['house_name'])
    
    # Build SET clause dynamically.
    $setParts = @()
    if (-not [string]::IsNullOrWhiteSpace($TemplateId)) {
        $tEsc = ConvertTo-DuneSqlString $TemplateId
        $setParts += "template_id = '$tEsc'"
    }
    if ($Amount -gt 0) {
        $setParts += "amount = $Amount::int"
    }
    $setClause = $setParts -join ', '
    
    $termGuard = if ($World) {
        @"
AND task_id IN (SELECT id FROM dune.landsraad_tasks WHERE term_id=(SELECT term_id FROM dune.landsraad_load_current_term()))
AND 1=(SELECT count(*) FROM dune.landsraad_task_rewards WHERE task_id=$TaskId AND threshold=$Threshold)
"@
    } else { '' }
    $sql = @"
UPDATE dune.landsraad_task_rewards
SET $setClause
WHERE task_id = $TaskId::bigint AND threshold = $Threshold::int $termGuard
RETURNING task_id;
"@
    $res = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 15
    if (-not $res.ok) { return @{ ok = $false; error = "set tier: $($res.error)" } }
    if ([int]$res.rowCount -lt 1) {
        return @{ ok = $false; error = "No reward row found for House $house (task $TaskId) at threshold $Threshold." }
    }
    
    return @{
        ok      = $true
        message = "Updated House $house threshold $Threshold reward."
        house   = $house
    }
}


# Apply an explicit saved goal to the current term. The INI supplies the value
# at term creation, so only touch live rows when this setting was saved.
function Update-DuneLandsraadGoalFromConfig {
    param([string]$Ip, [string]$World, [object[]]$Updates, [switch]$DeferUntilStart)
    $edit = $Updates | Where-Object {
        $_.file -eq 'game' -and $_.section -eq '/Script/DuneSandbox.LandsraadSettings' -and $_.key -eq 'm_TaskGoalAmount'
    } | Select-Object -Last 1
    if (-not $edit -or $edit.remove -eq $true -or [string]::IsNullOrWhiteSpace([string]$edit.value)) { return }

    $value = 0.0
    if (-not [double]::TryParse([string]$edit.value, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$value) -or
        [double]::IsNaN($value) -or $value -lt 0 -or $value -gt [int]::MaxValue) {
        return @{ ok = $false; error = 'Task Goal Amount is outside the live database range.' }
    }
    if ($DeferUntilStart) {
        return @{ ok = $true; skipped = $true; deferredGoal = [string]$edit.value; message = 'The saved goal can be applied to the current term when the battlegroup starts.' }
    }
    try {
        Set-DuneLandsraadCurrentTermGoal -Ip $Ip -World $World -Goal ([int][math]::Floor($value))
    } catch {
        @{ ok = $false; error = "Landsraad goal update failed: $($_.Exception.Message)" }
    }
}

function Set-DuneLandsraadCurrentTermGoal {
    param([string]$Ip, [string]$World, [int]$Goal)
    if ($Goal -lt 0) { return @{ ok = $false; error = 'goal must be >= 0.' } }
    # Resolve the current term and count the changes in the same statement.
    $sql = @"
WITH current_term AS (
    SELECT term_id FROM dune.landsraad_load_current_term()
), changed AS (
    UPDATE dune.landsraad_tasks SET goal_amount = $Goal::int
    WHERE term_id = (SELECT term_id FROM current_term)
    RETURNING 1
)
SELECT (SELECT term_id FROM current_term) AS term_id, count(*) AS updated FROM changed;
"@
    $r = Invoke-DuneLandsraadQuery -Ip $Ip -World $World -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "set goal_amount: $($r.error)" } }
    $receipt = ConvertTo-DuneRowMaps -Result $r
    if ($receipt.Count -ne 1) { return @{ ok = $false; error = 'The current Landsraad goal update could not be verified.' } }
    $termId = [long](ConvertTo-DuneInt $receipt[0]['term_id'])
    $updated = [int](ConvertTo-DuneInt $receipt[0]['updated'])
    if ($termId -le 0 -or $updated -eq 0) {
        return @{ ok = $true; skipped = $true; message = 'No current House tasks to update. The goal was saved for future terms.' }
    }

    return @{
        ok           = $true
        skipped      = $false
        term_id      = $termId
        goal_amount  = [long]$Goal
        updated      = $updated
        message      = "Set the contribution goal to $Goal for $updated House tasks in term $termId."
    }
}


# ---------------------------------------------------------------------------
# Landsraad term control - which House holds the Landsraad and which decree is
# in force for the running term.
#
# KEY FACTS (verified on the live DB + in-game 2026-07-30):
#   landsraad_decree_term(term_id, reigning_faction_id, active_decree_id,
#                         winning_faction_id, elected_decree_id, start/end_time)
#   Voting only ever writes elected_decree_id; landsraad_initialize_term then
#   promotes the PREVIOUS term's elected_decree_id into the new term's
#   active_decree_id. So a term nobody voted in has BOTH columns NULL and the
#   board shows no holder at all.
#   BOTH reigning_faction_id AND active_decree_id must be set for the decree to
#   appear in-game - a decree is held BY a House, so the decree alone renders
#   nothing. Confirmed in-game after a game-pod restart; it does NOT apply live.
#   Do NOT try to steer this via landsraad_decrees.disabled/weight: the server
#   calls landsraad_update_decrees on every boot and rewrites both columns.
#   The term row is not touched by that proc, which is why it persists.
# ---------------------------------------------------------------------------

# Only the two Great Houses ever hold the Landsraad. dune.factions also carries
# None(3) and Smuggler(4), which are not valid holders.
$script:DuneLandsraadHoldingFactionIds = @(1, 2)

# CamelCase decree keys -> readable labels: RepairAndRefiningTimes ->
# "Repair And Refining Times", SpecialVendorActive_Armor -> "Special Vendor Active - Armor".
function Get-DuneLandsraadDecreeDisplay {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    $parts = $Name -split '_', 2
    $label = ($parts[0] -creplace '(?<=[a-z0-9])(?=[A-Z])', ' ')
    if ($parts.Count -gt 1) { $label = "$label - $($parts[1])" }
    return $label
}

# Current term + every decree + the valid holding Houses, for the Landsraad
# control card. Read-only.
function Get-DuneLandsraadTermControl {
    param([string]$Ip, [string]$World)

    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }

    $factions = New-Object 'System.Collections.Generic.List[object]'
    $fr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql 'SELECT id, name FROM dune.factions ORDER BY id;' -MaxRows 50 -TimeoutSec 20
    if (-not $fr.ok) { return @{ ok = $false; error = "factions: $($fr.error)" } }
    foreach ($row in (ConvertTo-DuneRowMaps -Result $fr)) {
        $fid = [int](ConvertTo-DuneInt $row['id'])
        $factions.Add([ordered]@{
            id       = $fid
            name     = [string]$row['name']
            can_hold = ($script:DuneLandsraadHoldingFactionIds -contains $fid)
        })
    }

    $decrees = New-Object 'System.Collections.Generic.List[object]'
    $dr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql 'SELECT id, decree_name, disabled, weight FROM dune.landsraad_decrees ORDER BY id;' -MaxRows 200 -TimeoutSec 20
    if (-not $dr.ok) { return @{ ok = $false; error = "decrees: $($dr.error)" } }
    foreach ($row in (ConvertTo-DuneRowMaps -Result $dr)) {
        $dn = [string]$row['decree_name']
        $decrees.Add([ordered]@{
            id           = [long](ConvertTo-DuneInt $row['id'])
            decree_name  = $dn
            display_name = (Get-DuneLandsraadDecreeDisplay $dn)
            disabled     = ([string]$row['disabled'] -match '^(t|true|1)$')
            weight       = [string]$row['weight']
        })
    }

    $result = [ordered]@{
        ok                  = $true
        term_id             = [long]$term.term_id
        reigning_faction_id = 0
        active_decree_id    = 0
        elected_decree_id   = 0
        end_time            = $null
        factions            = $factions.ToArray()
        decrees             = $decrees.ToArray()
    }
    if ($term.term_id -le 0) { return $result }

    $sql = @"
SELECT COALESCE(reigning_faction_id, 0) AS reigning_faction_id,
       COALESCE(active_decree_id, 0)    AS active_decree_id,
       COALESCE(elected_decree_id, 0)   AS elected_decree_id,
       (end_time AT TIME ZONE 'UTC')::text AS end_time
FROM dune.landsraad_decree_term
WHERE term_id = $($term.term_id)::bigint;
"@
    $tr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -MaxRows 1 -TimeoutSec 20
    if (-not $tr.ok) { return @{ ok = $false; error = "term: $($tr.error)" } }
    $maps = ConvertTo-DuneRowMaps -Result $tr
    if ($maps.Count -gt 0) {
        $result.reigning_faction_id = [int](ConvertTo-DuneInt $maps[0]['reigning_faction_id'])
        $result.active_decree_id    = [long](ConvertTo-DuneInt $maps[0]['active_decree_id'])
        $result.elected_decree_id   = [long](ConvertTo-DuneInt $maps[0]['elected_decree_id'])
        $result.end_time            = [string]$maps[0]['end_time']
    }
    return $result
}

# Set the holding House and/or the in-force decree on the CURRENT term. Both
# parameters are optional but at least one must be supplied; 0 means "leave as
# is". Writes exactly one row, always scoped to the term id resolved from
# landsraad_load_current_term() rather than a caller-supplied id.
function Set-DuneLandsraadTermControl {
    param(
        [string]$Ip,
        [int]$FactionId = 0,
        [long]$DecreeId = 0,
        [string]$World
    )

    if ($FactionId -le 0 -and $DecreeId -le 0) {
        return @{ ok = $false; error = 'Nothing to change - supply a faction_id, a decree_id, or both.' }
    }
    if ($FactionId -gt 0 -and ($script:DuneLandsraadHoldingFactionIds -notcontains $FactionId)) {
        return @{ ok = $false; error = "faction_id $FactionId cannot hold the Landsraad (expected 1 = Atreides or 2 = Harkonnen)." }
    }

    $term = Get-DuneLandsraadCurrentTermId -Ip $Ip -World $World
    if (-not $term.ok) { return @{ ok = $false; error = $term.error } }
    if ($term.term_id -le 0) {
        return @{ ok = $false; error = 'No active Landsraad term to change.' }
    }

    $decreeName = $null
    if ($DecreeId -gt 0) {
        $dr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql "SELECT decree_name, disabled FROM dune.landsraad_decrees WHERE id = $DecreeId::bigint;" -MaxRows 1 -TimeoutSec 20
        if (-not $dr.ok) { return @{ ok = $false; error = "decree lookup: $($dr.error)" } }
        $dmaps = ConvertTo-DuneRowMaps -Result $dr
        if ($dmaps.Count -eq 0) { return @{ ok = $false; error = "No decree with id $DecreeId." } }
        if ([string]$dmaps[0]['disabled'] -match '^(t|true|1)$') {
            return @{ ok = $false; error = "Decree '$([string]$dmaps[0]['decree_name'])' is disabled by the server and cannot be made active." }
        }
        $decreeName = [string]$dmaps[0]['decree_name']
    }

    $factionName = $null
    if ($FactionId -gt 0) {
        $fr = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql "SELECT name FROM dune.factions WHERE id = $FactionId::smallint;" -MaxRows 1 -TimeoutSec 20
        if (-not $fr.ok) { return @{ ok = $false; error = "faction lookup: $($fr.error)" } }
        $fmaps = ConvertTo-DuneRowMaps -Result $fr
        if ($fmaps.Count -eq 0) { return @{ ok = $false; error = "No faction with id $FactionId." } }
        $factionName = [string]$fmaps[0]['name']
    }

    $sets = New-Object 'System.Collections.Generic.List[string]'
    if ($FactionId -gt 0) { $sets.Add("reigning_faction_id = $FactionId::smallint") }
    if ($DecreeId  -gt 0) { $sets.Add("active_decree_id = $DecreeId::bigint") }

    $currentTermGuard = if ($World) { " AND $($term.term_id)::bigint = (SELECT term_id FROM dune.landsraad_load_current_term())" } else { '' }
    if ($World -and $DecreeId -gt 0) {
        $currentTermGuard += " AND EXISTS (SELECT 1 FROM dune.landsraad_decrees WHERE id=$DecreeId AND NOT disabled FOR SHARE)"
    }
    $sql = @"
UPDATE dune.landsraad_decree_term
SET $($sets -join ', ')
WHERE term_id = $($term.term_id)::bigint$currentTermGuard$(if ($World) { ' RETURNING term_id' });
"@
    $r = Invoke-DuneLandsraadQuery -World $World -Ip $Ip -Sql $sql -ReadOnly $false -MaxRows 1 -TimeoutSec 30
    if (-not $r.ok) { return @{ ok = $false; error = "set term control: $($r.error)" } }

    if ($World -and [int]$r.rowCount -ne 1) { return @{ok=$false;error='The Landsraad term changed. Reload before saving.'} }
    $bits = New-Object 'System.Collections.Generic.List[string]'
    if ($factionName) { $bits.Add("House $factionName now holds the Landsraad") }
    if ($decreeName)  { $bits.Add("decree set to $(Get-DuneLandsraadDecreeDisplay $decreeName)") }

    return @{
        ok           = $true
        term_id      = [long]$term.term_id
        faction_id   = [int]$FactionId
        faction_name = $factionName
        decree_id    = [long]$DecreeId
        decree_name  = $decreeName
        updated      = [int]$r.rowCount
        message      = "$(($bits -join '; ')). Restart the battlegroup to apply - the game reads this at map-pod start, not live."
    }
}

# Clean battlegroup restart so the game re-reads the Landsraad term. Delegates to
# the shared helper in lib/Maps.ps1, which runs the same 'restart' command as the
# Commands screen, so Game Config's "Apply INIs & restart" and this card behave
# identically.
function Invoke-DuneLandsraadBgRestart {
    param([string]$Ip, [string]$World)
    if ($World) {
        $null = Invoke-WithDuneLock -Name "nextgen-vm-$World" -Script {
            Get-DuneNextGenPreviewStatus -ExpectedWorld $World -Action 'restart'
        }
        return @{ok=$true;message='NextGen battlegroup restarted. Maps are loading.'}
    }
    return Invoke-DuneBattlegroupRestart -Ip $Ip
}

# One hypothetical 15-minute turn. Use only fixed literals in this query.
function Get-DuneLandsraadSimulation {
    param([string]$Ip, [string]$Side, [string]$Atreides, [string]$Mode, [string]$Harkonnen,
          [string]$Minutes='15', [string]$Victory='false')
    if ($Minutes -notmatch '^[1-9][0-9]{0,3}\z' -or [int]$Minutes -gt 1440 -or
        $Victory -cnotin @('true','false')) {
        return @{ok=$false; invalid=$true; error='Invalid preview interval or victory option.'}
    }
    $rates = @{ Casual=2; Easy=4; Normal=8; Hard=12; Extreme=20 }
    $sides = @{ Atreides='Atreides'; Harkonnen='Harkonnen'; Both='Both' }
    if (-not $sides.ContainsKey($Side) -or -not $rates.ContainsKey($Atreides) -or
        -not $rates.ContainsKey($Harkonnen) -or
        $Mode -cnotin @('players','persistent')) {
        return @{ok=$false; invalid=$true; error='Choose a valid faction, difficulty and activity mode.'}
    }
    $pause = if ($Mode -ceq 'players') { 'true' } else { 'false' }
    $sql = @'
WITH settings AS (
  SELECT '@SIDE@'::text AS side, @PAUSE@ AS pause_empty,
         @MINUTES@ AS minutes, 25 AS variance, 3 AS targets
), population AS (
  SELECT CASE WHEN bool_or(map='Survival_1') AND bool_and(connected_players IS NOT NULL)
              THEN sum(greatest(connected_players,0)) END AS players
  FROM dune.farm_state WHERE alive AND ready
), cfg AS (
  SELECT s.*, p.players, floor(extract(epoch FROM now())/(60.0*minutes)) AS slot
  FROM settings s CROSS JOIN population p
), bots AS (
  SELECT f.id, f.name, s.*,
         CASE f.name WHEN 'Atreides' THEN @ATREIDES@::numeric
                     WHEN 'Harkonnen' THEN @HARKONNEN@::numeric END AS pct
  FROM dune.factions f CROSS JOIN cfg s
  WHERE f.name IN ('Atreides','Harkonnen') AND s.side IN ('Both',f.name)
), active AS (
  SELECT d.term_id FROM dune.landsraad_decree_term d
  WHERE d.start_time <= now() AND now() < d.end_time
    AND d.winning_faction_id IS NULL
), board AS (
  SELECT t.* FROM dune.landsraad_tasks t JOIN active a USING(term_id)
  WHERE (SELECT count(*) FROM active)=1
), valid AS (
  SELECT term_id FROM board GROUP BY term_id
  HAVING count(*)=25 AND count(DISTINCT board_index)=25
     AND min(board_index)=0 AND max(board_index)=24
     AND count(*) FILTER (WHERE sysselraad)=0 AND count(*) FILTER (WHERE goal_amount>0)=25
), cells AS (
  SELECT b.id AS bot, b.name, b.pct, t.term_id, t.id AS task,
         t.board_index AS pos, t.house_name, t.goal_amount AS goal,
         t.winning_faction_id AS winner, t.completed,
         coalesce(c.amount,0) AS points,
         EXISTS (SELECT 1 FROM dune.landsraad_task_reveal_state r
                 WHERE r.task_id=t.id AND r.faction_id=b.id AND r.revealed) AS visible
  FROM bots b CROSS JOIN (board t JOIN valid v USING(term_id))
  LEFT JOIN dune.landsraad_task_faction_contributions c
    ON c.task_id=t.id AND c.faction_id=b.id
), lines AS (
  -- Count claimed cells across the entire board. Only visible targets may be selected.
  SELECT c.*, l.path,
    count(*) FILTER (WHERE winner=bot) OVER w AS ours,
    count(*) FILTER (WHERE winner<>bot) OVER w AS theirs
  FROM cells c CROSS JOIN LATERAL (VALUES
    ('row ' || (pos/5+1)), ('column ' || (pos%5+1)),
    (CASE WHEN pos IN (0,6,12,18,24) THEN 'main diagonal' END),
    (CASE WHEN pos IN (4,8,12,16,20) THEN 'other diagonal' END)
  ) l(path)
  WHERE l.path IS NOT NULL
  WINDOW w AS (PARTITION BY bot,path)
), choices AS (
  SELECT l.*, b.targets,b.slot,
    bool_or(ours=4) OVER w AS winning,
    count(*) FILTER (WHERE theirs=0) OVER w AS open_lines,
    CASE WHEN ours=4 THEN 5 WHEN theirs=4 THEN 4
         WHEN theirs=0 AND ours>0 THEN 3 WHEN theirs=0 THEN 2 ELSE 1 END AS priority
  FROM lines l JOIN bots b ON l.bot=b.id
  WHERE visible AND NOT completed AND winner IS NULL AND goal>0
    AND points>=0 AND points<goal
  WINDOW w AS (PARTITION BY bot,task)
), houses AS (
  SELECT DISTINCT ON (bot,task) *
  FROM choices WHERE @VICTORY@ OR NOT winning
  ORDER BY bot,task,priority DESC,ours DESC,path
), ranked AS (
  SELECT *, row_number() OVER (PARTITION BY bot ORDER BY priority DESC,
    CASE WHEN theirs=0 THEN ours ELSE 0 END DESC,
    open_lines DESC,points::numeric/goal DESC,pos) AS pick
  FROM houses
), shortlist AS (
  SELECT *, CASE pick WHEN 1 THEN 6 WHEN 2 THEN 3 ELSE 1 END AS weight
  FROM ranked WHERE pick<=targets
), split AS (
  SELECT *, weight::numeric/sum(weight) OVER (PARTITION BY bot) AS share
  FROM shortlist
), dice AS (
  SELECT b.*,v.term_id,
    decode(md5(concat_ws('/',v.term_id,b.id,b.slot)),'hex') AS rolls
  FROM bots b LEFT JOIN valid v ON true
), turns AS (
  SELECT d.*,
    CASE WHEN term_id IS NULL THEN 'No valid active board'
         WHEN players IS NULL THEN 'Game server or player count unavailable'
         WHEN pause_empty AND players=0 THEN 'Paused'
         WHEN get_byte(rolls,0)<51 THEN 'Idle'
         WHEN get_byte(rolls,0)>=230 THEN 'Burst'
         ELSE 'Regular' END AS mode,
    pct*(1+(get_byte(rolls,1)*2-255)*variance/25500.0) AS rate
  FROM dice d
), plan AS (
  SELECT t.name AS faction,t.term_id,t.players,t.mode,t.slot,t.minutes,
    r.pick,r.house_name,r.task,r.points,r.goal,r.priority,r.path,r.open_lines,
    CASE WHEN r.task IS NULL OR t.mode NOT IN ('Regular','Burst') THEN 0
         ELSE least(r.goal-r.points,round(r.goal*t.rate*r.share*
                 CASE WHEN t.mode='Burst' THEN 3 ELSE 1 END/100)) END AS delta
  FROM turns t LEFT JOIN split r ON r.bot=t.id
)
SELECT faction,term_id,players,mode,pick,
  to_timestamp((slot*minutes*60)::double precision) AT TIME ZONE 'UTC' AS turn_utc,
  replace(house_name,'DA_House','') AS house,
  CASE WHEN task IS NULL THEN 'No eligible target'
       WHEN priority=5 THEN 'Complete ' || path
       WHEN priority=4 THEN 'Block ' || path
       WHEN priority=3 THEN 'Extend ' || path
       WHEN priority=2 THEN 'Start a line (' || open_lines || ' open lines)'
       ELSE 'Contest remaining territory' END AS reason,
  points AS current_points,delta AS proposed_add,points+delta AS projected,goal
FROM plan ORDER BY faction,pick
'@
    $sql = $sql.Replace('@MINUTES@',[string][int]$Minutes).Replace('@VICTORY@',$Victory)
    $sql = $sql.Replace('@SIDE@',$sides[$Side]).Replace('@PAUSE@',$pause)
    $sql = $sql.Replace('@ATREIDES@',[string]$rates[$Atreides]).Replace('@HARKONNEN@',[string]$rates[$Harkonnen])
    $result = Invoke-DuneLandsraadQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows 7 -TimeoutSec 15
    if (-not $result.ok -or $result.truncated) {
        return @{ok=$false; error='Could not read the complete Landsraad board. Check the connection and game schema.'}
    }
    $rows = ConvertTo-DuneRowMaps -Result $result
    $expected = if ($sides[$Side] -eq 'Both') { 2 } else { 1 }
    if ($rows.Count -gt 6 -or @($rows | ForEach-Object { $_.faction } | Sort-Object -Unique).Count -ne $expected) {
        return @{ok=$false; error='Unexpected faction data. Preview unavailable.'}
    }
    return @{ok=$true; candidates=$rows}
}

# Inspect the existing v0.7 installation. Never invoke the bot or change its switches.
function Get-DuneRegentStatus {
    param([Parameter(Mandatory)][string]$Ip)
    $probe = @'
set -eu
test -f /usr/local/sbin/edrilia-bot || exit 1
test "$(sha256sum /usr/local/sbin/edrilia-bot | cut -d ' ' -f1)" = '1bcdc6b602f680aa79843eecba6cc4ea0bfd930170f266b954588b64a0b4eb27' || exit 1
host=off
scheduler=unknown
if test -f /etc/edrilia-bot-live; then host=on; fi
if rc-service crond status >/dev/null 2>&1 && crontab -l | grep -Fxq '* * * * * /usr/local/sbin/edrilia-bot tick >/dev/null 2>&1 # Edrilia-Landsraad-v0.4'; then
    scheduler=running
fi
printf '%s %s\n' "$host" "$scheduler"
'@
    $result = Invoke-DuneBackupShell -Ip $Ip -Script $probe -TimeoutSec 12
    if ($result.rc -ne 0 -or ([string]$result.out).Trim() -cnotmatch '^(on|off) (running|unknown)$') {
        return @{ok=$false; error='Could not verify an installed Regent v0.7 on the selected VM.'}
    }
    $hostLive = $Matches[1] -eq 'on'
    $scheduler = $Matches[2] -eq 'running'
    $sql = @'
SELECT jsonb_build_object(
  'revision',c.xmin::text,'side',c.side,'atreides_pct',coalesce(c.atreides_pct,c.pct),'harkonnen_pct',coalesce(c.harkonnen_pct,c.pct),
  'pause_empty',c.pause_empty,'minutes',c.minutes,'allow_win',c.allow_win,
  'live',c.live,'enabled',c.enabled,
  'ready',EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND map='Survival_1')
          AND NOT EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND connected_players IS NULL),
  'history',COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
      'term',h.term_id,'at',floor(extract(epoch FROM h.applied_at)*1000),
      'a',COALESCE(t.a,0),'h',COALESCE(t.h,0),'captures',t.captures
    ) ORDER BY h.applied_at DESC)
    FROM (SELECT term_id,applied_at,moves FROM edrilia_landsraad.history ORDER BY applied_at DESC LIMIT 12) h
    CROSS JOIN LATERAL (
      SELECT sum((m->>'proposed_add')::bigint) FILTER (WHERE m->>'faction'='Atreides') AS a,
             sum((m->>'proposed_add')::bigint) FILTER (WHERE m->>'faction'='Harkonnen') AS h,
             string_agg(m->>'house',', ') FILTER (WHERE (m->>'would_capture')::boolean) AS captures
      FROM jsonb_array_elements(h.moves) m
    ) t
  ),'[]'::jsonb)
) AS snapshot
FROM edrilia_landsraad.config c WHERE singleton AND difficulty='Normal' AND NOT scale_players
  AND targets=3 AND strategic AND defensive AND activity AND variance=25
  AND coalesce(atreides_pct,pct) IN (2,4,8,12,20) AND coalesce(harkonnen_pct,pct) IN (2,4,8,12,20)
  AND EXISTS (SELECT FROM pg_constraint WHERE conrelid='edrilia_landsraad.config'::regclass
              AND conname='edrilia_split_presets_v07')
'@
    $query = Invoke-DuneLandsraadQuery -Ip $Ip -Sql $sql -ReadOnly $true -MaxRows 2 -TimeoutSec 15
    if ($query.ok -and -not $query.truncated) {
        $rows = ConvertTo-DuneRowMaps -Result $query
        if ($rows.Count -eq 1 -and $rows[0]['snapshot']) {
            $data = ConvertFrom-Json -InputObject $rows[0]['snapshot'] -ErrorAction Stop
            return @{ok=$true; manage=$true; hostLive=$hostLive; scheduler=$scheduler; data=$data}
        }
    }
    return @{ok=$false; error='Could not read a compatible Regent v0.7 configuration and history.'}
}

function Test-DuneRegentRequest {
    param([string]$RequestText, [string]$Confirmation)
    if ($RequestText -cnotmatch '^(pause|save|enable|enable-victory):[0-9]{1,10}:[01]:[01]:(Atreides|Harkonnen|Both):(2|4|8|12|20):(2|4|8|12|20):(true|false):[1-9][0-9]{0,3}:(true|false)\z') { return $false }
    $fields = $RequestText.Split(':')
    if ($Confirmation -cne $fields[0] -or [int]$fields[8] -gt 1440) { return $false }
    if ($Confirmation -ceq 'enable') { return $fields[9] -ceq 'false' }
    if ($Confirmation -ceq 'enable-victory') { return $fields[9] -ceq 'true' }
    return $true
}

function Set-DuneRegentState {
    param([string]$Ip, [string]$RequestText, [string]$Confirmation)
    if (-not (Test-DuneRegentRequest $RequestText $Confirmation)) { throw 'Invalid Regent action.' }
    $before = Get-DuneRegentStatus -Ip $Ip
    $fields = $RequestText.Split(':')
    if (-not $before.ok -or $before.data.revision -cne $fields[1] -or
        [int]$before.hostLive -ne [int]$fields[2] -or [int]$before.data.live -ne [int]$fields[3]) {
        throw 'Regent state changed.'
    }
    # No transport retry on mutations. The only input is the validated settings tuple.
    $scriptText = @'
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
bin=/usr/local/sbin/edrilia-bot
armed=/etc/edrilia-bot-live
[[ -f "$bin" && ! -L "$bin" && "$(sha256sum "$bin" | cut -d ' ' -f1)" == 1bcdc6b602f680aa79843eecba6cc4ea0bfd930170f266b954588b64a0b4eb27 ]] || exit 1
bg=$(sed -n 's/^bg=//p' "$bin")
[[ "$bg" =~ ^[a-z0-9-]+$ ]] || exit 1
[[ "$1" =~ ^(pause|save|enable|enable-victory):[0-9]{1,10}:[01]:[01]:(Atreides|Harkonnen|Both):(2|4|8|12|20):(2|4|8|12|20):(true|false):[1-9][0-9]{0,3}:(true|false)$ ]] || exit 1
IFS=: read -r op rev host live side a h pause minutes win <<< "$1"
(( minutes <= 1440 )) || exit 1
db(){
 timeout 15 k3s kubectl exec -i -n "funcom-seabass-$bg" "$bg-db-dbdepl-sts-0" -- psql -X -qAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -p 15432 -U dune -d dune
}
mkdir /run/regent-dst.lock
trap 'rmdir /run/regent-dst.lock' EXIT
actual=0
if [[ -f "$armed" ]]; then actual=1; fi
[[ "$host" == "$actual" ]] || exit 1
# Confirm the exact saved row and v0.7 schema on the bot's own database.
guard="singleton AND xmin::text='$rev' AND live=($live=1)
 AND EXISTS (SELECT FROM pg_constraint WHERE conrelid='edrilia_landsraad.config'::regclass AND conname='edrilia_split_presets_v07')"
if [[ "$op" == pause ]]; then
 [[ "$(db <<< "SELECT 1 FROM edrilia_landsraad.config WHERE $guard;")" == 1 ]] || exit 1
 "$bin" disable </dev/null >/dev/null
else
 [[ "$host" == "$live" ]] || exit 1
 guard="$guard AND enabled AND difficulty='Normal' AND NOT scale_players AND targets=3
 AND strategic AND defensive AND activity AND variance=25
 AND EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND map='Survival_1')
 AND NOT EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND connected_players IS NULL)
 AND EXISTS (SELECT FROM edrilia_landsraad.preview WHERE term_id IS NOT NULL AND players IS NOT NULL)"
 if [[ "$op" == save ]]; then
   rates="atreides_pct=$a,harkonnen_pct=$h"
   if [[ "$a" == "$h" ]]; then rates="pct=$a,atreides_pct=NULL,harkonnen_pct=NULL"; fi
   # Pause the database and save in one conditional write. Never arm on save.
   result=$(db <<SQL
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='8s';
UPDATE edrilia_landsraad.config SET live=false,side='$side',$rates,
 minutes=$minutes,pause_empty=$pause,allow_win=$win WHERE $guard RETURNING 1;
COMMIT;
SQL
)
   [[ "$result" == 1 ]] || exit 1
   rm -f "$armed"
 else
   [[ "$live" == 0 && "$op:$win" =~ ^(enable:false|enable-victory:true)$ ]] || exit 1
   result=$(db <<< "SELECT 1 FROM edrilia_landsraad.config WHERE $guard
     AND side='$side' AND coalesce(atreides_pct,pct)=$a AND coalesce(harkonnen_pct,pct)=$h
     AND pause_empty=$pause AND minutes=$minutes AND allow_win=$win;")
   [[ "$result" == 1 ]] || exit 1
   if [[ "$win" == true ]]; then
     DST_REVISION="$rev" "$bin" enable-victory CONFIRM </dev/null >/dev/null
   else
     DST_REVISION="$rev" "$bin" enable-live </dev/null >/dev/null
   fi
 fi
fi
echo REGENT_OK
'@
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($scriptText -replace "`r",'')))
    $remote = "base64 -d | sudo -n bash -s -- '$RequestText'"
    $reply = Invoke-V6Ssh -Ip $Ip -Cmd $remote -StdinData ($payload + "`n") -TimeoutSec 45 -SeparateStreams
    if ($reply.exitCode -ne 0 -or ([string]$reply.stdout).Trim() -cne 'REGENT_OK') {
        throw 'Regent action not confirmed.'
    }
    $after = Get-DuneRegentStatus -Ip $Ip
    $expected = $Confirmation -cin @('enable','enable-victory')
    if (-not $after.ok -or $after.hostLive -ne $expected -or $after.data.live -ne $expected) {
        throw 'Regent switches not confirmed.'
    }
    return $after
}
