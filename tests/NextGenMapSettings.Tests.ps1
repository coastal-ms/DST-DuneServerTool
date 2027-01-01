BeforeAll {
    . "$PSScriptRoot/_TestHelpers.ps1"
    Import-DstLib 'RetailServerSettings.ps1'
    Import-DstLib 'GameConfig.ps1'
    Import-DstLib 'MapSettings.ps1'
    Import-DstLib 'NextGenPreview.ps1'
    Import-DstLib 'NextGenGameConfig.ps1'
}
Describe 'NextGen map override eligibility' {
    BeforeEach {
        Mock Get-DuneNextGenPreviewStatus { @{maps=@(
            @{partition=1;map='Survival_1'}, @{partition=2;map='Overmap'},
            @{partition=3;map='SH_Arrakeen'}, @{partition=4;map='SH_HarkoVillage'},
            @{partition=8;map='DeepDesert_1';displayName='Deep Desert PvP'}, @{partition=17;map='Survival_1'},
            @{partition=21;map='DeepDesert_1'}, @{partition=38;map='PolarCap_1'},
            @{partition=39;map='CB_Story_DestroyedZanovar'}
        )} }
        Mock Invoke-DuneNextGenRequest { throw 'Unexpected guest access' }
    }
    It 'returns the current parent value alongside a local Deep Desert override' {
        Mock Invoke-DuneNextGenRequest {
            $header="[/Script/DuneSandbox.UserServerCustomSettings]`n"
            @{raw=$header+'WaterExtractionRate=5';globalRaw=$header+'WaterExtractionRate=7';overrideKeys=@('WaterExtractionRate');overridden=$true;revision='abc';pendingRestart=$false}
        }
        $field=(Get-DuneNextGenMapSettings -World test -Target 'test:8').fields|Where-Object key -eq WaterExtractionRate
        $field.value|Should -Be '5'
        $field.globalValue|Should -Be '7'
        $field.mapOverride|Should -BeTrue
    }
    It 'lists only buildable instances with distinct partition IDs' {
        $targets = (Get-DuneNextGenMapSettings -World test).targets
        $targets.id | Should -Be @('test:1','test:8','test:17','test:21','test:38')
        ($targets | Where-Object id -eq 'test:8').label | Should -Match 'partition 8 \(Deep Desert PvP\)'
    }
    It 'saves and clears only the selected partition settings in UserGame.ini' {
        Mock Test-DuneConfigurationInjectionEnabled { $true }
        $script:gameIni = "[Other]`r`nKeep=1`r`n;DST-SecurityZones 21 DeepDesert_1 False`r`n"
        $baseline = $script:gameIni
        Mock Invoke-DuneNextGenRequest {
            if ($Action -eq 'ini-write') { $script:gameIni = $Payload.files.game }
            @{files=@{game=$script:gameIni}; revision='a'*64}
        }

        $control = Invoke-DuneMapSecurityZones -World test -Target 'test:8'
        $control.mode | Should -Be 'inherit'
        (Invoke-DuneMapSecurityZones -World test -Target 'test:8' -Change @{mode='on';revision=$control.revision}).mode | Should -Be 'on'
        $script:gameIni | Should -BeExactly ($baseline + ";DST-SecurityZones 8 DeepDesert_1 True`r`n")
        (Invoke-DuneMapSecurityZones -World test -Target 'test:21').mode | Should -Be 'off'
        (Invoke-DuneMapSecurityZones -World test -Target 'test:8' -Change @{mode='inherit';revision=$control.revision}).mode | Should -Be 'inherit'
        $script:gameIni | Should -BeExactly $baseline
    }
    It 'rejects stale selections before reading or writing a guest file' {
        { Get-DuneNextGenMapSettings -World test -Target 'test:3' -Change @{file='server'} } | Should -Throw '*Choose a map instance*'
        Should -Invoke Invoke-DuneNextGenRequest -Times 0
    }
}
