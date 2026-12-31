function Get-DuneBackupLanePath {
    Join-Path (Split-Path -Parent (Get-DuneNextGenProfilePath)) 'backup-backend.json'
}

function Get-DuneBackupLane {
    $path = Get-DuneBackupLanePath
    if (-not [IO.File]::Exists($path)) {
        return @{target='windows'; pending=''; pauseNextGen=''; pauseWindows=$false; resumeWindows=$false; resumeNextGen=$false; saved=$false}
    }
    $state = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    $target = [string]$state.target
    $pending = [string]$state.pending
    $pauseNextGen = [string]$state.pauseNextGen
    if ($target -cnotmatch '^(windows|sh-[a-f0-9]+-[a-z]{6})$' -or
        ($pending -and $pending -cnotmatch '^(windows|sh-[a-f0-9]+-[a-z]{6})$') -or
        ($pauseNextGen -and $pauseNextGen -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$')) {
        throw 'The saved backup backend is invalid.'
    }
    return @{target=$target; pending=$pending; pauseNextGen=$pauseNextGen; pauseWindows=($state.pauseWindows -eq $true)
        resumeWindows=($state.resumeWindows -eq $true); resumeNextGen=($state.resumeNextGen -eq $true); saved=$true}
}

function Save-DuneBackupLane {
    param([string]$Target, [string]$Pending, [string]$PauseNextGen, [bool]$ResumeWindows, [bool]$ResumeNextGen, [bool]$PauseWindows)
    $path = Get-DuneBackupLanePath
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $path))
    $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    $previous = "$temporary.previous"
    try {
        $state = @{target=$Target; pending=$Pending; pauseNextGen=$PauseNextGen
            resumeWindows=$ResumeWindows; resumeNextGen=$ResumeNextGen; pauseWindows=$PauseWindows}
        [IO.File]::WriteAllText($temporary, ($state | ConvertTo-Json -Compress))
        if ([IO.File]::Exists($path)) { [IO.File]::Replace($temporary, $path, $previous) }
        else { [IO.File]::Move($temporary, $path) }
    } finally {
        foreach ($file in @($temporary, $previous)) {
            if ([IO.File]::Exists($file)) { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
        }
    }
}

function Assert-DuneActiveBackupLane {
    param([string]$World)
    $state = Get-DuneBackupLane
    $target = if ($World) { $World } else { 'windows' }
    if ($state.pending) { throw 'A backup backend switch is pending. Save the backend again in Settings.' }
    if ($state.target -cne $target) { throw 'Backups follow the saved server backend. Reload DST or select this backend in Settings.' }
}

function Get-DunePairedBackupWorld {
    $path = Get-DuneNextGenProfilePath
    if (-not [IO.File]::Exists($path)) { return '' }
    $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($profile.worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or $profile.control -ne $true) {
        throw 'Verify the paired NextGen guest before switching its backups.'
    }
    return [string]$profile.worldId
}

function Test-DuneNextGenBackupSchedule {
    param($Schedule)
    if ($Schedule.laneActive -isnot [bool] -or -not $Schedule.laneActive) { return $false }
    if ($Schedule.preset -ceq 'Off') { return ($Schedule.enabled -is [bool] -and -not $Schedule.enabled) }
    return ($Schedule.preset -and $Schedule.enabled -is [bool] -and $Schedule.enabled -and
        $Schedule.crondRunning -is [bool] -and $Schedule.crondRunning)
}

function Save-DuneNextGenBackupSchedule {
    param([string]$World, [string]$Preset, $KeepLast)
    # Called under backup-backend. Save the new preference before resuming
    # so the old schedule and retention can never run in between.
    Assert-DuneActiveBackupLane -World $World
    $saved = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action backup-schedule-save -Payload @{
        preset=$Preset; keepLast=$KeepLast
    }
    if ($saved.preset -cne $Preset -or $null -eq $saved.keepLast -or $saved.keepLast -ne $KeepLast) {
        throw 'Could not verify the saved backup settings. Refresh before trying again.'
    }
    if ($Preset -cne 'Off' -and $saved.laneActive -is [bool] -and -not $saved.laneActive) {
        Set-DuneBackupLaneTarget -Target $World -Active $true
    }
    $actual = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action backup-schedule
    if ($actual.preset -cne $Preset -or $null -eq $actual.keepLast -or $actual.keepLast -ne $KeepLast -or
        ($Preset -ceq 'Off' -and ($actual.enabled -isnot [bool] -or $actual.enabled)) -or
        ($Preset -cne 'Off' -and -not (Test-DuneNextGenBackupSchedule $actual))) {
        throw 'Could not verify the backup schedule. Check the timer and create a manual backup now.'
    }
    return $actual
}

