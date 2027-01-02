# Routes for Map SpinUp — per-map MinServers floor in the director.ini.

function Get-DuneMapSpinUpJsonBoolean {
    param($Body, [string]$Name)

    $found = $false
    $value = $null
    if ($Body -is [Collections.IDictionary] -and $Body.Contains($Name)) {
        $found = $true
        $value = $Body[$Name]
    } elseif ($null -ne $Body) {
        $property = $Body.PSObject.Properties[$Name]
        if ($null -ne $property) {
            $found = $true
            $value = $property.Value
        }
    }
    return @{
        ok    = ($found -and $value -is [bool])
        value = $value
    }
}

Register-DuneRoute -Method GET -Path '/api/map-spinup/memory' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    $target = Get-DuneSelectedNextGenWorld -Request $req
    if (-not $target) {
        Write-DuneError -Response $res -Status 409 -Message 'Select a NextGen server to manage guest RAM.'
        return
    }
    try { Write-DuneJson -Response $res -Body (Invoke-DuneNextGenRequest -ExpectedWorld $target -Action map-memory-read) }
    catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/map-spinup/memory' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    $target = Get-DuneSelectedNextGenWorld -Request $req
    if (-not $target -or $body -isnot [hashtable] -or (-not $body.ContainsKey('limitMiB') -and -not $body.ContainsKey('policy'))) {
        Write-DuneError -Response $res -Status 400 -Message 'Select a NextGen map and a RAM limit.'
        return
    }
    try {
        $payload = if ($body.ContainsKey('policy')) { @{policy=$body.policy} } else { @{map=$body.map;limitMiB=$body.limitMiB} }
        $updated = Invoke-WithDuneLock -Name "nextgen-map-memory-$target" -Script {
            Invoke-DuneNextGenRequest -ExpectedWorld $target -Action map-memory-save -Payload $payload
        }
        Write-DuneJson -Response $res -Body $updated
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/map-spinup' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        if ($nextGen) {
            $target = Get-DuneNextGenDashboardStatus -World $nextGen
            $hag = $target.maps | Where-Object partition -eq 1
            $hagState = if ($hag.gameReady) {'ready'} elseif ($hag.state -eq 'running') {'starting'} else {'stopped'}
            $maps = @($target.maps | Where-Object { $_.partition -notin @(1,2) -and $_.map -ne 'Survival_1' } | ForEach-Object {
                $definition = Get-DuneNextGenMapDefinition -Name $_.map
                $label = if ($definition) { $definition.label } else { _Get-DuneSpinUpLabel -Map $_.map }
                $enabled = [bool]$_.keepWarm
                $mapKey = $_.map
                if ($_.map -eq 'DeepDesert_1') {
                    $multipleDeserts = @($target.maps | Where-Object map -eq 'DeepDesert_1').Count -gt 1
                    if ($multipleDeserts) { $mapKey = "DeepDesert_1-$($_.partition)" }
                    if ($_.displayName) { $label = $_.displayName }
                    if ($multipleDeserts) { $label = "$label - partition $($_.partition)" }
                }
                @{map=$mapKey;label=$label;group='supported';enabled=$enabled
                    minServers=[int]$enabled;gameReady=$_.gameReady;availablePartitions=1;runtimeState=$_.state
                    startupError=$_.startupError;demandPhase=$_.demandPhase
                    startupQueued=($_.demandPhase -eq 'Queued' -or ($enabled -and $_.state -ne 'running' -and $target.warmQueuePhase -eq 'waiting' -and $_.partition -in $target.warmQueuePartitions))}
            })
            Write-DuneJson -Response $res -Body @{ok=$true;backend='nextgen';maps=$maps;hagga=@{state=$hagState};warmQueue=$target.warmQueue}
            return
        }
        $r = Get-DuneSpinUpMaps
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/map-spinup/startup-sequence' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld -Request $req
    if ($world) {
        try {
            $settings = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action warm-sequence-read
            Write-DuneJson -Response $res -Body @{ enabled = [bool]$settings.enabled }
        } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }
    $config = Read-DuneConfigRaw
    Write-DuneJson -Response $res -Body @{ enabled = ($config['KeepWarmStartupSequence'] -eq 'true') }
}

