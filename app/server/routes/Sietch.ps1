# Sietches API — list, add, remove the last shard.
# Add/Remove patch the K8s BG CRD via SSH; restart the battlegroup to apply.

Register-DuneRoute -Method GET -Path '/api/sietches' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        $r = if ($world) { Invoke-DuneNextGenRequest -ExpectedWorld $world -Action sietches-read }
             else { Get-DuneSietchOverview }
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

# Bulk configure: set the number of Hagga sietches (1-6), optionally name each,
# and clean-restart the battlegroup. Body: { count:int, names?:string[], applyNames?:bool }
Register-DuneRoute -Method POST -Path '/api/sietches/config' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        if (-not $world -and -not (Test-DuneDisruptiveActionGuard -Req $req -Res $res -Action 'reconfiguring Sietches and restarting the battlegroup')) { return }
        # $body is a [hashtable] (see ConvertFrom-DuneRequestJson) - use ContainsKey,
        # NOT $body.PSObject.Properties[...] which reads the hashtable's own .NET
        # members (Count/Keys/...) and silently misses JSON keys like applyNames.
        $desertCount = 0
        if ($body -is [hashtable] -and $body.ContainsKey('desertCount')) {
            $desertCount = [int]$body.desertCount
            if ($desertCount -lt 1 -or $desertCount -gt 6) { throw 'Choose one to six Deep Deserts.' }
        }
        $count = 0
        if ($body -is [hashtable] -and $body.ContainsKey('count')) { $count = [int]$body['count'] }
        $applyNames = $false
        if ($body -is [hashtable] -and $body.ContainsKey('applyNames')) { $applyNames = [bool]$body['applyNames'] }
        $names = @()
        if ($body -is [hashtable] -and $body.ContainsKey('names') -and $body['names']) { $names = @($body['names'] | ForEach-Object { [string]$_ }) }
        $r = if ($world) {
            Invoke-WithDuneLock -Name "nextgen-vm-$world" -Script {
                Invoke-DuneNextGenRequest -ExpectedWorld $world -Action sietches-save -Payload @{
                    count=$count;names=$names;applyNames=$applyNames;desertCount=$desertCount
                }
            }
        } else { Set-DuneSietchConfig -Count $count -DesertCount $desertCount -Names $names -ApplyNames $applyNames }
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}
