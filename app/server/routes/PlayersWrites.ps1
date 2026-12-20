# PlayersWrites.ps1 — v11.5.9 player write routes ported from the reference implementation.
# Wires Phase C/D/E/F endpoints onto the HTTP server. All routes use
# Invoke-DunePlayerWriteRoute + Get-DuneBodyInt/Value from routes/GameplayPlayers.ps1.

# ---------------------------------------------------------------------------
# §3 — Items / inventory
# ---------------------------------------------------------------------------

Register-DuneRoute -Method POST -Path '/api/gameplay/players/codex/grant' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        $ids = @(Get-DuneBodyValue -Body $body -Name 'ids')
        $confirm = [string](Get-DuneBodyValue -Body $body -Name 'confirm')
        if ($null -eq $account -or $account -le 0) { throw 'A current character account is required.' }
        $null = Get-DuneCodexSelection -Ids $ids
        Invoke-WithDuneLock -Name 'codex-grants' -Script {
            Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
                param($ip,$world) Invoke-DunePlayerCodexGrant -Ip $ip -World $world -AccountId $account -Ids $ids -Confirm $confirm
            }
        }
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/gameplay/players/unlock-testing-stations' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $controller = Get-DuneBodyInt -Body $body -Name 'controller_id'
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        $station = [string](Get-DuneBodyValue -Body $body -Name 'station')
        $confirm = [string](Get-DuneBodyValue -Body $body -Name 'confirm')
        if ($null -eq $pawn -or $pawn -le 0 -or $null -eq $controller -or $controller -le 0 -or $null -eq $account -or $account -le 0 -or $confirm -cne 'UNLOCK TESTING STATIONS') {
            Write-DuneError -Response $res -Status 400 -Message 'Confirm the unlock for a current selected character.'; return
        }
        $challengeLevel = 999
        if ($null -ne (Get-DuneBodyValue -Body $body -Name 'challenge_level')) {
            $challengeLevel = Get-DuneBodyInt -Body $body -Name 'challenge_level'
            if ($null -eq $challengeLevel -or $challengeLevel -lt 1 -or $challengeLevel -gt 999) {
                Write-DuneError -Response $res -Status 400 -Message 'Choose a whole challenge level from 1 to 999.'; return
            }
        }
        $world = Get-DuneSelectedNextGenWorld $req
        $null = @(Get-DuneTestingStationSelection -Station $station)
        Invoke-DunePlayerWriteRoute -Response $res -World $world -Action {
            param($ip,$world)
            Invoke-DunePlayerUnlockTestingStations -Ip $ip -World $world -PawnId $pawn -ControllerId $controller -AccountId $account -Station $station -ChallengeLevel $challengeLevel
        }
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

