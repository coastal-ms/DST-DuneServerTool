BeforeAll {
    . "$PSScriptRoot/_TestHelpers.ps1"
    Import-DstLib 'NextGenPreview.ps1'
    Import-DstLib 'NextGenLan.ps1'
    function Get-DuneHyperVLanCredential { param($HostIp, [switch]$NextGen) }
    function New-DuneHyperVLanCredential { param($User, $Password) }
    function Save-DuneHyperVLanCredential { param($HostIp, $User, $Password, [switch]$NextGen) }
    function Get-VM { [CmdletBinding()] param($Id) }
    function Get-VMSwitch { [CmdletBinding()] param($SwitchType) }
    function Get-VMNetworkAdapter { [CmdletBinding()] param($VM) }
    function Start-VM { [CmdletBinding()] param($VM) }
    function Stop-VM { [CmdletBinding()] param($VM) }
    function New-PSSession { [CmdletBinding()] param($ComputerName, $Credential) }
    function Remove-PSSession { param($Session) }
    function Invoke-Command { [CmdletBinding()] param($Session, $ArgumentList, $ScriptBlock) }
}

Describe 'NextGen on a separate Hyper-V host' {
    BeforeEach {
        $script:vmId = [guid]'7cfca610-a001-4c8d-95f9-e72cc59f253d'
        $script:vm = [pscustomobject]@{Name='DST-NextGen';Id=$script:vmId;Generation=2;State='Running'}
        $script:credential = [pscredential]::new('TEST\operator',(ConvertTo-SecureString 'fixture' -AsPlainText -Force))
        Mock Get-DuneHyperVLanCredential { @{ok=$true;matchesHost=$true;credential=$script:credential} }
        Mock New-PSSession { 'remote-session' }
        Mock Remove-PSSession {}
        Mock Invoke-Command {
            $original = $env:COMPUTERNAME
            try {
                $env:COMPUTERNAME = 'DST-FIXTURE-REMOTE'
                & $ScriptBlock @ArgumentList
            } finally { $env:COMPUTERNAME = $original }
        }
        Mock Get-VM { $script:vm }
        Mock Get-VMSwitch { [pscustomobject]@{Name='LAN External'} }
        Mock Get-CimInstance { [pscustomobject]@{DeviceID='D:';FreeSpace=200GB} }
        Mock Get-VMNetworkAdapter {
            [pscustomobject]@{SwitchName='LAN External';MacAddress='00155D003224';IPAddresses=@('192.168.42.24','8.8.8.8','198.51.100.219')}
        }
        Mock Get-NetNeighbor {}
    }

    It 'discovers the target, destination drive, and private guest address through the selected host' {
        $result = Invoke-DuneNextGenLanHost -HostName 'lab-hyperv' -Operation Discover
        $result.id | Should -Be $script:vmId.ToString()
        $result.drives[0].drive | Should -Be 'D:'
        $result.switches | Should -Be 'LAN External'
        $result.addresses | Should -Be '192.168.42.24'
        Should -Invoke New-PSSession -Exactly -Times 1 -ParameterFilter { $ComputerName -eq 'lab-hyperv' }
    }

    It 'imports on the remote host with the selected drive and switch' {
        # Pass an inert import body into the remote script for this transport fixture.
        function Import-DuneNextGenLocalGuest {
            param($ConfigurationPath, $LanDrive, $SwitchName, $StartAfterImport)
            if ($LanDrive -ne 'D:' -or $SwitchName -ne 'LAN External' -or $ConfigurationPath -ne 'D:/exports/test.vmcx' -or -not $StartAfterImport) {
                throw 'The import arguments did not survive remoting.'
            }
        }
        $result = Invoke-DuneNextGenLanHost -HostName 'lab-hyperv' -Operation Import -ConfigurationPath 'D:/exports/test.vmcx' -Drive 'D:' -SwitchName 'LAN External' -StartAfterImport $true
        $result.found | Should -BeTrue
        Should -Invoke Remove-PSSession -Exactly -Times 1
    }

    It 'checks the saved adapter before changing VM power' {
        Mock Stop-VM {}
        { Invoke-DuneNextGenLanHost -HostName 'lab-hyperv' -Operation Stop -VmId $script:vmId -Mac '00155D003225' } | Should -Throw '*adapter changed*'
        Should -Invoke Stop-VM -Exactly -Times 0
        $null = Invoke-DuneNextGenLanHost -HostName 'lab-hyperv' -Operation Stop -VmId $script:vmId -Mac '00155D003224'
        Should -Invoke Stop-VM -Exactly -Times 1
    }
}
