function Test-DuneNextGenLanAddress {
    param([string]$Address)
    $parsed = $null
    return ($Address -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' -and
        [ipaddress]::TryParse($Address, [ref]$parsed) -and $parsed.ToString() -ceq $Address)
}

function New-DuneNextGenLanSession {
    param([string]$HostName, [pscredential]$Credential)

    if ($HostName -notmatch '^[a-z0-9](?:[a-z0-9.-]{0,251}[a-z0-9])?$' -or $HostName -eq 'localhost') {
        throw 'Enter the separate Hyper-V server name or IPv4 address.'
    }
    if (-not $Credential) {
        $saved = Get-DuneHyperVLanCredential -HostIp $HostName -NextGen
        if (-not $saved.ok) { throw $saved.error }
        if (-not $saved.matchesHost) { $saved = Get-DuneHyperVLanCredential -HostIp $HostName }
        if (-not $saved.ok) { throw $saved.error }
        if (-not $saved.matchesHost) { throw 'Enter the Hyper-V server administrator credential and test the connection.' }
        $Credential = $saved.credential
    }
    New-PSSession -ComputerName $HostName -Credential $Credential -ErrorAction Stop
}

function Invoke-DuneNextGenLanHost {
    param(
        [string]$HostName,
        [ValidateSet('Discover','Import','Bound','Start','Stop','Recovery')][string]$Operation,
        [string]$User, [string]$Password,
        [string]$ConfigurationPath, [string]$Drive, [string]$SwitchName, [bool]$StartAfterImport,
        [guid]$VmId, [string]$Mac,
        [ValidateSet('Nothing','StartIfRunning','Start')][string]$HostStart,
        [ValidateSet('TurnOff','Save','ShutDown')][string]$HostStop
    )
    if ($Operation -eq 'Import' -and $Drive -cnotmatch '^[A-Z]:$') { throw 'Choose a destination drive on the Hyper-V server.' }
    if ($Operation -in @('Bound','Start','Stop','Recovery') -and ($VmId -eq [guid]::Empty -or $Mac -cnotmatch '^[0-9A-F]{12}$')) {
        throw 'The saved Hyper-V VM identity is incomplete.'
    }
    if ([bool]$User -xor [bool]$Password) { throw 'Enter both the host username and password.' }
    if ($User -and $Operation -ne 'Discover') { throw 'Test the host connection before continuing.' }
    $credential = if ($User) { New-DuneHyperVLanCredential -User $User -Password $Password }
    $session = New-DuneNextGenLanSession -HostName $HostName -Credential $credential
    try {
        $options = @{
            operation=$Operation; path=$ConfigurationPath; drive=$Drive; switchName=$SwitchName
            start=$StartAfterImport; vmId=$VmId; mac=$Mac; client=$env:COMPUTERNAME
            hostStart=$HostStart; hostStop=$HostStop
        }
        $importSource = ${function:Import-DuneNextGenLocalGuest}.ToString()
        $result = Invoke-Command -Session $session -ArgumentList $options,$importSource -ErrorAction Stop -ScriptBlock {
            param($options, $importSource)
            if ($env:COMPUTERNAME -eq $options.client) { throw 'This is the PC running DST. Choose This PC to install here.' }
            if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) { throw 'The remote server does not have the Hyper-V PowerShell module.' }
            $names = @('DST-NextGen','DST-NextGen-Lab')
            $switches = @(Get-VMSwitch -SwitchType External -ErrorAction Stop | Sort-Object Name | Select-Object -ExpandProperty Name)
            if ($options.operation -eq 'Import') {
                $import = [scriptblock]::Create($importSource)
                $mutex = [Threading.Mutex]::new($false, 'Global\DstNextGenLanImport')
                $locked = $false
                try {
                    try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
                    if (-not $locked) { throw 'Another NextGen VM import is already running on this server.' }
                    & $import -ConfigurationPath $options.path -LanDrive $options.drive -SwitchName $options.switchName -StartAfterImport $options.start
                } finally {
                    if ($locked) { $mutex.ReleaseMutex() }
                    $mutex.Dispose()
                }
            }
            if ($options.operation -in @('Bound','Start','Stop','Recovery')) {
                $vm = Get-VM -Id $options.vmId -ErrorAction Stop
                if ($vm.Name -notin $names) { throw 'The paired VM is no longer a NextGen VM.' }
            } else {
                $candidates = @(Get-VM -ErrorAction Stop | Where-Object Name -in $names)
                if ($candidates.Count -gt 1) { throw 'The server has multiple NextGen VMs. Keep one eligible VM for this pairing.' }
                $vm = $candidates | Select-Object -First 1
            }
            $result = @{ found=[bool]$vm; addresses=@(); switches=$switches }
            if ($options.operation -in @('Discover','Import')) {
                $result.drives = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop | ForEach-Object {
                    @{drive=$_.DeviceID;freeGB=[math]::Round($_.FreeSpace / 1GB, 1)}
                })
            }
            if (-not $vm) { return $result }
            $adapters = @(Get-VMNetworkAdapter -VM $vm -ErrorAction Stop)
            if ($vm.Generation -ne 2 -or $adapters.Count -ne 1 -or $adapters[0].SwitchName -notin $switches) {
                throw 'Connect the single adapter of the NextGen Generation 2 VM to an external Hyper-V switch.'
            }
            $adapter = $adapters[0]
            if ($options.operation -in @('Bound','Start','Stop','Recovery') -and $adapter.MacAddress -cne $options.mac) {
                throw 'The paired NextGen VM network adapter changed.'
            }
            switch ($options.operation) {
                Start {
                    if ($vm.State -notin @('Off','Saved')) { throw 'The paired VM is no longer stopped.' }
                    Start-VM -VM $vm -ErrorAction Stop | Out-Null
                }
                Stop {
                    if ($vm.State -ne 'Running') { throw 'The paired VM is no longer running.' }
                    Stop-VM -VM $vm -ErrorAction Stop
                }
                Recovery {
                    Set-VM -VM $vm -AutomaticStartAction $options.hostStart -AutomaticStopAction $options.hostStop -ErrorAction Stop
                    $vm = Get-VM -Id $options.vmId -ErrorAction Stop
                }
            }
            $result.id = [string]$vm.Id
            $result.name = [string]$vm.Name
            $result.state = [string]$vm.State
            $result.AutomaticStartAction = [string]$vm.AutomaticStartAction
            $result.AutomaticStopAction = [string]$vm.AutomaticStopAction
            $result.mac = [string]$adapter.MacAddress
            $result.switchName = [string]$adapter.SwitchName
            if ($vm.State -eq 'Running') {
                $result.addresses = @($adapter.IPAddresses)
                $interface = 'vEthernet (' + $adapter.SwitchName + ')'
                $result.addresses += @(Get-NetNeighbor -InterfaceAlias $interface -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                    Where-Object { ($_.LinkLayerAddress -replace '[:-]','') -eq $adapter.MacAddress -and $_.State -in @('Reachable','Stale','Delay','Probe','Permanent') } |
                    Select-Object -ExpandProperty IPAddress)
            }
            return $result
        }
        if ($User) {
            $stored = Save-DuneHyperVLanCredential -HostIp $HostName -User $User -Password $Password -NextGen
            if (-not $stored.ok) { throw $stored.error }
        }
        $result.lanHost = $HostName
        $result.addresses = @($result.addresses | Where-Object { Test-DuneNextGenLanAddress $_ } | Sort-Object -Unique)
        return $result
    } finally {
        Remove-PSSession -Session $session
    }
}
