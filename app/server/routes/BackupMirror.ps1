# BackupMirror.ps1 — routes for the "Local Backup Mirror" feature.
#
# The Database page exposes a card that lets the user pick a local folder;
# every backup that appears on the VM is SCP'd there. See lib/BackupMirror.ps1
# for the actual copy logic. Copy-only: this route never deletes local files.
#
# GET  /api/db/backup-mirror         → current settings + last sync state
# POST /api/db/backup-mirror         body { enabled?, folder?, includeSettings? }
# POST /api/db/backup-mirror/open    body { folder? }            open in Explorer
# POST /api/db/backup-mirror/sync                                run one mirror pass

Register-DuneRoute -Method GET -Path '/api/db/backup-mirror' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    $world = Get-DuneSelectedNextGenWorld $req
    if ($world) {
        try { Write-DuneJson -Response $res -Body (Read-DuneNextGenBackupMirror $world) }
        catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }
    $state = Read-DuneBackupMirrorState
    Write-DuneJson -Response $res -Body @{
        enabled         = (Get-DuneLocalBackupMirrorEnabled)
        folder          = (Get-DuneLocalBackupMirrorFolder)
        includeSettings = (Get-DuneLocalBackupMirrorIncludeSettings)
        lastMirroredAt  = $state.lastMirroredAt
        lastError       = $state.lastError
        lastCopiedCount = $state.lastCopiedCount
    }
}

Register-DuneRoute -Method POST -Path '/api/db/backup-mirror' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)

    $enabledSpecified = $false
    $folderSpecified  = $false
    $enabled = $false
    $folder  = ''
    $includeSettings = $null

    if ($body -is [hashtable] -or $body -is [System.Collections.IDictionary]) {
        if ($body.ContainsKey('enabled')) { $enabledSpecified = $true; $enabled = [bool]$body['enabled'] }
        if ($body.ContainsKey('folder'))  { $folderSpecified  = $true; $folder  = [string]$body['folder'] }
        if ($body.ContainsKey('includeSettings')) { $includeSettings = $body['includeSettings'] }
    } elseif ($body) {
        if ($null -ne $body.enabled) { $enabledSpecified = $true; $enabled = [bool]$body.enabled }
        if ($null -ne $body.folder)  { $folderSpecified  = $true; $folder  = [string]$body.folder }
        $includeSettings = $body.includeSettings
    }

    if ($null -ne $includeSettings -and $includeSettings -isnot [bool]) {
        Write-DuneError -Response $res -Status 400 -Message 'includeSettings must be a boolean.'
        return
    }
    if (-not $enabledSpecified -and -not $folderSpecified -and $null -eq $includeSettings) {
        Write-DuneError -Response $res -Status 400 -Message 'Supply enabled, folder, or includeSettings.'
        return
    }

    $world = Get-DuneSelectedNextGenWorld $req
    if ($world) {
        try {
            $state = Invoke-DuneNextGenBackupMirrorLocked -World $world -Action {
                $settings = Read-DuneNextGenBackupMirror $world
                if ($enabledSpecified) { $settings.enabled = $enabled }
                if ($folderSpecified) { $settings.folder = $folder.Trim() }
                if ($null -ne $includeSettings) { $settings.includeSettings = $includeSettings }
                if ($settings.folder -and $settings.folder -notmatch '^[A-Za-z]:[\\/]') { throw 'Choose a local Windows backup folder.' }
                Save-DuneNextGenBackupMirror -World $world -State $settings
                $settings.ok = $true
                $settings
            }
            Write-DuneJson -Response $res -Body $state
        } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }

    $updates = @{}
    if ($enabledSpecified) {
        $updates['LocalBackupMirrorEnabled'] = if ($enabled) { 'true' } else { 'false' }
    }
    if ($folderSpecified) {
        $updates['LocalBackupMirrorFolder'] = ($folder.Trim())
    }
    if ($null -ne $includeSettings) {
        $updates['LocalBackupMirrorIncludeSettings'] = if ($includeSettings) { 'true' } else { 'false' }
    }
    Save-DuneConfig -Config $updates | Out-Null

    $state = Read-DuneBackupMirrorState
    Write-DuneJson -Response $res -Body @{
        ok              = $true
        enabled         = (Get-DuneLocalBackupMirrorEnabled)
        folder          = (Get-DuneLocalBackupMirrorFolder)
        includeSettings = (Get-DuneLocalBackupMirrorIncludeSettings)
        lastMirroredAt  = $state.lastMirroredAt
        lastError       = $state.lastError
        lastCopiedCount = $state.lastCopiedCount
    }
}

