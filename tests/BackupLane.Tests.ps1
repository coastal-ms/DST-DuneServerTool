BeforeAll {
    . "$PSScriptRoot/../app/server/lib/BackupLane.ps1"
    . "$PSScriptRoot/../app/server/lib/BackupSchedule.ps1"
    . "$PSScriptRoot/../app/server/HttpServer.ps1"
    . "$PSScriptRoot/../app/server/lib/Commands.ps1"
    . "$PSScriptRoot/../app/server/routes/Commands.ps1"

    function Invoke-WithDuneLock { param($Name, $Script, $TimeoutSec) & $Script }
    function Invoke-DuneNextGenRequest { param($Action, $ExpectedWorld) throw 'Mock NextGen transport first.' }
    function Get-DuneNextGenBoundVm { param($World) }
    $script:world = 'sh-1111111111111111-lababc'
}

Describe 'A single active backup backend' {
    BeforeEach {
        $script:lanePath = Join-Path $TestDrive ("backend-$([guid]::NewGuid().ToString('N')).json")
        Mock Get-DuneBackupLanePath { $script:lanePath }
        Mock Get-DunePairedBackupWorld { $script:world }
        $script:changes = [System.Collections.Generic.List[string]]::new()
        Mock Set-DuneBackupLaneTarget { $script:changes.Add("${Target}:$Active") }
    }

    It 'pauses the old schedule before activating the selected one in either direction' {
        (Set-DuneBackupBackend $script:world).target | Should -Be $script:world
        ($script:changes -join ',') | Should -Be "windows:False,${script:world}:True"
        { Assert-DuneActiveBackupLane } | Should -Throw '*saved server backend*'
        { Assert-DuneActiveBackupLane -World $script:world } | Should -Not -Throw

        $script:changes.Clear()
        (Set-DuneBackupBackend windows).target | Should -Be 'windows'
        ($script:changes -join ',') | Should -Be "${script:world}:False,windows:True"
        { Assert-DuneActiveBackupLane -World $script:world } | Should -Throw '*saved server backend*'
        { Assert-DuneActiveBackupLane } | Should -Not -Throw
    }

    It 'saves either backend without touching either guest before the response' {
        Save-DuneBackupLane -Target windows -Pending $script:world
        $next = Set-DuneBackupBackend $script:world -DeferScheduleReconciliation
        $next.target | Should -Be $script:world
        $next.pending | Should -BeNullOrEmpty
        $next.pauseWindows | Should -BeTrue
        $next.resumeNextGen | Should -BeTrue

        $windows = Set-DuneBackupBackend windows -DeferScheduleReconciliation
        $windows.target | Should -Be 'windows'
        $windows.pending | Should -BeNullOrEmpty
        $windows.pauseNextGen | Should -Be $script:world
        $windows.resumeWindows | Should -BeTrue
        Should -Invoke Set-DuneBackupLaneTarget -Times 0 -Exactly
    }

    It 'repairs a paused guest when saving an already selected NextGen backend' {
        Save-DuneBackupLane -Target $script:world -Pending ''
        Mock Invoke-DuneNextGenRequest { @{laneActive=$false} } -ParameterFilter {
            $Action -eq 'backup-schedule' -and $ExpectedWorld -ceq $script:world
        }
        (Set-DuneBackupBackend $script:world).target | Should -Be $script:world
        ($script:changes -join ',') | Should -Be "windows:False,${script:world}:True"
        (Get-DuneBackupLane).pending | Should -BeNullOrEmpty
    }

    It 'activates NextGen once while Windows is offline and retries the old pause independently' {
        Save-DuneBackupLane -Target windows -Pending $script:world
        Mock Set-DuneBackupLaneTarget { throw 'Guest unavailable' } -ParameterFilter { $Target -eq 'windows' -and -not $Active }
        $result = Set-DuneBackupBackend $script:world
        $result.target | Should -Be $script:world
        $result.pauseWindows | Should -BeTrue
        $result.resumeNextGen | Should -BeFalse
        $result.pending | Should -BeNullOrEmpty
        Should -Invoke Set-DuneBackupLaneTarget -Times 1 -Exactly -ParameterFilter { $Target -eq $script:world -and $Active }
        { Assert-DuneActiveBackupLane } | Should -Throw '*saved server backend*'
        { Assert-DuneActiveBackupLane -World $script:world } | Should -Not -Throw

        Mock Set-DuneBackupLaneTarget {} -ParameterFilter { $Target -eq 'windows' -and -not $Active }
        Update-DuneSelectedBackupSchedules
        (Get-DuneBackupLane).pauseWindows | Should -BeFalse
        Should -Invoke Set-DuneBackupLaneTarget -Times 1 -Exactly -ParameterFilter { $Target -eq $script:world -and $Active }
    }

    It 'accepts one Windows save and launches its normal backup with the old VM off' {
        # A prior build may have left the old transition pending on disk.
        Save-DuneBackupLane -Target $script:world -Pending windows
        Mock Get-DuneNextGenBoundVm { @{State='Off'} }
        Mock Get-DuneCurrentState { @{vmExists=$true;vmRunning=$true;bgState='running'} }
        Mock Write-DuneJson { $Body }
        Mock Write-DuneError { throw $Message }
        Mock Invoke-DuneCommandExternal { @{ok=$true;name=$Name} }

        $result = Set-DuneBackupBackend windows
        $result.target | Should -Be 'windows'
        $result.pending | Should -BeNullOrEmpty
        $result.resumeWindows | Should -BeFalse
        $result.pauseNextGen | Should -Be $script:world
        ($script:changes -join ',') | Should -Be 'windows:True'
        { Assert-DuneActiveBackupLane -World $script:world } | Should -Throw '*saved server backend*'

        $request = @{
            Url = [uri]'http://127.0.0.1:8123/settings'
            Cookies = @{DuneNextGen8123 = @{Value = $script:world}}
            RemoteEndPoint = [Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 12345)
            Headers = @{}
        }
        $response = @{Headers = [Net.WebHeaderCollection]::new()}
        Set-DuneDesktopBackupBackendCookie -Request $request -Response $response
        $response.Headers['Set-Cookie'] | Should -Match '^DuneNextGen8123=; .*Max-Age=0'
        $request.Cookies.Clear()
        $dispatch = ($script:DuneRoutes | Where-Object Path -eq '/api/commands/run/{name}').Handler
        $listenerResponse = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([Net.HttpListenerResponse])
        (& $dispatch $request $listenerResponse @{name='backup'} $null).ok | Should -BeTrue
        Should -Invoke Invoke-DuneCommandExternal -Times 1 -Exactly -ParameterFilter { $Name -eq 'backup' }
        Should -Invoke Set-DuneBackupLaneTarget -Times 0 -Exactly -ParameterFilter { $Target -eq $script:world }
    }

    It 'resumes Windows without a second save and separately pauses the returning guest' {
        Save-DuneBackupLane -Target $script:world -Pending ''
        Mock Get-DuneNextGenBoundVm { @{State=$script:nextGenPower} }
        $script:nextGenPower = 'Off'
        $script:windowsOnline = $false
        Mock Set-DuneBackupLaneTarget {
            if (-not $script:windowsOnline) { throw 'The Hyper-V guest is booting.' }
            $script:changes.Add('windows:True')
        } -ParameterFilter { $Target -eq 'windows' -and $Active }

        (Set-DuneBackupBackend windows).resumeWindows | Should -BeTrue
        (Get-DuneBackupLane).target | Should -Be 'windows'
        $script:windowsOnline = $true
        Update-DuneSelectedBackupSchedules
        ($script:changes -join ',') | Should -Be 'windows:True'
        (Get-DuneBackupLane).resumeWindows | Should -BeFalse
        (Get-DuneBackupLane).pauseNextGen | Should -Be $script:world
        $script:nextGenPower = 'Running'
        Update-DuneSelectedBackupSchedules
        ($script:changes -join ',') | Should -Be "windows:True,${script:world}:False"
        (Get-DuneBackupLane).pauseNextGen | Should -BeNullOrEmpty
    }

    It 'leaves a schedule paused when switching after a verified graceful shutdown' {
        Save-DuneBackupLane -Target $script:world -Pending ''
        Suspend-DuneNextGenBackupForShutdown -World $script:world
        (Get-DuneBackupLane).resumeNextGen | Should -BeTrue
        (Set-DuneBackupBackend windows).pauseNextGen | Should -BeNullOrEmpty
        ($script:changes -join ',') | Should -Be "${script:world}:False,windows:True"
    }

    It 'keeps a resume pending when the guest pauses but the reply is lost' {
        Save-DuneBackupLane -Target $script:world -Pending '' -PauseWindows $true
        Mock Set-DuneBackupLaneTarget { throw 'Connection lost' }
        { Suspend-DuneNextGenBackupForShutdown -World $script:world } | Should -Throw '*Connection lost*'
        (Get-DuneBackupLane).resumeNextGen | Should -BeTrue
        (Get-DuneBackupLane).pauseWindows | Should -BeTrue
    }

    It 'resumes NextGen after boot when it remains the selected backend' {
        Save-DuneBackupLane -Target $script:world -Pending ''
        Suspend-DuneNextGenBackupForShutdown -World $script:world
        Mock Get-DuneNextGenBoundVm { @{State='Running'} }
        Update-DuneSelectedBackupSchedules
        ($script:changes -join ',') | Should -Be "${script:world}:False,${script:world}:True"
        (Get-DuneBackupLane).resumeNextGen | Should -BeFalse
    }

    It 'retains the exact paused Hyper-V schedule and independent crontab entries' {
        $cron = @'
0 5 * * * battlegroup backup independent
# DST-BACKUP BEGIN
# DST-BACKUP-PRESET: DailyUtc04
# DST-BACKUP-KEEP-LAST: 7
# DST-BACKUP-PAUSED: 0 4 * * * managed
# DST-BACKUP END
'@
        $parsed = ConvertFrom-DuneBackupCrontab $cron
        $parsed.block.paused | Should -BeTrue
        $parsed.block.preset | Should -Be 'DailyUtc04'
        $parsed.block.keepLast | Should -Be 7
        $parsed.block.raw | Should -Match '0 4 \* \* \* managed'
        $parsed.outsideText | Should -Be '0 5 * * * battlegroup backup independent'
    }
}
