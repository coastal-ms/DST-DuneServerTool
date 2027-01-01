function Get-DuneNextGenProfilePath {
    if ($env:DUNE_NEXTGEN_PREVIEW_PROFILE) { return $env:DUNE_NEXTGEN_PREVIEW_PROFILE }
    Join-Path $env:APPDATA 'DuneServer\NextGen\profile.json'
}

function Get-DuneNextGenPairingKey {
    param([switch]$Create,[switch]$Operator)

    $kind = if ($Operator) { 'operator-key' } else { 'pairing-key' }
    $directory = Join-Path (Split-Path -Parent (Get-DuneNextGenProfilePath)) $kind
    $private = Join-Path $directory 'id_ed25519'
    if ($Create) {
        Invoke-WithDuneLock -Name "nextgen-$kind" -Script {
            if ([IO.Directory]::Exists($directory)) { return }
            $stage = "$directory-$([guid]::NewGuid().ToString('N'))"
            $stageKey = Join-Path $stage 'id_ed25519'
            [void][IO.Directory]::CreateDirectory($stage)
            try {
                $keygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
                $start = New-Object System.Diagnostics.ProcessStartInfo
                $start.FileName = $keygen
                $start.Arguments = '-q -t ed25519 -N "" -C DST-NextGen -f "{0}"' -f $stageKey
                $start.UseShellExecute = $false
                $start.CreateNoWindow = $true
                $process = [System.Diagnostics.Process]::Start($start)
                try {
                    if (-not $process.WaitForExit(15000)) {
                        $process.Kill()
                        throw 'Windows OpenSSH did not finish creating the NextGen key.'
                    }
                    if ($process.ExitCode -ne 0 -or -not [IO.File]::Exists($stageKey) -or
                        -not [IO.File]::Exists("$stageKey.pub")) { throw 'Windows OpenSSH could not create the NextGen key.' }
                } finally { $process.Dispose() }
                [IO.Directory]::Move($stage, $directory)
            } finally {
                if ([IO.Directory]::Exists($stage)) {
                    Remove-Item -LiteralPath $stageKey,"$stageKey.pub" -ErrorAction SilentlyContinue
                    [IO.Directory]::Delete($stage)
                }
            }
        }
    }
    if (-not [IO.File]::Exists($private) -or -not [IO.File]::Exists("$private.pub")) {
        if ($Operator) { throw 'Select a private key for an SSH account already authorized on the guest.' }
        throw 'Prepare the NextGen setup bundle to create the Windows pairing key.'
    }
    $public = [IO.File]::ReadAllText("$private.pub").Trim()
    if ($public -cnotmatch '^(ssh-ed25519 [A-Za-z0-9+/]{68})(?: [^\r\n]*)?$') { throw 'The NextGen public key is invalid.' }
    return @{privatePath=$private; publicPath="$private.pub"}
}

function Open-DuneNextGenOperatorSsh {
    param([string]$World,[string]$User,[string]$Identity,[string]$Container,[switch]$DirectorEditor,[switch]$BattlegroupEditor)

    if ($User -cnotmatch '^[a-z_][a-z0-9_-]{0,30}$' -or $User -in @('root','dststatus')) {
        throw 'Enter a guest operator username.'
    }
    $path = Get-DuneNextGenProfilePath
    $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($profile.worldId -cne $World -or -not (Test-DuneNextGenLanAddress -Address $profile.endpoint)) {
        throw 'Select the paired NextGen guest before opening SSH.'
    }
    $null = Get-DuneNextGenHostPin -Path $path -Profile $profile
    $knownName = if ($profile.knownHostsFile) { [string]$profile.knownHostsFile } else { 'nextgen-known_hosts' }
    $known = Join-Path (Split-Path -Parent $path) $knownName
    $status = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action status
    if ($status.worldId -cne $World) { throw 'The NextGen guest identity could not be verified.' }
    if (-not $Identity -and $User -ceq 'dstoperator') {
        $Identity = (Get-DuneNextGenPairingKey -Operator).privatePath
        $null = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action operator-access
    }
    if (-not $Identity -or $Identity -notmatch '^[A-Za-z]:[\\/]' -or $Identity -match '["\x00-\x1f%]' -or
        -not [IO.File]::Exists($Identity) -or ($Identity -match '\.pub$')) {
        throw 'Choose the local private key file for this guest SSH account.'
    }
    $identityPath = [IO.Path]::GetFullPath($Identity).Replace('\','/')
    $arguments = '-F NUL -t -i "{0}" -o IdentitiesOnly=yes -o ConnectTimeout=5 -o "UserKnownHostsFile=\"{1}\"" -o GlobalKnownHostsFile=NUL -o StrictHostKeyChecking=yes -- {2}@{3}' -f
        $identityPath,$known.Replace('\','/'),$User,$profile.endpoint
    if ($Container) {
        if ($Container -cnotmatch '^dst-[a-f0-9]{32}-[a-z0-9-]+$') { throw 'Select a NextGen service.' }
        $services = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action services-list
        $running = @($services.pods | Where-Object { $_.name -ceq $Container -and $_.phase -ceq 'Running' })
        if ($running.Count -ne 1) { throw 'The selected NextGen service is no longer running.' }
        $arguments += " sudo -n /usr/bin/podman exec -it $Container /bin/sh"
    } elseif ($DirectorEditor) {
        $arguments += ' sudo -n /usr/bin/python3 -I /opt/dst-nextgen-preview/director_vi.py'
    } elseif ($BattlegroupEditor) {
        $arguments += ' sudo -n /usr/bin/python3 -I /opt/dst-nextgen-preview/battlegroup_edit.py'
    }
    $exe = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    Start-Process -FilePath $exe -ArgumentList $arguments -ErrorAction Stop
}

function Get-DuneNextGenLocalGuest {
    # Only inspect the explicitly named NextGen guests on the local host.
    $prerequisites = Get-DuneNextGenWindowsPrerequisites
    if ($prerequisites.missing.Count) {
        return @{found=$false;addresses=@();prerequisites=$prerequisites}
    }
    try {
        $vm = Get-VM -Name 'DST-NextGen' -ErrorAction SilentlyContinue
        if (-not $vm) { $vm = Get-VM -Name 'DST-NextGen-Lab' -ErrorAction SilentlyContinue }
        $switches = @(Get-DuneNextGenUsableSwitches | Select-Object -ExpandProperty Name)
        if (-not $vm) { return @{ found=$false; addresses=@();switches=$switches } }
        $adapters = @(Get-VMNetworkAdapter -VM $vm -ErrorAction Stop)
        $addresses = @(Get-DuneNextGenGuestAddresses -Adapters $adapters)
        return @{found=$true;name=[string]$vm.Name;state=[string]$vm.State;addresses=$addresses;switchName=($adapters.SwitchName -join ', ');switches=$switches}
    } catch {
        return @{found=$false;addresses=@();issue='Local Hyper-V did not report NextGen VM information.'}
    }
}

function Get-DuneNextGenWindowsPrerequisites {
    param([switch]$SshOnly)
    $missing = @()
    if (-not $SshOnly -and -not (Get-Command Get-VM -ErrorAction SilentlyContinue)) { $missing += 'Hyper-V' }
    $openssh = Join-Path $env:SystemRoot 'System32\OpenSSH'
    if (-not [IO.File]::Exists((Join-Path $openssh 'ssh.exe')) -or
        -not [IO.File]::Exists((Join-Path $openssh 'ssh-keygen.exe'))) { $missing += 'OpenSSH Client' }
    return @{missing=$missing}
}

function Enable-DuneNextGenWindowsPrerequisites {
    param([switch]$SshOnly)
    $missing = (Get-DuneNextGenWindowsPrerequisites -SshOnly:$SshOnly).missing
    $restart = $false
    if ('Hyper-V' -in $missing) {
        if (Get-Command Install-WindowsFeature -ErrorAction SilentlyContinue) {
            $feature = Install-WindowsFeature -Name Hyper-V -IncludeManagementTools -ErrorAction Stop
            if (-not $feature.Success) { throw 'Windows could not install Hyper-V on this PC.' }
            $restart = [string]$feature.RestartNeeded -eq 'Yes'
        } else {
            $feature = Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All -NoRestart -ErrorAction Stop
            $restart = [bool]$feature.RestartNeeded
        }
    }
    if ('OpenSSH Client' -in $missing) {
        $capability = Add-WindowsCapability -Online -Name 'OpenSSH.Client~~~~0.0.1.0' -ErrorAction Stop
        $restart = $restart -or [bool]$capability.RestartNeeded
    }
    $localGuest = if (-not $SshOnly) { Get-DuneNextGenLocalGuest }
    return @{restartRequired=$restart;localGuest=$localGuest}
}

function Get-DuneNextGenUsableSwitches {
    Get-VMSwitch -ErrorAction SilentlyContinue | Where-Object {
        $_.SwitchType -in @('Internal','External') -and
        (Get-NetIPAddress -InterfaceAlias ('vEthernet (' + $_.Name + ')') -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    } | Sort-Object Name
}

function Get-DuneNextGenGuestAddresses {
    param([object[]]$Adapters, [switch]$ForVerifiedProvision)

    $addresses = foreach ($adapter in $Adapters | Where-Object SwitchName) {
        $local = @(Get-NetIPAddress -InterfaceAlias ('vEthernet (' + $adapter.SwitchName + ')') -AddressFamily IPv4 -ErrorAction SilentlyContinue)
        $reported = @($adapter.IPAddresses)
        $mac = ([string]$adapter.MacAddress).ToUpperInvariant()
        $neighbors = if ($mac -cmatch '^[0-9A-F]{12}$' -and $mac -ne '000000000000') {
            foreach ($address in $local) {
                Get-NetNeighbor -InterfaceIndex $address.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { ($_.LinkLayerAddress -replace '[:-]','') -eq $mac -and
                        ($_.State -in @('Reachable','Stale','Delay','Probe') -or $_.IPAddress -in $reported -or
                            ($ForVerifiedProvision -and $_.State -eq 'Permanent')) } |
                    Select-Object -ExpandProperty IPAddress
            }
        }
        foreach ($candidate in @($reported) + @($neighbors)) {
            if (Test-DuneNextGenLocalSubnet -Endpoint $candidate -LocalAddresses $local) { $candidate }
        }
    }
    $addresses | Sort-Object -Unique
}

function Find-DuneNextGenSavedLanAddress {
    param($Adapter, [string]$SavedEndpoint)
    $switchName = [string]$Adapter.SwitchName
    if ($switchName -eq 'Default Switch' -or $Adapter.MacAddress -cnotmatch '^[0-9A-F]{12}$') { return }
    $local = Get-NetIPAddress -InterfaceAlias "vEthernet ($switchName)" -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.PrefixLength -ge 24 -and $_.PrefixLength -le 30 -and
            (Test-DuneNextGenLocalSubnet -Endpoint $SavedEndpoint -LocalAddresses @($_)) } | Select-Object -First 1
    if (-not $local) { return }
    $parts = $local.IPAddress -split '\.'
    $size = 1 -shl (32 - [int]$local.PrefixLength)
    $first = [int]([Math]::Floor([int]$parts[3] / $size) * $size)
    $base = $parts[0..2] -join '.'
    # Populate Windows' neighbor cache only on the bound VM's on-link subnet.
    # The caller still verifies both the pinned SSH key and the saved world.
    for ($start = $first + 1; $start -lt $first + $size - 1; $start += 48) {
        $pings = @()
        $pending = @()
        try {
            foreach ($last in $start..([Math]::Min($start + 47, $first + $size - 2))) {
                $address = "$base.$last"
                if ($address -eq $local.IPAddress) { continue }
                $ping = [Net.NetworkInformation.Ping]::new()
                $pings += $ping
                try { $pending += $ping.SendPingAsync($address, 260) } catch {}
            }
            if ($pending.Count) {
                try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]$pending, 350) } catch {}
            }
        } finally {
            foreach ($ping in $pings) { $ping.Dispose() }
        }
        $found = @(Get-DuneNextGenGuestAddresses -Adapters @($Adapter))
        if ($found.Count) { return $found }
    }
}

