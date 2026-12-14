BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'GameplayBot.ps1'
}

Describe 'Market Bot config persistence' -Tag 'MarketBot' {
    BeforeEach {
        Mock Get-DuneBotConfigPath { Join-Path $TestDrive 'gameplay-bot.json' }
    }

    It 'keeps Stackables Only enabled after saving and reopening the config' {
        $saved = Save-DuneBotConfig -Incoming @{ stackables_only = $true }
        $saved['stackables_only'] | Should -BeTrue

        $onDisk = Get-Content -LiteralPath (Get-DuneBotConfigPath) -Raw | ConvertFrom-Json
        $onDisk.sane_defaults_revision | Should -Be 3
        $onDisk.stackables_only | Should -BeTrue

        $reloaded = Read-DuneBotConfig
        $reloaded['stackables_only'] | Should -BeTrue
    }
}

Describe 'Market Bot catalog coverage' -Tag 'MarketBot' {
    BeforeAll {
        Import-DstLib 'Gameplay.ps1'
    }

    BeforeEach {
        Mock Get-DuneBotMaskCachePath { Join-Path $TestDrive 'market-masks.json' }
    }

    It 'adds refreshed catalog items to an existing world without overriding observed categories' {
        $path = Get-DuneBotMaskCachePath
        $prior = '{"stone":{"mask":42,"depth":2},"scouthelmet":{"mask":0,"depth":3},"uncategorized":{"mask":0,"depth":0}}'
        Set-Content -LiteralPath $path -Value $prior
        $cache = Read-DuneBotMaskCache
        $cache['stone'].mask | Should -Be 42
        $cache['scouthelmet'].depth | Should -Be 3
        $cache.ContainsKey('uncategorized') | Should -BeFalse
        $cache['glacialice'].mask | Should -Be 84082688
        $cache['polarcapcomponent1'].mask | Should -Be 84017152
        Get-Content -LiteralPath $path | Should -Be $prior
    }

    It 'lists newer resources, schematics and the valid zero-mask scout helmet category' {
        $cfg = Get-DuneBotConfigDefaults
        $cfg.disabled_items = @('PolarCapComponent1')
        $cache = Read-DuneBotMaskCache
        $candidates = Resolve-DuneBotListingCandidates -Snapshot @{} -Cfg $cfg -MaskCache $cache
        $ice = $candidates | Where-Object template_id -eq 'GlacialIce'
        $ice.stack_max | Should -Be 500
        $candidates.template_id | Should -Contain 'BuggyMining_Polarcap_6_Schematic'
        $candidates.template_id | Should -Not -Contain 'PolarCapComponent1'
        $candidates.template_id | Should -Not -Contain 'B1C4_CryoAmmo'
        $helmet = $candidates | Where-Object template_id -eq 'Combat_Light_SpiceMask'
        $helmet.category_mask | Should -Be 0
        $helmet.category_depth | Should -Be 3
    }
}
