BeforeAll {
    $script:server = (Resolve-Path "$PSScriptRoot/../app/server").Path
    . "$script:server/HttpServer.ps1"
    . "$script:server/lib/RestartSchedule.ps1"
    . "$script:server/lib/BackupLane.ps1"
}

Describe 'NextGen backup timer recovery' {
    It 'shares the API lock, retries an inactive timer and resumes once in the deferred worker' {
        $lock = Get-DuneLock -Name backup-backend
        $iss = New-DuneSchedulerInitialSessionState -ServerDir $script:server -DeferLibraryLoad
        $rs = [runspacefactory]::CreateRunspace($iss)
        $ps = [powershell]::Create()
        try {
            $rs.Open()
            $ps.Runspace = $rs
            [void]$ps.AddScript({
                param($path, $apiLock)
                $ErrorActionPreference = 'Stop'
                foreach ($file in $DuneSchedulerStartupScripts) { . $file }
                if (-not [object]::ReferenceEquals($apiLock,(Get-DuneLock backup-backend))) { throw 'Independent lock' }
                function Get-DuneBackupLanePath { $path }
                function Get-DuneNextGenBoundVm { @{State='Running'} }
                $script:calls = 0
                function Invoke-DuneNextGenRequest {
                    param($Action,$ExpectedWorld,$Payload)
                    if ($Action -ne 'backup-lane' -or !$Payload.active -or $ExpectedWorld -cne 'sh-111111-lababc') { throw 'Unexpected request' }
                    $script:calls++
                    @{laneActive=$true;enabled=$true;preset='Hourly';crondRunning=($script:calls -gt 1)}
                }
                Save-DuneBackupLane -Target sh-111111-lababc -ResumeNextGen $true
                Invoke-DuneBackupMirrorSchedulerTick
                if (!(Get-DuneBackupLane).resumeNextGen) { throw 'Lost retry' }
                Invoke-DuneBackupMirrorSchedulerTick
                Invoke-DuneBackupMirrorSchedulerTick
                if ((Get-DuneBackupLane).resumeNextGen) { throw 'Did not resume' }
                $script:calls
            }).AddArgument((Join-Path $TestDrive 'lane.json')).AddArgument($lock)
            $result = $ps.Invoke()
            $ps.Streams.Error | Should -BeNullOrEmpty
            $result[-1] | Should -Be 2
        } finally { $ps.Dispose(); $rs.Dispose() }
    }

    BeforeEach {
        $script:world = 'sh-111111-lababc'
        $script:lane = Join-Path $TestDrive 'selected.json'
        function Get-DuneBackupLanePath { $script:lane }
        Save-DuneBackupLane -Target $script:world
        $script:actions = @()
        $script:timer = $true
        function Invoke-DuneNextGenRequest {
            param($Action,$ExpectedWorld,$Payload)
            $script:actions += $Action
            $active = $Action -ne 'backup-schedule-save'
            if ($Payload.preset) { $script:preset = $Payload.preset }
            @{laneActive=$active;enabled=($active -and $script:preset -ne 'Off');preset=$script:preset;keepLast=8;crondRunning=$script:timer}
        }
    }

    It 'reactivates a paused schedule and reads it back' {
        (Save-DuneNextGenBackupSchedule $script:world Hourly 8).enabled | Should -BeTrue
        $script:actions -join ',' | Should -Be 'backup-schedule-save,backup-lane,backup-schedule'
    }
    It 'never activates an explicitly disabled schedule' {
        (Save-DuneNextGenBackupSchedule $script:world Off 8).enabled | Should -BeFalse
        $script:actions | Should -Not -Contain 'backup-lane'
    }
    It 'rejects an inactive timer or another world' {
        { Save-DuneNextGenBackupSchedule sh-111111-abcdef Hourly 8 } | Should -Throw '*saved server backend*'
        $script:actions | Should -BeNullOrEmpty
        $script:timer = $false
        { Save-DuneNextGenBackupSchedule $script:world Hourly 8 } | Should -Throw '*backup timer*'
    }
}