function Import-DuneNextGenLocalGuest {
    param([string]$ConfigurationPath, [bool]$StartAfterImport, [string]$SwitchName = 'Default Switch', [string]$LanDrive)

    if ($ConfigurationPath -notmatch '^[A-Za-z]:[\\/]' -or [IO.Path]::GetExtension($ConfigurationPath) -ine '.vmcx') {
        throw 'Enter the .vmcx file from a prepared NextGen Hyper-V export.'
    }
    $configuration = Get-Item -LiteralPath $ConfigurationPath -ErrorAction Stop
    $sourceId = [guid]::Empty
    if ($configuration.PSIsContainer -or ($configuration.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        -not [guid]::TryParse($configuration.BaseName, [ref]$sourceId)) {
        throw 'Select a regular NextGen VM configuration file.'
    }
    $current = @(Get-VM -ErrorAction Stop | Where-Object Name -in @('DST-NextGen','DST-NextGen-Lab'))
    if ($current.Count) { throw 'A NextGen VM already exists on this host. Use VM discovery to connect to it.' }
    if ($LanDrive) {
        $drive = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop | Where-Object DeviceID -EQ $LanDrive
        if (-not $drive) { throw 'Select a fixed storage drive on the Hyper-V server.' }
        $switch = Get-VMSwitch -SwitchType External -ErrorAction Stop | Where-Object Name -EQ $SwitchName
        if (-not $switch) { throw 'Select an external Hyper-V switch on the server.' }
        $root = Join-Path ($drive.DeviceID + '\') 'DuneServer\NextGen\VM'
    } else {
        $switch = Get-DuneNextGenUsableSwitches | Where-Object Name -EQ $SwitchName
        if (-not $switch) { throw 'Select a Hyper-V switch with a Windows management IPv4 address.' }
        $root = Join-Path $env:LOCALAPPDATA 'DuneServer\NextGen\VM'
    }
    $folder = Join-Path $root ([guid]::NewGuid().ToString('N'))
    if (Test-Path -LiteralPath $folder) { throw 'The NextGen VM storage folder already exists. Check the previous import before retrying.' }
    $options = @{
        Path=$configuration.FullName; Copy=$true; GenerateNewId=$true
        VirtualMachinePath=$folder; VhdDestinationPath=$folder; SnapshotFilePath=$folder; SmartPagingFilePath=$folder
        ErrorAction='Stop'
    }
    $report = Compare-VM @options
    $guest = $report.VM
    if (-not $guest -or $guest.Name -notin @('DST-NextGen','DST-NextGen-Lab') -or $guest.Generation -ne 2 -or $guest.State -ne 'Off' -or
        @($guest.NetworkAdapters).Count -ne 1 -or @($guest.HardDrives).Count -ne 1) {
        throw 'Export a powered-off NextGen Generation 2 VM with one disk and one network adapter.'
    }
    if (Get-VM -ErrorAction Stop | Where-Object Id -eq $guest.Id) {
        throw 'Hyper-V resolved this export to a VM that already exists.'
    }
    $adapter = $guest.NetworkAdapters[0]
    if ($adapter.SwitchName -and $adapter.SwitchName -ne $switch.Name) {
        Disconnect-VMNetworkAdapter -VMNetworkAdapter $adapter -ErrorAction Stop
        $report = Compare-VM -CompatibilityReport $report -ErrorAction Stop
    }
    if (@($report.Incompatibilities | Where-Object { $null -ne $_ }).Count) {
        throw 'Hyper-V reported an incompatibility with this NextGen export. Check the VM configuration on this host.'
    }
    $imported = Import-VM -CompatibilityReport $report -Confirm:$false -ErrorAction Stop
    if (-not $imported -or $imported.Id -eq $sourceId -or $imported.Name -ne $guest.Name -or $imported.State -ne 'Off') {
        throw 'Hyper-V did not confirm the imported NextGen copy.'
    }
    $nic = @(Get-VMNetworkAdapter -VM $imported -ErrorAction Stop)
    if ($nic.Count -ne 1) { throw 'The imported NextGen copy has an unexpected network configuration.' }
    Set-VM -VM $imported -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -ErrorAction Stop
    if ($nic[0].SwitchName -ne $switch.Name) {
        Connect-VMNetworkAdapter -VMNetworkAdapter $nic[0] -SwitchName $switch.Name -ErrorAction Stop
    }
    Set-VMNetworkAdapter -VMNetworkAdapter $nic[0] -DynamicMacAddress -ErrorAction Stop
    if ($StartAfterImport) { Start-VM -VM $imported -ErrorAction Stop | Out-Null }
    if (-not $LanDrive) { Get-DuneNextGenLocalGuest }
}


function Test-DuneNextGenLocalSubnet {
    param(
        [string]$Endpoint,
        [string]$SwitchName = 'Default Switch',
        [object[]]$LocalAddresses = @(Get-NetIPAddress -InterfaceAlias ('vEthernet (' + $SwitchName + ')') -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    )
    $address = $null
    if (-not [ipaddress]::TryParse($Endpoint,[ref]$address) -or $address.AddressFamily -ne 'InterNetwork' -or
        $Endpoint -cne $address.ToString() -or
        $Endpoint -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') { return $false }
    $targetBytes = $address.GetAddressBytes()
    foreach ($local in $LocalAddresses) {
        $hostAddress = [ipaddress]$local.IPAddress
        if ($hostAddress.Equals($address)) { continue }
        $length = [int]$local.PrefixLength
        if ($length -lt 8 -or $length -gt 30) { continue }
        $hostBytes = $hostAddress.GetAddressBytes()
        $match = $true
        for ($i = 0; $i -lt 4 -and ($i * 8) -lt $length; $i++) {
            $bits = [Math]::Min(8, $length - ($i * 8))
            if ((($targetBytes[$i] -bxor $hostBytes[$i]) -shr (8 - $bits)) -ne 0) { $match = $false; break }
        }
        if ($match) { return $true }
    }
    return $false
}

function Find-DuneNextGenLocalVm {
    param([string]$Endpoint, [string]$SwitchName = 'Default Switch')
    try {
        $local = @(Get-NetIPAddress -InterfaceAlias ('vEthernet (' + $SwitchName + ')') -AddressFamily IPv4 -ErrorAction SilentlyContinue)
        if (-not (Test-DuneNextGenLocalSubnet -Endpoint $Endpoint -LocalAddresses $local)) { return }
        $neighbors = @(foreach ($address in $local) {
            Get-NetNeighbor -AddressFamily IPv4 -IPAddress $Endpoint -InterfaceIndex $address.InterfaceIndex -ErrorAction SilentlyContinue |
                Where-Object { $_.LinkLayerAddress -and $_.State -in @('Reachable','Stale','Delay','Probe','Permanent') }
        })
        if ($neighbors.Count -ne 1) { return }
        $mac = ($neighbors[0].LinkLayerAddress -replace '[:-]','').ToUpperInvariant()
        if ($mac -cnotmatch '^[0-9A-F]{12}$' -or $mac -eq '000000000000') { return }
        $adapters = @(Get-VMNetworkAdapter -All -ErrorAction Stop | Where-Object { $_.MacAddress -eq $mac -and $_.VMId -and $_.SwitchName -eq $SwitchName })
        if ($adapters.Count -ne 1) { return }
        # Default Switch may report a newly booted guest as Permanent. Require
        # the same address from Hyper-V KVP before accepting a static neighbor.
        if ($neighbors[0].State -eq 'Permanent' -and $Endpoint -notin @($adapters[0].IPAddresses)) { return }
        return @{id=[string]$adapters[0].VMId;mac=$mac;switchName=$SwitchName}
    } catch {
        # Pairing over SSH also works when Windows cannot manage the hypervisor.
    }
}

function Find-DuneNextGenPairingBinding {
    param([string]$Endpoint)

    $binding = Find-DuneNextGenLocalVm -Endpoint $Endpoint
    if ($binding) { return $binding }
    if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) { return }
    $matches = @(foreach ($vm in Get-VM -Name 'DST-NextGen','DST-NextGen-Lab' -ErrorAction SilentlyContinue) {
        foreach ($adapter in Get-VMNetworkAdapter -VM $vm -ErrorAction SilentlyContinue) {
            if ($adapter.MacAddress -cmatch '^[0-9A-F]{12}$' -and $Endpoint -in @(Get-DuneNextGenGuestAddresses -Adapters @($adapter))) {
                @{id=[string]$vm.Id;mac=$adapter.MacAddress;switchName=$adapter.SwitchName}
            }
        }
    })
    if ($matches.Count -eq 1) { return $matches[0] }
}

function Get-DuneNextGenHostPin {
    param([string]$Path, $Profile)

    $name = if ($Profile.knownHostsFile) { [string]$Profile.knownHostsFile } else { 'nextgen-known_hosts' }
    if ($name -cnotmatch '^nextgen-known_hosts(?:-[a-f0-9]{32})?$') { throw 'Invalid NextGen host key filename.' }
    $file = Join-Path (Split-Path -Parent $Path) $name
    $pin = [IO.File]::ReadAllText($file).Trim()
    if ($pin -cnotmatch ('^' + [regex]::Escape($Profile.endpoint) + ' (ssh-ed25519 [A-Za-z0-9+/]{68})$')) {
        throw 'The saved NextGen SSH host key could not be verified.'
    }
    return $Matches[1]
}

function Initialize-DuneNextGenVmBinding {
    param([string]$World)
    Invoke-WithDuneLock -Name 'backup-backend' -TimeoutSec 2 -Script {
        $path = Get-DuneNextGenProfilePath
        $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        if ($profile.worldId -cne $World -or $profile.control -ne $true -or $profile.vmId -or $profile.vmMac) { return }

        # Verify the existing SSH pin and world before adopting a local VM.
        $verified = Get-DuneNextGenPreviewStatus -ExpectedWorld $World -ProfilePath $path
        if (-not $verified.configured -or $verified.worldId -cne $World -or $verified.endpoint -cne $profile.endpoint) { return }
        $binding = Find-DuneNextGenLocalVm -Endpoint $verified.endpoint
        if (-not $binding) { return }

        $profile | Add-Member -NotePropertyName vmId -NotePropertyValue $binding.id -Force
        $profile | Add-Member -NotePropertyName vmMac -NotePropertyValue $binding.mac -Force
        $profile | Add-Member -NotePropertyName switchName -NotePropertyValue $binding.switchName -Force
        $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
        $previous = "$temporary.previous"
        try {
            [IO.File]::WriteAllText($temporary, ($profile | ConvertTo-Json -Compress))
            [IO.File]::Replace($temporary, $path, $previous)
        } finally {
            foreach ($file in @($temporary, $previous)) { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
        }
    }
}

function Test-DuneNextGenSavedVmBinding {
    param([string]$World)
    try {
        $profile = [IO.File]::ReadAllText((Get-DuneNextGenProfilePath)) | ConvertFrom-Json -ErrorAction Stop
        $id = [guid]::Empty
        return ($profile.worldId -ceq $World -and $profile.control -eq $true -and
            $profile.vmMac -cmatch '^[0-9A-F]{12}$' -and
            [guid]::TryParse([string]$profile.vmId, [ref]$id) -and $id -ne [guid]::Empty)
    } catch { return $false }
}

function Get-DuneNextGenBoundVm {
    param([string]$World, [switch]$VerifyUnbound, [switch]$AllowStaleEndpoint)
    try {
        $path = Get-DuneNextGenProfilePath
        $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        if ($profile.lanHost) {
            if ($profile.worldId -ceq $World -and $profile.control -eq $true) {
                return Invoke-DuneNextGenLanHost -HostName $profile.lanHost -VmId $profile.vmId -Mac $profile.vmMac -Operation Bound
            }
            return
        }
        if ($VerifyUnbound -and $profile.worldId -ceq $World -and $profile.control -eq $true -and -not $profile.vmId -and -not $profile.vmMac) {
            Initialize-DuneNextGenVmBinding -World $World
            $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        }
        if ($profile.worldId -cne $World -or $profile.control -ne $true -or $profile.vmMac -cnotmatch '^[0-9A-F]{12}$') { return }
        $id = [guid]::Empty
        if (-not [guid]::TryParse([string]$profile.vmId, [ref]$id) -or $id -eq [guid]::Empty) { return }
        $vm = Get-VM -Id $id -ErrorAction Stop
        $adapter = @(Get-VMNetworkAdapter -VM $vm -ErrorAction Stop | Where-Object { $_.MacAddress -eq $profile.vmMac -and $_.SwitchName })
        if ($adapter.Count -eq 1 -and ($AllowStaleEndpoint -or
            (Test-DuneNextGenLocalSubnet -Endpoint $profile.endpoint -SwitchName $adapter[0].SwitchName))) { return $vm }
    } catch {
        # No local control if the VM or the originally paired adapter is unavailable.
    }
}

function Set-DuneNextGenVmRecoveryActions {
    param([string]$World,$Vm,
        [ValidateSet('Nothing','StartIfRunning','Start')][string]$StartAction,
        [ValidateSet('TurnOff','Save','ShutDown')][string]$StopAction)
    $bound = Get-DuneNextGenBoundVm -World $World -AllowStaleEndpoint
    if (-not $bound -or $bound.Id -ne $Vm.Id -or $bound.lanHost -cne $Vm.lanHost) {
        throw 'The paired Hyper-V VM changed while saving recovery.'
    }
    if ($bound.lanHost) {
        $result = Invoke-DuneNextGenLanHost -HostName $bound.lanHost -VmId $bound.Id -Mac $bound.mac -Operation Recovery -HostStart $StartAction -HostStop $StopAction
    } else {
        Set-VM -VM $bound -AutomaticStartAction $StartAction -AutomaticStopAction $StopAction -ErrorAction Stop
        $result = Get-VM -Id $bound.Id -ErrorAction Stop
    }
    if ($result.AutomaticStartAction -ne $StartAction -or $result.AutomaticStopAction -ne $StopAction) {
        throw 'Hyper-V did not confirm the recovery settings.'
    }
}

function Get-DuneNextGenVmRecovery {
    param([string]$World)
    $vm = Get-DuneNextGenBoundVm -World $World -AllowStaleEndpoint
    if (-not $vm) { throw 'DST could not verify the paired Hyper-V VM.' }
    if ($vm.State -ne 'Running') { return @{available=$false; message='Start the paired VM to read its recovery settings.'} }
    $guest = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action status
    if (-not $guest.bootRecovery) { return @{available=$false; message='The paired guest does not have the VM recovery feature.'} }
    return @{available=$true; enabled=[bool]$guest.bootRecovery.enabled
        hostStart=[string]$vm.AutomaticStartAction; hostStop=[string]$vm.AutomaticStopAction}
}

function Set-DuneNextGenVmRecovery {
    param([string]$World,[bool]$Enabled)
    $vm = Get-DuneNextGenBoundVm -World $World -AllowStaleEndpoint
    if (-not $vm -or $vm.State -ne 'Running') { throw 'Start the verified NextGen VM before changing recovery.' }
    $guest = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action status
    if (-not $guest.bootRecovery) { throw 'The paired guest does not have the VM recovery feature.' }
    $old = $guest.bootRecovery
    $startNames = @{Nothing='Nothing'; StartIfRunning='StartIfRunning'; Start='Start'}
    $stopNames = @{TurnOff='TurnOff'; Save='Save'; ShutDown='ShutDown'}
    $previousStart = $startNames[[string]$vm.AutomaticStartAction]
    $previousStop = $stopNames[[string]$vm.AutomaticStopAction]
    if (-not $previousStart -or -not $previousStop) { throw 'The current Hyper-V recovery actions could not be verified.' }
    if (-not $Enabled -and -not $old.enabled) { return Get-DuneNextGenVmRecovery -World $World }
    $nextStart = if ($Enabled) { 'StartIfRunning' } else { [string]$old.hostStart }
    $nextStop = if ($Enabled) { 'ShutDown' } else { [string]$old.hostStop }
    if ($nextStart -notin $startNames.Values -or $nextStop -notin $stopNames.Values) { throw 'The prior Hyper-V actions could not be verified.' }
    $payload = if ($Enabled) { @{enabled=$true;hostStart=$previousStart;hostStop=$previousStop} } else { @{enabled=$false} }
    $receipt = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action boot-recovery-save -Payload $payload
    if ($receipt.bootRecovery.enabled -isnot [bool] -or $receipt.bootRecovery.enabled -ne $Enabled) {
        throw 'The paired guest did not confirm the saved recovery setting.'
    }
    try {
        Set-DuneNextGenVmRecoveryActions -World $World -Vm $vm -StartAction $nextStart -StopAction $nextStop
    } catch {
        $failure = $_.Exception.Message
        try {
            $restore = if ($old.enabled) { @{enabled=$true;hostStart=[string]$old.hostStart;hostStop=[string]$old.hostStop} } else { @{enabled=$false} }
            $null = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action boot-recovery-save -Payload $restore
            Set-DuneNextGenVmRecoveryActions -World $World -Vm $vm -StartAction $previousStart -StopAction $previousStop
        } catch { throw 'DST could not save recovery or restore both settings. Refresh VM recovery before retrying.' }
        throw $failure
    }
    return @{available=$true;enabled=$Enabled;hostStart=$nextStart;hostStop=$nextStop}
}

function Get-DuneNextGenConnection {
    param([switch]$Reconnect, [string]$ExpectedWorld)

    $path = Get-DuneNextGenProfilePath
    if (-not [IO.File]::Exists($path)) { return @{configured=$false} }
    $profile = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    if ($ExpectedWorld -and $profile.worldId -cne $ExpectedWorld) {
        throw 'The selected NextGen world changed. Refresh DST before continuing.'
    }
    $connection = @{
        configured=$true; reachable=$false; control=$profile.control -eq $true
        name=[string]$profile.name; endpoint=[string]$profile.endpoint; worldId=[string]$profile.worldId
        switchName=[string]$profile.switchName
        keyPath=[string]$profile.sshKeyPath; lanHost=[string]$profile.lanHost; vmMac=[string]$profile.vmMac
    }
    try { $connection.hostKey = Get-DuneNextGenHostPin -Path $path -Profile $profile } catch {}
    try {
        $status = Get-DuneNextGenPreviewStatus -ProfilePath $path -ExpectedWorld $ExpectedWorld
        $connection.reachable = [bool]$status.configured
        if ($status.name) { $connection.name = $status.name }
        if ($status.playerAccess) { $connection.playerAccess = $status.playerAccess }
    } catch {
        $connection.issue = $_.Exception.Message
    }
    if ($connection.reachable -or -not $connection.control) { return $connection }

    $vm = Get-DuneNextGenBoundVm -World $connection.worldId -AllowStaleEndpoint
    if (-not $vm) { return $connection }
    if ($vm.State -ne 'Running') {
        $connection.issue = switch ([string]$vm.State) {
            'Off' { 'The saved NextGen VM is off. Start it, then retry the connection.' }
            'Starting' { 'The saved NextGen VM is starting. Waiting for the guest to connect.' }
            default { "The saved NextGen VM is $($vm.State). Waiting for the guest to connect." }
        }
        return $connection
    }
    if ($profile.lanHost) {
        $switchName = $vm.switchName
        $addresses = @($vm.addresses)
    } else {
        $adapters = @(Get-VMNetworkAdapter -VM $vm -ErrorAction Stop | Where-Object MacAddress -EQ $profile.vmMac)
        $switchName = $adapters[0].SwitchName
        $addresses = @(Get-DuneNextGenGuestAddresses -Adapters $adapters)
        if (-not $addresses.Count -and $Reconnect -and $adapters.Count -eq 1) {
            $addresses = @(Find-DuneNextGenSavedLanAddress -Adapter $adapters[0] -SavedEndpoint $profile.endpoint)
        }
    }
    if (-not $addresses.Count) {
        $connection.issue = 'Hyper-V has not reported the saved VM IPv4 address. Check the router reservation or select Find saved VM.'
    } elseif ($profile.endpoint -in $addresses -and $switchName -ceq $profile.switchName -and @($addresses).Count -eq 1) {
        $connection.issue = "The saved VM is running at $($profile.endpoint). Waiting for the guest to answer."
    } elseif ($Reconnect) {
        return Update-DuneNextGenConnection -Path $path -Profile $profile -Addresses $addresses -SwitchName $switchName -Connection $connection
    } else {
        $connection.reconnectAvailable = $true
        $connection.issue = 'The saved VM is available for reconnect. DST will verify its existing SSH identity.'
    }
    return $connection
}

function Update-DuneNextGenConnection {
    param([string]$Path, $Profile, [string[]]$Addresses, [string]$SwitchName, [hashtable]$Connection)

    Invoke-WithDuneLock -Name 'backup-backend' -Script {
        $current = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -ErrorAction Stop
        if (($current | ConvertTo-Json -Compress) -cne ($Profile | ConvertTo-Json -Compress)) {
            throw 'The saved NextGen connection changed. Refresh before retrying.'
        }
        $folder = Split-Path -Parent $Path
        $hostKey = Get-DuneNextGenHostPin -Path $Path -Profile $Profile
        $previousSwitch = if ($Profile.switchName) { $Profile.switchName } else { 'Default Switch' }
        foreach ($address in $Addresses | Where-Object { $_ -cne $Profile.endpoint -or $SwitchName -cne $previousSwitch }) {
            $id = [guid]::NewGuid().ToString('N')
            $name = "nextgen-known_hosts-$id"
            $nextPin = Join-Path $folder $name
            $candidate = Join-Path $folder "profile-$id.tmp"
            $previous = "$candidate.previous"
            $saved = $false
            try {
                $replacement = $current | ConvertTo-Json -Compress | ConvertFrom-Json
                $replacement.endpoint = $address
                $replacement | Add-Member -NotePropertyName knownHostsFile -NotePropertyValue $name -Force
                $replacement | Add-Member -NotePropertyName switchName -NotePropertyValue $SwitchName -Force
                [IO.File]::WriteAllText($nextPin, "$address $hostKey`n", [Text.Encoding]::ASCII)
                [IO.File]::WriteAllText($candidate, ($replacement | ConvertTo-Json -Compress))
                try { $status = Get-DuneNextGenPreviewStatus -ExpectedWorld $Profile.worldId -ProfilePath $candidate }
                catch { continue }
                if (-not $status.configured -or $status.worldId -cne $Profile.worldId -or $status.endpoint -cne $address) { continue }
                [IO.File]::Replace($candidate, $Path, $previous)
                $saved = $true
                $Connection.endpoint = $address
                $Connection.switchName = $SwitchName
                if ($status.name) { $Connection.name = $status.name }
                if ($status.playerAccess) { $Connection.playerAccess = $status.playerAccess }
                $Connection.reachable = $true
                $Connection.Remove('issue')
                return $Connection
            } finally {
                Remove-Item -LiteralPath $candidate,$previous -ErrorAction SilentlyContinue
                if (-not $saved) { Remove-Item -LiteralPath $nextPin -ErrorAction SilentlyContinue }
            }
        }
        $Connection.issue = 'DST could not verify the saved SSH identity and world at the addresses found for this VM.'
        return $Connection
    }
}

function Wait-DuneNextGenGuest {
    param([string]$World)
    $until = [DateTime]::UtcNow.AddMinutes(2)
    do {
        try { return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action status }
        catch {
            try {
                $connection = Get-DuneNextGenConnection -Reconnect -ExpectedWorld $World
                if ($connection.worldId -ceq $World -and $connection.reachable) {
                    return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action status
                }
            } catch {}
            Start-Sleep -Seconds 2
        }
    } while ([DateTime]::UtcNow -lt $until)
    throw 'The VM powered on, but the paired NextGen guest did not respond.'
}

function Invoke-DuneNextGenVmCommand {
    param([string]$World, [ValidateSet('start-vm','stop-vm','startup','shutdown','reboot','update-runtime')][string]$Command,
          [switch]$Automatic, [switch]$Operator)
    if ($Command -eq 'update-runtime') {
        $outcome = Update-DuneNextGenPairedGuestRuntime -World $World -Automatic:$Automatic
        if ($outcome.ok) { Sync-DuneNextGenAtlas -World $World }
        return $outcome
    }
    $active = Get-DuneNextGenBoundVm $World
    if (-not $active) { throw 'This NextGen target has no verified Hyper-V VM binding.' }
    if ($Command -in @('start-vm','startup','reboot') -and (Repair-DuneNextGenInterruptedMaintenance -Vm $active)) {
        $active = Get-DuneNextGenBoundVm -World $World -AllowStaleEndpoint
        if (-not $active) { throw 'The recovered NextGen VM could not be verified.' }
    }
    if ($Command -in @('stop-vm','shutdown','reboot')) {
        if ($active.State -eq 'Running') {
            $request = @{ExpectedWorld=$World;Action='stop'}
            if ($Operator) { $request.Payload = @{operator=$true} }
            try { $null = Invoke-DuneNextGenRequest @request }
            catch { throw "Battlegroup shutdown failed before VM power-off: $($_.Exception.Message)" }
            $backupLock = Get-DuneLock -Name 'backup-backend'
            $ownsBackupLock = $backupLock.Wait(0)
            try {
                $bound = Get-DuneNextGenBoundVm $World
                if (-not $bound -or $bound.Id -ne $active.Id) { throw 'The selected NextGen VM changed during shutdown.' }
                if ($ownsBackupLock) {
                    try { Suspend-DuneNextGenBackupForShutdown -World $World } catch {}
                }
                if ($active.lanHost -cne $bound.lanHost) { throw 'The selected Hyper-V host changed during shutdown.' }
                if ($bound.lanHost) {
                    $null = Invoke-DuneNextGenLanHost -HostName $bound.lanHost -VmId $bound.Id -Mac $bound.mac -Operation Stop
                } else { Stop-VM -VM $bound -ErrorAction Stop }
                $stopped = Get-DuneNextGenBoundVm -World $World -AllowStaleEndpoint
                if (-not $stopped -or $stopped.Id -ne $bound.Id -or $stopped.lanHost -cne $bound.lanHost) {
                    throw 'The battlegroup stopped, but DST could not verify the paired VM after requesting shutdown.'
                }
                if ($stopped.State -ne 'Off') {
                    throw "The battlegroup stopped, but Hyper-V still reports the paired VM as $($stopped.State)."
                }
            } finally {
                if ($ownsBackupLock) { [void]$backupLock.Release() }
            }
        } elseif ($active.State -ne 'Off') {
            throw "The paired VM cannot shut down while it is $($active.State)."
        }
    }
    if ($Command -in @('start-vm','startup','reboot')) {
        $bound = Get-DuneNextGenBoundVm $World
        if (-not $bound -or $bound.Id -ne $active.Id) { throw 'The selected NextGen VM changed before startup.' }
        if ($bound.State -in @('Off','Saved')) {
            if ($active.lanHost -cne $bound.lanHost) { throw 'The selected Hyper-V host changed before startup.' }
            if ($bound.lanHost) {
                $null = Invoke-DuneNextGenLanHost -HostName $bound.lanHost -VmId $bound.Id -Mac $bound.mac -Operation Start
            } else {
                Start-VM -VM $bound -ErrorAction Stop
            }
        }
        elseif ($bound.State -ne 'Running') { throw "The paired VM cannot start while it is $($bound.State)." }
        if ($Command -ne 'start-vm') {
            $null = Wait-DuneNextGenGuest $World
            $null = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action start

        }
    }
    $message = switch ($Command) {
        'start-vm' { 'The VM is powered on.' }
        'stop-vm' { 'The VM shut down gracefully.' }
        'shutdown' { 'The battlegroup stopped and the VM shut down gracefully.' }
        default { 'The VM is running and the battlegroup is loading.' }
    }
    $reply = @{ok=$true;name=$Command;mode='InApp';message=$message}
    if ($Command -in @('startup','reboot')) { $reply.nextGenBgState = 'starting' }
    elseif ($Command -in @('stop-vm','shutdown')) { $reply.nextGenBgState = 'stopped' }
    return $reply
}

function Assert-DuneNextGenGuestReport {
    param($Report, [string]$World, [string]$Action)
    # An enabled collector without its bundle is a repairable status, not an SSH failure.
    $repairableAtlas = $Action -eq 'atlas-status' -and $Report.enabled -eq $true -and
        $Report.phase -eq 'error' -and $Report.reasonCode -ceq 'package-unavailable'
    if ($Report.error -and -not $repairableAtlas) { throw ([string]$Report.error) }
    if ($Report.backend -cne 'podman' -or $Report.worldId -cne $World) {
        throw 'The connected server does not match the configured NextGen world.'
    }
}

function Invoke-DuneNextGenRequest {
    param(
        [ValidateSet('status','start','stop','restart','ini-read','ini-write','ini-preference',
            'ini-backups','ini-backup-download','ini-backup-delete','ini-defaults','base-backup-guard-read','base-backup-guard-save','cross-map-restore-read','cross-map-restore-save','deep-desert-pvp-read','deep-desert-pvp-write','map-ini-read','map-ini-write','apply-settings',
            'db-info','db-query','players-list','players-online','player-detail','player-export','player-rename','player-solari','player-scrip','player-stats','player-specs','player-set-spec',
            'repair-info','repair-items','player-delete-item','player-give-item','player-give-items','player-kick','player-admin-action','player-award-xp','player-teleport','chat-queue','chat-player-command','atlas-install','atlas-remove','atlas-status','atlas-resource','vehicle-delete','base-water','destroy-claim','world-restart-status','world-research-snapshot','world-restart','world-rollback','world-research-recover','world-research-rollback','regis-status','regis-support','regis-prepare','regis-finish','regis-disable',
            'backup-list','backup-create','backup-restore','backup-restore-names','backup-download','backup-upload','backup-delete','backup-schedule','backup-schedule-save','backup-lane',
            'update-status','update-check','update-apply','sietches-read','sietches-save','fls-status','fls-rotate',
            'storage-inspect','storage-status','storage-prepare','storage-metadata','storage-apply','vm-health','images-clean',
            'map-memory-read','map-memory-save','map-warm','map-control','warm-sequence-read','warm-sequence-save','broadcast-generic','broadcast-shutdown',
            'restart-schedule-read','restart-schedule-save','restart-discord-test','server-rename','player-access-save','public-address','local-loopback','services-list','service-details','logs-export','boot-recovery-save','web-link','director-settings-read','director-settings-save','operator-access')]
        [string]$Action = 'status',
        [string]$ExpectedWorld,
        [ValidateRange(0,999999999)][int]$Partition = 0,
        [string]$ProfilePath = (Get-DuneNextGenProfilePath),
        [hashtable]$Payload,
        [string]$Destination,
        [string]$SourceFile
    )

    if (-not (Test-Path -LiteralPath $ProfilePath -PathType Leaf)) {
        if ($Action -ne 'status' -or $ExpectedWorld) { throw 'No local NextGen target is configured.' }
        return @{ configured = $false }
    }

    $profile = Get-Content -LiteralPath $profilePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $endpoint = [string]$profile.endpoint
    $user = [string]$profile.user
    $worldId = [string]$profile.worldId
    $parsed = $null
    if (-not [ipaddress]::TryParse($endpoint, [ref]$parsed) -or
        $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork -or
        $parsed.ToString() -ne $endpoint -or
        $user -cnotmatch '^[a-z_][a-z0-9_-]{0,30}$' -or $worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$') {
        throw 'The NextGen preview profile is invalid.'
    }
    $control = $profile.control -eq $true
    $switchName = if ($profile.switchName) { [string]$profile.switchName } else { 'Default Switch' }
    if ($control -and $profile.lanHost -and -not (Test-DuneNextGenLanAddress $endpoint)) {
        throw 'The saved NextGen guest must have a private LAN IPv4 address.'
    }
    if ($control -and -not $profile.lanHost -and -not (Test-DuneNextGenLocalSubnet -Endpoint $endpoint -SwitchName $switchName)) {
        throw 'The saved NextGen address is outside the selected Hyper-V switch network.'
    }
    if (($Action -ne 'status' -or $ExpectedWorld) -and (-not $control -or $ExpectedWorld -cne $worldId)) {
        throw 'The selected world does not match the local NextGen control profile.'
    }
    $remoteCommand = 'status'
    if ($control) {
        $remoteCommand = "$Action $worldId"
        if ($Partition) { $remoteCommand += " $Partition" }
    }

    $profileDir = Split-Path -Parent (Resolve-Path -LiteralPath $profilePath -ErrorAction Stop).Path
    $keyPath = [string]$profile.sshKeyPath
    if ($keyPath -notmatch '^[A-Za-z]:[\\/]') {
        throw 'The saved NextGen connection is incomplete. Open Settings and pair the server again.'
    }
    $knownName = if ($profile.knownHostsFile) { [string]$profile.knownHostsFile } else { 'nextgen-known_hosts' }
    if ($knownName -notmatch '^nextgen-known_hosts(?:-[a-f0-9]{32})?$') { throw 'Invalid NextGen host key filename.' }
    $known = Join-Path $profileDir $knownName
    if (-not (Test-Path -LiteralPath $keyPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $known -PathType Leaf)) {
        throw 'The saved NextGen connection is incomplete. Open Settings and pair the server again.'
    }
    $key = (Resolve-Path -LiteralPath $keyPath -ErrorAction Stop).Path

    $ssh = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'
    $start = New-Object System.Diagnostics.ProcessStartInfo
    $start.FileName = $ssh
    $start.Arguments = '-F NUL -T -i "{0}" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=4 -o "UserKnownHostsFile=\"{1}\"" -o GlobalKnownHostsFile=NUL -o StrictHostKeyChecking=yes -- {2}@{3} {4}' -f $key,($known -replace '\\','/'),$user,$endpoint,$remoteCommand
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.RedirectStandardInput = $true

    $binary = $Action -in @('backup-download','storage-metadata')
    if ($binary -and ($Destination -notmatch '^[A-Za-z]:[\\/]' -or [IO.File]::Exists($Destination) -or
        -not [IO.Directory]::Exists([IO.Path]::GetDirectoryName($Destination)))) {
        throw 'Choose a new backup filename in a local Windows folder.'
    }
    $temporary = $null
    $outputFile = $null
    $inputFile = $null
    $process = [System.Diagnostics.Process]::Start($start)
    try {
        if ($binary) {
            $temporary = $Destination + '.' + [guid]::NewGuid().ToString('N') + '.part'
            $outputFile = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew)
            $output = $process.StandardOutput.BaseStream.CopyToAsync($outputFile)
        } else {
            $output = $process.StandardOutput.ReadToEndAsync()
        }
        $stderr = $process.StandardError.ReadToEndAsync()
        if ($Action -in @('backup-upload','atlas-install','regis-prepare')) {
            $inputFile = [IO.File]::OpenRead($SourceFile)
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $digest = [BitConverter]::ToString($sha.ComputeHash($inputFile)).Replace('-','').ToLowerInvariant() }
            finally { $sha.Dispose() }
            $inputFile.Position = 0
            $Payload = @{ sizeBytes = $inputFile.Length; sha256 = $digest }
            if ($Action -eq 'backup-upload') { $Payload.bundle = ($SourceFile -match '\.zip$') }
        }
        if ($Payload) {
            $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Payload | ConvertTo-Json -Compress -Depth 12)))
            $process.StandardInput.WriteLine($encoded)
        }
        if ($inputFile) {
            $process.StandardInput.Flush()
            $sent = $inputFile.CopyToAsync($process.StandardInput.BaseStream)
            if (-not $sent.Wait(240000)) {
                $process.Kill()
                throw 'The NextGen backup upload did not finish.'
            }
            $sent.GetAwaiter().GetResult() | Out-Null
        }
        $process.StandardInput.Close()
        $timeout = if ($Action -eq 'status') { 6500 } else { 240000 }
        if ($Action -in @('vehicle-delete','base-water','destroy-claim')) { $timeout = 600000 }
        if ($Action -in @('world-restart','world-rollback','world-research-recover','world-research-rollback','backup-restore','backup-restore-names')) { $timeout = 1000000 }
        if ($Action -in @('regis-prepare','regis-finish')) { $timeout = 600000 }
        if ($Action -in @('sietches-save','fls-rotate','storage-apply','server-rename','player-access-save')) { $timeout = 600000 }
        if ($Action -eq 'update-apply') { $timeout = 3600000 }
        if ($Action -eq 'db-query') { $timeout = ([Math]::Min(300, [Math]::Max(1, [int]$Payload.timeoutSec)) + 18) * 1000 }
        if (-not $process.WaitForExit($timeout)) {
            $process.Kill()
            throw 'The NextGen target did not answer in time. Refresh status before retrying.'
        }
        if ($process.ExitCode -eq 2 -and $Action -in @('director-settings-read','director-settings-save')) {
            throw 'In Commands, run Update VM Management Software before editing Director settings.'
        }
        if ($process.ExitCode -ne 0) {
            throw 'Could not reach the saved NextGen server. Check that its VM is running, then refresh.'
        }
        if ($binary) {
            $output.GetAwaiter().GetResult() | Out-Null
            $outputFile.Dispose()
            $outputFile = $null
            $receipt = $stderr.GetAwaiter().GetResult()
            if ($receipt -notmatch '(?m)^DST-BACKUP ([a-f0-9]{64}) ([0-9]+)\s*$') {
                throw 'The NextGen guest did not verify the backup download.'
            }
            $item = Get-Item -LiteralPath $temporary -ErrorAction Stop
            if ($item.Length -ne [long]$Matches[2] -or (Get-FileHash -LiteralPath $temporary).Hash -ne $Matches[1]) {
                throw 'The downloaded archive did not match the guest backup.'
            }
            [IO.File]::Move($temporary, $Destination)
            return @{ok=$true; path=$Destination; sizeBytes=$item.Length; message='Database backup downloaded and verified.'}
        }
        $report = $output.GetAwaiter().GetResult() | ConvertFrom-Json -ErrorAction Stop
    } finally {
        if ($inputFile) { $inputFile.Dispose() }
        if ($outputFile) { $outputFile.Dispose() }
        if ($temporary -and [IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) }
        try { if (-not $process.HasExited) { $process.Kill() } } catch [InvalidOperationException] { }
        $process.Dispose()
    }

    Assert-DuneNextGenGuestReport -Report $report -World $worldId -Action $Action
    $report | Add-Member -NotePropertyName configured -NotePropertyValue $true -Force
    $report | Add-Member -NotePropertyName endpoint -NotePropertyValue $endpoint -Force
    $report | Add-Member -NotePropertyName control -NotePropertyValue $control -Force
    $report | Add-Member -NotePropertyName switchName -NotePropertyValue $switchName -Force
    $report | Add-Member -NotePropertyName lanHosted -NotePropertyValue ([bool]$profile.lanHost) -Force
    return $report
}

