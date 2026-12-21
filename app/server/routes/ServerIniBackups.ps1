Register-DuneRoute -Method GET -Path '/api/gameconfig/ini-backups' -Handler {
    param($req, $res, $routeParams, $body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($nextGen) {
        try { Write-DuneJson -Response $res -Body (Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action ini-backups) }
        catch { Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message }
        return
    }
    $ctx = Get-DuneGameConfigContext
    if (-not $ctx.ok) { Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message; return }
    try { Write-DuneJson -Response $res -Body (Get-DuneServerIniBackups -Ip $ctx.ip) }
    catch { Write-DuneError -Response $res -Status 500 -Message $_.Exception.Message }
}

function Invoke-DuneServerIniBackupRoute {
        param($req, $res, $body, [string]$operation)
        $nextGen = Get-DuneSelectedNextGenWorld -Request $req
        if ($nextGen) {
            try {
                if ($body.files -isnot [array]) { throw 'Select INI backups first.' }
                $result = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action "ini-backup-$operation" -Payload @{files=$body.files}
                Write-DuneJson -Response $res -Body $result
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        $ctx = Get-DuneGameConfigContext
        if (-not $ctx.ok) { Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message; return }
        try {
            if ($body -isnot [hashtable] -or $body.files -isnot [array]) { throw 'Select INI backups first.' }
            $result = Invoke-WithDuneLock -Name 'server-ini-backups' -Script {
                if ($operation -eq 'download') { Export-DuneServerIniBackups -Ip $ctx.ip -Files $body.files }
                else { Remove-DuneServerIniBackups -Ip $ctx.ip -Files $body.files }
            }
            Write-DuneJson -Response $res -Body $result
        } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/gameconfig/ini-backups/download' -Handler {
    param($req, $res, $routeParams, $body)
    Invoke-DuneServerIniBackupRoute -req $req -res $res -body $body -operation download
}

Register-DuneRoute -Method POST -Path '/api/gameconfig/ini-backups/delete' -Handler {
    param($req, $res, $routeParams, $body)
    Invoke-DuneServerIniBackupRoute -req $req -res $res -body $body -operation delete
}