Register-DuneRoute -Method PUT -Path '/api/map-spinup/startup-sequence' -Handler {
    param($req, $res, $routeParams, $body)
    $enabledInput = Get-DuneMapSpinUpJsonBoolean -Body $body -Name 'enabled'
    if (-not $enabledInput.ok) {
        Write-DuneError -Response $res -Status 400 -Message 'enabled must be a JSON boolean.'
        return
    }
    try {
        $world = Get-DuneSelectedNextGenWorld -Request $req
        if ($world) {
            $settings = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action warm-sequence-save -Payload @{
                enabled=[bool]$enabledInput.value
            }
            Write-DuneJson -Response $res -Body @{ enabled = [bool]$settings.enabled }
            return
        }
        $saved = Invoke-WithDuneLock -Name 'config' -Script {
            Save-DuneConfig -Config @{ KeepWarmStartupSequence = ([string]$enabledInput.value).ToLowerInvariant() }
        }
        Write-DuneJson -Response $res -Body @{ enabled = ($saved['KeepWarmStartupSequence'] -eq 'true') }
    } catch {
        Write-DuneError -Response $res -Status 500 -Message 'Could not save the Keep Warm startup setting.'
    }
}

Register-DuneRoute -Method POST -Path '/api/map-spinup/{map}' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $enabledInput = Get-DuneMapSpinUpJsonBoolean -Body $body -Name 'enabled'
        if (-not $enabledInput.ok) {
            Write-DuneError -Response $res -Status 400 -Message 'enabled must be a JSON boolean.'
            return
        }
        $enabled = [bool]$enabledInput.value
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        if ($nextGen) {
            $map = Get-DuneNextGenMapDefinition -Name $routeParams.map
            if (-not $map) {
                $status = Get-DuneNextGenPreviewStatus -ExpectedWorld $nextGen
                $matched = @($status.maps | Where-Object map -CEQ $routeParams.map)
                if ($routeParams.map -cmatch '^DeepDesert_1-([1-9][0-9]{0,8})$') {
                    $partitionId = [int]$Matches[1]
                    $matched = @($status.maps | Where-Object { $_.map -ceq 'DeepDesert_1' -and $_.partition -eq $partitionId })
                }
                if ($matched.Count -eq 1) {
                    $map = @{partition=$matched[0].partition;label=(_Get-DuneSpinUpLabel -Map $routeParams.map)}
                }
            }
            if (-not $map) {
                Write-DuneError -Response $res -Status 400 -Message 'Unknown NextGen map.'
                return
            }
            if ($map.partition -in @(1,2)) {
                Write-DuneError -Response $res -Status 400 -Message 'Keep Warm applies to optional maps. Overmap and Hagga start with the battlegroup.'
                return
            }
            $null = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action map-warm -Partition $map.partition -Payload @{enabled=$enabled}
            Write-DuneJson -Response $res -Body @{ok=$true;map=$routeParams.map;label=$map.label;enabled=$enabled;minServers=[int]$enabled}
            return
        }

        $r = Invoke-WithDuneLock -Name 'director-ini' -Script { Set-DuneSpinUpMap -Map $routeParams.map -Enabled:$enabled }
        if (-not $r.ok -and $r.status) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method POST -Path '/api/map-spinup/hagga/lifecycle' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $start = Get-DuneMapSpinUpJsonBoolean -Body $body -Name 'start'
        if (-not $start.ok) {
            Write-DuneError -Response $res -Status 400 -Message 'start must be a JSON boolean.'
            return
        }
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        if ($nextGen) {
            $action = if ($start.value) {'start'} else {'stop'}
            $null = Get-DuneNextGenPreviewStatus -ExpectedWorld $nextGen -Action $action -Partition 1
            Write-DuneJson -Response $res -Body @{ok=$true;message="Hagga Basin ${action} completed."}
            return
        }
        $r = Invoke-WithDuneLock -Name 'director-ini' -Script { Set-DuneHaggaLifecycle -Start:$start.value }
        if (-not $r.ok) {
            Write-DuneError -Response $res -Status $r.status -Message $r.message
            return
        }
        Write-DuneJson -Response $res -Body $r
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method POST -Path '/api/map-spinup/{map}/party-sharing' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $sharedInput = Get-DuneMapSpinUpJsonBoolean -Body $body -Name 'shared'
        if (-not $sharedInput.ok) {
            Write-DuneError -Response $res -Status 400 -Message 'shared must be a JSON boolean.'
            return
        }
        $shared = [bool]$sharedInput.value

        $r = Invoke-WithDuneLock -Name 'director-ini' -Script {
            Set-DuneSpinUpMapPartySharing -Map $routeParams.map -Shared:$shared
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