function Set-DuneBackupLaneTarget {
    param([string]$Target, [bool]$Active)
    if ($Target -ne 'windows') {
        $reply = Invoke-DuneNextGenRequest -Action backup-lane -ExpectedWorld $Target -Payload @{active=$Active}
        if ($reply.laneActive -isnot [bool] -or $reply.laneActive -ne $Active) {
            throw 'The selected NextGen guest did not verify its backup schedule.'
        }
        if ($Active -and -not (Test-DuneNextGenBackupSchedule $reply)) {
            throw 'NextGen could not verify the backup timer. Create a manual backup now.'
        }
        return
    }
    $vm = Get-DuneVmStatus -Force -SkipGuestRecovery
    if (-not $vm.exists) {
        $config = Read-DuneConfigRaw
        if ($config['InstallationMode'] -eq 'solo' -or
            (-not $config['SshKey'] -and -not $config['LastKnownVmIp'] -and -not $config['HyperVHostIp'])) { return }
    }
    if (-not $vm.running -or -not $vm.ip) {
        throw 'Start the configured Hyper-V guest so DST can verify its backup schedule before switching.'
    }
    Set-DuneHyperVBackupLane -Ip $vm.ip -Active $Active
}

function Update-DuneWindowsBackupSchedules {
    param([hashtable]$Selection)
    # The caller holds the backup-backend lock. Clearing one retry never depends
    # on reaching the other guest.
    $pauseNextGen = $Selection.pauseNextGen
    $resumeWindows = $Selection.resumeWindows
    if ($pauseNextGen) {
        try {
            $vm = Get-DuneNextGenBoundVm -World $pauseNextGen
            if (-not $vm -or $vm.State -notin @('Off', 'Saved')) {
                Set-DuneBackupLaneTarget -Target $pauseNextGen -Active $false
                $pauseNextGen = ''
            }
        } catch {
            # An unavailable guest will be reconciled when it is reachable.
        }
    }
    if ($resumeWindows) {
        try {
            Set-DuneBackupLaneTarget -Target windows -Active $true
            $resumeWindows = $false
        } catch {
            # The local selection still permits manual backups on Hyper-V.
        }
    }
    if ($pauseNextGen -cne $Selection.pauseNextGen -or $resumeWindows -ne $Selection.resumeWindows) {
        Save-DuneBackupLane -Target windows -Pending '' -PauseNextGen $pauseNextGen -ResumeWindows $resumeWindows
    }
}

function Update-DuneNextGenBackupSchedules {
    param([hashtable]$Selection, [switch]$SkipResume)
    $pauseWindows = $Selection.pauseWindows
    $resumeNextGen = $Selection.resumeNextGen
    if ($pauseWindows) {
        try {
            Set-DuneBackupLaneTarget -Target windows -Active $false
            $pauseWindows = $false
        } catch {
            # Save the retry even when the outgoing VM is offline.
        }
    }
    if ($resumeNextGen -and -not $SkipResume) {
        try {
            Set-DuneBackupLaneTarget -Target $Selection.target -Active $true
            $resumeNextGen = $false
        } catch {
            if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
                Write-DuneLog 'NextGen backup schedule has not resumed. Will retry when the guest is reachable.' 'WARN'
            }
        }
    }
    if ($pauseWindows -ne $Selection.pauseWindows -or $resumeNextGen -ne $Selection.resumeNextGen) {
        Save-DuneBackupLane -Target $Selection.target -Pending '' -PauseWindows $pauseWindows -ResumeNextGen $resumeNextGen
    }
}

