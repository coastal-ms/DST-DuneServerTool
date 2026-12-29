BeforeAll {
    . (Join-Path $PSScriptRoot '_TestHelpers.ps1')
    Import-DstLib 'Config.ps1'
    Import-DstLib 'GameConfig.ps1'
    Import-DstLib 'Landsraad.ps1'
    Import-DstLib 'NextGenGameConfig.ps1'
    $script:ReadActualGameConfig = (Get-Command Get-DuneGameConfig).ScriptBlock
    function Invoke-V6Ssh { param($Ip,$Cmd,$StdinData,$TimeoutSec) throw 'Unmocked SSH' }
    function Register-DuneRoute {
        param($Method, $Path, $Handler, [switch]$LocalOnly)
        if ($Method -eq 'PUT' -and $Path -eq '/api/gameconfig') { $script:ClearRouteHandler = $Handler }
        if ($Method -eq 'PUT' -and $Path -eq '/api/gameconfig/retail-startup-sync') { $script:StartupSyncHandler = $Handler }
        if ($Method -eq 'PUT' -and $Path -eq '/api/gameconfig/client/lab') { $script:LabLocalHandler = $Handler; $script:LabLocalOnly = $LocalOnly }
        if ($Method -eq 'PUT' -and $Path -eq '/api/gameconfig/client/apply') { $script:ClientApplyHandler = $Handler; $script:ClientApplyLocalOnly = $LocalOnly }
        if ($Method -eq 'GET' -and $Path -eq '/api/gameconfig/time-of-day') { $script:TwilightReadHandler = $Handler }
        if ($Method -eq 'POST' -and $Path -eq '/api/gameconfig/time-of-day/stage') { $script:TwilightStageHandler = $Handler }
        if ($Method -eq 'POST' -and $Path -eq '/api/gameconfig/time-of-day/restore') { $script:TwilightRestoreHandler = $Handler }
    }
    function Get-DuneSelectedNextGenWorld { param($Request) '' }
    function Invoke-WithDuneLock { param($Name, $Script) & $Script }
    function Invoke-DuneNextGenRequest { param($Action, $ExpectedWorld, $Payload) throw 'Unmocked NextGen request' }
    function Get-DuneGameConfigContext { @{ ok=$true; ip='192.0.2.1' } }
    function Test-DunePlayerGuard { param($Req,$Res,$Ip) $true }
    function Write-DuneJson { param($Response,$Body) }
    function Write-DuneError { param($Response,$Status,$Message) throw $Message }
    . (Join-Path (Get-DstRepoRoot) 'app/server/routes/GameConfig.ps1')
}

Describe 'Client INIs on the selected NextGen target' {
    It 'loads structured defaults from NextGen and saves only to the local client' {
        $script:ClientApplyLocalOnly | Should -BeTrue
        Mock Get-DuneSelectedNextGenWorld { 'sh-f9230538a63a2b3d-gkoayg' }
        Mock Invoke-DuneNextGenRequest { @{defaults=@{game='selected world defaults'}} }
        Mock Get-DuneGameConfigContext { throw 'Legacy VM lookup would target the wrong server' }
        Mock Save-DuneGameConfigClient { @{applied=1} }
        Mock Get-DuneGameConfigClient { @{} }
        & $script:ClientApplyHandler $null $null @{} @{dir='fixture';updates=@(
            @{key='DST.SpiceStartup.DeepDesert.Large.Max';value='2'}
        )}
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly -ParameterFilter {
            $Action -eq 'ini-defaults' -and $ExpectedWorld -eq 'sh-f9230538a63a2b3d-gkoayg'
        }
        Should -Invoke Get-DuneGameConfigContext -Times 0 -Exactly
        Should -Invoke Save-DuneGameConfigClient -Times 1 -Exactly -ParameterFilter {
            $Dir -eq 'fixture' -and $DefaultsRaw -eq 'selected world defaults'
        }
    }
}

