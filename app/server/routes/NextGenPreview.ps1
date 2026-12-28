Register-DuneRoute -Method GET -Path '/api/setup/nextgen/guest-bundle' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'The guest bundle requires the local DST desktop.'
        return
    }
    $source = Join-Path $script:AppDir 'resources\NextGen'
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        $source = Join-Path $PSScriptRoot '..\..\..\nextgen'
    }
    $temporary = Join-Path ([IO.Path]::GetTempPath()) ('dst-nextgen-guest-' + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem -ErrorAction Stop
        $runtime = @(Get-ChildItem -LiteralPath (Join-Path $source 'runtime') -File -ErrorAction Stop |
            Where-Object { $_.Extension -in @('.sh','.py') -or $_.Name -in @('control-root','ssh-control','status-root','cross_map_restore.sql') })
        if ('world.py' -cnotin $runtime.Name -or 'status-root' -cnotin $runtime.Name) {
            throw 'The NextGen guest runtime is unavailable.'
        }
        $zip = [IO.Compression.ZipFile]::Open($temporary, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($entry in @('SetupGuest.py','GUEST-SETUP.md')) {
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $source $entry),$entry)
            }
            $publicKey = Join-Path (Split-Path -Parent (Get-DuneNextGenProfilePath)) 'pairing-key\id_ed25519.pub'
            if (Test-Path -LiteralPath $publicKey -PathType Leaf) {
                $pairingKey = Get-DuneNextGenPairingKey
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$pairingKey.publicPath,'dst-nextgen.pub')
            }
            $storage = Join-Path $script:AppDir 'tools\VmStorage\storage.py'
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$storage,'runtime/storage.py')
            $recipe = Join-Path $script:AppDir 'resources/regis-tanks/2207598.json'
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$recipe,'runtime/regis-update-recipe.json')
            foreach ($file in $runtime) {
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$file.FullName,("runtime/" + $file.Name))
            }
        } finally { $zip.Dispose() }
    } catch {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
        Write-DuneError -Response $res -Status 503 -Message 'The NextGen guest setup bundle could not be assembled.'
        return
    }
    try {
        $res.Headers['Content-Disposition'] = 'attachment; filename="DST-NextGen-guest.zip"'
        Write-DuneFile -Response $res -Path $temporary
    } finally { Remove-Item -LiteralPath $temporary -Force }
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/pairing-key' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen key setup requires the local DST desktop.'
        return
    }
    try {
        $null = Get-DuneNextGenPairingKey -Create
        Write-DuneJson -Response $res -Body @{ready=$true}
    } catch {
        Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/connection' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'Saved NextGen credentials require the local DST desktop.'
        return
    }
    try { Write-DuneJson -Response $res -Body (Get-DuneNextGenConnection) }
    catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/public-address' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen address detection requires the local DST desktop.'
        return
    }
    $world = [string]$req.QueryString['world']
    if ($world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 400 -Message 'Choose the paired NextGen world.'
        return
    }
    try {
        $answer = Invoke-DuneNextGenRequest -Action public-address -ExpectedWorld $world
        Write-DuneJson -Response $res -Body @{publicAddress=$answer.publicAddress}
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/p34' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'The NextGen connection check requires the local DST desktop.'
        return
    }
    $world = [string]$req.QueryString['world']
    if ($world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 400 -Message 'Choose the paired NextGen world.'
        return
    }
    try {
        $target = Get-DuneNextGenPreviewStatus -ExpectedWorld $world
        if (-not $target.configured -or $target.worldId -cne $world -or -not $target.playerAccess) {
            throw 'DST could not read Player Access for the paired NextGen world.'
        }
        $coreMaps = @($target.maps | Where-Object map -in @('Survival_1','Overmap'))
        $result = @{
            configuredAddress=[string]$target.playerAccess.publicAddress
            detectedAddress=''
            repairAddress=''
            maps=$coreMaps
            summary=''
        }
        if (-not $target.gatewayRunning) {
            $result.summary = 'The player gateway is stopped. Start the battlegroup and run the check again.'
        } elseif (-not $result.configuredAddress) {
            $result.summary = 'Player Access is set to Private. Players outside your local network need Public mode and port forwarding.'
        } else {
            try {
                $probe = Invoke-DuneNextGenRequest -Action public-address -ExpectedWorld $world
                $result.detectedAddress = [string]$probe.publicAddress
            } catch {
                $result.summary = 'DST could not detect a public IPv4 address for the VM. Check its internet connection and run the check again.'
            }
            if ($result.detectedAddress -and $result.detectedAddress -ne $result.configuredAddress) {
                $result.repairAddress = $result.detectedAddress
                $result.summary = 'The saved public IP differs from the public IP detected on the VM. This can cause P34. Use the detected address and save Player Access to apply it.'
            } elseif ($result.detectedAddress) {
                if ($probe.advertised -and ($probe.advertised.director -ne $result.configuredAddress -or
                    $probe.advertised.gateway -ne $result.configuredAddress)) {
                    $result.summary = 'The running battlegroup does not advertise the saved public IP. Restart it through DST and run the check again.'
                } elseif ($coreMaps.Count -ne 2 -or @($coreMaps | Where-Object gameReady -ne $true).Count) {
                    $result.summary = 'The saved public IP matches the detected address. Wait for Hagga Basin and Overmap to be ready, then run the check again.'
                } elseif ($probe.advertised) {
                    $result.summary = 'The battlegroup advertises the current public IP and both core maps are ready. If players still get P34, check port forwarding on the router.'
                } else {
                    $result.summary = 'The saved public IP matches the detected address and both core maps are ready. This guest reported its saved address. Check port forwarding if players still get P34.'
                }
            }
        }
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/setup/nextgen/player-access' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen player access requires the local DST desktop.'
        return
    }
    if ($body.worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or $body.publicAddress -isnot [string]) {
        Write-DuneError -Response $res -Status 400 -Message 'Choose Private or enter a public IPv4 address for the paired NextGen world.'
        return
    }
    try {
        $lock = Get-DuneLock -Name "nextgen-vm-$($body.worldId)"
        if (-not $lock.Wait(0)) { throw 'DST is already applying player access for this battlegroup.' }
        try {
            $restarted = $false
            $target = @{ExpectedWorld=$body.worldId}
            $change = @{publicAddress=$body.publicAddress}
            try {
                $result = Invoke-DuneNextGenRequest @target -Action player-access-save -Payload $change
                $restarted = $result.restarted -eq $true
            } catch {
                # Older paired guests only support saving access while stopped.
                if ($_.Exception.Message -cne 'Stop the NextGen battlegroup before changing player access.') { throw }
                $status = Invoke-DuneNextGenRequest @target -Action status
                if (-not $status.gatewayRunning) { throw 'Wait for the battlegroup to finish starting or stopping before saving player access.' }
                $stopped = Invoke-DuneNextGenRequest @target -Action stop
                if ($stopped.worldRunning) { throw 'DST could not verify that the battlegroup stopped.' }
                try {
                    $result = Invoke-DuneNextGenRequest @target -Action player-access-save -Payload $change
                    $started = Invoke-DuneNextGenRequest @target -Action start
                    if (-not $started.gatewayRunning) { throw 'The gateway did not restart.' }
                    $restarted = $true
                } catch {
                    try {
                        $current = Invoke-DuneNextGenRequest @target -Action status
                        if ($current.publicAddress -ne $status.publicAddress) {
                            if ($current.worldRunning) { $null = Invoke-DuneNextGenRequest @target -Action stop }
                            $null = Invoke-DuneNextGenRequest @target -Action player-access-save -Payload @{publicAddress=[string]$status.publicAddress}
                        }
                        $recovered = Invoke-DuneNextGenRequest @target -Action start
                        if (-not $recovered.gatewayRunning) { throw 'The gateway did not recover.' }
                    } catch {
                        throw 'DST could not finish changing player access or recover the battlegroup. Refresh its status.'
                    }
                    throw 'DST could not apply player access. The previous settings were restored.'
                }
            }
            Write-DuneJson -Response $res -Body @{publicAddress=$result.publicAddress; restarted=$restarted}
        } finally { [void]$lock.Release() }
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/reconnect' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen reconnect requires the local DST desktop.'
        return
    }
    try { Write-DuneJson -Response $res -Body (Get-DuneNextGenConnection -Reconnect) }
    catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/recovery' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    $world = Get-DuneSelectedNextGenWorld -Request $req
    if (-not (Test-DuneLaunchToken -Request $req) -or $world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 403 -Message 'VM recovery requires a paired NextGen desktop target.'
        return
    }
    try { Write-DuneJson -Response $res -Body (Get-DuneNextGenVmRecovery -World $world) }
    catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/setup/nextgen/recovery' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    $world = Get-DuneSelectedNextGenWorld -Request $req
    if (-not (Test-DuneLaunchToken -Request $req) -or $world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 403 -Message 'VM recovery requires a paired NextGen desktop target.'
        return
    }
    if ($body.enabled -isnot [bool]) {
        Write-DuneError -Response $res -Status 400 -Message 'Choose whether to enable VM recovery.'
        return
    }
    try {
        $result = Invoke-WithDuneLock -Name "nextgen-vm-$world" -Script {
            Set-DuneNextGenVmRecovery -World $world -Enabled $body.enabled
        }
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}


