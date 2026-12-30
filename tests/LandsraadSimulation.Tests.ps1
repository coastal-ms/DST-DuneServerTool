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
}