Describe 'Twilight on the selected NextGen target' {
    It 'reads, stages, and restores the saved cycle using only the selected world INIs' {
        $script:twilightFixture = @{revision='fixture'; files=@{game="[Unrelated]`nKeep=7`n";engine=''}}
        Mock Get-DuneSelectedNextGenWorld { 'sh-f9230538a63a2b3d-gkoayg' }
        Mock Get-DuneGameConfigContext { throw 'Unexpected legacy server lookup' }
        Mock Write-DuneJson { $script:twilightResponse = $Body }
        Mock Invoke-DuneNextGenRequest {
            if ($Action -eq 'ini-write') {
                $Payload.revision | Should -Be 'fixture'
                @($Payload.files.Keys) | Should -Be @('game')
                $script:twilightFixture.files.game = $Payload.files.game
                return $script:twilightFixture + @{backup='fixture-ini-backup'}
            }
            $Action | Should -Be 'ini-read'
            $script:twilightFixture
        }
        & $script:TwilightStageHandler $null $null @{} @{candidate='18.0'}
        $script:twilightResponse.restartRequired | Should -BeTrue
        $script:twilightResponse.backup | Should -Be 'fixture-ini-backup'
        & $script:TwilightReadHandler $null $null @{} $null
        $script:twilightResponse.current.candidate | Should -Be '18.0'
        & $script:TwilightRestoreHandler $null $null @{} $null
        $script:twilightResponse.restored | Should -BeTrue
        & $script:TwilightReadHandler $null $null @{} $null
        $script:twilightResponse.current.startTime | Should -BeNullOrEmpty
        (Get-DuneIniEffective -Raw $script:twilightFixture.files.game)['Unrelated||Keep'] | Should -Be '7'
        Should -Invoke Invoke-DuneNextGenRequest -Times 6 -Exactly -ParameterFilter {$ExpectedWorld -eq 'sh-f9230538a63a2b3d-gkoayg'}
        Should -Invoke Get-DuneGameConfigContext -Times 0 -Exactly
        { & $script:TwilightStageHandler $null $null @{} @{candidate='2.4'} } | Should -Throw '*Candidate must be one of*'
    }
}

Describe 'Land-claim timer on the selected NextGen target' {
    It 'stages and removes the same timer block without a legacy VM lookup' {
        $script:timerFixture = @{revision='fixture';files=@{game="[Unrelated]`nKeep=7`n";engine=''}}
        Mock Resolve-DuneGameConfigPaths { throw 'Unexpected legacy server lookup' }
        Mock Resolve-DuneGameConfigClientDir { 'TestDrive:/no-local-game' }
        Mock Get-DuneGameConfigClient { @{raw='';exists=$false;dirExists=$false} }
        Mock Invoke-DuneNextGenRequest {
            if ($Action -eq 'ini-write') {
                $script:timerFixture.files.game = $Payload.files.game
                return $script:timerFixture + @{backup='fixture-ini-backup'}
            }
            $Action | Should -Be 'ini-read'
            $script:timerFixture
        }
        $world = 'sh-f9230538a63a2b3d-gkoayg'
        $saved = Set-DuneLandclaimTimer -World $world -Enabled $true -Seconds '90'
        $saved.server.formattedOk | Should -BeTrue
        $saved.server.restartRequired | Should -BeTrue
        $saved.client.applied | Should -BeFalse
        $read = Get-DuneLandclaimTimer -World $world
        $read.server.seconds | Should -Be '90'
        $cleared = Set-DuneLandclaimTimer -World $world -Enabled $false -Seconds ''
        $cleared.server.hasOverrides | Should -BeFalse
        (Get-DuneIniEffective -Raw $script:timerFixture.files.game)['Unrelated||Keep'] | Should -Be '7'
        Should -Invoke Invoke-DuneNextGenRequest -Times 5 -Exactly -ParameterFilter {$ExpectedWorld -eq $world}
        Should -Invoke Resolve-DuneGameConfigPaths -Times 0 -Exactly
    }
}

