BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'PlatformCache.ps1'
    Import-DstLib 'PublicIp.ps1'
    Import-DstLib 'MapPlatform.ps1'
    function global:Get-DuneDbContext { param([switch]$SkipGuestRecovery) @{ ok=$true; ip='fixture' } }
    function global:Invoke-DuneSqlRaw { param($Ip,$Sql,[switch]$Csv,$TimeoutSec) }
    function global:Test-DunePsqlError { param($Output) $false }
}

Describe 'Widget discovery does not perform guest recovery' {
    BeforeAll {
        Import-DstLib 'Status.ps1'
        Import-DstLib 'Database.ps1'
        function global:Invoke-V6Ssh { }
        function global:Test-DuneSoloInstallation { $false }
        function global:Get-DuneHyperVSplat { @{ ComputerName='fixture' } }
        function global:Get-DuneLastKnownVmIp { '192.0.2.10' }
        function global:Test-DuneKnownVmIp { param($Ip) $true }
        function global:Invoke-DuneHyperVGuestRecovery { param($Ip,[switch]$ForceKvp) }
        function global:Get-VM { param($Name,$ErrorAction) }
        function global:Get-VMNetworkAdapter { param($VMName) }
    }
    BeforeEach {
        $script:DuneApiLockTable = [hashtable]::Synchronized(@{})
        Mock Get-DuneLanVmSnapshot { @{State='Running'; UptimeSeconds=60; IPAddresses=@('192.0.2.10')} }
        Mock Invoke-DuneHyperVGuestRecovery { @{ok=$true} }
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nSurvival_1,t,t,t" }
    }
    It 'reads readiness through the real database and VM helpers without invoking recovery' {
        $result = Get-DuneWidgetStatus
        $result.maps[0].ready | Should -BeTrue
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 0 -Exactly
        Should -Invoke Invoke-DuneSqlRaw -Times 1 -Exactly
    }
    It 'keeps Kubernetes partition names with their own readiness without guest recovery' {
        Mock Get-DuneBattlegroupSnapshot {
            @{available=$true;observedAt='fixture';gameServers=@(
                @{map='DeepDesert_1';overviewPartition=8;phase='Running';ready='True'}
                @{map='DeepDesert_1';overviewPartition=39;phase='Running';ready='Unknown';sietchName='Deep Desert PvP'}
            )}
        }
        $result = Get-DuneWidgetStatus
        $result.maps.partitionId | Should -Be @(8,39)
        $result.maps[0].ready | Should -BeTrue
        $result.maps[1].ready | Should -BeFalse
        $result.maps[1].alive | Should -BeTrue
        $result.maps[1].sietchName | Should -Be 'Deep Desert PvP'
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 0 -Exactly
        Should -Invoke Invoke-DuneSqlRaw -Times 0 -Exactly
    }
    It 'retains recovery for existing callers that did not opt out' {
        (Get-DuneDbContext).ok | Should -BeTrue
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 1 -Exactly
    }
    It 'uses a verified last-known IP without forcing KVP recovery from Widget' {
        Mock Get-DuneLanVmSnapshot { @{State='Running'; UptimeSeconds=60; IPAddresses=@()} }
        $result = Get-DuneWidgetStatus
        $result.maps[0].ready | Should -BeTrue
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 0 -Exactly
        Should -Invoke Invoke-DuneSqlRaw -Times 1 -Exactly -ParameterFilter { $Ip -eq '192.0.2.10' }
    }
    It 'preserves forced KVP recovery for ordinary discovery using a last-known IP' {
        Mock Get-DuneLanVmSnapshot { @{State='Running'; UptimeSeconds=60; IPAddresses=@()} }
        (Get-DuneDbContext).vm.ipSource | Should -Be 'last-known'
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 1 -Exactly -ParameterFilter { $ForceKvp }
    }
    It 'reports failed discovery without recovery or a database read' {
        Mock Get-DuneLanVmSnapshot { throw 'host unavailable' }
        { Get-DuneWidgetStatus } | Should -Throw '*VM does not exist*'
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 0 -Exactly
        Should -Invoke Invoke-DuneSqlRaw -Times 0 -Exactly
    }
    It 'also avoids recovery when discovering a VM on the local Hyper-V host' {
        Mock Get-DuneHyperVSplat { @{} }
        Mock Get-VM { [pscustomobject]@{State='Running'; Uptime=[timespan]::FromSeconds(60)} }
        Mock Get-VMNetworkAdapter { [pscustomobject]@{IPAddresses=@('192.0.2.10')} }
        (Get-DuneWidgetStatus).maps[0].ready | Should -BeTrue
        Should -Invoke Get-VM -Times 1 -Exactly
        Should -Invoke Get-DuneLanVmSnapshot -Times 0 -Exactly
        Should -Invoke Invoke-DuneHyperVGuestRecovery -Times 0 -Exactly
    }
}
Describe 'Demand-driven widget status' {
    BeforeEach {
        $script:DuneApiLockTable = [hashtable]::Synchronized(@{})
        Mock Get-DuneDbContext { @{ ok=$true; ip='fixture' } }
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nDeepDesert_1,t,t,t`nSurvival_1,t,f,t" }
    }
    It 'coalesces narrow reads and preserves the P34 alive distinction' {
        $a = Get-DuneWidgetStatus
        $b = Get-DuneWidgetStatus
        $a.maps.Count | Should -Be 2
        $a.maps[1].ready | Should -BeTrue
        $a.maps[1].alive | Should -BeFalse
        $b.observedAt | Should -Be $a.observedAt
        Should -Invoke Invoke-DuneSqlRaw -Times 1 -Exactly -ParameterFilter { $Sql -eq 'SELECT map, ready, alive, server_id IN (SELECT * FROM dune.active_server_ids) AS is_current FROM dune.farm_state ORDER BY map;' }
    }
    It 'ignores retired duplicates and old on-demand maps' {
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nDeepDesert_1,f,f,f`nDeepDesert_1,t,t,t`nSH_Arrakeen,f,f,f`nOvermap,t,t,t`nSurvival_1,t,t,t" }
        $result = Get-DuneWidgetStatus
        $result.maps.Count | Should -Be 3
        @($result.maps | Where-Object map -eq DeepDesert_1).Count | Should -Be 1
        @($result.maps | Where-Object { -not $_.ready -or -not $_.alive }).Count | Should -Be 0
    }
    It 'omits unloaded Deep Desert while the active battlegroup maps are ready' {
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nDeepDesert_1,t,t,f`nOvermap,t,t,t`nPolarCap_1,t,t,t`nSurvival_1,t,t,t" }
        $maps = (Get-DuneWidgetStatus).maps
        @($maps.map) | Should -Be @('Overmap', 'PolarCap_1', 'Survival_1')
        @($maps | Where-Object { -not $_.ready -or -not $_.alive }).Count | Should -Be 0
    }
    It 'retains always-on map outages after their database sessions end' {
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nOvermap,t,t,f`nSurvival_1,t,t,f" }
        $maps = (Get-DuneWidgetStatus).maps
        @($maps.map) | Should -Be @('Overmap', 'Survival_1')
        @($maps | Where-Object { $_.ready -or $_.alive }).Count | Should -Be 0
    }
    It 'does not combine stale readiness with current liveness or hide an active instance' {
        Mock Invoke-DuneSqlRaw { "map,ready,alive,is_current`nDeepDesert_1,t,f,f`nDeepDesert_1,f,t,t`nSH_Arrakeen,f,t,t" }
        $result = Get-DuneWidgetStatus
        $map = $result.maps | Where-Object map -eq DeepDesert_1
        $map.ready | Should -BeFalse
        $map.alive | Should -BeTrue
        @($result.maps | Where-Object map -eq SH_Arrakeen).Count | Should -Be 1
    }
    It 'returns an empty map list without inventing readiness' {
        Mock Invoke-DuneSqlRaw { 'map,ready,alive,is_current' }
        @( (Get-DuneWidgetStatus).maps ).Count | Should -Be 0
    }
    It 'does not return cached ready data after a failed fresh read' {
        Mock Invoke-DuneSqlRaw { throw 'offline' }
        { Get-DuneWidgetStatus } | Should -Throw '*offline*'
    }
    It 'does no map source work without a viewer and resumes for a live viewer' {
        Mock Invoke-DuneMapsPlatformRefresh {}
        Mock Set-DuneMapsSourceNextDue {}
        $cancel = [Threading.CancellationTokenSource]::new()
        try {
            $null = Invoke-DuneMapsPlatformRefreshLoop -CancellationToken $cancel.Token -InitialDelaySec 0 -NextDelay { $cancel.Cancel(); 0.01 }.GetNewClosure()
            Should -Invoke Invoke-DuneMapsPlatformRefresh -Times 0 -Exactly
        } finally { $cancel.Dispose() }
        (Get-DunePlatformCoordinationTable)['maps:viewer-until'] = [DateTime]::UtcNow.AddMinutes(2)
        $cancel = [Threading.CancellationTokenSource]::new()
        try {
            $null = Invoke-DuneMapsPlatformRefreshLoop -CancellationToken $cancel.Token -InitialDelaySec 0 -NextDelay { $cancel.Cancel(); 0.01 }.GetNewClosure()
            Should -Invoke Invoke-DuneMapsPlatformRefresh -Times 1 -Exactly
        } finally { $cancel.Dispose() }
    }
}
