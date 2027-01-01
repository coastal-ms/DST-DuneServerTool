Register-DuneRoute -Method GET -Path '/api/map-settings' -Handler {
    param($req,$res,$routeParams,$body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($req.QueryString['file'] -ceq 'security-zones') {
        try {
            $target = [string]$req.QueryString['target']
            if ($nextGen) { $result = Invoke-DuneMapSecurityZones -World $nextGen -Target $target }
            else {
                $context = Get-DuneGameConfigContext
                if (-not $context.ok) { Write-DuneError -Response $res -Status $context.status -Message $context.message; return }
                $result = Invoke-DuneMapSecurityZones -Ip $context.ip -Target $target
            }
            Write-DuneJson -Response $res -Body $result
        } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
        return
    }
    if ($nextGen) {
        try {
            if ($req.QueryString['file'] -and $req.QueryString['file'] -cne 'server') { throw 'Choose Custom Server Settings.' }
            Write-DuneJson -Response $res -Body (Get-DuneNextGenMapSettings -World $nextGen -Target ([string]$req.QueryString['target']))
        } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
        return
    }
    $ctx=Get-DuneGameConfigContext;if(-not $ctx.ok){Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message;return}
    try {$file=if($req.QueryString['file']){[string]$req.QueryString['file']}else{'server'};Write-DuneJson -Response $res -Body (Get-DuneMapSettingsPublic (Get-DuneMapSettingsSnapshot -Ip $ctx.ip -Target ([string]$req.QueryString['target']) -File $file))}
    catch {Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message}
}
Register-DuneRoute -Method PUT -Path '/api/map-settings' -Handler {
    param($req,$res,$routeParams,$body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($body -is [hashtable] -and $body.file -ceq 'security-zones') {
        try {
            if ($body.target -isnot [string] -or $body.revision -cnotmatch '^[a-f0-9]{64}$') { throw 'Review the selected map settings.' }
            if ($nextGen) {
                $result = Invoke-WithDuneLock -Name "nextgen-vm-$nextGen" -Script {
                    Invoke-DuneMapSecurityZones -World $nextGen -Target $body.target -Change $body
                }
            } else {
                $context = Get-DuneGameConfigContext
                if (-not $context.ok) { Write-DuneError -Response $res -Status $context.status -Message $context.message; return }
                $result = Invoke-WithDuneLock -Name 'map-settings' -Script {
                    Invoke-DuneMapSecurityZones -Ip $context.ip -Target $body.target -Change $body
                }
            }
            Write-DuneJson -Response $res -Body $result
        } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }
    if ($nextGen) {
        try {
            if ($body -isnot [hashtable] -or -not $body.target) { throw 'Review the selected map settings.' }
            Write-DuneJson -Response $res -Body (Get-DuneNextGenMapSettings -World $nextGen -Target $body.target -Change $body)
        } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }
    $ctx=Get-DuneGameConfigContext;if(-not $ctx.ok){Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message;return}
    try {if($body -isnot [hashtable]){throw 'Review the selected map settings.'};Write-DuneJson -Response $res -Body (Invoke-WithDuneLock -Name 'map-settings' -Script {Save-DuneMapSettings -Ip $ctx.ip -Request $body})}
    catch {Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message}
}