# POST /api/gameplay/players/give-items  { pawn_id, items:[{template,qty,quality}], allow_overflow? }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/give-items' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $items = Get-DuneBodyValue -Body $body -Name 'items'
        $fls = [string](Get-DuneBodyValue -Body $body -Name 'fls_id')
        # Drop-to-ground (overflow) defaults ON so a full inventory never silently
        # swallows kit parts; pass allow_overflow=false explicitly to opt out.
        $ovRaw = Get-DuneBodyValue -Body $body -Name 'allow_overflow'
        $overflow = if ($null -eq $ovRaw) { $true } else { [bool]$ovRaw }
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        if ($null -eq $items) { Write-DuneError -Response $res -Status 400 -Message 'items[] is required.'; return }
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            $batch = Invoke-DuneNextGenGiveItems -World $world -PawnId $pawn -Items $items -AllowOverflow $overflow
            if (-not $batch.ok) {
                $status = if ($batch.status) { $batch.status } else { 409 }
                Write-DuneError -Response $res -Status $status -Message $batch.message
                return
            }
            Write-DuneJson -Response $res -Body @{ok=$true;message=$batch.message;result=@{
                ok=$true;message=$batch.message;results=$batch.results;failures=$batch.failures;total=$batch.total
            }}
            return
        }
        Invoke-DunePlayerWriteRoute -Response $res -Action { param($ip) Invoke-DunePlayerGiveItemsBulk -Ip $ip -PawnId $pawn -Items $items -FlsId $fls -AllowOverflow $overflow }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Give items failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-house-swatches  { pawn_id, account_id, kind? }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-house-swatches' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        $kind = [string](Get-DuneBodyValue -Body $body -Name 'kind')
        if ([string]::IsNullOrWhiteSpace($kind)) { $kind = 'all' }
        if ($kind -notin @('all','placeables')) { Write-DuneError -Response $res -Status 400 -Message 'kind must be all or placeables.'; return }
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        if ($null -eq $account -or $account -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            Invoke-DunePlayerGrantHouseSwatches -Ip $ip -World $world -PawnId $pawn -AccountId $account -Kind $kind
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant House Swatches failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-building-sets { pawn_id, account_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-building-sets' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        if ($null -eq $account -or $account -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            Invoke-DunePlayerGrantBuildingSets -Ip $ip -World $world -PawnId $pawn -AccountId $account
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant building sets failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-skins { pawn_id, account_id, kind: armor | weapon | vehicle | dyes }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-skins' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        $kind = [string](Get-DuneBodyValue -Body $body -Name 'kind')
        if ($kind -notin @('armor','weapon','vehicle','dyes')) { Write-DuneError -Response $res -Status 400 -Message 'kind must be armor, weapon, vehicle or dyes.'; return }
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        if ($null -eq $account -or $account -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            Invoke-DunePlayerGrantSkins -Ip $ip -World $world -PawnId $pawn -AccountId $account -Kind $kind
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant skins failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/repair-gear  { pawn_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/repair-gear' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            _Load-DuneProgressionNodesCatalog
            $types = @($script:DuneProgressionNodesCatalog.repairGearInventoryTypes | ForEach-Object { [int]$_ })
            $result = Invoke-DuneNextGenRepairItems -World $world -Selection @{pawn=$pawn;inventoryTypes=$types}
            Write-DuneJson -Response $res -Body @{ok=$true;message=$result.message;result=$result}
            return
        }
        Invoke-DunePlayerWriteRoute -Response $res -Action { param($ip) Invoke-DunePlayerRepairGear -Ip $ip -PawnId $pawn }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Repair gear failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/repair-orphaned-building-pieces  { pawn_id }
# 2026-09-22: removes the six Gunner/Sentinel building-set piece ids a same-day
# Funcom patch orphaned (see Invoke-DunePlayerRepairOrphanedBuildingPieces).
# Offline-only.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/repair-orphaned-building-pieces' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerRepairOrphanedBuildingPieces -Ip $ip -World $world -PawnId $pawn }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Repair orphaned building pieces failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/max-augment-attributes  { pawn_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/max-augment-attributes' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerMaxAugmentAttributes -Ip $ip -World $world -PawnId $pawn }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Max augment attributes failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/restore-destroyed  { pawn_id }
# Sister of repair-gear that targets items where CurrentDurability is 0 or NULL
# (Chopper's "completely dead" case). Same gear-slot scope. Re-seeds durability
# stats; also grafts the FItemStackAndDurabilityStats block when missing.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/restore-destroyed' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        if ($null -eq $pawn -or $pawn -le 0) { Write-DuneError -Response $res -Status 400 -Message 'pawn_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerRestoreDestroyedGear -Ip $ip -World $world -PawnId $pawn }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Restore destroyed failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# §4 — Vehicles
# ---------------------------------------------------------------------------

# POST /api/gameplay/players/repair-vehicle  { vehicle_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/repair-vehicle' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $vid = Get-DuneBodyInt -Body $body -Name 'vehicle_id'
        if ($null -eq $vid -or $vid -le 0) { Write-DuneError -Response $res -Status 400 -Message 'vehicle_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DuneVehicleRepair -Ip $ip -World $world -VehicleId $vid }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Repair vehicle failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/refuel-vehicle  { vehicle_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/refuel-vehicle' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $vid = Get-DuneBodyInt -Body $body -Name 'vehicle_id'
        if ($null -eq $vid -or $vid -le 0) { Write-DuneError -Response $res -Status 400 -Message 'vehicle_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DuneVehicleRefuel -Ip $ip -World $world -VehicleId $vid }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Refuel vehicle failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# §5 — Teleport (offline path; online path deferred to RMQ phase)
# ---------------------------------------------------------------------------

# POST /api/gameplay/players/teleport-to-player  { source_pawn_id, target_pawn_id, partition_id? }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/teleport-to-player' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $src = Get-DuneBodyInt -Body $body -Name 'source_pawn_id'
        $tgt = Get-DuneBodyInt -Body $body -Name 'target_pawn_id'
        $partN = Get-DuneBodyInt -Body $body -Name 'partition_id'
        if ($null -eq $src -or $src -le 0) { Write-DuneError -Response $res -Status 400 -Message 'source_pawn_id is required.'; return }
        if ($null -eq $tgt -or $tgt -le 0) { Write-DuneError -Response $res -Status 400 -Message 'target_pawn_id is required.'; return }
        $partition = if ($null -eq $partN) { $null } else { [Nullable[long]]([long]$partN) }
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            try {
                $result = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action player-teleport -Payload @{
                    source=[long]$src; target=[long]$tgt; partition=$partition
                }
                Write-DuneJson -Response $res -Body @{ok=$true;message=$result.message;result=$result}
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        Invoke-DunePlayerWriteRoute -Response $res -Action { param($ip) Invoke-DunePlayerTeleportToPlayer -Ip $ip -SourcePawnId $src -TargetPawnId $tgt -PartitionId $partition }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Teleport failed: $($_.Exception.Message)"
    }
}

# GET /api/gameplay/players/teleport-destinations  (named maps/hubs for the UI)
Register-DuneRoute -Method GET -Path '/api/gameplay/players/teleport-destinations' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $dests = Get-DuneTeleportDestinations
        Write-DuneJson -Response $res -Body @{ destinations = @($dests); total = @($dests).Count; source = 'catalog' }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Teleport destinations failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/teleport-to-location  { account_id, destination }
# Offline-only: writes the player's partition + location (RAM-authoritative while
# connected). Moves the player to a named map/hub from the destination catalog.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/teleport-to-location' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $dest = [string](Get-DuneBodyValue -Body $body -Name 'destination')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $dest) { Write-DuneError -Response $res -Status 400 -Message 'destination is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            if (-not $world) {
                $off = Test-DunePlayerOfflineByAccount -Ip $ip -AccountId $acc
                if (-not $off.ok) {
                    return @{ ok = $false; error = "Player must be offline to teleport to a location. $($off.reason)" }
                }
            }
            Invoke-DunePlayerTeleportToLocation -Ip $ip -AccountId $acc -Destination $dest -World $world
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Teleport to location failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/set-respawn  { account_id, destination }
# Offline-only: adds a respawn point at a named destination (non-destructive -
# the player's existing respawn points are preserved).
Register-DuneRoute -Method POST -Path '/api/gameplay/players/set-respawn' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $dest = [string](Get-DuneBodyValue -Body $body -Name 'destination')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $dest) { Write-DuneError -Response $res -Status 400 -Message 'destination is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            if (-not $world) {
                $off = Test-DunePlayerOfflineByAccount -Ip $ip -AccountId $acc
                if (-not $off.ok) {
                    return @{ ok = $false; error = "Player must be offline to set a respawn point. $($off.reason)" }
                }
            }
            Invoke-DunePlayerSetRespawn -Ip $ip -AccountId $acc -Destination $dest -World $world
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Set respawn failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# §6 — Progression / journey / contracts / jobs / codex / tutorials
# ---------------------------------------------------------------------------

# POST /api/gameplay/players/progression-unlock  { actor_id, faction, preset }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/progression-unlock' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $aid = Get-DuneBodyInt -Body $body -Name 'actor_id'
        $fac = [string](Get-DuneBodyValue -Body $body -Name 'faction')
        $pre = [string](Get-DuneBodyValue -Body $body -Name 'preset')
        if ($null -eq $aid -or $aid -le 0) { Write-DuneError -Response $res -Status 400 -Message 'actor_id is required.'; return }
        if (-not $fac) { Write-DuneError -Response $res -Status 400 -Message 'faction is required (atreides|harkonnen).'; return }
        if (-not $pre) { Write-DuneError -Response $res -Status 400 -Message 'preset is required (ch3_start|rank19_eligible|rank20).'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerProgressionUnlock -Ip $ip -World $world -ActorId $aid -Faction $fac -Preset $pre }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Progression unlock failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/progression-reverse  { actor_id, faction, preset }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/progression-reverse' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $aid = Get-DuneBodyInt -Body $body -Name 'actor_id'
        $fac = [string](Get-DuneBodyValue -Body $body -Name 'faction')
        $pre = [string](Get-DuneBodyValue -Body $body -Name 'preset')
        if ($null -eq $aid -or $aid -le 0) { Write-DuneError -Response $res -Status 400 -Message 'actor_id is required.'; return }
        if (-not $fac) { Write-DuneError -Response $res -Status 400 -Message 'faction is required.'; return }
        if (-not $pre) { Write-DuneError -Response $res -Status 400 -Message 'preset is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerProgressionReverse -Ip $ip -World $world -ActorId $aid -Faction $fac -Preset $pre }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Progression reverse failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/faction/reset  { account_id, faction, deep? }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/faction/reset' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $fac = [string](Get-DuneBodyValue -Body $body -Name 'faction')
        $deepRaw = Get-DuneBodyValue -Body $body -Name 'deep'
        $deep = [bool]$deepRaw
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $fac) { Write-DuneError -Response $res -Status 400 -Message 'faction is required (atreides|harkonnen|both).'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to reset faction. $($off.reason)" } }
            Invoke-DunePlayerResetFaction -Ip $ip -World $world -AccountId $acc -Faction $fac -Deep $deep
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Reset faction failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/fresh-start/snapshot  { account_id }
# Capture the character's building sets/pieces + cosmetics to the snapshot store
# (keyed by name). Run BEFORE the player deletes their character in-game.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/fresh-start/snapshot' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        $world = Get-DuneSelectedNextGenWorld $req
        $action = {
            param($ip,$world)
            Invoke-DunePlayerSnapshotBuilds -Ip $ip -World $world -AccountId $acc
        }
        if ($world) {
            Invoke-WithDuneLock -Name "fresh-start-$world" -Script {
                Invoke-DunePlayerWriteRoute -Response $res -World $world -Action $action
            }
        } else {
            Invoke-DunePlayerWriteRoute -Response $res -Action $action
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Snapshot builds failed: $($_.Exception.Message)"
    }
}

# GET /api/gameplay/players/fresh-start/snapshots-path  -> disk path of the
# snapshots JSON, so Settings can render it + open the folder in Explorer.

Register-DuneRoute -Method GET -Path '/api/gameplay/players/fresh-start/snapshots-path' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $path = Get-DuneFreshStartSnapshotPath -World (Get-DuneSelectedNextGenWorld $req)
        $folder = Split-Path -Parent $path
        Write-DuneJson -Response $res -Body @{ ok = $true; file = $path; folder = $folder; exists = (Test-Path -LiteralPath $path) }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Snapshot path failed: $($_.Exception.Message)"
    }
}

