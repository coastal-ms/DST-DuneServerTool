BeforeAll {
    . "$PSScriptRoot\_TestHelpers.ps1"
    Import-DstLib 'PortalAuth.ps1'
    Import-DstLib 'Atlas.ps1'
    Import-DstLib 'VmMapHelper.ps1'
    function Get-DuneBackupContext { throw 'Unexpected VM access' }
}
Describe 'VM map existing authentication and opt-in' {
    It 'returns real in-flight collection state to Settings without starting collection' {
        Set-Content "$TestDrive\configuration.json" '{}'
        Mock Get-DuneVmMapDirectory { $TestDrive }
        Mock Get-DuneVmMapState { @{enabled=$true;phase='ready'} }
        Mock ConvertTo-DunePortalHashtable { @{} }
        Mock Invoke-DuneVmMapTool { @{live=$false;refreshSeconds=3;refreshing=$true;stopping=$false;activity=@('native');refreshError=$null} }
        Mock Save-DuneVmMapState {}
        $result=Set-DuneVmMapCollection -Action status
        $result.refreshing | Should -BeTrue
        $result.live | Should -BeFalse
        $result.activity | Should -Contain 'native'
        Should -Invoke Invoke-DuneVmMapTool -Times 1 -ParameterFilter { $Action -eq 'control' -and $Configuration.control.action -eq 'status' }
    }
    It 'redeploys changed map assets while leaving unchanged bundles alone' {
        $previousAppDir=$script:AppDir
        try {
            $script:AppDir=$TestDrive
            New-Item -ItemType Directory -Path "$TestDrive\tools\VmMapHelper","$TestDrive\tools\DuneAtlas" -Force | Out-Null
            Set-Content "$TestDrive\tools\VmMapHelper\manifest.json" 'helper-v1'
            Set-Content "$TestDrive\tools\DuneAtlas\manifest.json" 'map-v1'
            $original=Get-DuneVmMapPackageHash
            Mock Get-DuneVmMapState { @{enabled=$true;phase='ready';packageHash=$original} }
            Mock Start-DuneVmMapSetup { @{} }
            Resume-DuneVmMapSetup
            Should -Invoke Start-DuneVmMapSetup -Times 0
            Set-Content "$TestDrive\tools\DuneAtlas\manifest.json" 'map-v2'
            Get-DuneVmMapPackageHash | Should -Not -Be $original
            Resume-DuneVmMapSetup
            Should -Invoke Start-DuneVmMapSetup -Times 1
        } finally { $script:AppDir=$previousAppDir }
    }
    It 'uses only the VM collector when enabled' {
        Mock Get-DuneVmMapState { @{enabled=$true;phase='ready'} }
        Mock Get-DuneVmMapRelaySession { @{available=$true;url='private'} }
        Mock Start-DuneAtlasSession { throw 'Duplicate PC collector' }
        (Get-DuneAtlasSession).url | Should -Be 'private'
        Should -Invoke Start-DuneAtlasSession -Times 0
    }
    It 'does not start a desktop collector when Live Maps is disabled' {
        Mock Get-DuneVmMapState { @{enabled=$false} }
        Mock Start-DuneAtlasSession { throw 'Unexpected collection' }
        (Get-DuneAtlasSession).reasonCode | Should -Be 'helper-not-enabled'
        Should -Invoke Start-DuneAtlasSession -Times 0
    }
    It 'does not require another account setup to configure the helper' {
        Mock Get-DuneBackupContext { @{ok=$false;message='Reached VM configuration'} }
        Mock Get-DunePortalAccountStore { throw 'Second authentication setup' }
        { Get-DuneVmMapConfiguration } | Should -Throw '*Reached VM configuration*'
        Should -Invoke Get-DunePortalAccountStore -Times 0
    }
}

Describe 'Automatic guest updates' {
    BeforeAll {
        function Invoke-WithDuneLock { param($Name,$Script) & $Script }
        function Invoke-DuneNextGenRequest { param($ExpectedWorld,$Action) throw 'Unexpected guest access' }
    }
    It 'leaves absent and current NextGen collectors alone' {
        Mock Invoke-DuneNextGenRequest { @{enabled=$false} }
        Mock Install-DuneNextGenAtlas { throw 'unexpected installation' }
        Sync-DuneNextGenAtlas -World 'fixture'
        Mock Invoke-DuneNextGenRequest { @{enabled=$true;phase='ready';mapsDisabled=$true} }
        Sync-DuneNextGenAtlas -World 'fixture'
        Should -Invoke Install-DuneNextGenAtlas -Times 0
    }
    It 'updates only the paired guest collector and verifies its result' {
        Mock Invoke-DuneNextGenRequest { @{enabled=$true;updateAvailable=$true} }
        Mock Install-DuneNextGenAtlas { @{enabled=$true;phase='ready';mapsDisabled=$true} }
        Sync-DuneNextGenAtlas -World 'fixture'
        Should -Invoke Install-DuneNextGenAtlas -Times 1 -Exactly -ParameterFilter { $World -eq 'fixture' }
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter { $Action -eq 'atlas-status' -and $ExpectedWorld -eq 'fixture' }
    }
    It 'repairs an enabled collector that reports its bundle is unavailable' {
        Mock Invoke-DuneNextGenRequest {
            @{enabled=$true;phase='error';reasonCode='package-unavailable'
              error='Repair the VM-hosted Live Map to install its current bundle.'}
        }
        Mock Install-DuneNextGenAtlas { @{enabled=$true;phase='ready'} }
        { Sync-DuneNextGenAtlas -World 'fixture' } | Should -Not -Throw
        Should -Invoke Install-DuneNextGenAtlas -Times 1 -Exactly -ParameterFilter { $World -eq 'fixture' }
    }

    It 'allows retry when the collector has not verified' {
        Mock Invoke-DuneNextGenRequest { @{enabled=$true;reasonCode='package-unavailable'} }
        Mock Install-DuneNextGenAtlas { @{enabled=$true;phase='error'} }
        { Sync-DuneNextGenAtlas -World 'fixture' } | Should -Throw '*not verified*'
    }
    It 'does not install when a Kubernetes helper was removed during reconnect' {
        Mock Get-DuneVmMapState { @{enabled=$false} }
        Mock Get-DuneVmMapConfiguration { throw 'unexpected setup' }
        Start-DuneVmMapSetup -Automatic
        Should -Invoke Get-DuneVmMapConfiguration -Times 0
    }
}
