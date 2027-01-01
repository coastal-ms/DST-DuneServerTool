BeforeAll {
    . (Join-Path $PSScriptRoot '../app/lib/K8s.ps1')
    . (Join-Path $PSScriptRoot '../app/server/lib/Sietch.ps1')
    function Invoke-V6Ssh { param($Ip,$Cmd,$TimeoutSec,$StdinData,[switch]$SeparateStreams) }
    function Get-V6DbPort { 15432 }
}

Describe 'Kubernetes Deep Desert availability' {
    It 'keeps the catalog and names while limiting direct travel to the original partition' {
        $bg = @{
            metadata=@{uid='fixture';resourceVersion='17';annotations=@{unrelated='keep'}}
            spec=@{
                database=@{template=@{spec=@{deployment=@{spec=@{worldPartitions=@(
                    @{map='DeepDesert_1';partitions=@(@{id=8;dimension=0},@{id=39;dimension=1})}
                    @{map='Overmap';partitions=@(@{id=2;dimension=0})}
                )}}}}}
                serverGroup=@{template=@{spec=@{sets=@(
                    @{map='DeepDesert_1';partitions=@(8,39);podSpecs=@(
                        @{ index=39; arguments=@("Bgd.ServerDisplayName 'South'") }
                    )}
                    @{map='Overmap';partitions=@(2);podSpecs=@(
                        @{ index=2; arguments=@('-Unrelated=keep','-execcmds="igw.travel.dimensionselection.enabled 1,Demo.Command"') }
                    )}
                )}}}
                utilities=@{director=@{spec=@{configFiles=@{files=@{
                    'director.ini'="[ InstancingModes ]`r`nDeepDesert_1=Dimension`r`nPolarCap_1=ClassicalInstancing`r`n[ DeepDesert_1 ]`r`nEnforceSameHomeDimensionForAll=false`r`nMinServers=0`r`n"
                }}}}}
            }
            status=@{servers=@(@{partitionMap='DeepDesert_1';partitionIndex=8},@{partitionMap='DeepDesert_1';partitionIndex=39})}
        } | ConvertTo-Json -Depth 30 | ConvertFrom-Json
        $patch = @(Get-DuneK8sDeepDesertAvailabilityPatch -Bg $bg -Partition 39 -Enabled $false)
        ($patch | Where-Object path -like '*/sets/0/partitions').value | Should -Be @(8)
        $ini = ($patch | Where-Object path -like '*/director.ini').value
        $ini | Should -Match 'DeepDesert_1=ClassicalInstancing'
        $ini | Should -Match 'EnforceSameHomeDimensionForAll=true'
        $ini | Should -Match 'PolarCap_1=ClassicalInstancing'
        $ini | Should -Match 'MinServers=0'
        @($patch | Where-Object path -like '*worldPartitions*').Count | Should -Be 0
        $overland = ($patch | Where-Object path -like '*/sets/1/podSpecs').value[0]
        $overland.arguments[0] | Should -Be '-Unrelated=keep'
        $overland.arguments[1] | Should -Be '-execcmds="igw.travel.dimensionselection.enabled 1,Demo.Command,igw.travel.dimensionselection.enabled  0"'

        $bg.metadata.annotations | Add-Member -NotePropertyName 'duneservertool.com/disabled-deep-deserts' -NotePropertyValue '[39]'
        $extra = Get-V6ConfiguredDeepDesertInstancesFromBg -Bg $bg | Where-Object partitionId -eq 39
        $extra.enabled | Should -BeFalse
        $extra.name | Should -Be 'South'
        (Get-V6DeepDesertInstancesFromBg -Bg $bg).PartitionId | Should -Be @(8)
        $bg.spec.utilities.director.spec.configFiles.files.'director.ini' = $ini
        $bg.spec.serverGroup.template.spec.sets[1].podSpecs[0].arguments = $overland.arguments
        $restored = @(Get-DuneK8sDeepDesertAvailabilityPatch -Bg $bg -Partition 39 -Enabled $true)
        ($restored | Where-Object path -like '*/sets/0/partitions').value | Should -Be @(8,39)
        ($restored | Where-Object path -like '*/director.ini').value | Should -Match 'DeepDesert_1=Dimension'
        ($restored | Where-Object path -like '*/sets/1/podSpecs').value[0].arguments[1] |
            Should -Be '-execcmds="igw.travel.dimensionselection.enabled 1,Demo.Command"'
        { Get-DuneK8sDeepDesertAvailabilityPatch -Bg $bg -Partition 8 -Enabled $false } | Should -Throw '*only*additional*'
    }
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