# GET /api/gameplay/players/fresh-start/snapshots  -> saved snapshot metadata
Register-DuneRoute -Method GET -Path '/api/gameplay/players/fresh-start/snapshots' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $list = Get-DuneFreshStartSnapshotList -World (Get-DuneSelectedNextGenWorld $req)
        Write-DuneJson -Response $res -Body @{ ok = $true; snapshots = @($list) }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "List snapshots failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/fresh-start/restore  { name }
# Grant a saved snapshot's building sets + cosmetics onto the current live
# character with that name (the recreated one). Offline-only (checked in-helper).
Register-DuneRoute -Method POST -Path '/api/gameplay/players/fresh-start/restore' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $characterName = [string](Get-DuneBodyValue -Body $body -Name 'name')
        if (-not $characterName) { Write-DuneError -Response $res -Status 400 -Message 'name is required.'; return }
        $world = Get-DuneSelectedNextGenWorld $req
        $action = {
            param($ip,$world)
            Invoke-DunePlayerRestoreBuilds -Ip $ip -World $world -Name $characterName -SkipNpe $false
        }
        if ($world) {
            Invoke-WithDuneLock -Name "fresh-start-$world" -Script {
                Invoke-DunePlayerWriteRoute -Response $res -World $world -Action $action
            }
        } else {
            Invoke-DunePlayerWriteRoute -Response $res -Action $action
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Restore builds failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/fresh-start/restore-skip-npe  { name }
# Same as /fresh-start/restore but ALSO marks the tutorial as completed on the
# restored character (Fresh Start + No NPE variant). Offline-only.

Register-DuneRoute -Method POST -Path '/api/gameplay/players/fresh-start/restore-skip-npe' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $characterName = [string](Get-DuneBodyValue -Body $body -Name 'name')
        if (-not $characterName) { Write-DuneError -Response $res -Status 400 -Message 'name is required.'; return }
        $world = Get-DuneSelectedNextGenWorld $req
        $action = {
            param($ip,$world)
            Invoke-DunePlayerRestoreBuilds -Ip $ip -World $world -Name $characterName -SkipNpe $true
        }
        if ($world) {
            Invoke-WithDuneLock -Name "fresh-start-$world" -Script {
                Invoke-DunePlayerWriteRoute -Response $res -World $world -Action $action
            }
        } else {
            Invoke-DunePlayerWriteRoute -Response $res -Action $action
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Restore builds (+ skip NPE) failed: $($_.Exception.Message)"
    }
}

