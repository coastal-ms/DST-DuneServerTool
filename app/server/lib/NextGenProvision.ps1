function Get-DuneNextGenProvisionFolder {
    Join-Path (Split-Path -Parent (Get-DuneNextGenProfilePath)) 'provision'
}

function Get-DuneNextGenProvisionState {
    $path = Join-Path (Get-DuneNextGenProvisionFolder) 'state.json'
    if ([IO.File]::Exists($path)) {
        $state = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
        if ($state.phase -notin @('ready','error') -and $state.pid -ne $PID) {
            $state.phase = 'error'
            $state | Add-Member -NotePropertyName error -NotePropertyValue 'DST stopped during setup. Retry to continue the saved installation.' -Force
        }
        return $state
    }
    return @{phase='idle'}
}

function Set-DuneNextGenProvisionState {
    param([hashtable]$State)
    $folder = Get-DuneNextGenProvisionFolder
    [void][IO.Directory]::CreateDirectory($folder)
    $path = Join-Path $folder 'state.json'
    $temp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temp, ($State | ConvertTo-Json -Depth 7 -Compress))
        if ([IO.File]::Exists($path)) {
            [IO.File]::Replace($temp, $path, "$temp.previous")
        }
        else { [IO.File]::Move($temp, $path) }
    } finally { Remove-Item -LiteralPath $temp,"$temp.previous" -ErrorAction SilentlyContinue }
}

function Write-DuneNextGenSeedIso {
    param([string]$Source, [string]$Destination)
    if (-not ('DuneIsoStream' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class DuneIsoStream {
    public static void Save(object source, string destination) {
        IStream stream = (IStream)source;
        byte[] buffer = new byte[65536];
        IntPtr count = Marshal.AllocCoTaskMem(4);
        try {
            using (var output = File.Open(destination, FileMode.CreateNew)) {
                while (true) {
                    stream.Read(buffer, buffer.Length, count);
                    int read = Marshal.ReadInt32(count);
                    if (read == 0) break;
                    output.Write(buffer, 0, read);
                }
            }
        } finally { Marshal.FreeCoTaskMem(count); }
    }
}
'@
    }
    $image = New-Object -ComObject IMAPI2FS.MsftFileSystemImage
    $image.FileSystemsToCreate = 3
    $image.VolumeName = 'CIDATA'
    $image.Root.AddTree($Source, $false)
    $result = $image.CreateResultImage()
    [DuneIsoStream]::Save($result.ImageStream, $Destination)
}

function New-DuneNextGenCloudSeed {
    param([string]$Folder, [string]$AppRoot, [string]$InstanceId, $Key, $OperatorKey)
    $keygen = Join-Path $env:SystemRoot 'System32\OpenSSH\ssh-keygen.exe'
    $guestKey = Join-Path $Folder 'guest_ed25519'
    $process = Start-Process $keygen -WindowStyle Hidden -PassThru -ArgumentList ('-q -t ed25519 -N "" -f "{0}"' -f $guestKey)
    if (-not $process.WaitForExit(15000)) {
        $process.Kill()
        throw 'Windows OpenSSH timed out creating the guest identity.'
    }
    if ($process.ExitCode -ne 0) { throw 'Windows OpenSSH could not create the guest identity.' }
    $hostKey = ([IO.File]::ReadAllText("$guestKey.pub").Trim() -split '\s+')[0..1] -join ' '
    $hostPrivate = [IO.File]::ReadAllText($guestKey).Replace("`r`n", "`n")
    Remove-Item -LiteralPath $guestKey,"$guestKey.pub" -Force -ErrorAction Stop
    $public = [IO.File]::ReadAllText($Key.publicPath).Trim()
    $bundle = Join-Path $AppRoot 'resources\NextGen'
    $files = [Collections.Generic.List[object]]::new()
    function Add-GuestFile([string]$Target, [string]$LocalPath, [string]$Content, [string]$Mode = '0600') {
        $bytes = if ($LocalPath) { [IO.File]::ReadAllBytes($LocalPath) } else { [Text.Encoding]::UTF8.GetBytes($Content) }
        $files.Add(@{path=$Target;owner='root:root';permissions=$Mode;encoding='b64';content=[Convert]::ToBase64String($bytes)})
    }
    $location = '/opt/dst-nextgen-seed'
    Add-GuestFile "$location/SetupGuest.py" (Join-Path $bundle 'SetupGuest.py')
    Add-GuestFile "$location/dst-nextgen.pub" $Key.publicPath
    Add-GuestFile "$location/runtime/storage.py" (Join-Path $AppRoot 'tools\VmStorage\storage.py')
    foreach ($entry in Get-ChildItem -LiteralPath (Join-Path $bundle 'runtime') -File) {
        if ($entry.Extension -in @('.py','.sh') -or $entry.Name -in @('control-root','status-root','ssh-control','regis-update-recipe.json','cross_map_restore.sql')) {
            Add-GuestFile "$location/runtime/$($entry.Name)" $entry.FullName
        }
    }
    $bootstrap = @'
#!/bin/sh
set -eu
cd /opt/dst-nextgen-seed
[ "$(id -u)" = 0 ]
exec 9>/run/dst-nextgen-bootstrap.lock
flock -w 300 9
if [ ! -f dst-nextgen-pairing.json ]; then
    export DEBIAN_FRONTEND=noninteractive
    /usr/bin/python3 SetupGuest.py --name "NextGen" --token-stdin
fi
/usr/bin/python3 -c 'import json; print("DST_PAIRING " + json.dumps(json.load(open("dst-nextgen-pairing.json")), separators=(",", ":")))'
'@
    Add-GuestFile "$location/finish" '' $bootstrap.Replace("`r`n","`n") '0700'
    $dispatch = @'
#!/bin/sh
case "${SSH_ORIGINAL_COMMAND-}" in
    probe) printf 'DST_BOOTSTRAP_READY\n' ;;
    provision) exec /usr/bin/sudo -n /opt/dst-nextgen-seed/finish ;;
    *) exit 64 ;;
