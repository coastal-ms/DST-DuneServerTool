BeforeAll {
    . "$PSScriptRoot/_TestHelpers.ps1"
    Import-DstLib 'NextGenPreview.ps1'
    Import-DstLib 'NextGenRuntimeUpgrade.ps1'

    function Get-NetIPAddress { [CmdletBinding()] param($InterfaceAlias, $AddressFamily) }
    function Get-NetNeighbor { [CmdletBinding()] param($AddressFamily, $IPAddress, $InterfaceIndex) }
    function Get-VMNetworkAdapter { [CmdletBinding()] param([switch]$All, $VM) }
    function Get-VM { [CmdletBinding()] param($Id) }
    function Start-VM { [CmdletBinding()] param($VM) }
    function Stop-VM { [CmdletBinding()] param($VM) }
    function Invoke-DuneNextGenLanHost { [CmdletBinding()] param($HostName,$VmId,$Mac,$Operation) }
    function Invoke-WithDuneLock { param($Name, $Script, $TimeoutSec) & $Script }
    function Get-DuneLock { param($Name) [Threading.SemaphoreSlim]::new(1, 1) }
    function Suspend-DuneNextGenBackupForShutdown { param($World) }
}

Describe 'A paired NextGen local Hyper-V guest' {
    BeforeEach {
        $script:world = 'sh-0123456789abcdef-abcdef'
        $script:vmId = [guid]'7cfca610-a001-4c8d-95f9-e72cc59f253d'
        $script:profilePath = Join-Path $TestDrive 'profile.json'
        $script:vmState = 'Running'
        $script:actions = [Collections.Generic.List[string]]::new()
        @{
            worldId=$script:world; endpoint='172.27.188.26'; control=$true
            vmId=[string]$script:vmId; vmMac='00155D003224'
        } | ConvertTo-Json | Set-Content -LiteralPath $script:profilePath

        Mock Get-DuneNextGenProfilePath { $script:profilePath }
        Mock Get-NetIPAddress { [pscustomobject]@{IPAddress='172.27.176.1';PrefixLength=20;InterfaceIndex=22} }
        Mock Get-NetNeighbor { [pscustomobject]@{LinkLayerAddress='00-15-5D-00-32-24';State='Reachable'} }
        Mock Get-VM { [pscustomobject]@{Id=$script:vmId;State=$script:vmState} }
        Mock Get-VMNetworkAdapter { [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D003224';SwitchName='Default Switch'} }
        Mock Invoke-DuneNextGenRequest { $script:actions.Add($Action) }
        Mock Start-VM { $script:vmState='Running'; $script:actions.Add('power-on') }
        Mock Update-DuneNextGenPairedGuestRuntime { $script:actions.Add('runtime-update') }
        Mock Repair-DuneNextGenInterruptedMaintenance { $false }
        Mock Stop-VM { $script:vmState='Off'; $script:actions.Add('power-off') }
        Mock Suspend-DuneNextGenBackupForShutdown { $script:actions.Add('suspend-backups') }
        Mock Wait-DuneNextGenGuest { $script:actions.Add('guest-ready') }
    }

    It 'binds only a unique locally observed adapter' {
        (Find-DuneNextGenLocalVm -Endpoint '172.27.188.26').id | Should -Be ([string]$script:vmId)
        Mock Get-VMNetworkAdapter {
            [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D003224';SwitchName='Default Switch'}
            [pscustomobject]@{VMId=[guid]::NewGuid();MacAddress='00155D003224';SwitchName='Default Switch'}
        }
        Find-DuneNextGenLocalVm -Endpoint '172.27.188.26' | Should -BeNullOrEmpty
    }

    It 'allows a DHCP address ending in .219 on the verified VM subnet and rejects a public address' {
        Test-DuneNextGenLocalSubnet -Endpoint '172.19.212.219' -LocalAddresses @(@{IPAddress='172.19.208.1';PrefixLength=20}) | Should -BeTrue
        Test-DuneNextGenLocalSubnet -Endpoint '198.51.100.219' -LocalAddresses @(@{IPAddress='192.168.23.1';PrefixLength=24}) | Should -BeFalse
    }

    It 'accepts a permanent Default Switch neighbor only with the same Hyper-V guest address' {
        Mock Get-NetNeighbor { [pscustomobject]@{LinkLayerAddress='00-15-5D-00-32-24';State='Permanent'} }
        Mock Get-VMNetworkAdapter {
            [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D003224';SwitchName='Default Switch';IPAddresses=@('172.27.188.26')}
        }
        (Find-DuneNextGenLocalVm -Endpoint '172.27.188.26').id | Should -Be ([string]$script:vmId)
        Find-DuneNextGenLocalVm -Endpoint '172.27.188.27' | Should -BeNullOrEmpty
    }

    It 'allows the actual Default Switch subnet and binds only through its interface' {
        Mock Get-NetIPAddress { [pscustomobject]@{IPAddress='192.168.77.1';PrefixLength=24;InterfaceIndex=51} }
        (Find-DuneNextGenLocalVm -Endpoint '192.168.77.22').id | Should -Be ([string]$script:vmId)
        Find-DuneNextGenLocalVm -Endpoint '192.168.78.22' | Should -BeNullOrEmpty
        Should -Invoke Get-NetNeighbor -Times 1 -Exactly -ParameterFilter { $InterfaceIndex -eq 51 }
    }

    It 'discovers and binds the NextGen VM on its external switch while excluding DST Official' {
        Mock Get-NetIPAddress {
            [pscustomobject]@{IPAddress='192.168.23.23';PrefixLength=24;InterfaceIndex=51}
        } -ParameterFilter { $InterfaceAlias -eq 'vEthernet (Orbi Switch)' }
        Mock Get-VMNetworkAdapter {
            [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D003224';SwitchName='Orbi Switch';
                IPAddresses=@('192.168.23.50','198.51.100.219')}
        }
        Mock Get-NetNeighbor { [pscustomobject]@{IPAddress='192.168.23.50';LinkLayerAddress='00-15-5D-00-32-24';State='Reachable'} }
        $adapters = @(Get-VMNetworkAdapter -VM (Get-VM -Id $script:vmId))
        @(Get-DuneNextGenGuestAddresses -Adapters $adapters) | Should -Be @('192.168.23.50')
        (Find-DuneNextGenLocalVm -Endpoint '192.168.23.50' -SwitchName 'Orbi Switch').switchName | Should -Be 'Orbi Switch'
        Find-DuneNextGenLocalVm -Endpoint '198.51.100.219' -SwitchName 'Orbi Switch' | Should -BeNullOrEmpty
    }

    It 'rejects a public address and another selected world before reading a VM' {
        Find-DuneNextGenLocalVm -Endpoint '198.51.100.219' | Should -BeNullOrEmpty
        Get-DuneNextGenBoundVm -World 'sh-1111111111111111-ghijkl' | Should -BeNullOrEmpty
        Should -Invoke Get-NetNeighbor -Times 0 -Exactly
        Should -Invoke Get-VM -Times 0 -Exactly
    }

    It 'refuses to mutate a guest if the originally bound adapter changed' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D009999'} }
        { Invoke-DuneNextGenVmCommand -World $script:world -Command 'shutdown' } | Should -Throw '*verified Hyper-V VM binding*'
        Should -Invoke Stop-VM -Times 0 -Exactly
        Should -Invoke Invoke-DuneNextGenRequest -Times 0 -Exactly
    }

    It 'reports that Stop All could not confirm power-off if Hyper-V still shows Running' {
        Mock Stop-VM {}
        { Invoke-DuneNextGenVmCommand -World $script:world -Command 'shutdown' } | Should -Throw '*still reports the paired VM as Running*'
        Should -Invoke Stop-VM -Times 1 -Exactly
    }

    It 'reports a battlegroup stop failure before issuing a VM shutdown' {
        Mock Invoke-DuneNextGenRequest { throw 'Maps did not stop cleanly.' }
        { Invoke-DuneNextGenVmCommand -World $script:world -Command 'shutdown' } | Should -Throw '*Battlegroup shutdown failed before VM power-off: Maps did not stop cleanly*'
        Should -Invoke Stop-VM -Times 0 -Exactly
    }

    It 'recovers an older paired profile with confirmed SSH identity and gracefully shuts down that VM' {
        @{worldId=$script:world; endpoint='172.27.188.26'; control=$true; knownHostsFile='nextgen-known_hosts'} |
            ConvertTo-Json | Set-Content -LiteralPath $script:profilePath
        Mock Get-DuneNextGenPreviewStatus { @{configured=$true; worldId=$script:world; endpoint='172.27.188.26'} }

        (Get-DuneNextGenBoundVm -World $script:world -VerifyUnbound).Id | Should -Be $script:vmId
        $profile = Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json
        $profile.vmId | Should -Be ([string]$script:vmId)
        $profile.vmMac | Should -Be '00155D003224'
        $profile.knownHostsFile | Should -Be 'nextgen-known_hosts'
        (Invoke-DuneNextGenVmCommand -World $script:world -Command 'shutdown').ok | Should -BeTrue
        ($script:actions -join ',') | Should -Be 'stop,suspend-backups,power-off'
        Should -Invoke Get-DuneNextGenPreviewStatus -Times 1 -Exactly
    }

    It 'keeps the previous profile when the SSH identity cannot be verified' {
        @{worldId=$script:world; endpoint='172.27.188.26'; control=$true} |
            ConvertTo-Json | Set-Content -LiteralPath $script:profilePath
        Mock Get-DuneNextGenPreviewStatus { throw 'The pinned SSH target could not be verified.' }
        Get-DuneNextGenBoundVm -World $script:world -VerifyUnbound | Should -BeNullOrEmpty
        (Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json).vmId | Should -BeNullOrEmpty
        Should -Invoke Get-NetNeighbor -Times 0 -Exactly
        Should -Invoke Stop-VM -Times 0 -Exactly
    }

    Context 'Reconnecting a saved VM after an address change' {
        BeforeEach {
            $script:oldEndpoint = '172.27.188.26'
            $script:newEndpoint = '172.30.80.22'
            $script:pin = 'ssh-ed25519 ' + ('A' * 68)
            $script:known = Join-Path $TestDrive 'nextgen-known_hosts'
            Set-Content -LiteralPath $script:known -Value "$script:oldEndpoint $script:pin"
            @{
                worldId=$script:world; endpoint=$script:oldEndpoint; control=$true; name='Lab'
                vmId=[string]$script:vmId; vmMac='00155D003224'; knownHostsFile='nextgen-known_hosts'
            } | ConvertTo-Json | Set-Content -LiteralPath $script:profilePath
            Mock Get-NetIPAddress { [pscustomobject]@{IPAddress='172.30.80.1';PrefixLength=20;InterfaceIndex=22} }
            Mock Get-DuneNextGenGuestAddresses { $script:newEndpoint }
        }

        It 'shows a saved world even when the VM has no IPv4 address' {
            Mock Get-DuneNextGenPreviewStatus { throw 'Unavailable' }
            Mock Get-DuneNextGenGuestAddresses { }
            $connection = Get-DuneNextGenConnection -Reconnect
            $connection.configured | Should -BeTrue
            $connection.reachable | Should -BeFalse
            $connection.worldId | Should -Be $script:world
            $connection.issue | Should -Match 'IPv4'
            (Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json).endpoint | Should -Be $script:oldEndpoint
        }

        It 'reuses the pinned SSH key for the verified world at its new address' {
            Mock Get-DuneNextGenPreviewStatus {
                if ($ProfilePath -eq $script:profilePath) { throw 'Unavailable' }
                $profile = Get-Content -LiteralPath $ProfilePath -Raw | ConvertFrom-Json
                $knownHost = Get-Content -LiteralPath (Join-Path $TestDrive $profile.knownHostsFile)
                $knownHost | Should -Be "$script:newEndpoint $script:pin"
                $ExpectedWorld | Should -Be $script:world
                return @{configured=$true;worldId=$ExpectedWorld;endpoint=$profile.endpoint}
            }
            $connection = Get-DuneNextGenConnection -Reconnect
            $connection.reachable | Should -BeTrue
            $connection.endpoint | Should -Be $script:newEndpoint
            $profile = Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json
            $profile.endpoint | Should -Be $script:newEndpoint
            $profile.vmMac | Should -Be '00155D003224'
        }

        It 'saves the correct switch and preserves the Windows identity when a paired VM moves' {
            Mock Get-VMNetworkAdapter { [pscustomobject]@{VMId=$script:vmId;MacAddress='00155D003224';SwitchName='Orbi Switch'} }
            $profile = Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json
            $profile | Add-Member -NotePropertyName sshKeyPath -NotePropertyValue (Join-Path $TestDrive 'id_ed25519')
            $profile | ConvertTo-Json | Set-Content -LiteralPath $script:profilePath
            Mock Get-DuneNextGenPreviewStatus {
                if ($ProfilePath -eq $script:profilePath) { throw 'Unavailable' }
                $candidate = Get-Content -LiteralPath $ProfilePath -Raw | ConvertFrom-Json
                @{configured=$true;worldId=$ExpectedWorld;endpoint=$candidate.endpoint;name='Moved world'
                  playerAccess=@{publicAddress='';mapUdpPorts='7777-7810'}}
            }
            $connection = Get-DuneNextGenConnection -Reconnect
            $connection.reachable | Should -BeTrue
            $connection.playerAccess.mapUdpPorts | Should -Be '7777-7810'
            $connection.playerAccess.publicAddress | Should -Be ''
            $connection.name | Should -Be 'Moved world'
            $connection.switchName | Should -Be 'Orbi Switch'
            $connection.hostKey | Should -Be $script:pin
            $saved = Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json
            $saved.switchName | Should -Be 'Orbi Switch'
            $saved.sshKeyPath | Should -Be $profile.sshKeyPath
        }

        It 'does not save a replacement address with a mismatched SSH identity' {
            $priorPins = @(Get-ChildItem -LiteralPath $TestDrive -Filter 'nextgen-known_hosts-*').Count
            Mock Get-DuneNextGenPreviewStatus { throw 'Host key mismatch' }
            $connection = Get-DuneNextGenConnection -Reconnect
            $connection.reachable | Should -BeFalse
            (Get-Content -LiteralPath $script:profilePath -Raw | ConvertFrom-Json).endpoint | Should -Be $script:oldEndpoint
            @(Get-ChildItem -LiteralPath $TestDrive -Filter 'nextgen-known_hosts-*') | Should -HaveCount $priorPins
        }
    }

    It 'stops the game before reboot and waits for the guest before startup' {
        $result = Invoke-DuneNextGenVmCommand -World $script:world -Command 'reboot'
        $result.ok | Should -BeTrue
        ($script:actions -join ',') | Should -Be 'stop,suspend-backups,power-off,power-on,guest-ready,start'
        Should -Invoke Get-VM -ParameterFilter { $Id -eq $script:vmId }
    }

    It 'synchronizes the map helper on both VM update entry points without restarting the battlegroup' -ForEach @(
        @{ automatic = $false }
        @{ automatic = $true }
    ) {
        Mock Update-DuneNextGenPairedGuestRuntime { $script:actions.Add('runtime-update'); @{ok=$true;changed=3} }
        function Sync-DuneNextGenAtlas { param($World) throw 'Unexpected atlas sync' }
        Mock Sync-DuneNextGenAtlas { $script:actions.Add('atlas-sync') }
        $result = Invoke-DuneNextGenVmCommand -World $script:world -Command 'update-runtime' -Automatic:$automatic
        $result.changed | Should -Be 3
        Should -Invoke Sync-DuneNextGenAtlas -Times 1 -Exactly -ParameterFilter { $World -eq $script:world }
        ($script:actions -join ',') | Should -Be 'runtime-update,atlas-sync'
        Should -Invoke Start-VM -Times 0 -Exactly
        Should -Invoke Stop-VM -Times 0 -Exactly
    }

    It 'retains the package-unavailable status only for the verified map helper' {
        $report = @{backend='podman';worldId=$script:world;enabled=$true;phase='error';reasonCode='package-unavailable'
            error='Repair the VM-hosted Live Map to install its current bundle.'}
        { Assert-DuneNextGenGuestReport -World $script:world -Action 'atlas-status' -Report $report } | Should -Not -Throw
        { Assert-DuneNextGenGuestReport -World 'sh-0123456789abcdef-otherw' -Action 'atlas-status' -Report $report } | Should -Throw '*does not match*'
        { Assert-DuneNextGenGuestReport -World $script:world -Action 'atlas-install' -Report $report } | Should -Throw '*Repair the VM-hosted Live Map*'
    }

    It 'leaves the VM and battlegroup alone if the SSH update fails' {
        Mock Update-DuneNextGenPairedGuestRuntime { throw 'Update did not verify.' }
        { Invoke-DuneNextGenVmCommand -World $script:world -Command 'update-runtime' } | Should -Throw '*Update did not verify*'
        Should -Invoke Start-VM -Times 0 -Exactly
        Should -Invoke Stop-VM -Times 0 -Exactly
        $script:actions.Count | Should -Be 0
    }

    It 'leaves a running VM alone when the paired battlegroup cannot stop' {
        Mock Invoke-DuneNextGenRequest { throw 'Target unavailable.' }
        { Invoke-DuneNextGenVmCommand -World $script:world -Command 'shutdown' } | Should -Throw '*Target unavailable*'
        Should -Invoke Stop-VM -Times 0 -Exactly
    }
}

Describe 'Windows Commands dispatch for NextGen' {
    BeforeAll {
        $server = Join-Path (Get-DstRepoRoot) 'app/server'
        . (Join-Path $server 'HttpServer.ps1')
        Import-DstLib 'Commands.ps1'
        Import-DstLib 'PlayerGuard.ps1'
        . (Join-Path $server 'routes/Commands.ps1')
        . (Join-Path $server 'routes/Status.ps1')
        . (Join-Path $server 'lib/MapSpinUp.ps1')
        . (Join-Path $server 'routes/MapSpinUp.ps1')
        $script:keepWarmRoute = ($script:DuneRoutes | Where-Object {
            $_.Method -eq 'POST' -and $_.Path -eq '/api/map-spinup/{map}'
        }).Handler
        $script:mapSpinUpRead = ($script:DuneRoutes | Where-Object {
            $_.Method -eq 'GET' -and $_.Path -eq '/api/map-spinup'
        }).Handler
        function Get-DuneBodyValue($Body, $Name) { $Body[$Name] }
        $script:renameRoute = ($script:DuneRoutes | Where-Object Path -eq '/api/server/name').Handler
        $script:dispatch = ($script:DuneRoutes | Where-Object Path -eq '/api/commands/run/{name}').Handler
        $script:catalogue = ($script:DuneRoutes | Where-Object Path -eq '/api/commands').Handler
        $script:response = [Runtime.Serialization.FormatterServices]::GetUninitializedObject([System.Net.HttpListenerResponse])
    }

    BeforeEach {
        Mock Get-DuneSelectedNextGenWorld { 'sh-0123456789abcdef-abcdef' }
        Mock Write-DuneJson { }
        Mock Write-DuneError { throw $Message }
    }

    It 'allows a Keep Warm request for an extra Deep Desert partition and dispatches the selected instance' {
        Test-DuneNextGenRoute -Path '/api/map-spinup/DeepDesert_1-37' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/map-spinup/DeepDesert_1-037' -Method POST | Should -BeFalse
        Test-DuneNextGenRoute -Path '/api/map-spinup/DeepDesert_1-37/party-sharing' -Method POST | Should -BeFalse
        Mock Get-DuneNextGenMapDefinition { }
        Mock Get-DuneNextGenPreviewStatus {
            @{maps=@(@{map='DeepDesert_1';partition=8},@{map='DeepDesert_1';partition=37})}
        }
        Mock Invoke-DuneNextGenRequest { @{ok=$true} }
        & $script:keepWarmRoute @{} $script:response @{map='DeepDesert_1-37'} @{enabled=$true}
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter {
            $ExpectedWorld -eq 'sh-0123456789abcdef-abcdef' -and $Action -eq 'map-warm' -and
            $Partition -eq 37 -and $Payload.enabled -eq $true
        }
    }

    It 'rejects a Deep Desert partition that belongs to another map' {
        Mock Get-DuneNextGenMapDefinition { }
        Mock Get-DuneNextGenPreviewStatus {
            @{maps=@(@{map='DeepDesert_1';partition=8},@{map='Survival_1';partition=37})}
        }
        Mock Invoke-DuneNextGenRequest { throw 'Unexpected guest mutation' }
        { & $script:keepWarmRoute @{} $script:response @{map='DeepDesert_1-37'} @{enabled=$true} } |
            Should -Throw '*Unknown NextGen map.*'
        Should -Invoke Invoke-DuneNextGenRequest -Times 0 -Exactly
    }

    It 'displays custom Deep Desert names while retaining partition-specific Keep Warm keys' {
        Mock Get-DuneNextGenDashboardStatus {
            @{maps=@(@{map='DeepDesert_1';partition=8;displayName='North'},@{map='DeepDesert_1';partition=37;displayName='South'})}
        }
        & $script:mapSpinUpRead @{} $script:response @{} @{}
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter {
            $Body.maps[0].map -eq 'DeepDesert_1-8' -and $Body.maps[0].label -eq 'North - partition 8' -and
            $Body.maps[1].map -eq 'DeepDesert_1-37' -and $Body.maps[1].label -eq 'South - partition 37'
        }
    }

    It 'forwards the stopped-only rename guard to the selected guest' {
        Mock Invoke-DuneNextGenRequest { @{ok=$true} }
        & $script:renameRoute @{} $script:response @{} @{name='Test';stoppedOnly=$true}
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter {
            $Action -eq 'server-rename' -and $Payload.name -eq 'Test' -and $Payload.stoppedOnly
        }
    }

    It 'does not retry without the guard on an older guest' {
        Mock Invoke-DuneNextGenRequest { throw 'Enter a server name.' }
        { & $script:renameRoute @{} $script:response @{} @{name='Test';stoppedOnly=$true} } | Should -Throw '*Update VM Management Software*'
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly
    }

    It 'allows the local pairing and reconnect routes when NextGen is selected' {
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/connection' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/reconnect' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/pairing-key' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/player-access' -Method PUT | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/public-address' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/public-address' -Method PUT | Should -BeFalse
        Test-DuneNextGenRoute -Path '/api/public-ip/local-route' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/local-route' -Method PUT | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/local-route' -Method POST | Should -BeFalse
    }

    It 'returns the command catalogue without contacting the guest or Hyper-V host' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Get-DuneCommandLayout { @{sections=@(@(),@(),@());sectionNames=@('VM','Battlegroup','Tools')} }
        Mock Get-DuneNextGenStatusSnapshot { throw 'Catalogue must not wait for guest status.' }
        Mock Get-DuneNextGenBoundVm { throw 'Catalogue must not contact Hyper-V.' }
        Mock Write-DuneJson { $script:catalogueResult = $Body }

        $request = [pscustomobject]@{QueryString=@{catalogue='1'}}
        & $script:catalogue $request $script:response @{} $null

        ($script:catalogueResult.commands | Where-Object name -eq 'restart').reason | Should -Be 'Checking command availability.'
        @($script:catalogueResult.commands | Where-Object available).Count | Should -Be 0
        Should -Invoke Get-DuneNextGenStatusSnapshot -Times 0 -Exactly
        Should -Invoke Get-DuneNextGenBoundVm -Times 0 -Exactly
    }

    It 'uses a responding guest and saved binding for availability without a second host call' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Get-DuneCommandLayout { @{sections=@(@(),@(),@());sectionNames=@('VM','Battlegroup','Tools')} }
        Mock Test-DuneNextGenSavedVmBinding { $true }
        Mock Get-DuneNextGenStatusSnapshot {
            @{vm=@{exists=$true;running=$true;state='Running';backend='nextgen'}
              bg=@{available=$true;state='running'}}
        }
        Mock Get-DuneNextGenBoundVm { throw 'The host binding is checked when the command runs.' }
        Mock Write-DuneJson { $script:catalogueResult = $Body }

        & $script:catalogue $null $script:response @{} $null

        ($script:catalogueResult.commands | Where-Object name -eq 'restart').available | Should -BeTrue
        ($script:catalogueResult.commands | Where-Object name -eq 'shell-vm').available | Should -BeTrue
        Should -Invoke Get-DuneNextGenBoundVm -Times 0 -Exactly
        Should -Invoke Get-DuneNextGenStatusSnapshot -Times 1 -Exactly -ParameterFilter { $SkipPortProbe }
    }

    It 'offers startup once Hyper-V confirms a paired VM is off even if the guest status is unavailable' {
        Mock Get-DuneNextGenStatusSnapshot {
            @{vm=@{exists=$false;running=$false;state='Unavailable'}
              bg=@{available=$false;state='unknown';reason='Guest does not answer.'}}
        }
        Mock Get-DuneNextGenBoundVm { @{State='Off'} }
        Mock Get-DuneCommandLayout { @{sections=@(@(),@(),@());sectionNames=@('VM','Battlegroup','Tools')} }
        Mock Write-DuneJson { $script:catalogueResult = $Body }

        & $script:catalogue $null $script:response @{} $null

        ($script:catalogueResult.commands | Where-Object name -eq 'start-vm').available | Should -BeTrue
        ($script:catalogueResult.commands | Where-Object name -eq 'startup').available | Should -BeTrue
        ($script:catalogueResult.commands | Where-Object name -eq 'start').available | Should -BeFalse
        ($script:catalogueResult.commands | Where-Object name -eq 'update').label | Should -Be 'Update Funcom Server'
        ($script:catalogueResult.commands | Where-Object name -eq 'update-runtime').label | Should -Be 'Update VM Management Software'
        $script:catalogueResult.state.vm.state | Should -Be 'Off'

        Mock Get-DuneNextGenBoundVm { $null }
        & $script:catalogue $null $script:response @{} $null
        ($script:catalogueResult.commands | Where-Object name -eq 'startup').available | Should -BeFalse
    }

    It 'passes the battlegroup command through the per-world lock unchanged' {
        Mock Get-DuneNextGenPreviewStatus { @{gatewayRunning=$false;worldRunning=$false} }
        & $script:dispatch $null $script:response @{name='stop'} $null
        Should -Invoke Get-DuneNextGenPreviewStatus -Times 1 -Exactly -ParameterFilter {
            $ExpectedWorld -ceq 'sh-0123456789abcdef-abcdef' -and $Action -ceq 'stop'
        }
    }

    It 'keeps Windows dependencies, updates, and NextGen connectivity controls available' {
        Test-DuneNextGenRoute -Path '/api/system/dependencies' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/system/dependencies/install' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/system/dependencies/install-status' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/update/prereleases' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/update/install' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/resolve' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/datacenter-id' -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/datacenter-id' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/setup/nextgen/windows-prerequisites' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/commands/run/operator-logs-export' -Method POST | Should -BeTrue
        Test-DuneNextGenRoute -Path '/api/public-ip/apply' -Method POST | Should -BeFalse
    }

    It 'returns the native File Browser action for the local operator' {
        Mock Test-DuneLocalOnlyRequest { $true }
        & $script:dispatch $null $script:response @{name='open-file-browser'} $null
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter { $Body.nextGenTool -ceq 'fileBrowser' }
    }

    It 'keeps the dedicated transfer rules editor available' {
        Mock Test-DuneLocalOnlyRequest { $true }
        & $script:dispatch $null $script:response @{name='edit-transfer-rules'} $null
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter { $Body.nextGenDirectorSettings -eq $true -and -not $Body.nextGenTool }
    }

    It 'opens the guided battlegroup menu directly in the terminal' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Test-DuneLaunchToken { $true }
        Mock Invoke-DuneNextGenRequest { @{context=@{serverSets=@(@{map='Survival_1'})}} }
        Mock Open-DuneNextGenOperatorSsh {}

        & $script:dispatch $null $script:response @{name='edit'} $null

        Should -Invoke Open-DuneNextGenOperatorSsh -Times 1 -Exactly -ParameterFilter {
            $World -ceq 'sh-0123456789abcdef-abcdef' -and $User -ceq 'dstoperator' -and $BattlegroupEditor -and -not $DirectorEditor
        }
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter {
            $Body.mode -ceq 'Console' -and -not $Body.nextGenEditor -and -not $Body.nextGenDirectorSettings
        }
    }

    It 'opens Director YAML directly in vi using the paired operator identity' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Test-DuneLaunchToken { $true }
        Mock Invoke-DuneNextGenRequest { @{context=@{serverSets=@(@{map='Survival_1'})}} }
        Mock Open-DuneNextGenOperatorSsh {}

        & $script:dispatch $null $script:response @{name='edit-advanced'} $null

        Should -Invoke Open-DuneNextGenOperatorSsh -Times 1 -Exactly -ParameterFilter {
            $World -ceq 'sh-0123456789abcdef-abcdef' -and $User -ceq 'dstoperator' -and $DirectorEditor
        }
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter {
            $Body.mode -ceq 'Console' -and -not $Body.nextGenEditor -and -not $Body.nextGenDirectorSettings
        }
    }

    It 'reports the pending guest update before attempting to open vi on an older guest' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Test-DuneLaunchToken { $true }
        Mock Invoke-DuneNextGenRequest { @{values=@{}} }
        Mock Open-DuneNextGenOperatorSsh {}

        { & $script:dispatch $null $script:response @{name='edit-advanced'} $null } | Should -Throw '*Update VM Management Software*'
        Should -Invoke Open-DuneNextGenOperatorSsh -Times 0 -Exactly
    }

    It 'requires a desktop token before opening the paired guest SSH tool' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Test-DuneLaunchToken { $false }
        { & $script:dispatch $null $script:response @{name='ssh'} $null } | Should -Throw '*paired DST desktop*'
        Mock Test-DuneLaunchToken { $true }
        & $script:dispatch $null $script:response @{name='ssh'} $null
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter { $Body.nextGenEditor -ceq 'ssh' }
    }

    It 'rejects launching a VM console through the remote portal' {
        Mock Test-DuneLocalOnlyRequest { $false }
        { & $script:dispatch $null $script:response @{name='shell-vm'} $null } | Should -Throw '*Windows host*'
    }

    It 'changes only the experimental swap preference for the selected world' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Invoke-DuneNextGenRequest {
            if ($Action -eq 'map-memory-save') { return @{policy=@{shared=$true;swap=$false}} }
            @{policy=@{shared=$true;swap=$true}}
        }
        & $script:dispatch $null $script:response @{name='disable-experimental-swap'} $null
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter {
            $Action -ceq 'map-memory-save' -and $Payload.policy.shared -eq $true -and $Payload.policy.swap -eq $false
        }
    }

    It 'passes a VM command through the same per-world lock unchanged' {
        Mock Invoke-DuneNextGenVmCommand { @{ok=$true;name='startup'} }
        & $script:dispatch $null $script:response @{name='startup'} $null
        Should -Invoke Invoke-DuneNextGenVmCommand -Times 1 -Exactly -ParameterFilter {
            $World -ceq 'sh-0123456789abcdef-abcdef' -and $Command -ceq 'startup'
        }
    }

    It 'runs the guest update from the local Commands route without a Kubernetes player query' {
        Mock Test-DuneLocalOnlyRequest { $true }
        Mock Get-DuneNextGenBoundVm { @{State='Running'} }
        Mock Test-DuneDisruptiveActionGuard { throw 'Kubernetes player verification is not available.' }
        Mock Invoke-DuneNextGenVmCommand { @{ok=$true;name='update-runtime'} }

        & $script:dispatch $null $script:response @{name='update-runtime'} $null

        Should -Invoke Test-DuneDisruptiveActionGuard -Times 0 -Exactly
        Should -Invoke Invoke-DuneNextGenVmCommand -Times 1 -Exactly -ParameterFilter {
            $World -ceq 'sh-0123456789abcdef-abcdef' -and $Command -ceq 'update-runtime'
        }
        Should -Invoke Write-DuneJson -Times 1 -Exactly -ParameterFilter { $Body.ok -eq $true }
    }
}

