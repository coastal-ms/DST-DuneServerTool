BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Config.ps1'
    Import-DstLib 'GameConfig.ps1'
    Import-DstLib 'Gameplay.ps1'
    Import-DstLib 'GameplayWorld.ps1'
    Import-DstLib 'Landsraad.ps1'
    Import-DstLib 'NextGenGameConfig.ps1'
    function Invoke-V6Ssh { param($Ip, $Cmd, $StdinData, $TimeoutSec) throw 'Unexpected unmocked SSH call.' }
    function Invoke-DuneNextGenRequest { param($Action, $ExpectedWorld, $Payload) throw 'Unexpected unmocked NextGen request.' }
    $script:Section = '/Script/DuneSandbox.LandsraadSettings'
    $script:CurrentDefaults = "[$script:Section]`n" + 'DedicatedServerData=(m_TaskGoalAmount=70000,m_LandsraadContractsAbandonCooldownSeconds=3600,m_NumberOfWeeksTermRetention=4,m_TermStartedMessage=(Name="Default"),m_BoardLayouts=((Houses=2)),m_ExtraNewMember=True)' + "`nListenServerData=(m_TaskGoalAmount=500)`n"
    $script:Edit = @{file='game';section=$script:Section;key='m_LandsraadContractsAbandonCooldownSeconds';value='5'}
}