function Get-DuneNextGenPreviewStatus {
    param(
        [ValidateSet('status','start','stop','restart')][string]$Action = 'status',
        [string]$ExpectedWorld,
        [ValidateRange(0,999999999)][int]$Partition = 0,
        [string]$ProfilePath = (Get-DuneNextGenProfilePath),
        [hashtable]$Payload
    )
    $report = Invoke-DuneNextGenRequest @PSBoundParameters
    if (-not $report.configured) { return @{configured=$false} }

    $maps = @($report.maps | ForEach-Object {
        @{
            map = [string]$_.map
            partition = [int]$_.partition
            displayName = [string]$_.displayName
            state = [string]$_.state
            demandPhase = [string]$_.demandPhase
            gameReady = if ($null -eq $_.gameReady) { $null } else { [bool]$_.gameReady }
            players = if ($null -eq $_.players) { $null } else { [int]$_.players }
            ageSeconds = [long]$_.ageSeconds
            startupError = [string]$_.startupError
            keepWarm = if ($null -eq $_.keepWarm) { $_.state -eq 'running' } else { [bool]$_.keepWarm }
        }
    })
    return @{
        configured = $true
        endpoint = $report.endpoint
        worldId = $report.worldId
        backend = 'podman'
        playerAccess = if ($report.PSObject.Properties['publicAddress']) {
            $range = $maps | ForEach-Object { $_.partition } | Measure-Object -Minimum -Maximum
            @{
                publicAddress = [string]$report.publicAddress
                mapUdpPorts = if ($range.Minimum -gt 0) { "$(7776 + $range.Minimum)-$(7776 + $range.Maximum)" } else { '' }
            }
        } else { $null }
        name = [string]$report.name
        funcomUpdate = $report.funcomUpdate
        updateProgress = $report.updateProgress
        warmQueue = [string]$report.warmQueue
        warmQueuePhase = [string]$report.warmQueuePhase
        warmQueueSequenced = $report.warmQueuePhase -eq 'waiting' -and $report.warmQueueSequenced -eq $true
        warmQueuePartitions = @($report.warmQueuePartitions)
        control = $report.control
        worldRunning = [bool]($report.worldRunning -or $report.gatewayRunning)
        gatewayRunning = [bool]$report.gatewayRunning
        gatewayStartedAt = [long]$report.gatewayStartedAt
        postgresRunning = $report.postgresRunning
        directorRunning = $report.directorRunning
        guestUptime = [long]$report.guestUptime
        maps = $maps
    }
}