Describe 'Spice field settings on the selected NextGen target' {
    It 'shows the map defaults and applies a single change against the revision it read' {
        $script:spiceFixture = @{revision='read-revision';files=@{game="[Unrelated]`nKeep=7`n";engine=''}}
        $script:spiceDefaults = "[$script:DuneGcSecSpice]`n" +
            'm_PerMapSystemSettings=(("DeepDesert_1", (m_SpiceFieldTypeSettings=(((Name="Large"), (MaxGloballyPrimed=1,MaxGloballyActive=2))))))'
        Mock Get-DuneGameConfig { throw 'Unexpected legacy VM lookup' }
        Mock Invoke-DuneNextGenRequest {
            if ($Action -eq 'ini-defaults') { return @{defaults=@{game=$script:spiceDefaults}} }
            if ($Action -eq 'ini-write') {
                $Payload.revision | Should -Be 'read-revision'
                $script:spiceFixture.files.game = $Payload.files.game
                return $script:spiceFixture + @{backup='fixture-ini-backup'}
            }
            $Action | Should -Be 'ini-read'
            $script:spiceFixture
        }
        $world = 'sh-f9230538a63a2b3d-gkoayg'
        $before = Get-DuneRetailSpicefieldRows -World $world
        ($before.rows | Where-Object spicefield_type_id -eq 9203).max_globally_active | Should -Be 2
        $saved = Set-DuneRetailSpicefieldRow -World $world -TypeId 9203 -MaxActive 3 -MaxPrimed 1
        $saved.max_globally_active | Should -Be 3
        $saved.max_globally_primed | Should -Be 1
        (Get-DuneIniEffective -Raw $script:spiceFixture.files.game)['Unrelated||Keep'] | Should -Be '7'
        Should -Invoke Get-DuneGameConfig -Times 0 -Exactly
    }
}

Describe 'Lab local destination approval' {
    BeforeEach {
        Mock Save-DuneGameConfigClient { @{ok=$true;applied=1} }
        Mock Get-DuneGameConfigClient { @{game=@{effective=@{'Manual||Chosen'='2';'Manual||Unselected'='7'}};engine=@{effective=@{}}} }
    }
    It 'supplies complete defaults to read-only Lab preflight without fetching a client save result' {
        Mock Get-DuneGameConfigDefaults { @{game='complete verified defaults'} }
        & $script:LabLocalHandler $null $null @{} @{approved=$true;validateOnly=$true;updates=@(
            @{file='game';section=$script:DuneGcSecSpice;key='DST.SpiceStartup.DeepDesert.Large.Max';value='2'}
        )}
        Should -Invoke Save-DuneGameConfigClient -Times 1 -Exactly -ParameterFilter { $ValidateOnly -and $ReviewedRaw -and $DefaultsRaw -eq 'complete verified defaults' }
        Should -Invoke Get-DuneGameConfigClient -Times 0
    }
    It 'requires the local-only route and explicit approval before writing player files' {
        $script:LabLocalOnly | Should -BeTrue
        { & $script:LabLocalHandler $null $null @{} @{updates=@(@{file='game';section='Building';key='DoorTime';value='3'})} } | Should -Throw '*approve*'
        Should -Invoke Save-DuneGameConfigClient -Times 0
        & $script:LabLocalHandler $null $null @{} @{approved=$true;updates=@(@{file='game';section='Building';key='DoorTime';value='3'})}
        Should -Invoke Save-DuneGameConfigClient -Times 1 -ParameterFilter { $ReviewedRaw -and $Updates[0].key -eq 'DoorTime' }
    }
}

Describe 'Single winner comparison response' {
    It 'returns the complete local snapshot after writing only the chosen target' {
        Mock Save-DuneGameConfigClient { @{ok=$true;applied=1} }
        Mock Get-DuneGameConfigClient { @{game=@{effective=@{'Manual||Chosen'='2';'Manual||Unselected'='7'}};engine=@{effective=@{}}} }
        Mock Write-DuneJson { $script:ComparisonResponse=$Body }
        & $script:LabLocalHandler $null $null @{} @{approved=$true;updates=@(@{file='game';section='Manual';key='Chosen';value='2'})}
        Should -Invoke Save-DuneGameConfigClient -Times 1 -Exactly -ParameterFilter { $ReviewedRaw -and $Updates.Count -eq 1 -and $Updates[0].key -eq 'Chosen' }
        $script:ComparisonResponse.applied | Should -Be 1
        $script:ComparisonResponse.client.game.effective['Manual||Chosen'] | Should -Be '2'
        $script:ComparisonResponse.client.game.effective['Manual||Unselected'] | Should -Be '7'
    }
}

