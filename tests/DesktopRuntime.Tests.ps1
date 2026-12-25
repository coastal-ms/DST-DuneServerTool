BeforeAll {
    . "$PSScriptRoot/../app/installer/DesktopRuntime.ps1"
    $core = 'Microsoft.NETCore.App 10.0.16 [C:\Program Files\dotnet\shared\Microsoft.NETCore.App]'
    $desktop = 'Microsoft.WindowsDesktop.App 10.0.16 [C:\Program Files\dotnet\shared\Microsoft.WindowsDesktop.App]'
}
Describe 'Shared .NET Desktop Runtime setup' {
    It 'requires both compatible stable runtimes and accepts later patches' {
        Test-DstRuntimeList @($core,$desktop) | Should -BeTrue
        Test-DstRuntimeList @($core) | Should -BeFalse
        Test-DstRuntimeList @($desktop) | Should -BeFalse
        foreach ($version in '10.0.9','10.0.16-preview.1','11.0.0','9.0.20') {
            Test-DstRuntimeList @($core,$desktop.Replace('10.0.16',$version)) | Should -BeFalse
        }
    }
    It 'touches no network or installer when already present' {
        Mock Test-DstDesktopRuntime { $true }
        Mock Save-DstDesktopPackage { throw 'unexpected network' }
        Invoke-DstDesktopPrerequisite | Should -Be 0
    }
    It 'checks without downloading if missing until acquisition is requested' {
        Mock Test-DstDesktopRuntime { $false }
        Mock Save-DstDesktopPackage { throw 'unexpected network' }
        Invoke-DstDesktopPrerequisite | Should -Be 10
    }
    It 'rejects a non-Microsoft package URL' {
        Mock Invoke-RestMethod { @{
            'latest-runtime'='10.0.16'
            releases=@(@{windowsdesktop=@{version='10.0.16';files=@(@{rid='win-x64';url='https://example.org/file.exe';hash='a'*128})}})
        }}
        { Get-DstDesktopPackage } | Should -Throw '*metadata*'
    }
    It 'refuses to run a runtime with a bad signature or checksum' {
        Mock Get-DstDesktopPackage { @{hash='a'*128;url='https://example.org/unused'} }
        Mock Invoke-WebRequest {}
        Mock Get-FileHash { @{Hash='b'*128} }
        Mock Get-AuthenticodeSignature { @{Status='NotSigned'} }
        { Save-DstDesktopPackage 'runtime.exe' } | Should -Throw '*checksum*'
        Mock Get-FileHash { @{Hash='a'*128} }
        { Save-DstDesktopPackage 'runtime.exe' } | Should -Throw '*signature*'
    }
    It 'checks the dependency before stopping the installed server' {
        $iss=Get-Content -Raw "$PSScriptRoot/../app/installer/DuneServer.iss"
        $prepare=$iss.Substring($iss.IndexOf('function PrepareToInstall('))
        $prepare.IndexOf('CheckDesktopRuntime(NeedsRestart)') | Should -BeGreaterThan 0
        $prepare.IndexOf('StopRunningDuneServer()') | Should -BeGreaterThan $prepare.IndexOf('CheckDesktopRuntime(NeedsRestart)')
    }
}