Register-DuneRoute -Method GET -Path '/api/setup/nextgen/director-settings' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    $world = Get-DuneSelectedNextGenWorld -Request $req
    if (-not (Test-DuneLaunchToken -Request $req) -or $world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 403 -Message 'Director settings require a paired NextGen desktop target.'
        return
    }
    try { Write-DuneJson -Response $res -Body (Invoke-DuneNextGenRequest -ExpectedWorld $world -Action director-settings-read) }
    catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/setup/nextgen/director-settings' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    $world = Get-DuneSelectedNextGenWorld -Request $req
    if (-not (Test-DuneLaunchToken -Request $req) -or $world -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        Write-DuneError -Response $res -Status 403 -Message 'Director settings require a paired NextGen desktop target.'
        return
    }
    if ($body -isnot [hashtable] -or $world -cne $body.worldId -or $body.revision -isnot [string] -or
        $body.revision -cnotmatch '^[a-f0-9]{64}$' -or $body.ContainsKey('source') -eq $body.ContainsKey('changes')) {
        Write-DuneError -Response $res -Status 400 -Message 'Reload the Director settings for the selected world before saving.'
        return
    }
    try {
        $payload = @{revision=$body.revision}
        if ($body.ContainsKey('source')) { $payload.source = $body.source }
        else { $payload.changes = $body.changes }
        $result = Invoke-DuneNextGenRequest -ExpectedWorld $world -Action director-settings-save -Payload $payload
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/local-vm' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'VM discovery requires the local DST desktop.'
        return
    }
    Write-DuneJson -Response $res -Body (Get-DuneNextGenLocalGuest)
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/windows-prerequisites' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'Preparing Windows requires the local DST desktop.'
        return
    }
    try {
        $result = Invoke-WithDuneLock -Name 'nextgen-windows-prerequisites' -Script {
            Enable-DuneNextGenWindowsPrerequisites -SshOnly:($body.location -ceq 'lan')
        }
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/lan-host' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'Hyper-V over LAN setup requires the local DST desktop.'
        return
    }
    try {
        $prerequisites = Get-DuneNextGenWindowsPrerequisites -SshOnly
        if ($prerequisites.missing.Count) {
            Write-DuneJson -Response $res -Body @{found=$false;addresses=@();prerequisites=$prerequisites}
            return
        }
        $hostName = ([string]$body.lanHost).Trim()
        $result = Invoke-DuneNextGenLanHost -HostName $hostName -Operation Discover -User ([string]$body.user) -Password ([string]$body.password)
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method GET -Path '/api/setup/nextgen/provision' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen provisioning requires the local DST desktop.'
        return
    }
    Write-DuneJson -Response $res -Body (Get-DuneNextGenProvisionState)
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/provision' -LocalOnly -Handler {
    param($req,$res,$routeParams,$body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'NextGen provisioning requires the local DST desktop.'
        return
    }
    try {
        $options = @{
            HostName = ([string]$body.lanHost).Trim()
            SwitchName = [string]$body.switchName
            Token = ([string]$body.token).Trim()
            AppRoot = $script:AppDir
            Local = $body.location -ceq 'local'
            Move = $body.move
        }
        $result = Start-DuneNextGenProvision @options
        Write-DuneJson -Response $res -Body $result
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/import-vm' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'VM import requires the local DST desktop.'
        return
    }
    if ($body.configurationPath -isnot [string] -or $body.startAfterImport -isnot [bool]) {
        Write-DuneError -Response $res -Status 400 -Message 'Select a prepared NextGen VM configuration.'
        return
    }
    try {
        $switchName = if ($body.switchName -is [string] -and $body.switchName) { $body.switchName } else { 'Default Switch' }
        $guest = Invoke-WithDuneLock -Name 'nextgen-vm-import' -TimeoutSec 2 -Script {
            if ($body.lanHost) {
                Invoke-DuneNextGenLanHost -HostName ([string]$body.lanHost).Trim() -Operation Import -ConfigurationPath $body.configurationPath -Drive ([string]$body.drive) -SwitchName $switchName -StartAfterImport $body.startAfterImport
            } else {
                Import-DuneNextGenLocalGuest -ConfigurationPath $body.configurationPath -StartAfterImport $body.startAfterImport -SwitchName $switchName
            }
        }
        Write-DuneJson -Response $res -Body $guest
    } catch {
        Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
    }
}