Describe 'NextGen server update status' {
    It 'passes guest update progress through the Windows status snapshot' {
        Mock Get-DuneNextGenGatewayPort { @{} }
        Mock Invoke-DuneNextGenRequest {
            [pscustomobject]@{
                configured=$true; endpoint='172.27.188.26'; name='NextGen lab'
                updateProgress=@{
                    phase='downloading'; running=$true
                    steps=@(@{phase='downloading'; time='2026-12-11T04:44:25Z'})
                    steam=@{action='downloading'; percent=42.5}
                }
            }
        }

        $snapshot = Get-DuneNextGenStatusSnapshot -World 'sh-0123456789abcdef-abcdef'
        $snapshot.nextGenUpdate.phase | Should -Be 'downloading'
        $snapshot.nextGenUpdate.steps[0].phase | Should -Be 'downloading'
        $snapshot.nextGenUpdate.steam.percent | Should -Be 42.5
    }
}

Describe 'The NextGen battlegroup startup banner' {
    BeforeAll {
        . "$PSScriptRoot/_TestHelpers.ps1"
        Import-DstLib 'NextGenPreview.ps1'
    }

    BeforeEach {
        Mock Get-DuneNextGenGatewayPort { @{} }
        Mock Get-DuneNextGenMapDefinition { @{label=$Name} }
        Mock Get-DuneNextGenPreviewStatus {
            @{
                worldRunning=$true; gatewayRunning=$true
                warmQueuePhase=$script:warmPhase; warmQueuePartitions=@(8)
                maps=@(
                    @{map='Survival_1';partition=1;state='running';displayName='Hagga West';gameReady=$true;ageSeconds=1}
                    @{map='Overmap';partition=2;state='running';gameReady=$true;ageSeconds=1}
                    @{map='DeepDesert_1';partition=8;state='running';displayName='Deep Desert PvP';gameReady=$null;keepWarm=$true;ageSeconds=1}
                    @{map='PolarCap_1';partition=38;state='running';gameReady=$null;demandPhase='Starting';ageSeconds=1}
                )
            }
        }
    }

    It 'shows the startup Keep Warm map and leaves demand outside the banner' {
        $script:warmPhase = 'waiting'
        $snapshot = Get-DuneNextGenStatusSnapshot -World 'sh-0123456789abcdef-abcdef'
        $snapshot.bg.nextGenStartup.maps.partition | Should -Be @(1,2,8)
        ($snapshot.bg.nextGenStartup.maps | Where-Object partition -eq 8).phase | Should -Be 'Starting'
        ($snapshot.bg.gameServers | Where-Object map -eq 'PolarCap_1').phase | Should -Be 'Starting'
        ($snapshot.bg.gameServers | Where-Object overviewPartition -eq 1).sietchName | Should -Be 'Hagga West'
        ($snapshot.bg.gameServers | Where-Object overviewPartition -eq 8).sietchName | Should -Be 'Deep Desert PvP'
    }

    It 'shows only ready primary maps once the startup queue is finished' {
        $script:warmPhase = 'ready'
        $snapshot = Get-DuneNextGenStatusSnapshot -World 'sh-0123456789abcdef-abcdef'
        $snapshot.bg.nextGenStartup.maps.partition | Should -Be @(1,2)
        $snapshot.bg.nextGenStartup.maps.phase | Should -Be @('Ready','Ready')
    }
}
