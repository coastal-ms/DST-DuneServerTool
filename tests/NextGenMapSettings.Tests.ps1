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
            @{partition=8;map='DeepDesert_1'}, @{partition=17;map='Survival_1'},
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
        (Get-DuneNextGenMapSettings -World test).targets.id | Should -Be @('test:1','test:8','test:17','test:21','test:38')
    }
    It 'rejects stale selections before reading or writing a guest file' {
        { Get-DuneNextGenMapSettings -World test -Target 'test:3' -Change @{file='server'} } | Should -Throw '*Choose a map instance*'
        Should -Invoke Invoke-DuneNextGenRequest -Times 0
    }
}