Describe 'Landsraad current and legacy server structs' {
    It 'heals a current stub while preserving customized nested members' {
        $raw = "[$script:Section]`n" + 'DedicatedServerData=(m_TaskGoalAmount=12000,m_TermStartedMessage=(Name="Custom, with commas"))'
        $updates = @(Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit) -DefaultsRaw $script:CurrentDefaults)
        $updates[0].value | Should -Match 'm_TaskGoalAmount=12000'
        $updates[0].value | Should -Match 'm_TermStartedMessage=\(Name="Custom, with commas"\)'
        $updates[0].value | Should -Match 'm_BoardLayouts=\(\(Houses=2\)\)'
        $updates[0].value | Should -Match 'm_ExtraNewMember=True'
    }
    It 'seeds a complete current box from game defaults' {
        $updates = @(Convert-DuneStructUpdates -Raw '' -Updates @($script:Edit) -DefaultsRaw $script:CurrentDefaults)
        $updates.Count | Should -Be 1
        $updates[0].key | Should -Be 'DedicatedServerData'
        $updates[0].value | Should -Match 'm_LandsraadContractsAbandonCooldownSeconds=5'
        $updates[0].value | Should -Match 'm_BoardLayouts=\(\(Houses=2\)\)'
        $updates[0].value | Should -Match 'm_ExtraNewMember=True'
        $updates[0].value | Should -Not -Match 'm_TaskGoalAmount=500[,)]'
    }
    It 'preserves legacy nested customizations and the original legacy box' {
        $raw = "[$script:Section]`n" + 'Data=(m_TaskGoalAmount=12000,m_TermStartedMessage=(Name="Custom, message"),m_BoardLayouts=((Houses=9)),m_UnknownCustom=(Nested=(Value=7)))' + "`nListenServerData=(m_TaskGoalAmount=500)`n"
        $updates = @(Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit) -DefaultsRaw $script:CurrentDefaults)
        $out = ConvertTo-DuneIniManaged -Raw $raw -Updates $updates -QuotedKeys @{}
        $doc = ConvertFrom-DuneIniDoc -Raw $out
        $box = Get-DuneStructBlobFromDoc -Doc $doc -Section $script:Section -StructKey 'DedicatedServerData'
        $box | Should -Match 'm_TaskGoalAmount=12000'
        $box | Should -Match 'm_TermStartedMessage=\(Name="Custom, message"\)'
        $box | Should -Match 'm_BoardLayouts=\(\(Houses=9\)\)'
        $box | Should -Match 'm_UnknownCustom=\(Nested=\(Value=7\)\)'
        $box | Should -Match 'm_ExtraNewMember=True'
        (Get-DuneStructBlobFromDoc -Doc $doc -Section $script:Section -StructKey 'Data') | Should -Match 'm_TaskGoalAmount=12000'
        (Get-DuneStructBlobFromDoc -Doc $doc -Section $script:Section -StructKey 'ListenServerData') | Should -Be '(m_TaskGoalAmount=500)'
    }
    It 'prefers the current box when both formats are present' {
        $raw = "[$script:Section]`nData=(m_TaskGoalAmount=111)`nDedicatedServerData=(m_TaskGoalAmount=222)`n"
        (Get-DuneIniEffectiveByKey -Raw $raw).m_TaskGoalAmount | Should -Be '222'
        $updates = @(Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit) -DefaultsRaw $script:CurrentDefaults)
        $updates[0].key | Should -Be 'DedicatedServerData'
        $updates[0].value | Should -Match 'm_TaskGoalAmount=222'
    }
    It 'uses legacy defaults on an older installed game' {
        $raw = "[$script:Section]`nData=(m_TaskGoalAmount=111)`nDedicatedServerData=(m_TaskGoalAmount=222)`n"
        $defaults = "[$script:Section]`nData=(m_TaskGoalAmount=70000)`n"
        $updates = @(Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit) -DefaultsRaw $defaults)
        $updates[0].key | Should -Be 'Data'
        $updates[0].value | Should -Match 'm_TaskGoalAmount=111'
    }
    It 'retains existing legacy format when defaults are unavailable' {
        $raw = "[$script:Section]`nData=(m_TaskGoalAmount=111)`n"
        $updates = @(Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit))
        $updates[0].key | Should -Be 'Data'
        (Get-DuneIniEffectiveByKey -Raw $raw).m_TaskGoalAmount | Should -Be '111'
    }
    It 'fails closed for a malformed legacy box during migration' {
        $raw = "[$script:Section]`nData=(m_TermStartedMessage=(Name=Broken)`n"
        { Convert-DuneStructUpdates -Raw $raw -Updates @($script:Edit) -DefaultsRaw $script:CurrentDefaults } | Should -Throw '*Malformed Landsraad*'
    }
    It 'reads the current box in the Gameplay Admin summary' {
        Mock Resolve-DuneGameConfigPaths { @{game='/config/UserGame.ini'} }
        Mock Invoke-V6Ssh { "[/Script/Other]`nData=(m_TaskGoalAmount=999)`n[/Script/DuneSandbox.LandsraadSettings]`nData=(m_TaskGoalAmount=111)`nDedicatedServerData=(m_TaskGoalAmount=222)`n" }
        $result = Get-DuneLandsraadIniSettings -Ip 'fixture'
        $result.ok | Should -BeTrue
        ($result.settings | Where-Object key -eq 'm_TaskGoalAmount').value | Should -Be '222'
    }
}
Describe 'Landsraad production save defaults guard' {
    It 'requires a fresh defaults read and never writes after a failed lookup' {
        Mock Get-DuneGameConfigDefaults { throw 'No running pod' }
        Mock Invoke-V6Ssh { throw 'Unexpected write or read after missing defaults' }
        { Save-DuneGameConfig -Ip 'test-host' -Updates @($script:Edit) -ResolvedPaths @{game='/game';engine='/engine';authoritative=$true} } | Should -Throw '*No INI files were changed*'
        Assert-MockCalled Get-DuneGameConfigDefaults -Times 1 -Exactly -ParameterFilter { $Force -and $Ip -eq 'test-host' }
        Assert-MockCalled Invoke-V6Ssh -Times 0 -Exactly
    }
    It 'rejects readable defaults that omit the Landsraad struct before writing' {
        Mock Get-DuneGameConfigDefaults { @{game='[/Script/Other]';engine=''} }
        Mock Invoke-V6Ssh { throw 'Unexpected write' }
        { Save-DuneGameConfig -Ip 'test-host' -Updates @($script:Edit) -ResolvedPaths @{game='/game';engine='/engine';authoritative=$true} } | Should -Throw '*no Landsraad struct*'
        Assert-MockCalled Invoke-V6Ssh -Times 0 -Exactly
    }
}
Describe 'Landsraad current-default production write' {
    It 'migrates the reported four-member legacy line using fresh defaults and preserves complete members' {
        $script:ReportedRaw = "[$script:Section]`nData=(m_TaskGoalAmount=55000,m_LandsraadContractsAbandonCooldownSeconds=5,m_LandsraadContractsMaxActiveAmount=3,m_LandsraadContractsPerVotingBlock=8)`n"
        $script:CapturedWrite = ''
        Mock Get-DuneGameConfigDefaults { @{game=$script:CurrentDefaults;engine=''} }
        Mock Invoke-V6Ssh {
            if ($StdinData) {
                $script:CapturedWrite = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($StdinData))
                return Get-DuneGameConfigTextSha256 -Value $script:CapturedWrite
            }
            return $script:ReportedRaw
        }
        Save-DuneGameConfig -Ip 'test-host' -Updates @($script:Edit) -ResolvedPaths @{game='/game';engine='/engine';authoritative=$true;source='test'}
        $script:CapturedWrite | Should -Match 'DedicatedServerData='
        $script:CapturedWrite | Should -Match 'm_TaskGoalAmount=55000'
        $script:CapturedWrite | Should -Match 'm_LandsraadContractsAbandonCooldownSeconds=5'
        $script:CapturedWrite | Should -Match 'm_BoardLayouts=\(\(Houses=2\)\)'
        $script:CapturedWrite | Should -Match 'm_ExtraNewMember=True'
        Assert-MockCalled Get-DuneGameConfigDefaults -Times 1 -Exactly -ParameterFilter { $Force }
    }
}

