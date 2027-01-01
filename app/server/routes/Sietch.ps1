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
        if ($body -is [hashtable] -and $body.ContainsKey('desertEnabled')) {
            $change = $body.desertEnabled
            if ($body.Count -ne 1 -or $change -isnot [hashtable] -or $change.Count -ne 1) {
                Write-DuneError -Response $res -Status 400 -Message 'Select one additional Deep Desert partition.'
                return
            }
            $id = [string]@($change.Keys)[0]
            if ($id -cnotmatch '^[1-9][0-9]{0,8}$' -or $change[$id] -isnot [bool]) {
                Write-DuneError -Response $res -Status 400 -Message 'Select a valid Deep Desert partition and availability.'
                return
            }
            $result = if ($world) {
                Invoke-WithDuneLock -Name "nextgen-vm-$world" -Script {
                    Invoke-DuneNextGenRequest -ExpectedWorld $world -Action sietches-save -Payload @{desertEnabled=$change}
                }
            } else {
                Invoke-WithDuneLock -Name 'director-ini' -Script {
                    Set-DuneK8sDeepDesertEnabled -Partition ([int]$id) -Enabled $change[$id]
                }
            }
            if (-not $result.ok -and $result.status) {
                Write-DuneError -Response $res -Status $result.status -Message $result.message
                return
            }
            Write-DuneJson -Response $res -Body $result
            return
        }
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
                $payload = @{
                    count=$count;names=$names;applyNames=$applyNames;desertCount=$desertCount
                }
                if ($body -is [hashtable] -and $body.ContainsKey('desertNames')) { $payload.desertNames = $body.desertNames }
                Invoke-DuneNextGenRequest -ExpectedWorld $world -Action sietches-save -Payload $payload
            }
        } else {
            if ($body -is [hashtable] -and $body.ContainsKey('desertNames') -and $body.desertNames -isnot [hashtable]) {
                throw 'Deep Desert names must be keyed by partition ID.'
            }
            $config = @{Count=$count;DesertCount=$desertCount;Names=$names;ApplyNames=$applyNames
                DesertNames=$body.desertNames;DesertNamesOnly=($body.desertNamesOnly -eq $true -and $body.desertNames.Count -gt 0)}
            Set-DuneSietchConfig @config
        }
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}
