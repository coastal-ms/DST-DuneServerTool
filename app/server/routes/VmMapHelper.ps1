Register-DuneRoute -Method GET -Path '/api/v1/maps/vm-helper' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            Write-DuneJson -Response $res -Body (Invoke-DuneNextGenRequest -ExpectedWorld $world -Action atlas-status)
            return
        }
        $state=Get-DuneVmMapState
        if ($state.enabled -and $state.phase -eq 'ready') { $state=Set-DuneVmMapCollection -Action 'status' }
        Write-DuneJson -Response $res -Body $state
    }
    catch { Write-DuneError -Response $res -Status 503 -Message 'VM map status is unavailable. Check the VM connection and retry.' }
}

Register-DuneRoute -Method POST -Path '/api/v1/maps/vm-helper' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        if ($world) {
            if (-not $body.resourcesAccepted) { throw 'Accept the Live Map resource requirements before installing the helper.' }
            Write-DuneJson -Response $res -Body (Invoke-WithDuneLock -Name "nextgen-atlas-$world" -Script { Install-DuneNextGenAtlas -World $world })
            return
        }
        if (-not (Get-DuneVmMapState).enabled -and -not $body.resourcesAccepted) { throw 'Accept the Live Map resource requirements before installing the helper.' }
        Write-DuneJson -Response $res -Body (Start-DuneVmMapSetup)
    }
    catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method DELETE -Path '/api/v1/maps/vm-helper' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        $state = if ($world) { Invoke-WithDuneLock -Name "nextgen-atlas-$world" -Script { Invoke-DuneNextGenRequest -ExpectedWorld $world -Action atlas-remove } }
                 else { Start-DuneVmMapSetup -Remove }
        Write-DuneJson -Response $res -Body $state
    }
    catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/v1/maps/vm-helper/control' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $world = Get-DuneSelectedNextGenWorld $req
        $state = if ($world) { Set-DuneNextGenAtlasCollection -World $world -Action ([string]$body.action) -Preferences $body.preferences }
                 else { Set-DuneVmMapCollection -Action ([string]$body.action) -Preferences $body.preferences }
        Write-DuneJson -Response $res -Body $state
    }
    catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/v1/maps/vm-helper/resume' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    try {
        if (Get-DuneSelectedNextGenWorld $req) { throw 'The selected VM has changed.' }
        Resume-DuneVmMapSetup
        $helper = Get-DuneVmMapState
        Write-DuneJson -Response $res -Body @{pending=($helper.enabled -and $helper.phase -ne 'ready')}
    } catch { Write-DuneError -Response $res -Status 409 -Message 'VM map update is pending.' }
}
