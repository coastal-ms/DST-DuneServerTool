function Get-DuneNextGenMaintenanceJournalPath {
    param([guid]$VmId)
    $root = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'DuneServer\NextGenMaintenance'
    Join-Path $root "$VmId.json"
}

function Restore-DuneNextGenMaintenanceVm {
    param([guid]$VmId,[string]$Mac)
    $path = Get-DuneNextGenMaintenanceJournalPath -VmId $VmId
    if (-not [IO.File]::Exists($path)) { return }
    $journal = [IO.File]::ReadAllText($path) | ConvertFrom-Json -ErrorAction Stop
    $vm = Get-VM -Id $VmId -ErrorAction Stop
    $adapter = @(Get-VMNetworkAdapter -VM $vm -ErrorAction Stop)
    if ($adapter.Count -ne 1 -or $adapter[0].MacAddress -cne $Mac -or
        $journal.vmId -ne $VmId -or $journal.mac -cne $Mac) {
        throw 'The pending guest update does not match the paired NextGen VM.'
    }
    $disk = @(Get-VMHardDiskDrive -VM $vm -ErrorAction Stop)
    $primary = @($disk | Where-Object {
        $_.ControllerNumber -eq $journal.controller -and $_.ControllerLocation -eq $journal.slot
    })
    $secondary = @($disk | Where-Object { $_ -notin $primary })
    if ($primary.Count -ne 1 -or $primary[0].Path -notin @($journal.disk,$journal.boot) -or $secondary.Count -gt 1 -or
        ($secondary.Count -and ($primary[0].Path -ine $journal.boot -or $secondary[0].Path -ine $journal.disk))) {
        throw 'The paired NextGen disk configuration changed during maintenance.'
    }
    if ($vm.State -ne 'Off') {
        if ($primary[0].Path -ine $journal.boot) {
            throw 'A guest update journal exists while the original NextGen system disk is running.'
        }
        Stop-VM -VM $vm -TurnOff -Confirm:$false -ErrorAction Stop
        $vm = Get-VM -Id $VmId -ErrorAction Stop
        if ($vm.State -ne 'Off') { throw 'Could not stop the NextGen maintenance boot.' }
    }
    if ($secondary.Count) { Remove-VMHardDiskDrive -VMHardDiskDrive $secondary[0] -ErrorAction Stop }
    if ($primary[0].Path -ieq $journal.boot) {
        Set-VMHardDiskDrive -VMHardDiskDrive $primary[0] -Path $journal.disk -ErrorAction Stop
    }
    $dvd = Get-VMDvdDrive -VM $vm -ErrorAction Stop | Where-Object {
        $_.ControllerNumber -eq $journal.dvdController -and $_.ControllerLocation -eq $journal.dvdSlot
    }
    if ($dvd) {
        if ($journal.hadDvd) {
            if ([string]$dvd.Path -ine [string]$journal.dvdPath) {
                Set-VMDvdDrive -VMDvdDrive $dvd -Path $journal.dvdPath -ErrorAction Stop
            }
        } elseif ($dvd.Path -ieq $journal.seed) {
            Remove-VMDvdDrive -VMDvdDrive $dvd -ErrorAction Stop
        }
    }
    $com = Get-VMComPort -VM $vm -Number 1 -ErrorAction Stop
    if ([string]$com.Path -ine [string]$journal.serial) {
        Set-VMComPort -VM $vm -Number 1 -Path ([string]$journal.serial) -ErrorAction Stop
    }
    if ($null -ne $journal.automaticCheckpoints -and $journal.automaticStartAction -and
        ($vm.AutomaticCheckpointsEnabled -ne [bool]$journal.automaticCheckpoints -or
         [string]$vm.AutomaticStartAction -ne $journal.automaticStartAction)) {
        Set-VM -VM $vm -AutomaticCheckpointsEnabled ([bool]$journal.automaticCheckpoints) `
            -AutomaticStartAction $journal.automaticStartAction -ErrorAction Stop
    }
    [IO.File]::Delete($path)
}

function Get-DuneNextGenMaintenanceFunctions {
    $names = @('Get-DuneNextGenMaintenanceJournalPath','Restore-DuneNextGenMaintenanceVm')
    ($names | ForEach-Object { "function $_ {`n$((Get-Command $_ -CommandType Function).Definition)`n}" }) -join "`n"
}
