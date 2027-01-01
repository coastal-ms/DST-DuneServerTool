# Regression coverage for the "Battlegroup Info" raw-output pane column drift.
#
# Funcom's `battlegroup status` script awk-parses a positional row, so a server
# TITLE containing spaces or a comma (e.g. "Dune, my Arrakis") shifts the Status
# cell (and every column after it) — the raw-output pane then shows the second
# word of the name where the status should be. The Info *panel* is already
# rebuilt from the Battlegroup CRD JSON (v12.16.1); Repair-DuneBgInfoRawOutput
# also rewrites the drifted row in the raw text from those canonical values so
# the debug pane reads correctly, tagging it "(DST-corrected)".

BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Status.ps1'

    function Invoke-DuneWorldListQuery { param($Ip,$World,$Sql,$MaxRows,$TimeoutSec) }
    Import-DstLib 'Gameplay.ps1'
    $script:Info = @{ status = 'Healthy'; database = 'Healthy'; gateway = 'Running'; director = 'Ready'; uptime = '3d4h' }

    # Extract the single data row under the "Battlegroup Info" header.
    function Get-InfoRow {
        param([string] $Text)
        $lines = $Text -split "`r?`n"
        for ($i = 0; $i -lt $lines.Length; $i++) {
            if ($lines[$i] -match '^\s*Battlegroup Info\s*$') { return $lines[$i + 3] }
        }
        return $null
    }
}

Describe 'Stopped battlegroup Game Servers table' {
    It 'recovers an unnamed pending Polar Sink pod and its scheduling failure' {
        $json = '{"items":[{"metadata":{"name":"world"},"status":{"servers":[{"partitionMap":"","phase":"Pending","ordinalIndex":38},{"partitionMap":"Survival_1","phase":"Running","ordinalIndex":1}]}}]}'
        $lines = @(
            '__DST_BG_STATUS_BEGIN__', 'Game Servers', 'Map Phase Ready Players Age', '--- ----- ----- ------- ---',
            'Survival_1 Running true 0 1m', '   32m', '__DST_BG_STATUS_END__',
            '__DST_BG_JSON_BEGIN__', $json, '__DST_BG_JSON_END__', '__DST_BG_PENDING_BEGIN__',
            (@('set','world-polar','PolarCap_1') -join [char]9),
            (@('pod','other-polar-pod-38','other-polar','other','2026-12-01T16:49:06Z','Wrong battlegroup') -join [char]9),
            (@('pod','world-polar-pod-38','world-polar','world','2026-12-01T16:49:06Z','Insufficient memory') -join [char]9),
            '__DST_BG_PENDING_END__'
        )
        $split = Split-DuneBgCompoundOutput $lines
        @(($split.StatusLines -join [Environment]::NewLine).Split([Environment]::NewLine) | Where-Object { $_ -match 'Insufficient' }).Count | Should -Be 0
        $rows = @(Get-DuneUnnamedPendingGameServers -BgJson $split.JsonText -Rows $split.PendingRows)
        $rows.Count | Should -Be 1
        $rows[0].map | Should -Be 'PolarCap_1'
        $rows[0].phase | Should -Be 'Pending'
        $rows[0].ready | Should -Be 'false'
        $rows[0].schedulingMessage | Should -Be 'Insufficient memory'
        @(Get-DuneUnnamedPendingGameServers -BgJson ($json.Replace('"partitionMap":""','"partitionMap":"PolarCap_1"')) -Rows $split.PendingRows).Count | Should -Be 0
    }
    It 'keeps stopping ahead of an empty server table' {
        Get-BgStateFromStatusText "Reconciling Stopping`nNo resources found in world namespace." | Should -Be 'stopping'
    }
    It 'uses the requested stop and structured phase independently of server rows' {
        foreach ($phase in @('Healthy','Reconciling','Stopped')) {
            $json = @{items=@(@{spec=@{stop=$true};status=@{phase=$phase}})} | ConvertTo-Json -Depth 6
            $r = ConvertFrom-DuneBgJsonStatus $json
            $expected = if ($phase -eq 'Stopped') {'stopped'} else {'stopping'}
            $r.state | Should -Be $expected
            $r.reason | Should -Not -BeNullOrEmpty
        }
    }
    It 'reports zero servers for the kubectl empty-table notice' {
        $text = @'
Battlegroup: sh-example
Battlegroup Info
Status     Database   Gateway    Director   Uptime
---------- ---------- ---------- ---------- --------
Stopped    Ready      Suspended  Suspended

Game Servers
Map             Phase                  Ready  Players  Age
--------------- ---------------------- ------ -------- ------
No resources found in funcom-seabass-sh-example namespace.
'@
        $parsed = ConvertFrom-BgStatusText -Text $text
        Get-BgStateFromStatusText -Text $text | Should -Be 'stopped'
        @($parsed.gameServers).Count | Should -Be 0
    }

    It 'recovers the rotated Testing Station row during a pod reset' {
        $text = "Game Servers`nMap Phase Ready Players Age`n--- ----- ----- ------- ---`n30m 0 21 CB_Ecolab_Bronze_Green_024`nOvermap Running true 1 33m"
        $json = '{"items":[{"status":{"servers":[{"partitionMap":"CB_Ecolab_Bronze_Green_024","ordinalIndex":21,"phase":"Startup","ready":false}]}}]}'
        $rows = @( (ConvertFrom-BgStatusText -Text $text -BgJson $json).gameServers )
        $rows.Count | Should -Be 2
        $rows[0].map | Should -Be 'CB_Ecolab_Bronze_Green_024'
        $rows[0].phase | Should -Be 'Startup'
        $rows[0].players | Should -Be 'Unknown'
        $rows[0].age | Should -Be '30m'
        $rows[1].players | Should -Be '1'
    }

    It 'ignores a rotated row when the map and ordinal cannot both be confirmed' {
        $known = @{'21' = [pscustomobject]@{partitionMap='Survival_1';phase='Running';ready=$true}}
        @(Get-BgGameServerValues -Line '30m 0 21 CB_Ecolab_Bronze_Green_024' -StructuredServers $known).Count | Should -Be 0
    }

    It 'keeps actual draining server rows while ignoring an ANSI-colored empty-table notice' {
        $notice = "$([char]27)[33mNo resources found in funcom-seabass-sh-example namespace.$([char]27)[0m"
        @(Get-BgGameServerValues -Line $notice).Count | Should -Be 0
        $text = "Game Servers`nMap Phase Ready Players Age`n--- ----- ----- ------- ---`nSurvival_1 Reconciling Stopping False 0 2m"
        $parsed = ConvertFrom-BgStatusText -Text $text
        @($parsed.gameServers).Count | Should -Be 1
        $parsed.gameServers[0].map | Should -Be 'Survival_1'
        $parsed.gameServers[0].phase | Should -Be 'Reconciling Stopping'
    }
}