Describe 'Clearing server INI scalar overrides' {
    BeforeEach {
        Mock Resolve-DunePersistentGameConfigPaths { $null }
        $script:SavedClearUpdates = @()
        Mock Save-DuneGameConfigLocked { $script:SavedClearUpdates = $Updates }
        Mock Get-DuneGameConfig { @{source='installed';game=@{};engine=@{}} }
        Mock Save-DuneGameConfigClient { throw 'Server save must not write local player INIs' }
        Mock Set-DuneLandsraadCurrentTermGoal { throw 'Unexpected current-term goal update' }
    }

    It 'applies the saved Windows Kubernetes House goal to the current term after saving' {
        Mock Write-DuneJson { $script:GoalSaveResponse = $Body }
        Mock Set-DuneLandsraadCurrentTermGoal {
            $script:SavedClearUpdates[0].key | Should -Be 'm_TaskGoalAmount'
            @{ok=$true;term_id=12;goal_amount=5500;updated=25}
        }

        & $script:ClearRouteHandler $null $null @{} @{updates=@{m_TaskGoalAmount='5500'}}

        Should -Invoke Set-DuneLandsraadCurrentTermGoal -Times 1 -Exactly -ParameterFilter { $Ip -eq '192.0.2.1' -and !$World -and $Goal -eq 5500 }
        $script:GoalSaveResponse.landsraadGoalApply.goal_amount | Should -Be 5500
    }

    It 'persists landclaim inheritance with the resolved map values through the save and migration paths' {
        $segments = '(((Name="HaggaBasin"), 24), ((Name="PolarCap_1"), 24), ((Name="DeepDesert"), 24), ((Name="OtherMap"), 7))'
        $inherited = 'HaggaBasin:24,PolarCap_1:24,DeepDesert:24'
        & $script:ClearRouteHandler $null $null @{} @{updates=@{
            m_MaxNumLandclaimSegments = '24'
            m_MaxLandclaimSegmentsPerMap = $segments
            InheritedLandclaimSegments = $inherited
        }}
        Should -Invoke Save-DuneGameConfigLocked -Times 1 -Exactly
        $serverRaw = ConvertTo-DuneIniManaged -Raw "[Unrelated]`nKeep=7" -Updates $script:SavedClearUpdates
        $server = Get-DuneIniEffective -Raw $serverRaw
        $server['/Script/DuneSandbox.BuildingSettings||m_MaxLandclaimSegmentsPerMap'] | Should -BeExactly $segments
        $server['DST.LandclaimSegments||InheritedLandclaimSegments'] | Should -BeExactly $inherited
        $server['Unrelated||Keep'] | Should -Be '7'
        $migrated = Get-DuneGameConfigMigrationUpdates -GameRaw $serverRaw -EngineRaw ''
        ($migrated | Where-Object key -eq 'InheritedLandclaimSegments').value | Should -BeExactly $inherited
        Should -Invoke Set-DuneLandsraadCurrentTermGoal -Times 0 -Exactly
        Should -Invoke Save-DuneGameConfigClient -Times 0
    }

    It 'removes a cleared curated CVar through the real save route' -ForEach @(
        @{ value='' }, @{ value='   ' }, @{ value=$null }
    ) {
        & $script:ClearRouteHandler $null $null @{} @{updates=@{'Dune.GlobalMiningOutputMultiplier'=$value}}
        $script:SavedClearUpdates.Count | Should -Be 1
        $script:SavedClearUpdates[0].remove | Should -BeTrue
        Should -Invoke Save-DuneGameConfigClient -Times 0
    }

    It 'removes cleared Experimental Lab CVars and raw INI entries' -ForEach @(
        @{ file='engine'; section='ConsoleVariables'; key='Dune.GlobalVehicleMiningOutputMultiplier' },
        @{ file='game'; section='ManualSection'; key='ManualTestKey' }
    ) {
        & $script:ClearRouteHandler $null $null @{} @{updates=@(@{file=$file;section=$section;key=$key;value=''})}
        $script:SavedClearUpdates[0].remove | Should -BeTrue
        $script:SavedClearUpdates[0].file | Should -Be $file
        Should -Invoke Save-DuneGameConfigClient -Times 0
    }

    It 'honors an explicit raw removal and preserves zero as a real value' {
        & $script:ClearRouteHandler $null $null @{} @{updates=@(
            @{file='engine';section='ConsoleVariables';key='Dune.GlobalMiningOutputMultiplier';value='2';remove=$true},
            @{file='engine';section='ConsoleVariables';key='Dune.GlobalVehicleMiningOutputMultiplier';value='0'}
        )}
        $script:SavedClearUpdates[0].remove | Should -BeTrue
        $script:SavedClearUpdates[1].remove | Should -BeFalse
    }

    It 'writes an explicitly supplied Funcom default instead of removing the entry' {
        & $script:ClearRouteHandler $null $null @{} @{updates=@{'Dune.GlobalMiningOutputMultiplier'='1.0'}}
        $script:SavedClearUpdates[0].value | Should -Be '1.0'
        $script:SavedClearUpdates[0].remove | Should -BeFalse
    }

    It 'uses the same clear and zero semantics for an actual Experimental Lab catalog key' {
        $key = @(Get-DuneAdvancedCvarCatalog)[0].key
        & $script:ClearRouteHandler $null $null @{} @{updates=@{"$key"=''} }
        $script:SavedClearUpdates[0].remove | Should -BeTrue
        & $script:ClearRouteHandler $null $null @{} @{updates=@{"$key"='0'} }
        $script:SavedClearUpdates[0].remove | Should -BeFalse
        $script:SavedClearUpdates[0].value | Should -Be '0'
    }

    It 'clears a structured member without substituting a default or deleting sibling customizations' {
        $section = '/Script/DuneSandbox.LandsraadSettings'
        $folded = @(Convert-DuneStructUpdates -Raw "[$section]`nData=(m_TaskGoalAmount=600,ManualSibling=77)" -Updates @(
            @{file='game';section=$section;key='m_TaskGoalAmount';value='';remove=$true}
        ))
        $folded[0].value | Should -Not -Match 'm_TaskGoalAmount='
        $folded[0].value | Should -Match 'ManualSibling=77'
    }

    It 'reads manual changes from an established authoritative file without replaying an older PVC' {
        Mock Invoke-V6Ssh {
            param($Ip,$Cmd)
            if ($Cmd -match 'curGame=') { return 'stale' }
            if ($Cmd -match "cat '.*/UserGame.ini'") { return '[ManualGame]' }
            if ($Cmd -match "cat '.*/UserEngine.ini'") { return "[ConsoleVariables]`nManualTest=2.5" }
            throw 'Reading manually changed authoritative INIs must not migrate or write anything.'
        }
        $actual = & $script:ReadActualGameConfig -Ip '192.0.2.1'
        $actual.engine.effectiveByKey.ManualTest | Should -Be '2.5'
        $actual.engine.effectiveByKey.ContainsKey('Dune.GlobalMiningOutputMultiplier') | Should -BeFalse
        Should -Invoke Invoke-V6Ssh -Times 0 -ParameterFilter { $StdinData -or $Cmd -match 'tee |install |ls -t' }
    }

    It 'rebuilds startup commands from present values including explicit defaults, omitting cleared entries' {
        Mock Get-DuneGameConfig { @{engine=@{effectiveByKey=@{
            'Dune.GlobalMiningOutputMultiplier'='1.0'
            'Dune.GlobalVehicleMiningOutputMultiplier'=''
            'dw.FuelBurningMultiplier'='0'
        }}} }
        Mock Set-DuneStartupConsoleVariableOverrides {
            $Values.ContainsKey('Dune.GlobalVehicleMiningOutputMultiplier') | Should -BeFalse
            $Values['Dune.GlobalMiningOutputMultiplier'] | Should -Be '1.0'
            $Values['dw.FuelBurningMultiplier'] | Should -Be '0'
            @{Success=$true}
        }
        $null = Sync-DuneStartupConsoleVariableOverrides -Ip '192.0.2.1'
        Should -Invoke Set-DuneStartupConsoleVariableOverrides -Times 1
    }

    It 'deletes all duplicate assignments while preserving manual siblings and other sections' {
        $raw = "[ConsoleVariables]`nDune.GlobalMiningOutputMultiplier=2`nManualOther=7`n[ConsoleVariables]`nDune.GlobalMiningOutputMultiplier=3`n[Unrelated]`nManualElsewhere=9`n"
        $out = ConvertTo-DuneIniManaged -Raw $raw -Updates @(
            @{section='ConsoleVariables';key='Dune.GlobalMiningOutputMultiplier';value=''}
        ) -QuotedKeys @{}
        $effective = Get-DuneIniEffective -Raw $out
        $effective.ContainsKey('ConsoleVariables||Dune.GlobalMiningOutputMultiplier') | Should -BeFalse
        $effective['ConsoleVariables||ManualOther'] | Should -Be '7'
        $effective['Unrelated||ManualElsewhere'] | Should -Be '9'
        # A later unrelated save must not resurrect the removed assignment.
        $again = ConvertTo-DuneIniManaged -Raw $out -Updates @(@{section='ConsoleVariables';key='ManualOther';value='8'}) -QuotedKeys @{}
        (Get-DuneIniEffective -Raw $again).ContainsKey('ConsoleVariables||Dune.GlobalMiningOutputMultiplier') | Should -BeFalse
    }
}

