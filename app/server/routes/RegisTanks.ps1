Register-DuneRoute -Method GET -Path '/api/gameplay/vehicles/regis-tanks' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if ($world) {
        try { Write-DuneJson -Response $res -Body (Get-DuneRegisTankSupport -World $world) }
        catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
        return
    }
    $ctx = Get-DuneGameConfigContext
    if (-not $ctx.ok) { Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message; return }
    try { Write-DuneJson -Response $res -Body (Get-DuneRegisTankSupport -Ip $ctx.ip) }
    catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/gameconfig/regis-tanks' -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if ($world) {
        try { Write-DuneJson -Response $res -Body (Invoke-DuneNextGenRequest -ExpectedWorld $world -Action regis-status) }
        catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
        return
    }
    $ctx = Get-DuneGameConfigContext
    if (-not $ctx.ok) { Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message; return }
    try {
        $deployment = Get-DuneRegisTankDeployment -Ip $ctx.ip
        Write-DuneJson -Response $res -Body @{enabled=($deployment.managed -and $deployment.optedIn);supported=$deployment.supported;legacyPending=($deployment.managed -and -not $deployment.optedIn)}
    } catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/gameconfig/regis-tanks' -Handler {
    param($req, $res, $routeParams, $body)
    if ($body -isnot [hashtable] -or $body.enabled -isnot [bool]) { Write-DuneError -Response $res -Status 400 -Message 'enabled must be a boolean.'; return }
    $world = Get-DuneSelectedNextGenWorld $req
    if ($world) {
        try {
            $ack = $body.acknowledgeStoredTanks -is [bool] -and $body.acknowledgeStoredTanks
            $result = Invoke-WithDuneLock -Name "nextgen-regis-tanks-$world" -TimeoutSec 5 -Script {
                Enable-DuneNextGenRegisTankCompatibility -World $world -Enabled $body.enabled -AcknowledgeStoredTanks $ack
            }
            Write-DuneJson -Response $res -Body $result
        } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
        return
    }
    $ctx = Get-DuneGameConfigContext
    if (-not $ctx.ok) { Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message; return }
    try {
        $ack = $body.acknowledgeStoredTanks -is [bool] -and $body.acknowledgeStoredTanks
        $result = Invoke-WithDuneLock -Name 'regis-tanks-activation' -Script { Set-DuneRegisTankCompatibility -Ip $ctx.ip -Enabled $body.enabled -AcknowledgeStoredTanks:$ack }
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/gameplay/vehicles/regis-tanks' -Handler {
    param($req, $res, $routeParams, $body)
    try {
        $actorId = [long](Get-DuneBodyValue -Body $body -Name 'actor_id')
        $template = [string](Get-DuneBodyValue -Body $body -Name 'template_name')
        Invoke-DunePlayerWriteRoute -Response $res -World (Get-DuneSelectedNextGenWorld $req) -Action {
            param($ip,$world)
            if ($world) {
                return Invoke-WithDuneLock -Name "nextgen-vehicle-spawn-$world" -Script {
                    Invoke-DuneRegisTankGrant -World $world -ActorId $actorId -TemplateName $template
                }
            }
            Invoke-DuneRegisTankGrant -Ip $ip -ActorId $actorId -TemplateName $template
        }
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}
