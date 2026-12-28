function Invoke-DuneCrossMapRestore {
    param($Request, $Response, [ValidateSet('status','enable','disable')][string]$Action)

    try {
        $nextGen = Get-DuneSelectedNextGenWorld -Request $Request
        if ($nextGen) {
            $result = if ($Action -eq 'status') {
                Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action cross-map-restore-read
            } else {
                Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action cross-map-restore-save -Payload @{enabled = $Action -eq 'enable'}
            }
        } else {
            $ctx = Get-DuneDbContext -SkipGuestRecovery
            if (-not $ctx.ok) {
                if ($Action -ne 'status') {
                    Write-DuneError -Response $Response -Status $ctx.status -Message $ctx.message
                    return
                }
                Write-DuneJson -Response $Response -Body @{ok=$true;available=$false;message=$ctx.message}
                return
            }
            $path = Join-Path $script:AppDir 'resources/NextGen/runtime/cross_map_restore.sql'
            if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                $path = Join-Path $script:AppDir '../nextgen/runtime/cross_map_restore.sql'
            }
            $transaction = if ($Action -eq 'status') { 'READ ONLY' } else { 'READ WRITE' }
            $sql = (Get-Content -LiteralPath $path -Raw -ErrorAction Stop).
                Replace('__DST_ACTION__', $Action).
                Replace('__DST_TRANSACTION__', $transaction)
            $output = Invoke-DuneSqlRawStdin -Ip $ctx.ip -Sql $sql -TimeoutSec 20
            if (Test-DunePsqlError -Output $output) {
                throw (Get-DunePsqlErrorMessage -Output $output)
            }
            $state = @($output -split '\r?\n' | Where-Object { $_.StartsWith('{') })
            if ($state.Count -ne 1) { throw 'The battlegroup did not return a cross-map restoration state.' }
            $result = $state[0] | ConvertFrom-Json -ErrorAction Stop
        }
        Write-DuneJson -Response $Response -Body $result
    } catch {
        $status = if ($Action -eq 'status') { 503 } else { 409 }
        Write-DuneError -Response $Response -Status $status -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/gameconfig/cross-map-restore' -Handler {
    param($req, $res, $routeParams, $body)
    Invoke-DuneCrossMapRestore -Request $req -Response $res -Action status
}

Register-DuneRoute -Method PUT -Path '/api/gameconfig/cross-map-restore' -Handler {
    param($req, $res, $routeParams, $body)
    if ($body -isnot [hashtable] -or $body.Count -ne 1 -or $body['enabled'] -isnot [bool]) {
        Write-DuneError -Response $res -Status 400 -Message 'enabled must be a JSON boolean.'
        return
    }
    $action = if ($body['enabled']) { 'enable' } else { 'disable' }
    Invoke-DuneCrossMapRestore -Request $req -Response $res -Action $action
}
