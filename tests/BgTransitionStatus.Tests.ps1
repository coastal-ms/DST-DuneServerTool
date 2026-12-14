BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Status.ps1'
    function Read-DuneConfig {}
    function Invoke-DuneSshHidden {}
}
Describe 'Structured battlegroup transition status' {
    BeforeEach {
        $script:key = Join-Path $TestDrive 'key'
        Set-Content $script:key 'fixture'
        Mock Read-DuneConfig { @{ SshKey=$script:key } }
        $script:stopRequested = $false
        $script:phase = 'Healthy'
        $script:ready = 'false'
        Mock Invoke-DuneSshHidden {
            $json = @{items=@(@{metadata=@{name='world'};spec=@{stop=$script:stopRequested};status=@{phase=$script:phase}})} | ConvertTo-Json -Depth 6 -Compress
            @{Exit=0;Stderr='';Stdout=@('__DST_BG_STATUS_BEGIN__','Battlegroup: world','No resources found in world namespace.','Game Servers','Map Phase Ready Players Age','--- --- --- --- ---',"Survival_1 Startup $script:ready 0 2m",'__DST_BG_STATUS_END__','__DST_BG_JSON_BEGIN__',$json,'__DST_BG_JSON_END__')}
        }
    }
    It 'reports a temporarily unavailable API without inventing a battlegroup or game server row' {
        Mock Invoke-DuneSshHidden {
            $errorLine = 'Error from server (ServiceUnavailable): the server is currently unable to handle the request'
            @{Exit=0;Stderr='';Stdout=@(
                '__DST_BG_STATUS_BEGIN__','Battlegroup Info','Status Database Gateway Director Uptime',
                '------ -------- ------- -------- ------',"$errorLine (get battlegroups.igw.funcom.com)",
                'Game Servers','Map Phase Ready Players Age','--- ----- ----- ------- ---',
                "$errorLine (get serverstats.igw.funcom.com)",'__DST_BG_STATUS_END__'
            )}
        }
        $r = Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}
        $r.state | Should -Be 'unknown'
        $r.available | Should -BeFalse
        $r.info | Should -BeNullOrEmpty
        @($r.gameServers).Count | Should -Be 0
        $r.reason | Should -Be 'Kubernetes status is temporarily unavailable.'
        $r.output | Should -Match 'ServiceUnavailable'
    }
    It 'keeps a genuine startup row if the battlegroup API is temporarily unavailable' {
        Mock Invoke-DuneSshHidden {
            @{Exit=0;Stderr='';Stdout=@(
                '__DST_BG_STATUS_BEGIN__','Battlegroup Info','Status Database Gateway Director Uptime',
                '------ -------- ------- -------- ------','Error from server (ServiceUnavailable): request failed',
                'Game Servers','Map Phase Ready Players Age','--- ----- ----- ------- ---',
                'Survival_1 Startup false 0 7s','Error from server (ServiceUnavailable): request failed','__DST_BG_STATUS_END__'
            )}
        }
        $r = Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}
        $r.available | Should -BeTrue
        $r.state | Should -Be 'unknown'
        @($r.gameServers).Count | Should -Be 1
        $r.gameServers[0].map | Should -Be 'Survival_1'
        $r.gameServers[0].phase | Should -Be 'Startup'
    }
    It 'reports starting until the login map is ready despite a healthy control plane' {
        $r=Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}
        $r.state | Should -Be 'starting'
        $r.reason | Should -Match 'Hagga is not ready'
        @($r.gameServers).Count | Should -Be 1
    }
    It 'keeps stopping when server rows are absent or stale' {
        $script:stopRequested=$true
        $r=Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}
        $r.state | Should -Be 'stopping'
        $r.reason | Should -Not -Match 'namespace is empty'
    }
    It 'reports running only after the login map becomes ready' {
        $script:ready='true'
        (Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}).state | Should -Be 'running'
    }
    It 'reports starting once Kubernetes has accepted a start on a stopped battlegroup' {
        $script:phase = 'Stopped'
        $r = Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}
        $r.state | Should -Be 'starting'
        $r.info.status | Should -Be 'Starting'
        $r.reason | Should -Match 'Start requested'
    }
    It 'reports a confirmed stop from the structured phase' {
        $script:stopRequested=$true; $script:phase='Stopped'
        (Get-DuneBattlegroupSnapshotFresh @{exists=$true;running=$true;ip='192.0.2.1'}).state | Should -Be 'stopped'
    }
}
