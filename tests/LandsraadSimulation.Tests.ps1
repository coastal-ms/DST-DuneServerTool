# No network or live game database needed.
Describe 'Landsraad simulation preview' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../app/server/lib/Landsraad.ps1')
        function Invoke-DuneLandsraadQuery {
            param($Ip,$Sql,$ReadOnly,$MaxRows,$TimeoutSec)
            if ($ReadOnly -ne $true -or $Sql -match '(?i)\b(insert|update|delete|create|drop|alter|pg_notify)\b') {
                throw 'Preview must be read-only'
            }
            if ($Sql -match 'edrilia_landsraad|@SIDE@|@ATREIDES@|@HARKONNEN@|@PAUSE@' -or
                $Sql -notmatch 'landsraad_task_reveal_state' -or $Sql -notmatch 'r.revealed') {
                throw 'Unexpected planner query'
            }
            return @{ok=$true; truncated=($Ip -eq 'truncated'); text=$Sql}
        }
        function ConvertTo-DuneRowMaps {
            param($Result)
            return ,@(@{faction='Atreides'; sql=$Result.text},@{faction='Harkonnen'; sql=$Result.text})
        }
    }
    It 'rejects invalid choices before previewing' {
        (Get-DuneLandsraadSimulation test "Both'" Normal players Normal).invalid | Should -BeTrue
        (Get-DuneLandsraadSimulation test Both Custom players Normal).invalid | Should -BeTrue
        (Get-DuneLandsraadSimulation test Both Normal always Normal).invalid | Should -BeTrue
    }
    It 'uses the Normal rate and pauses on an empty server in players mode' {
        $result = Get-DuneLandsraadSimulation test Both Normal players Normal
        $result.ok | Should -BeTrue
        $result.candidates[0].sql | Should -Match 'true AS pause_empty'
        $result.candidates[0].sql | Should -Match "WHEN 'Atreides' THEN 8::numeric"
    }
    It 'models persistent scoring with the selected preset' {
        $result = Get-DuneLandsraadSimulation test Both Extreme persistent Extreme
        $result.candidates[0].sql | Should -Match 'false AS pause_empty'
        $result.candidates[0].sql | Should -Match "WHEN 'Harkonnen' THEN 20::numeric"
    }
    It 'keeps allied assistance independent of opposing difficulty' {
        $result = Get-DuneLandsraadSimulation test Both Casual persistent Hard
        $result.candidates[0].sql | Should -Match "WHEN 'Atreides' THEN 2::numeric"
        $result.candidates[0].sql | Should -Match "WHEN 'Harkonnen' THEN 12::numeric"
        (Get-DuneLandsraadSimulation test Both Normal players Custom).invalid | Should -BeTrue
    }
    It 'refuses a partial response' {
        (Get-DuneLandsraadSimulation truncated Both Normal players Normal).ok | Should -BeFalse
    }
    It 'defaults to fifteen minutes with victory protected' {
        $sql = (Get-DuneLandsraadSimulation test Both Normal players Normal).candidates[0].sql
        $sql | Should -Match '15 AS minutes'
        $sql | Should -Match 'WHERE false OR NOT winning'
    }
    It 'models an alternate interval and victory without writing' {
        $sql = (Get-DuneLandsraadSimulation test Both Casual persistent Hard 30 true).candidates[0].sql
        $sql | Should -Match '30 AS minutes'
        $sql | Should -Match 'WHERE true OR NOT winning'
    }
    It 'rejects invalid intervals and victory flags' {
        foreach ($invalid in @('0','1441','1.5','1 OR 1')) {
            (Get-DuneLandsraadSimulation test Both Normal players Normal $invalid false).invalid | Should -BeTrue
        }
        (Get-DuneLandsraadSimulation test Both Normal players Normal 15 yes).invalid | Should -BeTrue
    }
}

Describe 'Regent status' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../app/server/lib/Landsraad.ps1')
        function Invoke-DuneBackupShell {
            param($Ip,$Script,$TimeoutSec)
            if ($Ip -eq 'unknown') { return @{rc=1;out=''} }
            return @{rc=0;out='off running'}
        }
        function Invoke-DuneLandsraadQuery {
            param($Ip,$Sql,$ReadOnly,$MaxRows,$TimeoutSec)
            if ($ReadOnly -ne $true -or $Sql -notmatch 'LIMIT 12') { throw 'Expected bounded read' }
            return @{ok=$true;truncated=($Ip -eq 'partial')}
        }
        function ConvertTo-DuneRowMaps {
            param($Result)
            return ,@(@{snapshot='{"live":false,"history":[]}'})
        }
    }
    It 'reports a paused host independently of the scheduler' {
        $status = Get-DuneRegentStatus test
        $status.ok | Should -BeTrue
        $status.hostLive | Should -BeFalse
        $status.scheduler | Should -BeTrue
        $status.data.history.Count | Should -Be 0
    }
    It 'rejects an unknown installation or incomplete snapshot' {
        (Get-DuneRegentStatus unknown).ok | Should -BeFalse
        (Get-DuneRegentStatus partial).ok | Should -BeFalse
    }
}

Describe 'Regent management' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../app/server/lib/Landsraad.ps1')
        function Invoke-V6Ssh { throw 'Unexpected SSH invocation' }
        function Get-DuneRegentStatus {
            param($Ip)
            return @{ok=$true;hostLive=$false;data=@{revision='12';live=$false}}
        }
    }
    It 'accepts explicit split saves and victory confirmation' {
        Test-DuneRegentRequest 'save:12:0:0:Both:2:12:true:30:false' save | Should -BeTrue
        Test-DuneRegentRequest 'enable-victory:12:0:0:Both:2:12:true:30:true' enable-victory | Should -BeTrue
    }
    It 'rejects missing or mismatched confirmation and invalid fields' {
        Test-DuneRegentRequest 'enable:12:0:0:Both:2:12:true:30:true' enable | Should -BeFalse
        Test-DuneRegentRequest 'save:12:0:0:Both:2:12:true:30:false' pause | Should -BeFalse
        Test-DuneRegentRequest 'save:12:0:0:Both:2:12:true:1441:false' save | Should -BeFalse
        Test-DuneRegentRequest 'save:12:0:0:Both:3:12:true:30:false' save | Should -BeFalse
        Test-DuneRegentRequest "pause:12:0:0:Both:2:12:true:30:false`n" pause | Should -BeFalse
    }
    It 'rejects stale state before sending a mutation' {
        { Set-DuneRegentState test 'save:11:0:0:Both:2:12:false:15:false' save } | Should -Throw '*state changed*'
    }
}