Register-DuneRoute -Method GET -Path '/api/setup/nextgen/status' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)

    try {
        Write-DuneJson -Response $res -Body (Get-DuneNextGenPreviewStatus)
    } catch {
        Write-DuneError -Response $res -Status 503 -Message $_.Exception.Message
    }
}

Register-DuneRoute -Method PUT -Path '/api/setup/nextgen/backend' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)
    if (-not (Test-DuneLaunchToken -Request $req)) {
        Write-DuneError -Response $res -Status 403 -Message 'Backend selection requires the local DST desktop.'
        return
    }
    $target = [string]$body.target
    if ($target -cnotmatch '^(windows|sh-[a-f0-9]+-[a-z]{6})$') {
        Write-DuneError -Response $res -Status 400 -Message 'Choose Kubernetes or a paired NextGen world.'
        return
    }
    try {
        Write-DuneJson -Response $res -Body (Set-DuneBackupBackend -Target $target -DeferScheduleReconciliation)
    } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
}

Register-DuneRoute -Method PUT -Path '/api/setup/nextgen/profile' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)

    $endpoint = ([string]$body.endpoint).Trim()
    $worldId = ([string]$body.worldId).Trim()
    $hostKey = ([string]$body.hostKey).Trim()
    if ($worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or $hostKey -cnotmatch '^ssh-ed25519 [A-Za-z0-9+/]{68}$') {
        Write-DuneError -Response $res -Status 400 -Message 'Enter the NextGen VM address, its world ID and its verified SSH host public key.'
        return
    }
    $lanHost = ([string]$body.lanHost).Trim()
    if ($lanHost) {
        if (-not (Test-DuneLaunchToken -Request $req)) {
            Write-DuneError -Response $res -Status 403 -Message 'Hyper-V over LAN setup requires the local DST desktop.'
            return
        }
        try {
            $binding = Invoke-DuneNextGenLanHost -HostName $lanHost -Operation Discover
            $provision = Get-DuneNextGenProvisionState
            $verifiedBySetup = $provision.phase -eq 'ready' -and $provision.lanHost -eq $lanHost -and $provision.vmId -ceq $binding.id -and
                $provision.pairing.endpoint -ceq $endpoint -and $provision.pairing.hostKey -ceq $hostKey -and $provision.pairing.worldId -ceq $worldId
            if (-not $binding.found -or $binding.mac -cnotmatch '^[0-9A-F]{12}$' -or
                ($endpoint -notin $binding.addresses -and -not $verifiedBySetup)) {
                throw 'Choose the IPv4 address reported for the NextGen VM on this server. Start the VM and test the host connection again if needed.'
            }
        } catch {
            Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
            return
        }
    } else {
        $binding = Find-DuneNextGenPairingBinding -Endpoint $endpoint
        $provision = Get-DuneNextGenProvisionState
        if ($provision.local -and $provision.phase -eq 'ready' -and $provision.pairing.endpoint -ceq $endpoint -and
            $provision.pairing.hostKey -ceq $hostKey -and $provision.pairing.worldId -ceq $worldId) {
            $vm = Get-VM -Id ([guid]$provision.vmId) -ErrorAction SilentlyContinue
            if ($vm -and $vm.Notes -ceq "DST NextGen setup $($provision.id)") {
                $adapters = @(Get-VMNetworkAdapter -VM $vm -ErrorAction SilentlyContinue | Where-Object {
                    $_.SwitchName -ceq $provision.switchName -and $_.MacAddress -cmatch '^[0-9A-F]{12}$'
                })
                if ($adapters.Count -eq 1) {
                    $binding = @{id=[string]$vm.Id; mac=[string]$adapters[0].MacAddress; switchName=$provision.switchName}
                }
            }
        }
    }
    if (-not $binding -and -not (Test-DuneNextGenLocalSubnet -Endpoint $endpoint)) {
        Write-DuneError -Response $res -Status 400 -Message 'DST did not find this address on the selected NextGen VM. Check its Hyper-V switch and IPv4 address.'
        return
    }
    $path = Get-DuneNextGenProfilePath
    $dir = Split-Path -Parent $path
    $id = [guid]::NewGuid().ToString('N')
    $candidate = Join-Path $dir "profile-$id.tmp"
    $backup = Join-Path $dir "profile-$id.previous"
    $pinName = "nextgen-known_hosts-$id"
    $pin = Join-Path $dir $pinName
    $saved = $false
    try {
        $key = ([string]$body.keyPath).Trim()
        if ($key -and ($key -notmatch '^[A-Za-z]:[\\/]' -or $key -match '[\x00-\x1F"]')) {
            throw 'Enter the local Windows path to the SSH key authorized for NextGen.'
        }
        if (-not $key -and $body.managedKey -eq $true) { $key = (Get-DuneNextGenPairingKey).privatePath }
        if (-not $key) { $key = [string](Read-DuneConfigRaw)['SshKey'] }
        if (-not $key) { $key = Join-Path $env:LOCALAPPDATA 'DuneAwakeningServer\sshKey' }
        if (-not (Test-Path -LiteralPath $key -PathType Leaf)) { throw 'Configure your existing DST SSH key before pairing NextGen.' }
        New-Item -Path $dir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        [IO.File]::WriteAllText($pin, "$endpoint $hostKey`n", [Text.Encoding]::ASCII)
        $profile = @{endpoint=$endpoint; worldId=$worldId; user='dststatus'; sshKeyPath=$key; knownHostsFile=$pinName; control=$true}
        if ($lanHost) { $profile.lanHost = $lanHost }
        if ($binding) { $profile.vmId = $binding.id; $profile.vmMac = $binding.mac; $profile.switchName = $binding.switchName }
        [IO.File]::WriteAllText($candidate, ($profile | ConvertTo-Json -Compress))
        $status = Get-DuneNextGenPreviewStatus -ExpectedWorld $worldId -ProfilePath $candidate
        $profile.name = $status.name
        if (-not $binding) {
            $binding = Find-DuneNextGenPairingBinding -Endpoint $endpoint
            if ($binding) { $profile.vmId = $binding.id; $profile.vmMac = $binding.mac; $profile.switchName = $binding.switchName }
        }
        [IO.File]::WriteAllText($candidate, ($profile | ConvertTo-Json -Compress))
        Invoke-WithDuneLock -Name 'backup-backend' -Script {
            $selection = Get-DuneBackupLane
            $previousWorld = if ($selection.pending -eq 'windows') { Get-DunePairedBackupWorld }
            foreach ($selectedWorld in @($selection.target, $selection.pending, $previousWorld)) {
                if ($selectedWorld -and $selectedWorld -ne 'windows' -and $selectedWorld -cne $worldId) {
                    throw 'Switch the active backend to Hyper-V before replacing this NextGen world.'
                }
            }
            if ([IO.File]::Exists($path)) { [IO.File]::Replace($candidate, $path, $backup) } else { [IO.File]::Move($candidate, $path) }
        }
        $saved = $true
        Remove-Item -LiteralPath $backup -ErrorAction SilentlyContinue
        Write-DuneJson -Response $res -Body $status
    } catch {
        Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
    } finally {
        if (-not $saved) {
            Remove-Item -LiteralPath $candidate,$pin -ErrorAction SilentlyContinue
        }
    }
}

Register-DuneRoute -Method POST -Path '/api/setup/nextgen/lifecycle' -LocalOnly -Handler {
    param($req, $res, $routeParams, $body)

    $action = [string]$body.action
    $expected = [string]$body.worldId
    $partition = [string]$body.partition
    if ($action -cnotmatch '^(start|stop)$' -or $expected -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or
        ($partition -and $partition -cnotmatch '^[1-9][0-9]{0,8}$')) {
        Write-DuneError -Response $res -Status 400 -Message 'Invalid NextGen lifecycle request.'
        return
    }
    try {
        $status = Invoke-WithDuneLock -Name "nextgen-vm-$expected" -Script {
            Get-DuneNextGenPreviewStatus -Action $action -ExpectedWorld $expected -Partition ([int]$partition)
        }
        Write-DuneJson -Response $res -Body $status
    } catch {
        Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
    }
}
