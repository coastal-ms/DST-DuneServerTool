# Coriolis Admin routes — v11.5.7
#
# Endpoints for inspecting and setting Coriolis storm seeds. Mounted under
# /api/gameplay/coriolis/* so it lives next to the existing Gameplay admin
# surface (no separate admin tab needed).

# GET /api/gameplay/coriolis/seeds  → current seeds
Register-DuneRoute -Method GET -Path '/api/gameplay/coriolis/seeds' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $source = 'demo'; $payload = $null; $liveError = $null
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world -and -not (Test-DuneDemoRequested $req)) {
            $payload = Get-DuneCoriolisSeedsLive -World $world
            if (-not $payload.ok) { Write-DuneError -Response $res -Status 503 -Message $payload.error; return }
            $source = 'live'
        } elseif (-not (Test-DuneDemoRequested $req)) {
            $ctx = Get-DuneDbContext
            if ($ctx.ok) {
                $live = Get-DuneCoriolisSeedsLive -Ip $ctx.ip
                if ($live.ok) { $payload = $live; $source = if ($live.unsupported) { 'demo' } else { 'live' } }
                else { $liveError = $live.error }
            } else { $liveError = $ctx.message }
        }
        if (-not $payload) { $payload = Get-DuneCoriolisSeedsDemo }
        $out = @{
            ok         = $true
            source     = $source
            farm_seed  = $payload.farm_seed
            maps       = $payload.maps
            partitions = $payload.partitions
        }
        if ($liveError) { $out['liveError'] = $liveError }
        Write-DuneJson -Response $res -Body $out
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Coriolis seeds failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/coriolis/set-farm-seed  { seed }
Register-DuneRoute -Method POST -Path '/api/gameplay/coriolis/set-farm-seed' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $seed = Get-DuneBodyInt -Body $body -Name 'seed'
        if ($null -eq $seed -or $seed -lt -1 -or $seed -gt 11) { Write-DuneError -Response $res -Status 400 -Message 'seed must be -1 (auto) or 0-11.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world) Invoke-DuneCoriolisSetFarmSeed -Ip $ip -World $world -Seed ([int]$seed)
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Set farm seed failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/coriolis/set-map-seed  { map, seed }
Register-DuneRoute -Method POST -Path '/api/gameplay/coriolis/set-map-seed' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $map = [string](Get-DuneBodyValue -Body $body -Name 'map')
        $seed = Get-DuneBodyInt -Body $body -Name 'seed'
        if (-not $map) { Write-DuneError -Response $res -Status 400 -Message 'map (string) is required.'; return }
        if ($null -eq $seed -or $seed -lt -1 -or $seed -gt 11) { Write-DuneError -Response $res -Status 400 -Message 'seed must be -1 (auto) or 0-11.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world) Invoke-DuneCoriolisSetMapSeed -Ip $ip -World $world -Map $map -Seed ([int]$seed)
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Set map seed failed: $($_.Exception.Message)"
    }
}

# POST /api/gameplay/coriolis/set-partition-seed  { partition_id, seed }
Register-DuneRoute -Method POST -Path '/api/gameplay/coriolis/set-partition-seed' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        # $partId, not $pid — $PID is a read-only automatic variable.
        $partId = Get-DuneBodyInt -Body $body -Name 'partition_id'
        $seed = Get-DuneBodyInt -Body $body -Name 'seed'
        if ($null -eq $partId -or $partId -le 0) { Write-DuneError -Response $res -Status 400 -Message 'partition_id (positive integer) is required.'; return }
        if ($null -eq $seed -or $seed -lt -1 -or $seed -gt 11) { Write-DuneError -Response $res -Status 400 -Message 'seed must be -1 (auto) or 0-11.'; return }
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world) Invoke-DuneCoriolisSetPartitionSeed -Ip $ip -World $world -PartitionId ([long]$partId) -Seed ([int]$seed)
        }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Set partition seed failed: $($_.Exception.Message)"
    }
}
