BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'PublicIp.ps1'
    function Invoke-WithDuneLock { param($Name,$TimeoutSec,[scriptblock]$Script) & $Script }
    function Invoke-DuneNextGenRequest { param($ExpectedWorld,$Action,$Payload) }
    function Set-DunePublicIpHostRouteEnabled { param($Enabled) }
}

Describe 'Windows local game route' {
    BeforeEach {
        $global:DstFixtureRoutes = @(
            @{NextHop='192.168.23.219'; InterfaceIndex=23; RouteMetric=1; Store='PersistentStore'},
            @{NextHop='192.168.23.219'; InterfaceIndex=23; RouteMetric=1; Store='ActiveStore'}
        )
        Mock Test-DuneAdminElevated { $true }
        Mock Get-DuneLocalGameRouteOptions {
            @(
                @{id='kubernetes'; vmIp='192.168.23.219'; publicIp='8.8.8.8'; available=$true},
                @{id='nextgen'; vmIp='192.168.23.111'; publicIp='8.8.8.8'; available=$true; worldId='sh-0123456789abcdef-abcdef'}
            )
        }
        Mock Find-NetRoute {
            param($RemoteIPAddress)
            if ($RemoteIPAddress -eq '8.8.8.8') {
                $route = $global:DstFixtureRoutes | Where-Object Store -eq 'ActiveStore' | Select-Object -First 1
                if ($route) { [pscustomobject]($route + @{DestinationPrefix='8.8.8.8/32'}) }
            } else {
                [pscustomobject]@{DestinationPrefix='192.168.23.0/24'; NextHop='0.0.0.0'; InterfaceIndex=23}
                [pscustomobject]@{IPAddress='192.168.23.23'; InterfaceIndex=23}
            }
        }
        Mock Get-NetRoute {
            param($PolicyStore,$NextHop,$InterfaceIndex)
            foreach ($route in $global:DstFixtureRoutes) {
                if ($route.Store -eq $PolicyStore -and (!$NextHop -or $NextHop -contains $route.NextHop) -and
                    (!$InterfaceIndex -or $InterfaceIndex -contains $route.InterfaceIndex)) { [pscustomobject]$route }
            }
        }
        Mock Remove-NetRoute {
            param($NextHop,$InterfaceIndex,$PolicyStore)
            $global:DstFixtureRoutes = @($global:DstFixtureRoutes | Where-Object {
                $_.Store -ne $PolicyStore -or $NextHop -notcontains $_.NextHop -or $InterfaceIndex -notcontains $_.InterfaceIndex
            })
        }
        Mock Add-DuneLocalGameRoute {
            param($Ip,$NextHop,$InterfaceIndex,$Metric,$Persistent)
            $global:DstFixtureRoutes += @{NextHop=$NextHop;InterfaceIndex=$InterfaceIndex;RouteMetric=$Metric;Store='ActiveStore'}
            if ($Persistent) { $global:DstFixtureRoutes += @{NextHop=$NextHop;InterfaceIndex=$InterfaceIndex;RouteMetric=$Metric;Store='PersistentStore'} }
        }
        Mock Invoke-DuneNextGenRequest {}
        Mock Set-DunePublicIpHostRouteEnabled {}
        Mock Invoke-DunePublicIpApply { throw 'Unexpected battlegroup operation' }
    }

    AfterEach { Remove-Variable DstFixtureRoutes -Scope Global -ErrorAction SilentlyContinue }

    It 'redirects the saved route to NextGen using only its local packet forwarding action' {
        $result = Set-DuneLocalGameRoute -Target nextgen -UseRouter $false
        $result.vmIp | Should -Be '192.168.23.111'
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $Action -eq 'local-loopback' -and $Payload.clientAddress -eq '192.168.23.23'
        }
        Should -Invoke Invoke-DunePublicIpApply -Exactly -Times 0
    }

    It 'replaces the saved Kubernetes route after the source VM stops reporting its address' {
        Mock Get-DuneLocalGameRouteOptions {
            @(
                @{id='kubernetes'; vmIp=''; publicIp='8.8.8.8'; available=$false; savedRouteVmIp='192.168.23.219'},
                @{id='nextgen'; vmIp='192.168.23.111'; publicIp='8.8.8.8'; available=$true; worldId='sh-0123456789abcdef-abcdef'}
            )
        }
        (Set-DuneLocalGameRoute -Target nextgen -UseRouter $false).ok | Should -BeTrue
        @($global:DstFixtureRoutes | Where-Object NextHop -eq '192.168.23.219').Count | Should -Be 0
        @($global:DstFixtureRoutes | Where-Object NextHop -eq '192.168.23.111').Count | Should -Be 2
    }

    It 'uses the router without sending a command to either guest' {
        (Set-DuneLocalGameRoute -Target kubernetes -UseRouter $true).ok | Should -BeTrue
        $global:DstFixtureRoutes.Count | Should -Be 0
        Should -Invoke Set-DunePublicIpHostRouteEnabled -Exactly -Times 1 -ParameterFilter { -not $Enabled }
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
        Should -Invoke Invoke-DunePublicIpApply -Exactly -Times 0
    }


    It 'keeps a working Kubernetes route in both stores on reapply' {
        (Set-DuneLocalGameRoute -Target kubernetes -UseRouter $false).ok | Should -BeTrue
        Should -Invoke Remove-NetRoute -Exactly -Times 0
        Should -Invoke Add-DuneLocalGameRoute -Exactly -Times 0
    }

    It 'restores the old Kubernetes route if the replacement fails' {
        Mock Add-DuneLocalGameRoute { throw 'Route creation failed' } -ParameterFilter { $NextHop -eq '192.168.23.111' }
        { Set-DuneLocalGameRoute -Target nextgen -UseRouter $false } | Should -Throw '*Route creation failed*'
        @($global:DstFixtureRoutes | Where-Object NextHop -eq '192.168.23.219').Count | Should -Be 2
        @($global:DstFixtureRoutes | Where-Object NextHop -eq '192.168.23.111').Count | Should -Be 0
    }

    It 'keeps an unrelated next hop intact' {
        $global:DstFixtureRoutes = @(@{NextHop='192.168.23.44'; InterfaceIndex=23; RouteMetric=1; Store='ActiveStore'})
        { Set-DuneLocalGameRoute -Target nextgen -UseRouter $false } | Should -Throw '*unrelated next hop*'
        Should -Invoke Remove-NetRoute -Exactly -Times 0
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
    }
}

Describe 'Windows route creation' {
    It 'uses the default Windows stores to persist a host route' {
        Mock New-NetRoute {}
        Add-DuneLocalGameRoute -Ip '203.0.113.10' -NextHop '192.168.23.219' -InterfaceIndex 25 -Metric 1 -Persistent
        Should -Invoke New-NetRoute -Exactly -Times 1 -ParameterFilter {
            $DestinationPrefix -eq '203.0.113.10/32' -and $NextHop -eq '192.168.23.219' -and
                $InterfaceIndex -eq 25 -and $RouteMetric -eq 1 -and -not $PolicyStore
        }
    }

    It 'restores a temporary route only to ActiveStore' {
        Mock New-NetRoute {}
        Add-DuneLocalGameRoute -Ip '203.0.113.10' -NextHop '192.168.23.219' -InterfaceIndex 25 -Metric 3
        Should -Invoke New-NetRoute -Exactly -Times 1 -ParameterFilter {
            $PolicyStore -eq 'ActiveStore' -and $RouteMetric -eq 3
        }
    }
}