Describe 'Repair-DuneBgInfoRawOutput' {
    It 'rewrites a drifted row from JSON and marks it corrected' {
        # Multi-word title "Dune, my Arrakis" -> Funcom puts "my" in the Status cell.
        $drifted = @"
Battlegroup: sh-abc123
Battlegroup Info
Status     Database   Gateway    Director   Uptime
---------- ---------- ---------- ---------- --------
my         Healthy    Running    Ready      3d4h
Game Servers
"@
        $out = Repair-DuneBgInfoRawOutput -Text $drifted -Info $script:Info
        $row = Get-InfoRow -Text $out

        $row | Should -Match 'DST-corrected'
        # Each canonical value lands under its own column header.
        $vals = @(Get-BgRowValues -Line $row -Cols (Get-BgColumnSpans -Header 'Status     Database   Gateway    Director   Uptime' -Dashes '---------- ---------- ---------- ---------- --------'))
        $vals[0] | Should -Be 'Healthy'
        $vals[1] | Should -Be 'Healthy'
        $vals[2] | Should -Be 'Running'
        $vals[3] | Should -Be 'Ready'
    }

    It 'leaves an already-correct row verbatim (no marker)' {
        $clean = @"
Battlegroup: sh-abc123
Battlegroup Info
Status     Database   Gateway    Director   Uptime
---------- ---------- ---------- ---------- --------
Healthy    Healthy    Running    Ready      3d4h
"@
        $out = Repair-DuneBgInfoRawOutput -Text $clean -Info $script:Info
        $out | Should -Be ($clean -replace "`r`n", "`n")
        $out | Should -Not -Match 'DST-corrected'
    }

    It 'returns text unchanged when JSON info is absent' {
        $drifted = "Battlegroup Info`nStatus     Database`n---------- ----------`nmy         Healthy"
        Repair-DuneBgInfoRawOutput -Text $drifted -Info $null | Should -Be $drifted
    }

    It 'does nothing when there is no Battlegroup Info table' {
        $text = "Battlegroup: sh-abc123`nNo resources found in namespace"
        Repair-DuneBgInfoRawOutput -Text $text -Info $script:Info | Should -Be $text
    }
}

Describe 'ConvertFrom-DuneBgJsonStatus server title' {
    It 'returns the title already present in the status SSH payload' {
        $json = @{
            items = @(@{
                metadata = @{ name = 'sh-abc123' }
                spec = @{ title = 'Dune, my Arrakis' }
                status = @{ phase = 'Healthy' }
            })
        } | ConvertTo-Json -Depth 6

        $result = ConvertFrom-DuneBgJsonStatus -JsonText $json

        $result.name | Should -Be 'sh-abc123'
        $result.title | Should -Be 'Dune, my Arrakis'
    }

    It 'falls back to the operator title annotation' {
        $json = @{
            items = @(@{
                metadata = @{
                    name = 'sh-abc123'
                    annotations = @{ 'igw.funcom.com/battlegroup-title' = 'Annotated title' }
                }
                spec = @{}
                status = @{ phase = 'Healthy' }
            })
        } | ConvertTo-Json -Depth 6

        (ConvertFrom-DuneBgJsonStatus -JsonText $json).title | Should -Be 'Annotated title'
    }
}