function Test-DuneNextGenStoryCharacterOffline {
    param([string]$World, [long]$AccountId)
    $sql = "SELECT id FROM dune.player_state WHERE account_id=$AccountId::bigint AND online_status::text='Offline';"
    $result = Invoke-DuneProgressionQuery -World $World -Sql $sql -ReadOnly $true -MaxRows 2 -TimeoutSec 10
    return $result.ok -and $result.rowCount -eq 1
}

# POST /api/gameplay/players/progression/apply-preset  { account_id, preset_id, include_contracts }

Register-DuneRoute -Method POST -Path '/api/gameplay/players/progression/apply-preset' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        # NOTE: do NOT name this $pid — $PID is a PowerShell read-only automatic
        # variable (and AllScope), so $pid = ... throws "Cannot overwrite variable
        # PID because it is read-only or constant." See issue: Apply preset failed.
        $presetId = [string](Get-DuneBodyValue -Body $body -Name 'preset_id')
        $includeContracts = Get-DuneBodyValue -Body $body -Name 'include_contracts'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $presetId) { Write-DuneError -Response $res -Status 400 -Message 'preset_id is required.'; return }
        if ($null -ne $includeContracts -and $includeContracts -isnot [bool]) {
            Write-DuneError -Response $res -Status 400 -Message 'include_contracts must be true or false.'; return
        }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            # Offline-only: completing journey nodes writes journey_story_node rows,
            # the pawn TechKnowledge recipe blob, and reward tags - all RAM-authoritative
            # while the player is connected, so an online edit is overwritten on logout.
            if ($world) {
                if (-not (Test-DuneNextGenStoryCharacterOffline -World $world -AccountId $acc)) {
                    return @{ok=$false; error='The matching character must be offline before applying the progression preset.'}
                }
                return Invoke-DunePlayerApplyProgressionPreset -World $world -AccountId $acc -PresetId $presetId -IncludeContracts:([bool]$includeContracts)
            }
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to apply a progression preset. $($off.reason)" }
            }
            Invoke-DunePlayerApplyProgressionPreset -Ip $ip -AccountId $acc -PresetId $presetId -IncludeContracts:([bool]$includeContracts)
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Apply preset failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/journey/complete  { account_id, node_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/journey/complete' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $node = [string](Get-DuneBodyValue -Body $body -Name 'node_id')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $node) { Write-DuneError -Response $res -Status 400 -Message 'node_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            # Offline-only: same RAM-authoritative journey/TechKnowledge writes as the
            # preset path - an online edit is overwritten when the player logs out.
            if (-not $world) {
                $off = Test-DunePlayerOfflineByAccount -Ip $ip -AccountId $acc
                if (-not $off.ok) {
                    return @{ ok = $false; error = "Player must be offline to complete a journey node. $($off.reason)" }
                }
            }
            Invoke-DunePlayerCompleteJourneyNode -Ip $ip -World $world -AccountId $acc -NodeId $node
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Complete journey failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/journey/reset  { account_id, node_id? }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/journey/reset' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $node = [string](Get-DuneBodyValue -Body $body -Name 'node_id')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            if ($node) { Invoke-DunePlayerResetJourneyNode -Ip $ip -World $world -AccountId $acc -NodeId $node }
            else { Invoke-DunePlayerResetJourneyNodes -Ip $ip -World $world -AccountId $acc }
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Reset journey failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/journey/reset-story — offline, preserves skills and tech.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/journey/reset-story' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            Invoke-DunePlayerWipeJourneyNodes -Ip $ip -World $world -AccountId $acc -KeepNpeCompleted
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Story-only reset failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/journey/wipe  { account_id } — offline only
Register-DuneRoute -Method POST -Path '/api/gameplay/players/journey/wipe' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerWipeJourneyNodes -Ip $ip -World $world -AccountId $acc }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Wipe journey failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/contract/complete  { account_id, contract_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/contract/complete' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $cid = [string](Get-DuneBodyValue -Body $body -Name 'contract_id')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $cid) { Write-DuneError -Response $res -Status 400 -Message 'contract_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerCompleteContracts -Ip $ip -World $world -AccountId $acc -ContractIds @($cid) }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Complete contract failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/contracts/complete  { account_id, contract_ids:[..] }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/contracts/complete' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $ids = Get-DuneBodyValue -Body $body -Name 'contract_ids'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $ids -or @($ids).Count -eq 0) { Write-DuneError -Response $res -Status 400 -Message 'contract_ids[] is required.'; return }
        $arr = @($ids | ForEach-Object { [string]$_ })
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerCompleteContracts -Ip $ip -World $world -AccountId $acc -ContractIds $arr }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Complete contracts failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/contracts/reverse  { account_id, contract_ids:[..] }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/contracts/reverse' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $ids = Get-DuneBodyValue -Body $body -Name 'contract_ids'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $ids -or @($ids).Count -eq 0) { Write-DuneError -Response $res -Status 400 -Message 'contract_ids[] is required.'; return }
        $arr = @($ids | ForEach-Object { [string]$_ })
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerReverseContracts -Ip $ip -World $world -AccountId $acc -ContractIds $arr }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Reverse contracts failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/unlock-trainer  { account_id, job }
# Offline-only: skill grants write to the character's FLevelComponent in Postgres,
# but the map pod holds the authoritative copy in RAM while the player is online.
# If they're online when we write, the pod flushes its RAM state on logout and
# overwrites our grants. Same class of issue as Fill Base Water (#221).
Register-DuneRoute -Method POST -Path '/api/gameplay/players/unlock-trainer' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $job = [string](Get-DuneBodyValue -Body $body -Name 'job')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $job) { Write-DuneError -Response $res -Status 400 -Message 'job is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to unlock trainers. $($off.reason)" }
            }
            Invoke-DunePlayerUnlockTrainer -Ip $ip -World $world -AccountId $acc -Job $job
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Unlock trainer failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/unlock-main-quest  { account_id, quest }
# Offline-only: same FLevelComponent RAM-authority issue as unlock-trainer.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/unlock-main-quest' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $quest = [string](Get-DuneBodyValue -Body $body -Name 'quest')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $quest) { Write-DuneError -Response $res -Status 400 -Message 'quest is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            if ($world) {
                if (-not (Test-DuneNextGenStoryCharacterOffline -World $world -AccountId $acc)) {
                    return @{ok=$false; error='The matching character must be offline before unlocking a main quest.'}
                }
                return Invoke-DunePlayerUnlockMainQuest -World $world -AccountId $acc -Quest $quest
            }
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to unlock main quests. $($off.reason)" }
            }
            Invoke-DunePlayerUnlockMainQuest -Ip $ip -AccountId $acc -Quest $quest
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Unlock main quest failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-job-skills  { account_id, job }
# Offline-only: same FLevelComponent RAM-authority issue as unlock-trainer.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-job-skills' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $job = [string](Get-DuneBodyValue -Body $body -Name 'job')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $job) { Write-DuneError -Response $res -Status 400 -Message 'job is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to grant job skills. $($off.reason)" }
            }
            Invoke-DunePlayerGrantJobSkills -Ip $ip -World $world -AccountId $acc -Job $job
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant job skills failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/reset-job-skills  { account_id, job }
# Offline-only: same FLevelComponent RAM-authority issue as unlock-trainer.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/reset-job-skills' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $job = [string](Get-DuneBodyValue -Body $body -Name 'job')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $job) { Write-DuneError -Response $res -Status 400 -Message 'job is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to reset job skills. $($off.reason)" }
            }
            Invoke-DunePlayerResetJobSkills -Ip $ip -World $world -AccountId $acc -Job $job
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Reset job skills failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/set-starter-class  { account_id, job }
# Offline-only: same FLevelComponent RAM-authority issue as unlock-trainer.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/set-starter-class' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        $job = [string](Get-DuneBodyValue -Body $body -Name 'job')
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        if (-not $job) { Write-DuneError -Response $res -Status 400 -Message 'job is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) {
                return @{ ok = $false; error = "Player must be offline to set starter class. $($off.reason)" }
            }
            Invoke-DunePlayerSetStarterClass -Ip $ip -World $world -AccountId $acc -Job $job
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Set starter class failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/delete-tutorials  { account_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/delete-tutorials' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerDeleteTutorials -Ip $ip -World $world -AccountId $acc }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Delete tutorials failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/wipe-codex  { account_id }
Register-DuneRoute -Method POST -Path '/api/gameplay/players/wipe-codex' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action { param($ip,$world) Invoke-DunePlayerWipeCodex -Ip $ip -World $world -AccountId $acc }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Wipe codex failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-all-skills  { account_id }
# Grants every skill in the bundled catalog on the character. Offline-only.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-all-skills' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to grant skills. $($off.reason)" } }
            Invoke-DunePlayerGrantAllSkills -Ip $ip -World $world -AccountId $acc
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant all skills failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/players/grant-all-tech  { account_id }
# Marks every buildable patent + crafting recipe + starter group in the bundled
# catalog as Purchased on the character's Intel terminal. Offline-only.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/grant-all-tech' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acc = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acc -or $acc -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            $off = Test-DunePlayerOfflineByAccount -Ip $ip -World $world -AccountId $acc
            if (-not $off.ok) { return @{ ok = $false; error = "Player must be offline to grant tech recipes. $($off.reason)" } }
            Invoke-DunePlayerGrantAllTech -Ip $ip -World $world -AccountId $acc
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Grant all tech recipes failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# §10 — Storage owner debug (read-only)
# ---------------------------------------------------------------------------

# GET /api/gameplay/storage/owner-debug?id=<placeable_id>
Register-DuneRoute -Method GET -Path '/api/gameplay/storage/owner-debug' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $idStr = Get-DuneQ $req 'id'
        $id = 0L
        [void][Int64]::TryParse($idStr, [ref]$id)
        if ($id -le 0) { Write-DuneError -Response $res -Status 400 -Message 'id (placeable id) is required.'; return }
        $ctx = Get-DuneDbContext
        if (-not $ctx.ok) { Write-DuneError -Response $res -Status 503 -Message $ctx.message; return }
        $r = Get-DuneStorageOwnerDebug -Ip $ctx.ip -PlaceableId $id
        if (-not $r.ok) { Write-DuneError -Response $res -Status 503 -Message $r.error; return }
        Write-DuneJson -Response $res -Body @{ ok = $true; placeable_id = $id; debug = $r.result; source = 'live' }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Owner debug failed: $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------------
# §7 refine — Account/identity: update-tags (add+remove delta)
# ---------------------------------------------------------------------------

# POST /api/gameplay/players/update-tags  { account_id, add?[], remove?[] }
# Mirrors the reference implementation cmdUpdatePlayerTags (calls dune.update_player_tags proc
# so server-side triggers fire). Separate from POST /tags (overwrite model)
# which is kept for back-compat.
Register-DuneRoute -Method POST -Path '/api/gameplay/players/update-tags' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $acct = Get-DuneBodyInt -Body $body -Name 'account_id'
        if ($null -eq $acct -or $acct -le 0) { Write-DuneError -Response $res -Status 400 -Message 'account_id is required.'; return }
        $add  = @(Get-DuneBodyValue -Body $body -Name 'add')
        $rem  = @(Get-DuneBodyValue -Body $body -Name 'remove')
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world) Invoke-DunePlayerUpdateTags -Ip $ip -World $world -AccountId ([long]$acct) -Add $add -Remove $rem
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Update tags failed: $($_.Exception.Message)"
    }
}
Register-DuneRoute -Method POST -Path '/api/gameplay/players/reviewed-customization' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $pawn = Get-DuneBodyInt -Body $body -Name 'pawn_id'
        $controller = Get-DuneBodyInt -Body $body -Name 'controller_id'
        $account = Get-DuneBodyInt -Body $body -Name 'account_id'
        $id = [string](Get-DuneBodyValue -Body $body -Name 'customizationId')
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world -and $routeParams -and $routeParams['portalAccountRole'] -eq 'owner' -and $req.PSObject.Properties['DunePortalWorld'] -and
            -not $id.StartsWith('appearance:', [StringComparison]::Ordinal) -and
            $id -cnotin @('ObservedCharacterSwatches','ObservedGearAppearances')) {
            Write-DuneError -Response $res -Status 403 -Message 'Choose a character appearance or swatch in the NextGen portal.'
            return
        }
        if ((Get-DuneBodyValue -Body $body -Name 'checkOnly') -eq $true) {
            $statusSql = Get-DuneReviewedGrantStatusSql $pawn $controller $account $id
            Invoke-DunePlayerWriteRoute -Response $res -World $world -Action {
                param($ip,$world)
                $result = Invoke-DuneReviewedGrantQuery -Ip $ip -World $world -Sql $statusSql -ReadOnly -TimeoutSec 30
                $rows = ConvertTo-DuneRowMaps -Result $result
                if (-not $result.ok -or $rows.Count -ne 1) { return @{ok=$false;error='Character grant counts are unavailable.'} }
                # Assign the parsed array before enumerating it. Windows PowerShell
                # otherwise serializes the pipeline array's ETS wrapper as value/Count.
                $entries = ConvertFrom-Json -InputObject ([string]$rows[0]['entries_json']) -ErrorAction Stop
                $remaining = [int]$rows[0]['total']-[int]$rows[0]['owned']
                $reissuable = if ($rows[0].ContainsKey('grantable')) { [int]$rows[0]['grantable']-$remaining } else { 0 }
                return @{ok=$true;total=[int]$rows[0]['total'];owned=[int]$rows[0]['owned'];remaining=$remaining;reissuable=$reissuable;entries=@($entries)}
            }
            return
        }
        if ([string](Get-DuneBodyValue -Body $body -Name 'confirm') -cne 'GRANT REVIEWED CUSTOMIZATION') { throw 'Confirm the selected customization.' }
        $null = Get-DuneReviewedCustomization -CustomizationId $id
        Invoke-DunePlayerWriteRoute -Response $res -World $world -Action {
            param($ip,$world)
            Invoke-DunePlayerReviewedCustomization -Ip $ip -World $world -PawnId $pawn -ControllerId $controller -AccountId $account -CustomizationId $id
        }
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}