esac
'@
    Add-GuestFile "$location/dispatch" '' $dispatch.Replace("`r`n","`n") '0755'
    $publishAddress = @'
#!/bin/sh
set -eu
export DEBIAN_FRONTEND=noninteractive
if ! systemctl is-active --quiet hv-kvp-daemon.service; then
    exec 9>/run/dst-nextgen-bootstrap.lock
    flock 9
    apt-get -o DPkg::Lock::Timeout=120 update
    apt-get -o DPkg::Lock::Timeout=120 install -y "linux-cloud-tools-$(uname -r)"
    if [ -c /dev/vmbus/hv_kvp ]; then
        device=$(udevadm info --query=path --name=/dev/vmbus/hv_kvp)
        udevadm control --reload
        udevadm trigger --action=add --settle "/sys$device"
    fi
fi
systemctl enable --now hv-kvp-daemon.service
'@
    Add-GuestFile "$location/publish-address" '' $publishAddress.Replace("`r`n","`n") '0755'
    Add-GuestFile '/etc/sudoers.d/90-dst-nextgen-seed' '' "dstlab ALL=(root) NOPASSWD: $location/finish `"`"`n" '0440'
    Add-GuestFile '/etc/apt/apt.conf.d/99-dst-nextgen-manual' '' "APT::Periodic::Enable `"0`";`nAPT::Periodic::Update-Package-Lists `"0`";`nAPT::Periodic::Unattended-Upgrade `"0`";`n"
    $config = @{
        hostname='dst-nextgen-lab'; manage_etc_hosts=$true; ssh_pwauth=$false; disable_root=$true
        ssh_deletekeys=$true; ssh_genkeytypes=@(); ssh_keys=@{ed25519_private=$hostPrivate;ed25519_public=$hostKey}
        users=@(@{name='dstlab';lock_passwd=$true;shell='/bin/sh';ssh_authorized_keys=@("restrict,command=`"$location/dispatch`" $public")})
        write_files=$files; package_update=$false; package_upgrade=$false
        runcmd=@(
            'systemctl mask --now apt-daily.timer apt-daily-upgrade.timer',
            'systemctl enable --now ssh',
            'systemd-run --quiet --collect --unit dst-nextgen-setup-address --property=RuntimeMaxSec=300 /opt/dst-nextgen-seed/publish-address'
        )
    }
    if ($OperatorKey) {
        $operatorPublic = [IO.File]::ReadAllText($OperatorKey.publicPath).Trim()
        if ($operatorPublic -cnotmatch '^(ssh-ed25519 [A-Za-z0-9+/]{68})(?: [^\r\n]*)?$' -or $operatorPublic -ceq $public) {
            throw 'The guest operator needs a separate SSH identity.'
        }
        $config.users += @{name='dstoperator';lock_passwd=$true;shell='/bin/bash';
            sudo=@('ALL=(ALL) NOPASSWD:ALL');ssh_authorized_keys=@("no-agent-forwarding,no-port-forwarding,no-X11-forwarding $operatorPublic")}
    }
    $seed = Join-Path $Folder 'seed'
    [void][IO.Directory]::CreateDirectory($seed)
    [IO.File]::WriteAllText((Join-Path $seed 'user-data'), "#cloud-config`n" + ($config | ConvertTo-Json -Depth 10 -Compress) + "`n")
    [IO.File]::WriteAllText((Join-Path $seed 'meta-data'), "instance-id: $InstanceId`nlocal-hostname: dst-nextgen-lab`n")
    $iso = Join-Path $Folder 'bootstrap.iso'
    Write-DuneNextGenSeedIso -Source $seed -Destination $iso
    return @{iso=$iso;hostKey=$hostKey}
}

function Invoke-DuneNextGenBootstrapSsh {
    param([string]$Address, [string]$PublicHostKey, $Key, [string]$Token, [string]$Folder, [hashtable]$State, [hashtable]$Move, [switch]$Probe)
    $known = Join-Path $Folder 'bootstrap-known-hosts'
    [IO.File]::WriteAllText($known, "$Address $PublicHostKey" + [char]10, [Text.Encoding]::ASCII)
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32\OpenSSH\ssh.exe'))
    $action = if ($Probe) { 'probe' } else { 'provision' }
    $start.Arguments = '-F NUL -T -i "{0}" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=4 -o "UserKnownHostsFile=\"{1}\"" -o GlobalKnownHostsFile=NUL -o StrictHostKeyChecking=yes -- dstlab@{2} {3}' -f $Key.privatePath,($known -replace '\\','/'),$Address,$action
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.RedirectStandardInput = $true
    $child = [Diagnostics.Process]::Start($start)
    try {
        $stderr = $child.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        if (-not $Probe) {
            try {
                $child.StandardInput.WriteLine($Token)
                if ($Move) {
                    $file = [IO.File]::Open($Move.path, 'Open', 'Read', 'Read')
                    try {
                        $sha256 = [Security.Cryptography.SHA256]::Create()
                        try {
                            $checksum = [BitConverter]::ToString($sha256.ComputeHash($file)).Replace('-', '').ToLowerInvariant()
                        } finally { $sha256.Dispose() }
                        $file.Position = 0
                        $header = @{worldId=$Move.worldId;tokenIndex=$Move.tokenIndex;size=$file.Length;sha256=$checksum;name=$Move.name;region=$Move.region}
                        # Windows PowerShell 5.1 has no -EscapeHandling and may use an OEM pipe encoding.
                        $json = [regex]::Replace(($header | ConvertTo-Json -Compress), '[^\x00-\x7F]', {
                            param($character)
                            '\u{0:x4}' -f [int][char]$character.Value
                        })
                        $child.StandardInput.WriteLine($json)
                        $child.StandardInput.Flush()
                        $transfer = $file.CopyToAsync($child.StandardInput.BaseStream)
                        if (-not $transfer.Wait(1200000)) {
                            $child.Kill()
                            throw 'The world backup took more than 20 minutes to transfer. Check the connection to the VM and retry.'
                        }
                        [void]$transfer.GetAwaiter().GetResult()
                    } finally { $file.Dispose() }
                }
            } catch [IO.IOException] {
                if ($Move) { throw 'The backup could not be transferred to the VM. Check that the file and VM are available, then retry.' }
            }
        }
        $child.StandardInput.Close()
        $timeout = if ($Probe) { 8000 } else { 3600000 }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $rows = [Collections.Generic.List[string]]::new()
        $probeReady = $false
        while ($true) {
            $pending = $child.StandardOutput.ReadLineAsync()
            if (-not $pending.Wait([Math]::Max(0, $timeout - [int]$timer.ElapsedMilliseconds))) { break }
            $line = $pending.GetAwaiter().GetResult()
            if ($null -eq $line) { break }
            if ($Probe) {
                if ($line -ceq 'DST_BOOTSTRAP_READY') { $probeReady = $true }
                continue
            }
            if ($line -cmatch '^DST_SETUP_PROGRESS (packages|network|configuration|receiving-backup|preallocating|downloading|verifying|committing|images|database|restoring-world|pairing)(?: (100|[0-9]{1,2}))?$') {
                $State.guestStage = $Matches[1]
                $State.guestPercent = if ($Matches[2]) { [int]$Matches[2] } else { $null }
                Set-DuneNextGenProvisionState $State
            } elseif ($line -clike 'DST_PAIRING *') {
                $rows.Add($line)
            }
        }
        if (-not $child.WaitForExit([Math]::Max(0, $timeout - [int]$timer.ElapsedMilliseconds))) {
            $child.Kill()
            if ($Probe) { return $false }
            throw 'Guest setup took longer than one hour. Check the guest network before trying again.'
        }
        if ($Probe) { return ($child.ExitCode -eq 0 -and $probeReady) }
        if ($child.ExitCode -eq 255) { return }
        if ($child.ExitCode -ne 0) {
            $detail = switch ($State.guestStage) {
                'packages' { 'Ubuntu could not finish preparing its packages. Check the VM network and retry.' }
                'network' { 'Ubuntu could not verify its private IPv4 address. Check DHCP on the selected switch and retry.' }
                'receiving-backup' { 'The NextGen VM could not receive the backup. Check free space and choose the original backup again.' }
                'restoring-world' { 'DST could not restore this world. Verify that the backup came from a compatible server build and was taken after all players signed out.' }
                'configuration' { 'Ubuntu could not prepare the world configuration. Check the Funcom self-hosting token and retry.' }
                'preallocating' { 'Ubuntu could not reserve space for the server files. Check the VM disk and retry.' }
                'downloading' { 'Ubuntu could not download the server files. Check the VM connection to Steam and retry.' }
                'verifying' { 'Ubuntu could not verify the downloaded server files. Retry the installation.' }
                'committing' { 'Ubuntu could not write the verified server files. Check the VM disk and retry.' }
                'images' { 'Ubuntu could not install the server images. Retry the installation.' }
                'database' { 'Ubuntu could not create the world database. Retry the installation.' }
                'pairing' { 'Ubuntu could not finish preparing the pairing information. Retry the installation.' }
                default { 'Ubuntu stopped before it reported its setup stage. Retry the installation.' }
            }
            throw $detail
        }
        if ($rows.Count -ne 1) { throw 'The new guest did not return its pairing information.' }
        $pairing = $rows[0].Substring(12) | ConvertFrom-Json -ErrorAction Stop
        if ($pairing.endpoint -cne $Address -or $pairing.hostKey -cne $PublicHostKey -or
            $pairing.worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or ($Move -and $pairing.worldId -cne $Move.worldId)) { throw 'The new guest did not confirm its pinned identity.' }
        return $pairing
    } finally { $child.Dispose() }
}

function Get-DuneNextGenProvisionFileHash {
    param([string]$Path)
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $stream = [IO.File]::OpenRead($Path)
        try { return [BitConverter]::ToString($sha256.ComputeHash($stream)).Replace('-', '') }
        finally { $stream.Dispose() }
    } finally { $sha256.Dispose() }
}

function Get-DuneNextGenUbuntuDisk {
    param([string]$Folder, [string]$AppRoot, [hashtable]$State)
    $source = Join-Path $Folder 'ubuntu.img'
    $archive = Join-Path $Folder 'NextGenUbuntu.zip'
    $url = 'https://cloud-images.ubuntu.com/releases/noble/release-20261017/ubuntu-24.04-server-cloudimg-amd64.img'
    try {
        if ($State) {
            $State.phase='downloading'
            Set-DuneNextGenProvisionState $State
        }
        Invoke-WebRequest -Uri $url -UseBasicParsing -OutFile $source -TimeoutSec 1800 -ErrorAction Stop
        if ((Get-DuneNextGenProvisionFileHash -Path $source) -cne '04E8F2461A16A44E78A370284471F29616CDD9BAF1893DF25807B71F985B6C94') {
            throw 'The Ubuntu download did not match the verified Canonical image.'
        }
        if ($State) {
            $State.phase='converting'
            Set-DuneNextGenProvisionState $State
        }
        $python = Get-DuneAtlasPython -AppRoot $AppRoot
        $convert = Join-Path $AppRoot 'resources\NextGen\ConvertCloudImage.py'
        & $python -I -B $convert $source $archive 2>&1 | Out-Null
        if ($LASTEXITCODE -or -not [IO.File]::Exists($archive)) { throw 'DST could not prepare the verified Ubuntu disk for Hyper-V.' }
        return $archive
    } finally { Remove-Item -LiteralPath $source -Force -ErrorAction SilentlyContinue }
}

function Invoke-DuneNextGenProvision {
    param([hashtable]$State, [string]$Token, [string]$AppRoot, [hashtable]$Key, [hashtable]$Move, [hashtable]$OperatorKey)
    $folder = Join-Path (Get-DuneNextGenProvisionFolder) $State.id
    [void][IO.Directory]::CreateDirectory($folder)
    $session = $null
    $invokeTarget = @{}
    $copyTarget = @{}
    if (-not $State.local) {
        $saved = Get-DuneHyperVLanCredential -HostIp $State.lanHost -NextGen
        if (-not $saved.ok) { throw $saved.error }
        if (-not $saved.matchesHost) { $saved = Get-DuneHyperVLanCredential -HostIp $State.lanHost }
        if (-not $saved.matchesHost) { throw 'Test the Hyper-V host connection before installing.' }
        $session = New-PSSession -ComputerName $State.lanHost -Credential $saved.credential -ErrorAction Stop
        $invokeTarget.Session = $session
        $copyTarget.ToSession = $session
    }
    $plan = $null
    try {
        if (-not $State.vmId) {
            $State.phase='preparing'
            Set-DuneNextGenProvisionState $State
            $seed = New-DuneNextGenCloudSeed -Folder $folder -AppRoot $AppRoot -InstanceId $State.id -Key $key -OperatorKey $OperatorKey
            $State.hostKey = $seed.hostKey
            $plan = Invoke-Command @invokeTarget -ArgumentList $env:COMPUTERNAME,$State.id,$State.switchName,([bool]$State.local) -ErrorAction Stop -ScriptBlock {
                param($client,$id,$switchName,$localInstall)
                if (-not $localInstall -and $env:COMPUTERNAME -eq $client) { throw 'Choose a separate Hyper-V host for this install.' }
                if (Get-VM -ErrorAction Stop | Where-Object { $_.Name -eq 'DST-NextGen' -or
                        ($_.Name -eq 'DST-NextGen-Lab' -and (-not $localInstall -or $_.State -ne 'Off')) }) {
                    throw 'This host already has a NextGen VM. Use the existing connection flow.'
                }
                $switches = if ($localInstall) { @(Get-DuneNextGenUsableSwitches) }
                    else { @(Get-VMSwitch -SwitchType External -ErrorAction Stop) }
                if ($switchName) { $switches = @($switches | Where-Object Name -CEQ $switchName) }
                if (@($switches).Count -ne 1) { throw 'Choose a Hyper-V network switch in NextGen Setup.' }
                $disk = Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop |
                    Where-Object FreeSpace -GE 128GB | Sort-Object FreeSpace -Descending | Select-Object -First 1
                if (-not $disk) { throw 'The Hyper-V server needs a fixed drive with 128 GiB free for the new VM.' }
                $memory = (Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory
                $startupMemory = 40GB
                if ($memory -lt $startupMemory -or ($localInstall -and
                        [long](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).FreePhysicalMemory * 1KB -lt $startupMemory)) {
                    throw 'NextGen needs 40 GiB of available RAM to start its VM. Free memory on the selected host and retry.'
                }
                $path = Join-Path ($disk.DeviceID + '\') ("DuneServer\NextGen\VM\$id")
                $directory = New-Item -ItemType Directory -Path $path -ErrorAction Stop
                return @{root=$directory.FullName;switchName=$switches[0].Name;memory=[long]$startupMemory}
            }
            $archive = Get-DuneNextGenUbuntuDisk -Folder $folder -AppRoot $AppRoot -State $State
            $diskHash = Get-DuneNextGenProvisionFileHash -Path $archive
            $State.phase='copying'
            Set-DuneNextGenProvisionState $State
            Copy-Item -LiteralPath $archive -Destination (Join-Path $plan.root 'NextGenUbuntu.zip') @copyTarget -ErrorAction Stop
            Copy-Item -LiteralPath $seed.iso -Destination (Join-Path $plan.root 'bootstrap.iso') @copyTarget -ErrorAction Stop
            $State.phase='creating-vm'
            Set-DuneNextGenProvisionState $State
            $guest = Invoke-Command @invokeTarget -ArgumentList $plan,$diskHash,$State.id,([bool]$State.local) -ErrorAction Stop -ScriptBlock {
                param($plan,$hash,$id,$localInstall)
                $mutex = [Threading.Mutex]::new($false,'Global\DstNextGenLanImport')
                $owns = $false
                try {
                    try { $owns=$mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owns=$true }
                    if (-not $owns) { throw 'Another NextGen installation is creating a VM on this host.' }
                    if (Get-VM -ErrorAction Stop | Where-Object { $_.Name -eq 'DST-NextGen' -or
                            ($_.Name -eq 'DST-NextGen-Lab' -and (-not $localInstall -or $_.State -ne 'Off')) }) {
                        throw 'A NextGen VM already exists.'
                    }
                    $zip = Join-Path $plan.root 'NextGenUbuntu.zip'
                    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
                    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -cne $hash) { throw 'The copied Ubuntu archive failed its integrity check.' }
                    $reader = [IO.Compression.ZipFile]::OpenRead($zip)
                    $fixed = Join-Path $plan.root 'ubuntu.vhd'
                    $disk = Join-Path $plan.root 'ubuntu.vhdx'
                    try {
                        $entry = $reader.GetEntry('ubuntu.vhd')
                        if ($reader.Entries.Count -ne 1 -or -not $entry -or $entry.Length -ne 3758096896) { throw 'The Ubuntu package has the wrong disk layout.' }
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$fixed)
                    } finally { $reader.Dispose() }
                    Convert-VHD -Path $fixed -DestinationPath $disk -VHDType Dynamic -ErrorAction Stop
                    Remove-Item -LiteralPath $zip,$fixed -Force -ErrorAction Stop
                    Resize-VHD -Path $disk -SizeBytes 128GB -ErrorAction Stop
                    # Keep the DHCP reservation tied to this adapter across Hyper-V restarts.
                    $mac = '02' + $id.Substring(0,10).ToUpperInvariant()
                    if (Get-VMNetworkAdapter -All -ErrorAction Stop | Where-Object MacAddress -EQ $mac) {
                        throw 'A network adapter already uses this MAC address. Retry to prepare a new VM.'
                    }
                    $vm = New-VM -Name 'DST-NextGen' -Generation 2 -MemoryStartupBytes $plan.memory -Path $plan.root -VHDPath $disk -SwitchName $plan.switchName -ErrorAction Stop
                    Set-VM -VM $vm -ProcessorCount 4 -Notes "DST NextGen setup $id" -AutomaticStartAction Nothing -AutomaticStopAction ShutDown -ErrorAction Stop
                    Set-VMNetworkAdapter -VM $vm -StaticMacAddress $mac -ErrorAction Stop
                    $adapter = Get-VMNetworkAdapter -VM $vm -ErrorAction Stop
                    if ($adapter.DynamicMacAddressEnabled -or $adapter.MacAddress -cne $mac) {
                        throw 'Hyper-V did not confirm the NextGen adapter MAC address.'
                    }
                    Set-VMMemory -VM $vm -DynamicMemoryEnabled $false -ErrorAction Stop
                    Set-VMFirmware -VM $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftUEFICertificateAuthority -ErrorAction Stop
                    Add-VMDvdDrive -VM $vm -Path (Join-Path $plan.root 'bootstrap.iso') -ErrorAction Stop
                    return @{id=[string]$vm.Id;switchName=$plan.switchName}
                } finally {
                    if ($owns) { $mutex.ReleaseMutex() }
                    $mutex.Dispose()
                }
            }
            $State.vmId = $guest.id
            $State.switchName = $guest.switchName
        }
        $State.phase='starting-ubuntu'
        Set-DuneNextGenProvisionState $State
        $null = Invoke-Command @invokeTarget -ArgumentList $State.vmId,$State.id -ErrorAction Stop -ScriptBlock {
            param([guid]$vmId,$id)
            $vm = Get-VM -Id $vmId -ErrorAction Stop
            if ($vm.Notes -cne "DST NextGen setup $id") { throw 'The VM no longer belongs to this setup attempt.' }
            if ($vm.State -eq 'Off') { Start-VM -VM $vm -ErrorAction Stop | Out-Null }
            elseif ($vm.State -ne 'Running') { throw 'The NextGen VM cannot start in its current state.' }
        }
        $deadline = [DateTime]::UtcNow.AddMinutes(8)
        do {
            $vm = if ($State.local) {
                $guest = Get-VM -Id ([guid]$State.vmId) -ErrorAction Stop
                @{id=[string]$guest.Id; addresses=@(Get-DuneNextGenGuestAddresses -ForVerifiedProvision -Adapters @(Get-VMNetworkAdapter -VM $guest -ErrorAction Stop))}
            } else {
                Invoke-DuneNextGenLanHost -HostName $State.lanHost -Operation Discover
            }
            if ($vm.id -cne $State.vmId) { throw 'The VM discovered on this host does not match the new VM.' }
            foreach ($ip in $vm.addresses) {
                if (-not (Invoke-DuneNextGenBootstrapSsh -Address $ip -PublicHostKey $State.hostKey -Key $key -Folder $folder -Probe)) { continue }
                if ($State.phase -ne 'setting-up-guest') {
                    $State.phase='setting-up-guest'
                    Set-DuneNextGenProvisionState $State
                }
                $pairing = Invoke-DuneNextGenBootstrapSsh -Address $ip -PublicHostKey $State.hostKey -Key $key -Token $Token -Folder $folder -State $State -Move $Move
                if ($pairing) {
                    $State.phase='ready'
                    $State.pairing=$pairing
                    Set-DuneNextGenProvisionState $State
                    # Detach the seed so restarts do not reuse its private bootstrap material.
                    try {
                        Invoke-Command @invokeTarget -ArgumentList $State.vmId,$State.id -ErrorAction Stop -ScriptBlock {
                            param([guid]$vmId,$id)
                            $vm=Get-VM -Id $vmId -ErrorAction Stop
                            if ($vm.Notes -cne "DST NextGen setup $id") { return }
                            $seed=@(Get-VMDvdDrive -VM $vm -ErrorAction Stop | Where-Object { $_.Path -and [IO.Path]::GetFileName($_.Path) -ceq 'bootstrap.iso' })
                            if ($seed.Count -eq 1) {
                                $iso=$seed[0].Path
                                Set-VMDvdDrive -VMDvdDrive $seed[0] -Path $null -ErrorAction Stop
                                Remove-Item -LiteralPath $iso -Force -ErrorAction Stop
                            }
                        }
                    } catch {}
                    return
                }
            }
            Start-Sleep -Seconds 5
        } while ([DateTime]::UtcNow -lt $deadline)
        throw 'Ubuntu did not answer with its verified SSH identity. Check DHCP on the external switch and retry.'
    } finally {
        if ($plan -and -not $State.vmId) {
            try {
                Invoke-Command @invokeTarget -ArgumentList $plan.root,$State.id -ErrorAction Stop -ScriptBlock {
                    param($folder,$id)
                    if ($folder -cnotmatch '^[A-Z]:\\DuneServer\\NextGen\\VM\\[a-f0-9]{32}$' -or
                        (Split-Path -Leaf $folder) -cne $id) { return }
                    if (Get-VM -ErrorAction Stop | Where-Object { $_.Notes -ceq "DST NextGen setup $id" -or $_.Path -like "$folder*" }) { return }
                    foreach ($file in @('NextGenUbuntu.zip','ubuntu.vhd','ubuntu.vhdx','bootstrap.iso')) {
                        Remove-Item -LiteralPath (Join-Path $folder $file) -Force -ErrorAction SilentlyContinue
                    }
                }
            } catch {}
        }
        if ($session) { Remove-PSSession -Session $session -ErrorAction SilentlyContinue }
        foreach ($name in @('NextGenUbuntu.zip','bootstrap.iso','seed\user-data','seed\meta-data','guest_ed25519','guest_ed25519.pub')) {
            Remove-Item -LiteralPath (Join-Path $folder $name) -Force -ErrorAction SilentlyContinue
        }
    }
}

function Start-DuneNextGenProvision {
    param([string]$HostName, [string]$SwitchName, [string]$Token, [string]$AppRoot, [switch]$Local, $Move)
    if ((-not $Local -and $HostName -notmatch '^[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?$') -or
        $Token -notmatch '^[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+\.[a-zA-Z0-9_-]+$' -or $Token.Length -gt 16384) {
        throw 'Enter the Hyper-V address and a Funcom self-hosting token for the new world.'
    }
    $moveOptions = $null
    if ($null -ne $Move) {
        $path = [string]$Move.backupPath
        $worldId = [string]$Move.worldId
        $name = ([string]$Move.name).Trim()
        $region = [string]$Move.region
        $slot = [string]$Move.tokenIndex
        if ($Move.sourceOffline -isnot [bool] -or -not $Move.sourceOffline) {
            throw 'Shut down the source battlegroup and confirm that it is offline before moving the world.'
        }
        if ($worldId -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or $slot -notmatch '^\d{1,5}$' -or
            -not $name -or $name.Length -gt 50 -or $name -match '[\x00-\x1f]' -or
            $region -cnotin @('Asia','Europe','North America','Oceania','South America')) {
            throw 'Enter the original battlegroup ID, hosting slot, server name, and region.'
        }
        if ($path -notmatch '^[A-Za-z]:[\\/].+\.(?:backup|dump)$' -or -not [IO.File]::Exists($path)) {
            throw 'Choose an existing Windows .backup or Docker .dump file on this PC.'
        }
        try {
            $payload = $Token.Split('.')[1].Replace('-','+').Replace('_','/')
            $payload = $payload.PadRight($payload.Length + (4 - $payload.Length % 4) % 4, '=')
            $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json -ErrorAction Stop
        } catch { throw 'Enter the Funcom self-hosting token for the original world.' }
        if ([string]$claims.HostId -notmatch '^[a-f0-9]+$' -or
            -not $worldId.StartsWith("sh-$(([string]$claims.HostId).ToLowerInvariant())-") -or
            [string]$claims.TokenIndex -notmatch '^\d{1,5}$' -or [int]$claims.TokenIndex -ne [int]$slot) {
            throw 'The Funcom token must match the original battlegroup and hosting slot.'
        }
        $file = [IO.File]::OpenRead($path)
        try {
            $signature = [byte[]]::new(5)
            if ($file.Length -le 5 -or $file.Read($signature,0,5) -ne 5 -or
                [Text.Encoding]::ASCII.GetString($signature) -cne 'PGDMP') {
                throw 'Choose a Windows .backup or Docker .dump database archive.'
            }
        } finally { $file.Dispose() }
        $moveOptions = @{path=$path;worldId=$worldId;tokenIndex=[int]$slot;name=$name;region=$region}
    }
    Invoke-WithDuneLock -Name 'nextgen-provision' -TimeoutSec 2 -Script {
        $prior = Get-DuneNextGenProvisionState
        $current = [AppDomain]::CurrentDomain.GetData('DuneNextGenProvisionWorker')
        if ($current) {
            if (-not $current.handle.IsCompleted) { throw 'NextGen installation is already running.' }
            $current.ps.Dispose()
            [AppDomain]::CurrentDomain.SetData('DuneNextGenProvisionWorker',$null)
        }
        $sameTarget = ([bool]$prior.local -eq [bool]$Local) -and ($Local -or $prior.lanHost -eq $HostName)
        if ($sameTarget -and $prior.phase -eq 'ready') {
            if ($moveOptions -and $prior.pairing.worldId -cne $moveOptions.worldId) { throw 'This NextGen VM is already paired. Use a new NextGen VM for a world move.' }
            return $prior
        }
        $state = @{id=[guid]::NewGuid().ToString('N');local=[bool]$Local;lanHost=$HostName;switchName=$SwitchName;phase='starting';pid=$PID}
        if ($moveOptions) { $state.moveWorldId = $moveOptions.worldId }
        if ($sameTarget -and $prior.vmId -and $prior.hostKey) {
            if ([string]$prior.moveWorldId -cne [string]$state.moveWorldId) {
                throw 'Retry this VM with the original setup choice and battlegroup ID.'
            }
            $state.id=$prior.id
            $state.vmId=$prior.vmId
            $state.hostKey=$prior.hostKey
            $state.switchName=$prior.switchName
        }
        # Generate the keys under the HTTP server's shared lock before dispatching.
        $key = Get-DuneNextGenPairingKey -Create
        $operatorKey = Get-DuneNextGenPairingKey -Create -Operator
        Set-DuneNextGenProvisionState $state
        $ps = [PowerShell]::Create()
        $null = $ps.AddScript({
            param($state,$token,$appRoot,$key,$moveOptions,$operatorKey)
            try {
                $script:AppDir=$appRoot
                Get-ChildItem -LiteralPath (Join-Path $appRoot 'server\lib') -Filter '*.ps1' | ForEach-Object { . $_.FullName }
                Invoke-DuneNextGenProvision -State $state -Token $token -AppRoot $appRoot -Key $key -Move $moveOptions -OperatorKey $operatorKey
            } catch {
                $state.phase='error'
                $state.error=$_.Exception.Message
                Set-DuneNextGenProvisionState $state
            }
        }).AddArgument($state.Clone()).AddArgument($Token).AddArgument($AppRoot).AddArgument($key).AddArgument($moveOptions).AddArgument($operatorKey)
        try {
            $handle=$ps.BeginInvoke()
            [AppDomain]::CurrentDomain.SetData('DuneNextGenProvisionWorker',@{ps=$ps;handle=$handle})
        } catch {
            $ps.Dispose()
            $state.phase='error'
            $state.error='DST could not start the background installer.'
            Set-DuneNextGenProvisionState $state
            throw
        }
        return $state
    }
}