function Suspend-DuneNextGenBackupForShutdown {
    param([string]$World)
    $selection = Get-DuneBackupLane
    # Record the retry before pausing the selected guest. A lost SSH reply
    # after disabling its timer must not strand it on the next boot.
    $pauseNextGen = if ($selection.pauseNextGen -cne $World) { $selection.pauseNextGen }
    $state = @{
        Target=$selection.target; Pending=$selection.pending; ResumeWindows=$selection.resumeWindows; PauseWindows=$selection.pauseWindows
        PauseNextGen=$pauseNextGen
        ResumeNextGen=$selection.resumeNextGen -or $selection.target -ceq $World
    }
    if ($selection.target -ceq $World) { Save-DuneBackupLane @state }
    Set-DuneBackupLaneTarget -Target $World -Active $false
    if ($selection.target -cne $World) { Save-DuneBackupLane @state }
}

function Update-DuneSelectedBackupSchedules {
    $selection = Get-DuneBackupLane
    if ($selection.pending -or -not ($selection.pauseNextGen -or $selection.pauseWindows -or $selection.resumeWindows -or $selection.resumeNextGen)) { return }
    Invoke-WithDuneLock -Name 'backup-backend' -TimeoutSec 1 -Script {
        $current = Get-DuneBackupLane
        if ($current.pending) { return }
        if ($current.target -eq 'windows') {
            Update-DuneWindowsBackupSchedules -Selection $current
        } else {
            $vm = if ($current.resumeNextGen) { Get-DuneNextGenBoundVm -World $current.target }
            Update-DuneNextGenBackupSchedules -Selection $current -SkipResume:($vm -and $vm.State -ne 'Running')
        }
    }
}

function Set-DuneBackupBackend {
    param([string]$Target, [switch]$DeferScheduleReconciliation)
    Invoke-WithDuneLock -Name 'backup-backend' -Script {
        $selection = Get-DuneBackupLane
        if ($Target -eq 'windows') {
            if (-not $selection.saved -or $selection.target -ne 'windows' -or $selection.pending) {
                $pauseNextGen = if ($selection.target -ne 'windows') { $selection.target }
                    elseif ($selection.pending -and $selection.pending -ne 'windows') { $selection.pending }
                    elseif ($selection.pauseNextGen) { $selection.pauseNextGen }
                    else { try { Get-DunePairedBackupWorld } catch {} }
                if (-not $DeferScheduleReconciliation -and $selection.resumeNextGen -and $pauseNextGen -ceq $selection.target) { $pauseNextGen = '' }
                Save-DuneBackupLane -Target windows -Pending '' -PauseNextGen $pauseNextGen -ResumeWindows $true
                $selection = Get-DuneBackupLane
            }
            if (-not $DeferScheduleReconciliation) { Update-DuneWindowsBackupSchedules -Selection $selection }
            return Get-DuneBackupLane
        }

        $paired = Get-DunePairedBackupWorld
        if (-not $paired -or $Target -cne $paired) {
            throw 'Pair the requested NextGen world before selecting it.'
        }
        if ($selection.target -ne 'windows' -and $selection.target -cne $paired) {
            throw 'Restore the previous NextGen pairing so DST can pause its backups before switching.'
        }
        if ($DeferScheduleReconciliation) {
            # The existing backup scheduler reconciles the saved flags independently of Settings.
            $pauseWindows = $selection.pauseWindows -or $selection.target -ceq 'windows'
            Save-DuneBackupLane -Target $Target -Pending '' -PauseWindows $pauseWindows -ResumeNextGen $true
            return Get-DuneBackupLane
        }
        if ($selection.saved -and -not $selection.pending -and $selection.target -ceq $Target -and -not $selection.resumeNextGen) {
            try {
                $schedule = Invoke-DuneNextGenRequest -Action backup-schedule -ExpectedWorld $Target
                if (Test-DuneNextGenBackupSchedule $schedule) {
                    Update-DuneNextGenBackupSchedules -Selection $selection
                    return Get-DuneBackupLane
                }
            } catch {
                # A stale schedule status must not block saving the backend.
            }
        }
        Save-DuneBackupLane -Target $Target -Pending '' -PauseWindows $true -ResumeNextGen $true
        Update-DuneNextGenBackupSchedules -Selection (Get-DuneBackupLane)
        return Get-DuneBackupLane
    }
}