Describe 'Overview player placement' {
    It 'maps separate Kubernetes shards to the same serverstats order as the table' {
        $text = "Game Servers`nMap Phase Ready Players Age`n--- ----- ----- ------- ---`nSurvival_1 Running true 1 11m`nSurvival_1 Running true 1 22m"
        $json = '{"status":{"servers":[{"partitionMap":"Survival_1","ordinalIndex":1,"partitionIndex":1},{"partitionMap":"Survival_1","ordinalIndex":11,"partitionIndex":11}]}}'
        $rows = (ConvertFrom-BgStatusText -Text $text -BgJson $json -ServerStatsRows @("Survival_1`t11","Survival_1`t1")).gameServers
        $rows.overviewPartition -join ',' | Should -Be '11,1'
    }

    It 'labels named Hagga and Deep Desert rows by partition, even when serverstats is reordered' {
        $text = "Game Servers`nMap Phase Ready Players Age`n--- ----- ----- ------- ---`nSurvival_1 Running true 0 1m`nDeepDesert_1 Running false 0 2m`nDeepDesert_1 Running true 0 3m"
        $json = @{
            spec = @{serverGroup=@{template=@{spec=@{sets=@(
                @{map='Survival_1';podSpecs=@(@{index=1;arguments=@("Bgd.ServerDisplayName 'Hagga West'")})},
                @{map='DeepDesert_1';podSpecs=@(@{index=39;arguments=@("Bgd.ServerDisplayName 'Deep Desert PvP'")})}
            )}}}}
            status = @{servers=@(
                @{partitionMap='Survival_1';ordinalIndex=1;partitionIndex=1},
                @{partitionMap='DeepDesert_1';ordinalIndex=7;partitionIndex=8},
                @{partitionMap='DeepDesert_1';ordinalIndex=5;partitionIndex=39}
            )}
        } | ConvertTo-Json -Depth 20
        $rows = (ConvertFrom-BgStatusText -Text $text -BgJson $json -ServerStatsRows @("Survival_1`t1","DeepDesert_1`t5","DeepDesert_1`t7")).gameServers
        $rows[0].sietchName | Should -Be 'Hagga West'
        $rows[1].sietchName | Should -Be 'Deep Desert PvP'
        $rows[1].ready | Should -Be 'false'
        $rows[2].sietchName | Should -BeNullOrEmpty
        $rows[2].overviewPartition | Should -Be 8
    }

    It 'counts the occupied map once and retains lifecycle counts on <Backend>' -ForEach @(
        @{Backend='Kubernetes';World='';Ip='192.0.2.20'}
        @{Backend='NextGen';World='sh-0123456789abcdef-abcdef';Ip=''}
    ) {
        $bg = @{available=$true;gameServers=@(
            @{map='Overmap';overviewPartition=2;players='1';ready='true'}
            @{map='CB_Ecolab_Bronze_Green_024';overviewPartition=21;players='1';ready='false'}
        )}
        Mock Invoke-DuneWorldListQuery {
            @{ok=$true; columns=@('partition_id','players'); rows=@(, @('21','1'))}
        }
        $result = Add-DuneOverviewPlayerCounts -Battlegroup $bg -Ip $Ip -World $World
        $result.gameServers.overviewPlayers -join ',' | Should -Be '0,1'
        $result.gameServers.players -join ',' | Should -Be '1,1'
        $result.gameServers[1].ready | Should -Be 'false'
        $bg.gameServers[0].ContainsKey('overviewPlayers') | Should -BeFalse
        Should -Invoke Invoke-DuneWorldListQuery -Exactly -Times 1 -ParameterFilter {
            $Sql -match "online_status::text = 'Online'" -and $Sql -match 'COALESCE\(NULLIF\(pawn.partition_id'
        }
    }

    It 'shows unknown rather than replaying overlapping pod counts when the roster read fails' {
        Mock Invoke-DuneWorldListQuery { @{ok=$false} }
        $bg = @{available=$true;gameServers=@(@{map='Overmap';overviewPartition=2;players='1'})}
        $result = Add-DuneOverviewPlayerCounts -Battlegroup $bg -Ip '192.0.2.20'
        $result.gameServers[0].overviewPlayers | Should -Be 'Unknown'
        $result.gameServers[0].players | Should -Be '1'
    }
}
