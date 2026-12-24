BeforeAll {
    . (Join-Path $PSScriptRoot '../app/lib/K8s.ps1')
    function Invoke-V6Ssh { param($Ip,$Cmd,$TimeoutSec,$StdinData,[switch]$SeparateStreams) }
    function Get-V6DbPort { 15432 }
}

Describe 'Kubernetes startup map repair' {
    BeforeEach {
        $script:world = @{
            Name='sh-fixture-test'; Ns='funcom-seabass-sh-fixture-test'
            Bg=@{spec=@{database=@{template=@{spec=@{deployment=@{spec=@{worldPartitions=@(
                @{map='Overmap';partitions=@(@{id=1;dimension=0;minX=0;minY=0;maxX=1;maxY=1})}
                @{map='PolarCap_1';partitions=@(@{id=41;dimension=0;minX=0;minY=0;maxX=1;maxY=1})}
                @{map='FutureMap';partitions=@(@{id=99;dimension=2;disable=$true;minX=-1;minY=0;maxX=1;maxY=1})}
            )}}}}}}}
        }
    }

    It 'generates insert-only repair from arbitrary installed map IDs and preserves bounds' {
        $sql = New-DuneK8sPartitionRepairSql -Battlegroup $script:world.Bg
        $script:sqlMatch = [regex]::Match($sql, "decode\('([A-Za-z0-9+/=]+)'")
        $rows = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($script:sqlMatch.Groups[1].Value)) | ConvertFrom-Json
        @($rows.id) | Should -Be @(1,41,99)
        $rows[2].definition.box.min_x | Should -Be -1
        $rows[2].blocked | Should -BeTrue
        $sql | Should -Match 'ON CONFLICT \(partition_id\) DO NOTHING'
        $sql | Should -Not -Match '\bUPDATE dune\.world_partition\b'
    }

    It 'uses the selected StatefulSet pod and stops PostgreSQL on the first error' {
        Mock Invoke-V6Ssh {
            if ($Cmd -like '*get pod*') {return @{exitCode=0;stdout='StatefulSet|sh-fixture-test-db-dbdepl-sts|True'}}
            @{exitCode=0;stdout='verified'}
        }
        Sync-DuneK8sStartupPartitions -Ip '192.0.2.5' -Info $script:world | Should -BeTrue
        Should -Invoke Invoke-V6Ssh -Times 1 -Exactly -ParameterFilter {
            $Cmd -match 'funcom-seabass-sh-fixture-test.*sh-fixture-test-db-dbdepl-sts-0.*ON_ERROR_STOP=1' -and
            $StdinData -match 'LOCK TABLE dune.world_partition'
        }
    }

    It 'does not issue SQL against a pod with unverified ownership' {
        Mock Invoke-V6Ssh { @{exitCode=0;stdout='StatefulSet|different-db-dbdepl-sts|True'} }
        Sync-DuneK8sStartupPartitions -Ip '192.0.2.5' -Info $script:world | Should -BeFalse
        Should -Invoke Invoke-V6Ssh -Times 0 -Exactly -ParameterFilter { $Cmd -match 'psql' }
    }

    It 'rejects duplicate partition IDs before contacting PostgreSQL' {
        $script:world.Bg.spec.database.template.spec.deployment.spec.worldPartitions[2].partitions[0].id = 41
        {New-DuneK8sPartitionRepairSql -Battlegroup $script:world.Bg} | Should -Throw '*invalid partition data*'
    }
}
