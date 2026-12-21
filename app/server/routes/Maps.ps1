# Routes for on-demand map control (currently DeepDesert).

# Versioned Maps reads renew a short viewer lease. Responses remain cache-only;
# the background worker does no source reads after the last viewer expires.
Register-DuneRoute -Method GET -Path '/api/v1/maps/catalog' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if (-not $world) { (Get-DunePlatformCoordinationTable)['maps:viewer-until'] = [DateTime]::UtcNow.AddMinutes(2) }
    try {
        $requestId = if ($routeParams.requestId) { [string]$routeParams.requestId } else { New-DuneRequestId }
        Write-DuneJson -Response $res -Body (Get-DuneMapsCatalogResponse -World $world -RequestId $requestId)
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/v1/maps/deep-desert' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if (-not $world) { (Get-DunePlatformCoordinationTable)['maps:viewer-until'] = [DateTime]::UtcNow.AddMinutes(2) }
    try {
        $requestId = if ($routeParams.requestId) { [string]$routeParams.requestId } else { New-DuneRequestId }
        Write-DuneJson -Response $res -Body (Get-DuneDeepDesertMapResponse -World $world -RequestId $requestId)
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/v1/maps/deep-desert/layers/{layer}' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if (-not $world) { (Get-DunePlatformCoordinationTable)['maps:viewer-until'] = [DateTime]::UtcNow.AddMinutes(2) }
    try {
        $layer = [string]$routeParams.layer
        if ($layer -notin @('active-spice','public-poi')) {
            Write-DuneError -Response $res -Status 404 -Message "Unknown Deep Desert layer '$layer'."
            return
        }
        $requestId = if ($routeParams.requestId) { [string]$routeParams.requestId } else { New-DuneRequestId }
        Write-DuneJson -Response $res -Body (
            Get-DuneDeepDesertLayerResponse -World $world -RequestId $requestId -LayerId $layer)
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

# Static route — clears drifted partitions so on-demand maps launch again.
# Registered separately from /api/maps/{key} (it's a POST so there's no
# collision with the GET param route).
Register-DuneRoute -Method POST -Path '/api/maps/fix-partitions' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $result = Invoke-WithDuneLock -Name 'ondemand-maps' -Script { Invoke-DuneFixOnDemandPartitions }
        if (-not $result.ok -and $result.status) {
            Write-DuneError -Response $res -Status $result.status -Message $result.message
            return
        }
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

# Static route — restart (delete) the pod(s) backing a map's ServerSet so the
# operator recreates them fresh. Body: { key: 'survival' | 'deepdesert' }.
# POST so there's no collision with the GET /api/maps/{key} param route.
Register-DuneRoute -Method POST -Path '/api/maps/restart-pods' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $key = [string](Get-DuneBodyValue -Body $body -Name 'key')
        if ([string]::IsNullOrWhiteSpace($key)) {
            Write-DuneError -Response $res -Status 400 -Message 'key is required (survival or deepdesert).'
            return
        }
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            if ($key -notin @('survival','deepdesert')) {
                Write-DuneError -Response $res -Status 400 -Message 'Choose Hagga Basin or Deep Desert.'
                return
            }
            Invoke-DuneNextGenOnDemandMapRoute -Response $res -World $world -Key $key -Operation restart `
                -Force:([string]$req.QueryString['force'] -in @('true','1','yes'))
            return
        }
        if (-not (Test-DuneDisruptiveActionGuard -Req $req -Res $res -Action "restarting the $key map pods")) { return }
        $result = Invoke-WithDuneLock -Name 'ondemand-maps' -Script { Restart-DuneMapPods -Key $key }
        if (-not $result.ok -and $result.status) {
            Write-DuneError -Response $res -Status $result.status -Message $result.message
            return
        }
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/maps/{key}' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        if ($nextGen) {
            $name = Get-DuneNextGenDashboardMap -Key ([string]$routeParams.key)
            if (-not $name) {
                Write-DuneError -Response $res -Status 404 -Message 'Unknown NextGen map.'
                return
            }
            $definition = Get-DuneNextGenMapDefinition -Name $name
            $target = Get-DuneNextGenDashboardStatus -World $nextGen
            $map = $target.maps | Where-Object partition -eq $definition.partition
            $present = $null -ne $map
            $active = $map.state -eq 'running'
            $ready = $active -and $map.gameReady -eq $true
            Write-DuneJson -Response $res -Body @{ok=$true;key=$routeParams.key;label=$definition.label;present=$present
                running=$ready;playersOnline=$map.players;readyInstances=[int]$ready
                targetInstances=[int]$present;activeInstances=[int]$active;setCount=[int]$present;totalReplicas=[int]$active
                hasDisabledPart=$false;sets=@()}
            return
        }
        $state = Get-DuneOnDemandMapState -Key $routeParams.key
        if (-not $state.ok) {
            Write-DuneError -Response $res -Status $state.status -Message $state.message
            return
        }
        if ([string]$routeParams.requestPrincipal.type -eq 'linked-player') {
            $state = @{
                ok=$true; key=$state.key; label=$state.label; running=[bool]$state.running
                playersOnline=$state.playersOnline; present=[bool]$state.present
                targetInstances=$state.targetInstances; readyInstances=$state.readyInstances
            }
        }
        Write-DuneJson -Response $res -Body $state
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

function Get-DuneNextGenDashboardMap {
    param([string]$Key)
    @{deepdesert='DeepDesert_1';survival='Survival_1';polarsink='PolarCap_1';arakeen='SH_Arrakeen';harkovillage='SH_HarkoVillage'}[$Key]
}

function Invoke-DuneNextGenOnDemandMapRoute {
    param($Response, [string]$World, [string]$Key, [string]$Operation, [bool]$Force)
    $name = Get-DuneNextGenDashboardMap -Key $Key
    if (-not $name) { Write-DuneError -Response $Response -Status 404 -Message 'Unknown NextGen map.'; return }
    $definition = Get-DuneNextGenMapDefinition -Name $name
    $payload = @{operation=$Operation;force=$Force}
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $result = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action map-control -Partition $definition.partition -Payload $payload
            break
        } catch {
            # The guest returns this only when it did not acquire the control
            # lock. Do not repeat operations with an uncertain outcome.
            if ($_.Exception.Message -cne 'A NextGen operation is already in progress.') { throw }
            if ($attempt -eq 3) {
                Write-DuneError -Response $Response -Status 503 -Message 'The server is finishing another operation. Refresh the map status before retrying.'
                return
            }
            Start-Sleep -Milliseconds 750
        }
    }
    $statusCode = if ($result.requiresConfirmation) { 409 } else { 200 }
    $body = @{
        ok=[bool]$result.ok; key=$Key; label=$definition.label; noop=[bool]$result.noop
        playersOnline=$result.playersOnline; requiresConfirmation=[bool]$result.requiresConfirmation; message=$result.message
    }
    if ($result.requiresConfirmation) { $body.conflict = 'players_online'; $body.players = @(); $body.playerNames = @() }
    Write-DuneJson -Response $Response -Status $statusCode -Body $body
}

Register-DuneRoute -Method POST -Path '/api/maps/{key}/start' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            Invoke-DuneNextGenOnDemandMapRoute -Response $res -World $world -Key $routeParams.key -Operation start -Force $false
            return
        }
        $result = Invoke-WithDuneLock -Name 'ondemand-maps' -Script { Start-DuneOnDemandMap -Key $routeParams.key }
        if (-not $result.ok -and $result.status) {
            Write-DuneError -Response $res -Status $result.status -Message $result.message
            return
        }
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method POST -Path '/api/maps/{key}/stop' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        # ?force=true bypasses the "players online" guard
        $force = $false
        try {
            $q = $req.Url.Query
            if ($q -and $q -match '(?:^|[?&])force=(true|1|yes)(?:&|$)') { $force = $true }
        } catch {}
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            Invoke-DuneNextGenOnDemandMapRoute -Response $res -World $world -Key $routeParams.key -Operation stop -Force $force
            return
        }
        $result = Invoke-WithDuneLock -Name 'ondemand-maps' -Script { Stop-DuneOnDemandMap -Key $routeParams.key -Force:$force }
        if (-not $result.ok -and $result.status) {
            # 409 = players online, needs confirmation. Return the body so
            # the frontend can show the count and re-POST with ?force=true.
            if ($result.status -eq 409) {
                $res.StatusCode = 409
                Write-DuneJson -Response $res -Body $result
                return
            }
            Write-DuneError -Response $res -Status $result.status -Message $result.message
            return
        }
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message
    }
}
