param([Parameter(Mandatory)][string]$SqlFile,[Parameter(Mandatory)][string]$OutputFile,[int]$MaxRows=2000)
$ErrorActionPreference='Stop'
$atlasAppRoot=if($env:DST_ATLAS_APP_ROOT){[IO.Path]::GetFullPath($env:DST_ATLAS_APP_ROOT)}else{throw 'DST_ATLAS_APP_ROOT is required'}
$script:AppDir=$atlasAppRoot
. (Join-Path $atlasAppRoot 'server\lib\Config.ps1')
. (Join-Path $atlasAppRoot 'lib\Db-Postgres.ps1')
. (Join-Path $atlasAppRoot 'server\lib\Database.ps1')
$mapCfg=Read-DuneConfigRaw
$mapIp=[string]$mapCfg['LastKnownVmIp']
if(-not $mapIp){throw 'No saved VM address'}
$result=Invoke-DuneSqlQuery -Ip $mapIp -Sql ([IO.File]::ReadAllText($SqlFile)) -ReadOnly $true -MaxRows $MaxRows -TimeoutSec 25
if ($result.ok -and [IO.Path]::GetFileName($SqlFile) -ceq 'collect.sql') {
    # Reuse the battlegroup's saved map names without a second query every frame.
    $cachePath = Join-Path (Split-Path -Parent $OutputFile) 'partition-names.json'
    try {
        $cache = if (Test-Path -LiteralPath $cachePath) { Get-Content -LiteralPath $cachePath -Raw | ConvertFrom-Json }
        if (-not $cache -or $cache.ip -cne $mapIp -or ([datetime]::UtcNow - [datetime]$cache.at).TotalSeconds -gt 60) {
            . (Join-Path $atlasAppRoot 'lib/K8s.ps1')
            . (Join-Path $atlasAppRoot 'server/lib/MapSettings.ps1')
            $names = @{}
            $worlds = ((Invoke-V6Ssh -Ip $mapIp -Cmd 'sudo kubectl get battlegroups -A -o json' -TimeoutSec 4) -join "`n") | ConvertFrom-Json
            if (@($worlds.items).Count -ne 1) { throw 'The atlas battlegroup identity is ambiguous.' }
            foreach ($target in (Get-DuneKubernetesMapSettingsTargets -Bg @{Bg=$worlds.items[0]})) {
                if ($target.displayName) { $names[[string]$target.partition] = $target.displayName }
            }
            $cache = @{ip=$mapIp;at=[datetime]::UtcNow.ToString('o');names=$names}
            $cache | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cachePath -Encoding UTF8
        }
        $result['partitionNames'] = $cache.names
    } catch {
        # The read-only map data remains usable with its database labels.
    }
}
$result | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $OutputFile -Encoding utf8
if(-not $result.ok){throw $result.error}
Write-Output ('Read-only rows: '+$result.rowCount)
