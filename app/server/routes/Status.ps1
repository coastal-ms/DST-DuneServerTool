# GET /api/status — combined VM + Battlegroup + Ports snapshot
Register-DuneRoute -Method GET -Path '/api/status' -Handler {
    param($req, $res, $routeParams, $body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($nextGen) {
        $fresh = (Get-DuneQ $req 'fresh') -ceq '1'
        $snapshot = Get-DuneNextGenStatusSnapshot -World $nextGen -Dashboard:(-not $fresh)
        $snapshot.bg = Add-DuneOverviewPlayerCounts -Battlegroup $snapshot.bg -World $nextGen
        Write-DuneJson -Response $res -Body $snapshot
        return
    }
    if (Test-DuneSoloInstallation) {
        Write-DuneJson -Response $res -Body @{
            vm = @{ exists=$false; running=$false; name=''; state='Not applicable'; ip=$null; uptime=0 }
            bg=$null; ports=$null; serverName=''; ts=(Get-Date).ToString('o')
        }
        return
    }
    $vm = Get-DuneVmStatus
    $bg = $null
    if ($vm.running) {
        $fresh = (Get-DuneQ $req 'fresh') -ceq '1'
        try { $bg = Get-DuneBattlegroupSnapshot -VmStatus $vm -Force:$fresh } catch { $bg = @{ available=$false; reason=$_.Exception.Message } }
    }
    $ports = $null
    try { $ports = Get-DunePortStatus -BattlegroupState $bg.state } catch { $ports = $null }
    $serverName = ''
    if ((Get-Command Test-DuneHyperVLanSetupPending -ErrorAction SilentlyContinue) -and (Test-DuneHyperVLanSetupPending)) {
        $serverName = ''
    } elseif ($bg -and $bg.title) {
        $serverName = [string]$bg.title
    } elseif ($vm.running -and (Get-Command Get-DuneServerName -ErrorAction SilentlyContinue)) {
        try { $serverName = Get-DuneServerName -CachedOnly } catch { $serverName = '' }
    }
    Write-DuneJson -Response $res -Body @{
        vm           = $vm
        bg           = (Add-DuneOverviewPlayerCounts -Battlegroup $bg -Ip $vm.ip)
        ports        = $ports
        serverName   = $serverName
        funcomUpdate = (Get-DuneFuncomUpdateBadge)
        ts           = (Get-Date).ToString('o')
    }
}

Register-DuneRoute -Method GET -Path '/api/status/reboot-progress' -Handler {
    param($req, $res, $routeParams, $body)
    $progress = $null
    if (-not (Get-DuneSelectedNextGenWorld -Request $req) -and -not (Test-DuneSoloInstallation)) {
        $progress = Get-DuneRebootProgress
    }
    Write-DuneJson -Response $res -Body @{ progress = $progress }
}

# Read the last persisted Funcom server-update result from the restart-schedule
# state file. Cheap (no SSH) - the live check runs during scheduled restarts or
# via POST /api/restart-schedule/check-update.
function Get-DuneFuncomUpdateBadge {
    try {
        if (-not (Get-Command Get-DuneRestartSchedule -ErrorAction SilentlyContinue)) { return $null }
        $s = Get-DuneRestartSchedule
        return @{
            available      = [bool]$s.updateAvailable
            installedBuild = [string]$s.installedBuild
            latestBuild    = [string]$s.latestBuild
            checkedAt      = [string]$s.updateCheckedAt
        }
    } catch { return $null }
}

# POST /api/status/refresh — force re-check (ports + everything)
Register-DuneRoute -Method POST -Path '/api/status/refresh' -Handler {
    param($req, $res, $routeParams, $body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($nextGen) {
        $snapshot = Get-DuneNextGenStatusSnapshot -World $nextGen
        $snapshot.bg = Add-DuneOverviewPlayerCounts -Battlegroup $snapshot.bg -World $nextGen
        Write-DuneJson -Response $res -Body $snapshot
        return
    }
    # Apply needs the remote VM/BG state, not slow public port observers.
    $lifecycleOnly = $body -and $body.lifecycleOnly -eq $true
    $vm = Get-DuneVmStatus
    $bg = $null
    if ($vm.running) {
        try { $bg = Get-DuneBattlegroupSnapshot -Force -VmStatus $vm } catch { $bg = @{ available=$false; reason=$_.Exception.Message } }
    }
    $ports = $null
    if (-not $lifecycleOnly) {
        try { $ports = Get-DunePortStatus -Force -BattlegroupState $bg.state } catch { $ports = $null }
    }
    $serverName = ''
    if ((Get-Command Test-DuneHyperVLanSetupPending -ErrorAction SilentlyContinue) -and (Test-DuneHyperVLanSetupPending)) {
        $serverName = ''
    } elseif ($bg -and $bg.title) {
        $serverName = [string]$bg.title
    } elseif (-not $lifecycleOnly -and $vm.running -and (Get-Command Get-DuneServerName -ErrorAction SilentlyContinue)) {
        try { $serverName = Get-DuneServerName -Force } catch { $serverName = '' }
    }
    Write-DuneJson -Response $res -Body @{
        vm         = $vm
        bg         = if ($lifecycleOnly) { $bg } else { Add-DuneOverviewPlayerCounts -Battlegroup $bg -Ip $vm.ip }
        ports      = $ports
        serverName = $serverName
        ts         = (Get-Date).ToString('o')
    }
}

# POST /api/server/name — rename the server (battlegroup spec.title shown in the
# in-game server browser). RESTART-class: the operator recreates the battlegroup
# pods to apply the new title, so players are disconnected briefly. No data loss.
Register-DuneRoute -Method POST -Path '/api/server/name' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $name = [string](Get-DuneBodyValue -Body $body -Name 'name')
        if ([string]::IsNullOrWhiteSpace($name)) {
            Write-DuneError -Response $res -Status 400 -Message 'A non-empty "name" is required.'
            return
        }
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        $stoppedOnly = (Get-DuneBodyValue -Body $body -Name 'stoppedOnly') -eq $true
        if ($stoppedOnly -and -not $nextGen) {
            Write-DuneError -Response $res -Status 409 -Message 'The selected server changed. Refresh before renaming.'
            return
        }
        if ($nextGen) {
            try {
                $payload = @{name=$name}
                if ($stoppedOnly) {
                    $payload.stoppedOnly = $true
                }
                $result = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action server-rename -Payload $payload
                Write-DuneJson -Response $res -Body $result
            } catch {
                $message = $_.Exception.Message
                if ($stoppedOnly -and $message -like '*Enter a server name.*') {
                    $message = 'In Commands, run Update VM Management Software, then retry the rename.'
                }
                Write-DuneError -Response $res -Status 409 -Message $message
            }
            return
        }
        if (-not (Get-Command Set-DuneServerName -ErrorAction SilentlyContinue)) {
            Write-DuneError -Response $res -Status 503 -Message 'Server rename helper unavailable.'
            return
        }
        $r = Set-DuneServerName -Name $name
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}
