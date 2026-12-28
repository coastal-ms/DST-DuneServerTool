function Repair-DuneNextGenInterruptedMaintenance {
    param($Vm)

    $profile = [IO.File]::ReadAllText((Get-DuneNextGenProfilePath)) | ConvertFrom-Json -ErrorAction Stop
    if ($profile.vmId -ne $Vm.Id -or [string]$profile.lanHost -cne [string]$Vm.lanHost) {
        throw 'The saved NextGen VM changed before startup.'
    }
    if (-not $Vm.lanHost -and -not [IO.File]::Exists((Get-DuneNextGenMaintenanceJournalPath -VmId $Vm.Id))) { return $false }
    $session = $null
    $target = @{ ErrorAction = 'Stop' }
    try {
        if ($Vm.lanHost) {
            $session = New-DuneNextGenLanSession -HostName $Vm.lanHost
            $target.Session = $session
        }
        Invoke-Command @target -ArgumentList (Get-DuneNextGenMaintenanceFunctions),$Vm.Id,$profile.vmMac -ScriptBlock {
            param($functions,[guid]$id,[string]$mac)
            . ([scriptblock]::Create($functions))
            if (-not [IO.File]::Exists((Get-DuneNextGenMaintenanceJournalPath -VmId $id))) { return $false }
            $mutex = [Threading.Mutex]::new($false,"Global\DstNextGenRuntime-$id")
            $locked = $false
            try {
                try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
                if (-not $locked) { throw 'The NextGen guest update is already in progress.' }
                Restore-DuneNextGenMaintenanceVm -VmId $id -Mac $mac
                $true
            } finally {
                if ($locked) { $mutex.ReleaseMutex() }
                $mutex.Dispose()
            }
        }
    } finally {
        if ($session) { Remove-PSSession -Session $session }
    }
}

function Update-DuneNextGenPairedGuestRuntime {
    param([string]$World, [switch]$Automatic)

    $profilePath = Get-DuneNextGenProfilePath
    $profileDir = Split-Path -Parent $profilePath
    $profile = [IO.File]::ReadAllText($profilePath) | ConvertFrom-Json -ErrorAction Stop
    if ($World -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or $profile.worldId -cne $World -or
        $profile.control -ne $true -or -not (Test-DuneNextGenLanAddress $profile.endpoint)) {
        throw 'Select the paired NextGen guest before updating its management software.'
    }
    $pin = Get-DuneNextGenHostPin -Path $profilePath -Profile $profile
    $knownName = if ($profile.knownHostsFile) { $profile.knownHostsFile } else { 'nextgen-known_hosts' }
    $known = Join-Path $profileDir $knownName
    $stampPath = Join-Path $profileDir 'guest-ssh-runtime.json'
    $root = Join-Path $script:AppDir 'resources/NextGen'
    $installer = Join-Path $root 'UpdateGuestRuntime.py'
    $storage = Join-Path $script:AppDir 'tools/VmStorage/storage.py'
    $entries = @(Get-ChildItem -LiteralPath (Join-Path $root 'runtime') -File | Where-Object {
        $_.Extension -in @('.sh','.py') -or $_.Name -in @('control-root','status-root','ssh-control','regis-update-recipe.json','cross_map_restore.sql')
    } | Sort-Object Name) + @(Get-Item -LiteralPath $storage -ErrorAction Stop)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $files = @(foreach ($entry in $entries) {
            $bytes = [Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText($entry.FullName).Replace("`r`n", "`n"))
            $hash = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
            @{ name=$entry.Name; sha256=$hash; data=[Convert]::ToBase64String($bytes) }
        })
        $manifest = ($files | ForEach-Object { "$($_.name)=$($_.sha256)" }) -join "`n"
        $digest = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($manifest)))).Replace('-', '')
    } finally { $sha.Dispose() }

    if ($Automatic -and [IO.File]::Exists($stampPath)) {
        try {
            $stamp = [IO.File]::ReadAllText($stampPath) | ConvertFrom-Json -ErrorAction Stop
            if ($stamp.worldId -ceq $World -and $stamp.pin -ceq $pin -and $stamp.digest -ceq $digest) {
                return @{ok=$true;name='update-runtime';mode='InApp';changed=0;message='NextGen management software is current.'}
            }
        } catch {}
    }
    $key = (Get-DuneNextGenPairingKey -Operator).privatePath
    if (-not [IO.File]::Exists($key)) {
        throw 'The existing NextGen guest operator key is unavailable. Check the guest SSH pairing in Settings.'
    }
    # The restricted connection can activate an operator key staged by setup.
    $verified = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action operator-access -ProfilePath $profilePath
    if ($verified.worldId -cne $World -or $verified.ok -ne $true) {
        throw 'The paired guest did not verify its management update connection.'
    }

    $payload = (@{world=$World;files=$files} | ConvertTo-Json -Depth 6 -Compress)
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
    $program = "bundle = '$payload'`n" + [IO.File]::ReadAllText($installer)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $env:SystemRoot 'System32/OpenSSH/ssh.exe'
    $start.Arguments = '-F NUL -T -i "{0}" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=5 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o "UserKnownHostsFile=\"{1}\"" -o GlobalKnownHostsFile=NUL -o StrictHostKeyChecking=yes -- dstoperator@{2} sudo -n /usr/bin/python3 -I -' -f $key,$known.Replace('\','/'),$profile.endpoint
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardInput = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $write = $process.StandardInput.WriteAsync($program)
        if (-not $write.Wait(30000)) { throw 'Sending the NextGen management bundle timed out.' }
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(90000)) { throw 'The NextGen guest did not finish verifying the update in time.' }
        if ($process.ExitCode -ne 0) {
            $reason = $stderr.GetAwaiter().GetResult().Trim()
            if ($reason) { throw $reason }
            throw 'The paired guest rejected the management update.'
        }
        $result = $stdout.GetAwaiter().GetResult() | ConvertFrom-Json -ErrorAction Stop
    } finally {
        if (-not $process.HasExited) { $process.Kill() }
        $process.Dispose()
    }
    if ($result.worldId -cne $World) { throw 'The updated guest did not match the selected NextGen world.' }
    if ($result.busy) { throw 'The NextGen guest is running another management operation. Retry shortly.' }
    if ($result.files -ne $files.Count -or -not $result.PSObject.Properties['changed']) {
        throw 'The guest did not confirm all management files.'
    }
    $changed = @($result.changed).Count
    try {
        [IO.File]::WriteAllText($stampPath, (@{worldId=$World;pin=$pin;digest=$digest} | ConvertTo-Json -Compress))
    } catch {}
    $message = if ($changed) { 'Updated NextGen management software over SSH.' } else { 'NextGen management software is current.' }
    return @{ok=$true;name='update-runtime';mode='InApp';changed=$changed;message=$message}
}