Register-DuneRoute -Method POST -Path '/api/db/backup-mirror/open' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    $folder = $null
    if ($body -is [hashtable] -or $body -is [System.Collections.IDictionary]) {
        if ($body.ContainsKey('folder')) { $folder = [string]$body['folder'] }
    } elseif ($body -and $body.folder) {
        $folder = [string]$body.folder
    }
    if (-not $folder) {
        $world = Get-DuneSelectedNextGenWorld $req
        $folder = if ($world) { (Read-DuneNextGenBackupMirror $world).folder } else { Get-DuneLocalBackupMirrorFolder }
    }
    if (-not $folder) {
        Write-DuneError -Response $res -Status 400 -Message 'No mirror folder set.'
        return
    }
    if (-not (Test-Path -LiteralPath $folder)) {
        try {
            New-Item -ItemType Directory -Path $folder -Force -ErrorAction Stop | Out-Null
        } catch {
            Write-DuneError -Response $res -Status 400 -Message "Folder unavailable: $($_.Exception.Message)"
            return
        }
    }
    try {
        Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$folder`"" | Out-Null
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Failed to open folder: $($_.Exception.Message)"
        return
    }
    Write-DuneJson -Response $res -Body @{ ok = $true; folder = $folder }
}

Register-DuneRoute -Method POST -Path '/api/db/backup-mirror/sync' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)

    $world = Get-DuneSelectedNextGenWorld $req
    try { Assert-DuneActiveBackupLane -World $world }
    catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message; return }
    if ($world) {
        try {
            $reply = Invoke-WithDuneLock -Name 'backup-backend' -Script {
                Assert-DuneActiveBackupLane -World $world
                Invoke-DuneNextGenBackupMirrorSync $world
            }
            Write-DuneJson -Response $res -Body $reply
        }
        catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
        return
    }

    $enabled = Get-DuneLocalBackupMirrorEnabled
    $folder  = Get-DuneLocalBackupMirrorFolder
    $state   = Read-DuneBackupMirrorState

    if (-not $enabled) {
        Write-DuneJson -Response $res -Body @{
            ok              = $true
            skipped         = $true
            reason          = 'disabled'
            enabled         = $false
            folder          = $folder
            lastMirroredAt  = $state.lastMirroredAt
            lastError       = $state.lastError
            lastCopiedCount = $state.lastCopiedCount
        }
        return
    }
    if (-not $folder) {
        $errMsg = 'No mirror folder set.'
        $state.lastError = $errMsg
        Save-DuneBackupMirrorState -State $state
        Write-DuneJson -Response $res -Body @{
            ok              = $false
            enabled         = $true
            folder          = ''
            error           = $errMsg
            lastMirroredAt  = $state.lastMirroredAt
            lastError       = $errMsg
            lastCopiedCount = $state.lastCopiedCount
        }
        return
    }

    $ctx = Get-DuneBackupContext
    if (-not $ctx.ok) {
        $errMsg = "VM unavailable: $($ctx.message)"
        $state.lastError = $errMsg
        Save-DuneBackupMirrorState -State $state
        Write-DuneJson -Response $res -Body @{
            ok              = $false
            skipped         = $true
            reason          = 'vm-unavailable'
            enabled         = $true
            folder          = $folder
            error           = $errMsg
            lastMirroredAt  = $state.lastMirroredAt
            lastError       = $errMsg
            lastCopiedCount = $state.lastCopiedCount
        }
        return
    }

    $keyPath = Get-V6SshKeyPath
    if (-not $keyPath -or -not (Test-Path -LiteralPath $keyPath)) {
        $errMsg = 'SSH key not available (VM v6 key missing).'
        $state.lastError = $errMsg
        Save-DuneBackupMirrorState -State $state
        Write-DuneJson -Response $res -Body @{
            ok              = $false
            enabled         = $true
            folder          = $folder
            error           = $errMsg
            lastMirroredAt  = $state.lastMirroredAt
            lastError       = $errMsg
            lastCopiedCount = $state.lastCopiedCount
        }
        return
    }

    try {
        $tick = Invoke-WithDuneLock -Name 'backup-backend' -Script {
            Assert-DuneActiveBackupLane
            Invoke-DuneBackupMirrorTick -Ip $ctx.ip -KeyPath $keyPath -LocalFolder $folder -IncludeSettings:(Get-DuneLocalBackupMirrorIncludeSettings)
        }
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message; return }

    # Surface per-file failures in lastError so the UI can flag them. Without
    # this the sidecar only ever recorded $tick.error (top-level "VM listing
    # failed" / "folder not writable" errors), so a run where every single
    # SCP/ssh-cat died would silently report "copied 0 file(s)" with a green
    # banner — how the pre-v12.18.12 scp bug hid for a full release cycle.
    $errMsg = ''
    if ($tick.error) {
        $errMsg = [string]$tick.error
    } elseif ($tick.failed -and @($tick.failed).Count -gt 0) {
        $failed = @($tick.failed)
        $first  = if ($failed[0] -and $failed[0].error) { [string]$failed[0].error } else { 'unknown error' }
        $errMsg = "$($failed.Count) file(s) failed to copy - first: $first"
    }

    $now = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $newState = @{
        lastMirroredAt  = $now
        lastError       = $errMsg
        lastCopiedCount = @($tick.copied).Count
    }
    Save-DuneBackupMirrorState -State $newState

    Write-DuneJson -Response $res -Body @{
        ok              = [bool]$tick.ok
        enabled         = $true
        folder          = $folder
        vmFileCount     = $tick.vmFileCount
        copied          = @($tick.copied)
        copiedCount     = @($tick.copied).Count
        skipped         = $tick.skipped
        failed          = @($tick.failed)
        error           = $newState.lastError
        lastMirroredAt  = $newState.lastMirroredAt
        lastError       = $newState.lastError
        lastCopiedCount = $newState.lastCopiedCount
    }
}