Describe 'Landsraad saves on the selected NextGen world' {
    BeforeEach {
        $script:World = 'sh-abc-fixtur'
        $script:LegacyLine = 'Data=(m_TaskGoalAmount=57000,m_LandsraadContractsAbandonCooldownSeconds=10,m_LandsraadContractsPerVotingBlock=12)'
        $script:Snapshot = @{revision='reviewed';files=@{game="[$script:Section]`n$script:LegacyLine`n[Unrelated]`nKeep=7`n";engine=''}}
        Mock Invoke-DuneNextGenRequest {
            switch ($Action) {
                'ini-read' { return $script:Snapshot }
                'ini-defaults' { return @{defaults=@{game=$script:CurrentDefaults}} }
                'ini-write' {
                    $Payload.revision | Should -Be 'reviewed'
                    return @{files=$Payload.files;backup='previous-ini'}
                }
                default { throw "Unexpected NextGen request: $Action" }
            }
        }
    }

    It 'writes the reviewed count and cooldown to the installed DedicatedServerData struct' {
        $edits = @(
            @{file='game';section=$script:Section;key='m_LandsraadContractsAbandonCooldownSeconds';value='10'}
            @{file='game';section=$script:Section;key='m_LandsraadContractsPerVotingBlock';value='12'}
        )
        $saved = Save-DuneNextGenIniUpdates -World $script:World -Updates $edits
        $doc = ConvertFrom-DuneIniDoc -Raw $saved.game.raw
        $struct = Get-DuneStructBlobFromDoc -Doc $doc -Section $script:Section -StructKey 'DedicatedServerData'
        $struct | Should -Match 'm_TaskGoalAmount=57000'
        $struct | Should -Match 'm_LandsraadContractsAbandonCooldownSeconds=10'
        $struct | Should -Match 'm_LandsraadContractsPerVotingBlock=12'
        $struct | Should -Match 'm_BoardLayouts=\(\(Houses=2\)\)'
        (Get-DuneIniEffective -Raw $saved.game.raw)['Unrelated||Keep'] | Should -Be '7'
        $saved.game.raw | Should -Match ([regex]::Escape($script:LegacyLine))
        $saved.backup | Should -Be 'previous-ini'
        $saved.ContainsKey('landsraadGoalApply') | Should -BeFalse
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 0 -Exactly -ParameterFilter { $Action -eq 'db-query' }
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter { $Action -eq 'ini-defaults' -and $ExpectedWorld -eq $script:World }
    }

    It 'applies an explicit saved goal to the current term in the same world' {
        $edit = @{file='game';section=$script:Section;key='m_TaskGoalAmount';value='5000'}
        Mock Invoke-DuneNextGenRequest {
            @{query=@{ok=$true;columns=@('term_id','updated');rows=,@('12','25');rowCount=1}}
        } -ParameterFilter { $Action -eq 'db-query' }

        $saved = Save-DuneNextGenIniUpdates -World $script:World -Updates @($edit)

        $saved.game.effectiveByKey.m_TaskGoalAmount | Should -Be '5000'
        $saved.landsraadGoalApply.term_id | Should -Be 12
        $saved.landsraadGoalApply.updated | Should -Be 25
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter {
            $Action -eq 'db-query' -and $ExpectedWorld -eq $script:World -and -not $Payload.readOnly -and
            $Payload.sql -match 'landsraad_load_current_term' -and $Payload.sql -match 'SET goal_amount = 5000::int'
        }
    }

    It 'reports a failed current-term apply without discarding the saved goal' {
        $edit = @{file='game';section=$script:Section;key='m_TaskGoalAmount';value='5000'}
        Mock Invoke-DuneNextGenRequest { throw 'Database unavailable' } -ParameterFilter { $Action -eq 'db-query' }

        $saved = Save-DuneNextGenIniUpdates -World $script:World -Updates @($edit)

        $saved.ok | Should -BeTrue
        $saved.game.effectiveByKey.m_TaskGoalAmount | Should -Be '5000'
        $saved.landsraadGoalApply.ok | Should -BeFalse
        $saved.landsraadGoalApply.error | Should -Match 'Database unavailable'
    }

    It 'defers the current-term update when the battlegroup is stopped and applies the matching saved goal after startup' {
        $script:Snapshot.stopped = $true
        $edit = @{file='game';section=$script:Section;key='m_TaskGoalAmount';value='5000'}
        $saved = Save-DuneNextGenIniUpdates -World $script:World -Updates @($edit)
        $saved.landsraadGoalApply.deferredGoal | Should -Be '5000'
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 0 -Exactly -ParameterFilter { $Action -eq 'db-query' }

        $script:Snapshot.files.game = $saved.game.raw
        Mock Get-DuneNextGenIniSnapshot { $script:Snapshot }
        Mock Invoke-DuneNextGenRequest {
            @{query=@{ok=$true;columns=@('term_id','updated');rows=,@('12','25');rowCount=1}}
        } -ParameterFilter { $Action -eq 'db-query' }
        $done = Complete-DuneNextGenLandsraadGoal -World $script:World -ExpectedGoal $saved.landsraadGoalApply.deferredGoal
        $done.updated | Should -Be 25
        (Complete-DuneNextGenLandsraadGoal -World $script:World -ExpectedGoal '70000').ok | Should -BeFalse
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter { $Action -eq 'db-query' }
    }

    It 'leaves live targets alone if the saved INI does not match the requested write' {
        $edit = @{file='game';section=$script:Section;key='m_TaskGoalAmount';value='5000'}
        Mock Invoke-DuneNextGenRequest { $script:Snapshot } -ParameterFilter { $Action -eq 'ini-write' }

        { Save-DuneNextGenIniUpdates -World $script:World -Updates @($edit) } | Should -Throw '*Could not verify*'
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 0 -Exactly -ParameterFilter { $Action -eq 'db-query' }
    }

    It 'leaves the saved configuration intact when installed defaults are unavailable' {
        Mock Invoke-DuneNextGenRequest { throw 'No readable defaults' } -ParameterFilter { $Action -eq 'ini-defaults' }
        { Save-DuneNextGenIniUpdates -World $script:World -Updates @($script:Edit) } | Should -Throw '*No INI files were changed*'
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 0 -Exactly -ParameterFilter { $Action -eq 'ini-write' }
    }

    It 'leaves the saved configuration intact when the installed defaults omit Landsraad' {
        Mock Invoke-DuneNextGenRequest { @{defaults=@{game='[Unrelated]'}} } -ParameterFilter { $Action -eq 'ini-defaults' }
        { Save-DuneNextGenIniUpdates -World $script:World -Updates @($script:Edit) } | Should -Throw '*contain no Landsraad struct*'
        Assert-MockCalled Invoke-DuneNextGenRequest -Times 0 -Exactly -ParameterFilter { $Action -eq 'ini-write' }
    }
}