function Format-DuneNextGenAge {
    param([long]$Seconds)
    if ($Seconds -ge 86400) { return "$([int][math]::Floor($Seconds / 86400))d" }
    if ($Seconds -ge 3600) { return "$([int][math]::Floor($Seconds / 3600))h" }
    if ($Seconds -ge 60) { return "$([int][math]::Floor($Seconds / 60))m" }
    return "${Seconds}s"
}

function Get-DuneNextGenGatewayPort {
    param([string]$Address)
    $client = [Net.Sockets.TcpClient]::new()
    $state = 'unknown'
    try {
        if ($client.ConnectAsync($Address, 31982).Wait(350) -and $client.Connected) { $state = 'open' }
    } catch {
        $errorCause = $_.Exception.GetBaseException()
        if ($errorCause -is [Net.Sockets.SocketException] -and
            $errorCause.SocketErrorCode -eq [Net.Sockets.SocketError]::ConnectionRefused) {
            $state = 'closed'
        }
    } finally { $client.Dispose() }
    return @{mode='builtin'; publicIp=$null; showUdp=$false
        results=@(@{port=31982; protocol='TCP'; label='Game gateway'; status=$state; detail='Checked from this Windows host.'})}
}

function Get-DuneNextGenDashboardStatus {
    param([Parameter(Mandatory)][string]$World)

    # Several pages poll the same guest during startup. Share the in-flight
    # read across those pages without using it to authorize lifecycle writes.
    Invoke-DunePlatformSingleFlight -Key "nextgen-dashboard:$World" -TimeoutSec 10 -Script {
        Get-DuneNextGenPreviewStatus -ExpectedWorld $World
    }
}