Describe 'Management toggle on the selected NextGen target' {
    BeforeEach {
        Mock Get-DuneSelectedNextGenWorld { 'sh-f9230538a63a2b3d-gkoayg' }
        Mock Start-Sleep {}
        Mock Write-DuneError { $script:startupError = @{status=$Status;message=$Message} }
        Mock Write-DuneJson { $script:startupResponse = $Body }
        $script:startupError = $null
        $script:startupResponse = $null
        $script:startupAttempts = 0
    }

    It 'keeps the confirmed request pending when the guest rejects it before acting' {
        Mock Invoke-DuneNextGenRequest {
            $script:startupAttempts++
            if ($script:startupAttempts -eq 1) { throw 'A NextGen operation is already in progress.' }
            @{enabled=$true;restartStarted=$true}
        }

        & $script:StartupSyncHandler $null $null @{} @{enabled=$true;restartConfirmed=$true}

        $script:startupResponse.restartStarted | Should -BeTrue
        $script:startupError | Should -BeNullOrEmpty
        Should -Invoke Invoke-DuneNextGenRequest -Times 2 -Exactly -ParameterFilter {
            $Action -eq 'ini-preference' -and $ExpectedWorld -eq 'sh-f9230538a63a2b3d-gkoayg' -and $Payload.restartConfirmed
        }
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'reports what to do when the conflicting operation remains busy' {
        Mock Invoke-DuneNextGenRequest { throw 'A NextGen operation is already in progress.' }

        & $script:StartupSyncHandler $null $null @{} @{enabled=$true;restartConfirmed=$true}

        $script:startupError.status | Should -Be 409
        $script:startupError.message | Should -Match 'Check Server Overview'
        Should -Invoke Invoke-DuneNextGenRequest -Times 10 -Exactly
        Should -Invoke Start-Sleep -Times 9 -Exactly
        Should -Invoke Write-DuneJson -Times 0 -Exactly
    }

    It 'does not retry when the outcome of the first request is uncertain' {
        Mock Invoke-DuneNextGenRequest { throw 'Could not reach the saved NextGen server.' }

        & $script:StartupSyncHandler $null $null @{} @{enabled=$true;restartConfirmed=$true}

        $script:startupError.message | Should -Be 'Could not reach the saved NextGen server.'
        Should -Invoke Invoke-DuneNextGenRequest -Times 1 -Exactly
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }
}
