Register-DuneRoute -Method GET -Path '/api/vm-storage' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    try {
        $world = Get-DuneSelectedNextGenWorld -Request $req
        $plan = if ($world) { (Invoke-DuneNextGenRequest -ExpectedWorld $world -Action storage-inspect).data } else { Get-DuneVmStoragePlan }
        Write-DuneJson -Response $res -Body $plan
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}
Register-DuneRoute -Method GET -Path '/api/vm-storage/status' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    try {
        $world = Get-DuneSelectedNextGenWorld -Request $req
        $state = if ($world) { (Invoke-DuneNextGenRequest -ExpectedWorld $world -Action storage-status).data } else { Get-DuneVmStorageStatus }
        Write-DuneJson -Response $res -Body $state
    } catch { Write-DuneError -Response $res -Status 400 -Message $_.Exception.Message }
}
Register-DuneRoute -Method POST -Path '/api/vm-storage/expand' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    try {
        if($body -isnot [hashtable] -or $body.confirmed -isnot [bool] -or -not $body.confirmed){throw 'Review the storage preview and confirm expansion.'}
        $world = Get-DuneSelectedNextGenWorld -Request $req
        $result = if ($world) {
            Expand-DuneNextGenVmStorage -World $world -Revision ([string]$body.revision)
        } else {
            Expand-DuneVmStorage -Revision ([string]$body.revision)
        }
        Write-DuneJson -Response $res -Body $result
    }catch{Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message}
}

Register-DuneRoute -Method POST -Path '/api/vm-storage/tools' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    try {Write-DuneJson -Response $res -Body (Install-DuneVmStorageTools)}catch{Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message}
}