function Get-DuneNextGenStatusSnapshot {
    param([string]$World, [switch]$SkipPortProbe, [switch]$Dashboard)

    $vm = @{exists=$false; running=$false; name='NextGen'; state='Unavailable'; ip=$null; uptime=0; backend='nextgen'}
    try {
        $target = if ($Dashboard) { Get-DuneNextGenDashboardStatus -World $World }
            else { Get-DuneNextGenPreviewStatus -ExpectedWorld $World }
        $vm.exists = $true
        $vm.running = $true
        $vm.state = 'Running'
        $vm.ip = $target.endpoint
        $vm.name = $target.name
        $vm.uptime = $target.guestUptime
        $maps = @($target.maps | Where-Object { $_.state -in @('running','stopping','restarting','paused') -or $_.demandPhase } | ForEach-Object {
            @{
                map=$_.map; overviewPartition=$_.partition; phase=if ($_.demandPhase) { $_.demandPhase } else { [Globalization.CultureInfo]::InvariantCulture.TextInfo.ToTitleCase($_.state) }
                sietchName=$_.displayName
                ready=if ($null -ne $_.gameReady) { ([bool]$_.gameReady).ToString() } else {'Unknown'}
                players=if ($null -ne $_.players) {[string]$_.players} else {'Unknown'}
                age=Format-DuneNextGenAge -Seconds $_.ageSeconds
            }
        })
        $state = if ($target.gatewayRunning) {'running'} elseif ($target.worldRunning) {'starting'} else {'stopped'}
        $multipleDeserts = @($target.maps | Where-Object map -eq 'DeepDesert_1').Count -gt 1
        $uptime = if ($target.gatewayRunning -and $target.gatewayStartedAt -gt 0) {
            Format-DuneNextGenAge -Seconds ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $target.gatewayStartedAt)
        } else { '' }
        $startup = @($target.maps | Where-Object {
            $_.map -in @('Survival_1','Overmap') -or
            ($_.keepWarm -and $_.partition -in $target.warmQueuePartitions -and
                $target.warmQueuePhase -in @('waiting','held'))
        } | ForEach-Object {
            $map = $_
            $phase = if ($map.gameReady -eq $true -and $map.state -eq 'running') { 'Ready' }
                elseif ($map.state -eq 'running') { 'Starting' }
                elseif ($map.startupError) { 'Failed' }
                elseif ($target.warmQueuePhase -eq 'waiting' -and $map.partition -in $target.warmQueuePartitions) { 'Queued' }
            if ($phase) {
                $definition = Get-DuneNextGenMapDefinition -Name $map.map
                $label = if ($map.displayName) { $map.displayName } elseif ($definition) { $definition.label } else { $map.map }
                if ($map.map -eq 'DeepDesert_1' -and $multipleDeserts) { $label = "$label - partition $($map.partition)" }
                @{ partition=$map.partition; map=$map.map; label=$label
                    phase=$phase; error=$map.startupError }
            }
        })
        $bg = @{available=$true; state=$state; title=$target.name; gameServers=$maps
            nextGenStartup=@{ maps=$startup; sequenced=$target.warmQueueSequenced; message=$target.warmQueue }
            info=@{status=$state; uptime=$uptime
                database=if ($null -ne $target.postgresRunning) { if ($target.postgresRunning) {'Running'} else {'Stopped'} } else {''}
                director=if ($null -ne $target.directorRunning) { if ($target.directorRunning) {'Running'} else {'Stopped'} } else {''}
                gateway=if ($target.gatewayRunning) {'Running'} else {'Stopped'}}}
        return @{vm=$vm; bg=$bg; ports=$(if (-not $SkipPortProbe) { Get-DuneNextGenGatewayPort -Address $target.endpoint })
            publicIp=$target.playerAccess.publicAddress; serverName=$target.name
            funcomUpdate=$target.funcomUpdate; nextGenUpdate=$target.updateProgress; ts=(Get-Date).ToString('o')}
    } catch {
        $reason = $_.Exception.Message
        try {
            $profile = Get-Content -LiteralPath (Get-DuneNextGenProfilePath) -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($profile.worldId -ceq $World) {
                $vm.exists = $true
                $vm.state = 'Status unavailable'
                $vm.ip = [string]$profile.endpoint
                if ($profile.name) { $vm.name = [string]$profile.name }
            }
        } catch {}
        $bound = Get-DuneNextGenBoundVm $World
        if ($bound -and $bound.State -in @('Off','Saved')) {
            $vm.exists = $true
            $vm.running = $false
            $vm.state = [string]$bound.State
            return @{vm=$vm;bg=@{available=$true;state='stopped';gameServers=@()};ports=$null;serverName=$vm.name;ts=(Get-Date).ToString('o')}
        }
        return @{vm=$vm; bg=@{available=$false; state='unknown'; reason=$reason}
            ports=$null; serverName=$vm.name; ts=(Get-Date).ToString('o')}
    }
}

function Get-DuneNextGenMapDefinition {
    param([string]$Name)
    switch ($Name) {
        Overmap { @{partition=2;label='Overmap'} }
        Survival_1 { @{partition=1;label='Hagga Basin'} }
        SH_Arrakeen { @{partition=3;label='Arrakeen'} }
        SH_HarkoVillage { @{partition=4;label='Harko Village'} }
        DeepDesert_1 { @{partition=8;label='Deep Desert'} }
        PolarCap_1 { @{partition=38;label='Polar Sink'} }
    }
}
