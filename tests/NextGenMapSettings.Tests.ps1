BeforeAll {
    . "$PSScriptRoot/_TestHelpers.ps1"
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
    It 'lists only buildable instances with distinct partition IDs' {
        (Get-DuneNextGenMapSettings -World test).targets.id | Should -Be @('test:1','test:8','test:17','test:21','test:38')
    }
    It 'rejects stale selections before reading or writing a guest file' {
        { Get-DuneNextGenMapSettings -World test -Target 'test:3' -Change @{file='server'} } | Should -Throw '*Choose a map instance*'
        Should -Invoke Invoke-DuneNextGenRequest -Times 0
    }
}
