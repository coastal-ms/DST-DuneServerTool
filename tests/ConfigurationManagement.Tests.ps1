BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'RetailServerSettings.ps1'
    Import-DstLib 'GameConfig.ps1'
    . (Join-Path (Get-DstRepoRoot) 'app/server/lib/Maps.ps1')
    function global:Invoke-V6Ssh {param($Ip,$Cmd,$StdinData,$TimeoutSec)}
    function global:Set-V6ConsoleVariableOverrides {param($Ip,$Names,$Values,$ManagedNames)}
    function global:Get-V6Battlegroup {param($Ip)}
    function global:Invoke-DuneCommandExternal {param($Name)}
    function global:Set-DuneSavedMapSettingsEnabled {param($Ip,$Enabled)}
}

Describe 'Self-managed configuration preserves INIs and avoids automatic writes' {
    It 'routes the Game Config Apply INIs button through explicit restoration' {
        $route=Get-Content (Join-Path (Get-DstRepoRoot) 'app/server/routes/GameConfig.ps1') -Raw
        $route.Substring($route.IndexOf("Register-DuneRoute -Method POST -Path '/api/gameconfig/reload-pods'")) | Should -Match 'Invoke-DuneBattlegroupRestart -Ip \$ctx.ip -ApplyInis'
    }
    BeforeEach {
        Mock Get-DuneRetailStartupSyncPreference { @{enabled=$false;injectionsApplied=$false} }
        Mock Invoke-V6Ssh { 'yes' }
        Mock Invoke-DuneCommandExternal { @{ok=$true} }
        Mock Invoke-DuneDeployInstalledUserSettings { throw 'Must not deploy INIs' }
    }
    It 'uses existing setup files without writes when there is no active persistent settings claim' {
        Mock Resolve-DunePersistentGameConfigPaths { $null }
        $paths = Resolve-DuneGameConfigPaths -Ip '192.0.2.10'
        $paths.source | Should -Be 'self-managed'
        Should -Invoke Invoke-V6Ssh -Times 1 -Exactly
        Should -Invoke Invoke-V6Ssh -Times 0 -ParameterFilter { $Cmd -match 'tee|printf|cp |mv |rm ' }
    }
    It 'restarts without deploying INIs or rebuilding injections even for Apply INIs while disabled' {
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -ApplyInis).ok | Should -BeTrue
        Should -Invoke Invoke-DuneDeployInstalledUserSettings -Times 0
        Should -Invoke Invoke-V6Ssh -Times 0
        Should -Invoke Invoke-DuneCommandExternal -Times 1 -ParameterFilter {$Name -eq 'restart'}
    }
    It 'does not restore injections on an ordinary restart after re-enabling' {
        Mock Get-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$false} }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10').ok | Should -BeTrue
        Should -Invoke Invoke-DuneDeployInstalledUserSettings -Times 0
        Should -Invoke Invoke-V6Ssh -Times 0
    }
    It 'restores injections only through explicit Apply INIs and records completion' {
        Mock Get-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$false} }
        Mock Sync-DuneRetailServerSettingsForStartup { @{ok=$true} }
        Mock Invoke-DuneDeployInstalledUserSettings { @{ok=$true} }
        Mock Sync-DuneStartupConsoleVariableOverrides { @{Success=$true} }
        Mock Set-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$true} }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -ApplyInis).ok | Should -BeTrue
        Should -Invoke Sync-DuneRetailServerSettingsForStartup -Times 1 -ParameterFilter {$StageForRestart}
        Should -Invoke Sync-DuneStartupConsoleVariableOverrides -Times 1
        Should -Invoke Set-DuneRetailStartupSyncPreference -Times 1 -ParameterFilter {$Enabled -and $Applied}
    }
    It 'enables management and verifies deployment before launching a Kubernetes restart' {
        Mock Sync-DuneRetailServerSettingsForStartup { @{ok=$true} }
        Mock Invoke-DuneDeployInstalledUserSettings { @{ok=$true} }
        Mock Sync-DuneStartupConsoleVariableOverrides { @{Success=$true} }
        Mock Set-DuneSavedMapSettingsEnabled {}
        Mock Set-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$true} }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -EnableManagement).ok | Should -BeTrue
        Should -Invoke Sync-DuneRetailServerSettingsForStartup -Times 1 -Exactly -ParameterFilter {$StageForRestart}
        Should -Invoke Set-DuneSavedMapSettingsEnabled -Times 1 -Exactly -ParameterFilter {$Enabled}
        Should -Invoke Set-DuneRetailStartupSyncPreference -Times 1 -Exactly -ParameterFilter {$Enabled -and $Applied}
        Should -Invoke Invoke-DuneCommandExternal -Times 1 -Exactly -ParameterFilter {$Name -eq 'restart'}
    }
    It 'clears only DST startup YAML names without INI writes' {
        Mock Set-V6ConsoleVariableOverrides { @{Success=$true} }
        Mock Get-DuneRetailServerSettingsSnapshot { @{available=$true;fileAuthority=$false;target=@{upstreamConfigured=$false}} }
        (Remove-DuneManagedSettingsYamlInjections -Ip '192.0.2.10').ok | Should -BeTrue
        Should -Invoke Set-V6ConsoleVariableOverrides -Times 1 -ParameterFilter {$Names.Count -eq 0 -and $Values.Count -eq 0 -and $ManagedNames.Count -gt 0}
        Should -Invoke Invoke-V6Ssh -Times 0
    }
    It 'deploys before starting a fully stopped battlegroup without a second restart' {
        Mock Get-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$false} }
        Mock Resolve-DuneRetailServerSettingsTarget { @{available=$true;stopped=$true;serverPodCount=0} }
        Mock Sync-DuneRetailServerSettingsForStartup { @{ok=$true} }
        Mock Invoke-DuneDeployInstalledUserSettings { @{ok=$true} }
        Mock Sync-DuneStartupConsoleVariableOverrides { @{Success=$true} }
        Mock Set-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$true} }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -ApplyInis -StartStopped).ok | Should -BeTrue
        Should -Invoke Sync-DuneRetailServerSettingsForStartup -Times 1 -ParameterFilter { -not $StageForRestart }
        Should -Invoke Invoke-DuneDeployInstalledUserSettings -Times 1
        Should -Invoke Invoke-DuneCommandExternal -Times 1 -ParameterFilter { $Name -eq 'start' }
        Should -Invoke Invoke-DuneCommandExternal -Times 0 -ParameterFilter { $Name -eq 'restart' }
    }
    It 'refuses the stopped-start path while even one game-server pod remains' {
        Mock Resolve-DuneRetailServerSettingsTarget { @{available=$true;stopped=$true;serverPodCount=1} }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -ApplyInis -StartStopped).ok | Should -BeFalse
        Should -Invoke Invoke-DuneCommandExternal -Times 0
        Should -Invoke Invoke-DuneDeployInstalledUserSettings -Times 0
    }
    It 'does not start or mark application complete if deployment fails' {
        Mock Get-DuneRetailStartupSyncPreference { @{enabled=$true;injectionsApplied=$false} }
        Mock Resolve-DuneRetailServerSettingsTarget { @{available=$true;stopped=$true;serverPodCount=0} }
        Mock Sync-DuneRetailServerSettingsForStartup { @{ok=$true} }
        Mock Invoke-DuneDeployInstalledUserSettings { @{ok=$false;error='copy failed'} }
        Mock Set-DuneRetailStartupSyncPreference { throw 'Must not mark applied' }
        (Invoke-DuneBattlegroupRestart -Ip '192.0.2.10' -ApplyInis -StartStopped).ok | Should -BeFalse
        Should -Invoke Invoke-DuneCommandExternal -Times 0
        Should -Invoke Set-DuneRetailStartupSyncPreference -Times 0
    }
    It 'removes only the owned YAML file entry and verifies readback without changing INIs' {
        Mock Set-V6ConsoleVariableOverrides { @{Success=$true} }
        Mock Get-DuneRetailServerSettingsSnapshot { @{available=$true;fileAuthority=$true;target=@{upstreamConfigured=$true;upstreamFileName='ServerCustomSettings.ini';namespace='test';battlegroup='bg'}} }
        $script:YamlReads = 0
        Mock Get-V6Battlegroup {
            $script:YamlReads++
            $files = @{'Other.ini'='preserve'}
            if ($script:YamlReads -eq 1) {$files['ServerCustomSettings.ini']='owned'}
            @{Bg=@{metadata=@{resourceVersion='7'};spec=@{serverGroup=@{template=@{spec=@{global=@{userIniConfig=@{files=$files;mountPath='preserve'}}}}}}}}
        }
        Mock Invoke-V6Ssh {
            $patch = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($StdinData)) | ConvertFrom-Json
            @($patch | Where-Object op -eq 'remove').Count | Should -Be 1
            ($patch | Where-Object op -eq 'remove').path | Should -Be '/spec/serverGroup/template/spec/global/userIniConfig/files/ServerCustomSettings.ini'
            'battlegroup patched'
        }
        (Remove-DuneManagedSettingsYamlInjections -Ip '192.0.2.10').ok | Should -BeTrue
        Should -Invoke Invoke-V6Ssh -Times 1 -Exactly -ParameterFilter {$Cmd -match 'kubectl patch battlegroup' -and $Cmd -notmatch 'tee|cp |mv |rm '}
    }
}
