BeforeAll {
    . "$PSScriptRoot/../app/server/HttpServer.ps1"
    . "$PSScriptRoot/../app/server/lib/RemoteIdentity.ps1"
    . "$PSScriptRoot/../app/server/lib/PortalAuth.ps1"
    . "$PSScriptRoot/../app/server/lib/RequestPrincipal.ps1"
    . "$PSScriptRoot/../app/server/lib/BackupLane.ps1"
    . "$PSScriptRoot/../app/server/lib/Capabilities.ps1"
    . "$PSScriptRoot/../app/server/lib/ApiContract.ps1"
    . "$PSScriptRoot/../app/server/lib/PlayerAccess.ps1"
    . "$PSScriptRoot/../app/server/lib/PlayersRmq.ps1"
    . "$PSScriptRoot/../app/server/lib/WorldRestart.ps1"

    . "$PSScriptRoot/../app/server/lib/Gameplay.ps1"
    . "$PSScriptRoot/../app/server/lib/PlayersWrites.ps1"
    . "$PSScriptRoot/../app/server/lib/AugmentCatalog.ps1"
    . "$PSScriptRoot/../app/server/lib/SoloCosmetics.ps1"

    function Invoke-DuneNextGenRequest { param($ExpectedWorld, $Action, $Payload) throw 'Unexpected guest request' }
    function Get-DuneNextGenProgressionTarget { param($World, $PawnId) throw 'Unexpected character lookup' }
    function Get-DuneShortClass { param($Class) $Class }
    function Test-DuneDemoRequested { $false }

    function Invoke-TestPortalRequest {
        param($Path = '/api/gameplay/players', $Method = 'GET', $ExpectedTarget = '', $Body)
        $bytes = if ($null -ne $Body) { [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress)) }
        $request = [pscustomobject]@{
            Url = [uri]("http://127.0.0.1:8123$Path")
            HttpMethod = $Method
            IsWebSocketRequest = $false
            Headers = @{'X-Forwarded-Proto' = 'https'; 'X-Dune-Server-Target' = $ExpectedTarget}
            QueryString = [Collections.Specialized.NameValueCollection]::new()
            Cookies = @{}
            RemoteEndPoint = [pscustomobject]@{Address = [Net.IPAddress]::Loopback}
            HasEntityBody = $null -ne $Body
            ContentType = 'application/json'
            ContentEncoding = [Text.Encoding]::UTF8
            InputStream = if ($bytes) { [IO.MemoryStream]::new([byte[]]$bytes) }
        }
        $response = [pscustomobject]@{
            StatusCode = 0
            ContentType = ''
            ContentLength64 = 0L
            Headers = @{}
            OutputStream = [IO.MemoryStream]::new()
        }
        Invoke-DuneContext -Ctx ([pscustomobject]@{Request = $request; Response = $response})
        return @{status = $response.StatusCode; body = [Text.Encoding]::UTF8.GetString($response.OutputStream.ToArray()) | ConvertFrom-Json}
    }
}

Describe 'Remote NextGen gameplay routing' {
    BeforeEach {
        $script:DuneApiPoolEnabled = $false
        $script:DuneRoutes = [Collections.Generic.List[object]]::new()
        $script:world = 'sh-1111111111111111-lababc'
        $script:role = 'owner'
        Mock Test-DunePortalAccountModeEnabled { $true }
        Mock Test-DuneAccountModeLaunchAccess { $false }
        Mock Get-DunePortalSessionAuth { @{ok = $true; account = @{role = $script:role; id = 'account-test'; gameCharacterId = '11'}} }
        Mock Get-DuneBackupLane { @{target = $script:world; pending = ''} }
        Mock Test-DuneWorldRestartMaintenanceActive { $false }
        Mock Test-DunePortalRequestOrigin { $true }
        Mock Invoke-DuneNextGenRequest {
            switch ($Action) {
                'players-list' { return @{players = @(@{id = 21; account_id = 11; controller_id = 31; name = 'Test character'; class = 'Mentat'})} }
                'player-admin-action' { return @{ok = $true; message = 'Command queued.'} }
                default { throw "Unexpected guest request: $Action" }
            }
        }
        Mock Get-DuneNextGenProgressionTarget { @{ok = $true; status = 'Online'} }
        . "$PSScriptRoot/../app/server/routes/GameplayPlayers.ps1"
    }

    It 'loads the live roster for a remote <Role> without a desktop cookie' -TestCases @(
        @{Role = 'owner'}, @{Role = 'admin'}
    ) {
        param($Role)
        $script:role = $Role
        $reply = Invoke-TestPortalRequest
        $reply.status | Should -Be 200
        $reply.body.source | Should -Be 'live'
        $reply.body.players[0].name | Should -Be 'Test character'
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -ceq $script:world -and $Action -eq 'players-list'
        }
    }

    It 'rejects a stale target header before reaching either backend' {
        (Invoke-TestPortalRequest -ExpectedTarget windows).status | Should -Be 409
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
    }

    It 'keeps other NextGen gameplay writes restricted to the desktop' {
        (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/rename').status | Should -Be 403
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
    }

    It 'allows a remote <Role> to refill any character on the saved NextGen target' -TestCases @(
        @{Role = 'owner'}, @{Role = 'admin'}
    ) {
        param($Role)
        $script:role = $Role
        $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/fill-water' -Body @{pawn_id = 42}
        $reply.status | Should -Be 200
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -ceq $script:world -and $Action -eq 'player-admin-action' -and
            $Payload.action -eq 'fill-water' -and $Payload.pawn -eq 42
        }
    }

    It 'allows a remote Player to refill their linked character' {
        $script:role = 'player'
        $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/fill-water' -Body @{pawn_id = 21}
        $reply.status | Should -Be 200
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -ceq $script:world -and $Action -eq 'player-admin-action' -and
            $Payload.action -eq 'fill-water' -and $Payload.pawn -eq 21
        }
    }

    It 'rejects a Player refill for <Context>' -TestCases @(
        @{Context = 'another pawn'; Body = @{pawn_id = 42}},
        @{Context = 'a supplied FLS override'; Body = @{pawn_id = 21; fls_id = 'other-player'}}
    ) {
        param($Context, $Body)
        $script:role = 'player'
        (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/fill-water' -Body $Body).status | Should -Be 403
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0 -ParameterFilter { $Action -eq 'player-admin-action' }
    }

    It 'rejects portal refills from an untrusted origin' {
        Mock Test-DunePortalRequestOrigin { $false }
        (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/fill-water' -Body @{pawn_id = 42}).status | Should -Be 403
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
    }

    It 'keeps host-only routes restricted to the host' {
        Register-DuneRoute -Method GET -Path '/api/gameplay/players/fresh-start/snapshots-path' -LocalOnly -Handler {
            throw 'Host-only handler should never run'
        }
        (Invoke-TestPortalRequest -Path '/api/gameplay/players/fresh-start/snapshots-path').status | Should -Be 403
    }

    Context 'Owner Appearance actions' {
        BeforeEach {
            . "$PSScriptRoot/../app/server/routes/Catalog.ps1"
            . "$PSScriptRoot/../app/server/routes/PlayersWrites.ps1"
            Mock Get-DuneCosmeticsCatalog { @{ok=$true; templates=@(@{template='Fixture_Armor_Variant'}, @{template='appearance:Fixture'; grant_method='character'})} }
            Mock Test-DuneValidGiveTemplate { @{ok=$true} }
            Mock Test-DuneNextGenProtectedBuildable { $false }
            Mock Get-DuneNextGenGrantVolumes { @() }
            Mock New-DuneNextGenGrantEntry { @{template=$Template; qty=$Quantity} }
            Mock Invoke-DuneNextGenRequest { @{ok=$true; message='Fixture submitted.'} } -ParameterFilter { $Action -eq 'player-give-item' }
            Mock Invoke-DunePlayerGrantBuildingSets { @{ok=$true;message='Fixture submitted.'} }
            Mock Invoke-DunePlayerGrantSkins { @{ok=$true;message='Fixture submitted.'} }
            Mock Invoke-DunePlayerGrantHouseSwatches { @{ok=$true;message='Fixture submitted.'} }
            Mock Get-DuneReviewedCustomization { @{id=$CustomizationId} }
            Mock Invoke-DunePlayerReviewedCustomization { @{ok=$true;message='Fixture submitted.'} }
            Mock Get-DuneReviewedGrantStatusSql { 'fixture' }
            Mock Invoke-DuneReviewedGrantQuery { @{ok=$true; columns=@('total','owned','entries_json'); rows=,@('1','0','[]')} }
        }

        It 'loads the selected NextGen cosmetics catalog for an Owner' {
            $reply = Invoke-TestPortalRequest -Path '/api/catalog/cosmetics' -ExpectedTarget $script:world
            $reply.status | Should -Be 200
            Should -Invoke Get-DuneCosmeticsCatalog -Exactly -Times 1 -ParameterFilter { $NextGen }
        }

        It 'grants a single catalog token to the selected NextGen character' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-item' -ExpectedTarget $script:world -Body @{
                pawn_id=42; template='Fixture_Armor_Variant'; qty=1; quality=0
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
                $ExpectedWorld -ceq $script:world -and $Action -eq 'player-give-item' -and
                $Payload.pawn -eq 42 -and $Payload.template -ceq 'Fixture_Armor_Variant' -and $Payload.qty -eq 1
            }
        }

        It 'rejects tiered, multiple, or non-appearance item grants (<Template>, <Qty>, <Quality>)' -TestCases @(
            @{Template='Generic_Item'; Qty=1; Quality=0}
            @{Template='appearance:Fixture'; Qty=1; Quality=0}
            @{Template='Fixture_Armor_Variant'; Qty=2; Quality=0}
            @{Template='Fixture_Armor_Variant'; Qty=1; Quality=1}
        ) {
            param($Template,$Qty,$Quality)
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-item' -Body @{
                pawn_id=42; template=$Template; qty=$Qty; quality=$Quality
            }
            $reply.status | Should -Be 403
            Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
        }

        It 'routes the <Action> bulk grant for <Kind> to the selected NextGen character' -TestCases @(
            @{Action='grant-building-sets'; Kind=''; Handler='Invoke-DunePlayerGrantBuildingSets'}
            @{Action='grant-skins'; Kind='armor'; Handler='Invoke-DunePlayerGrantSkins'}
            @{Action='grant-skins'; Kind='weapon'; Handler='Invoke-DunePlayerGrantSkins'}
            @{Action='grant-skins'; Kind='vehicle'; Handler='Invoke-DunePlayerGrantSkins'}
            @{Action='grant-skins'; Kind='dyes'; Handler='Invoke-DunePlayerGrantSkins'}
            @{Action='grant-house-swatches'; Kind='all'; Handler='Invoke-DunePlayerGrantHouseSwatches'}
            @{Action='grant-house-swatches'; Kind='placeables'; Handler='Invoke-DunePlayerGrantHouseSwatches'}
        ) {
            param($Action,$Kind,$Handler)
            $reply = Invoke-TestPortalRequest -Method POST -Path "/api/gameplay/players/$Action" -ExpectedTarget $script:world -Body @{
                pawn_id=42; account_id=52; kind=$Kind
            }
            $reply.status | Should -Be 200
            Should -Invoke $Handler -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $PawnId -eq 42 -and $AccountId -eq 52
            }
        }

        It 'allows reviewed appearance <Selection> and preserves the saved world' -TestCases @(
            @{Selection='appearance:Fixture'}
            @{Selection='ObservedGearAppearances'}
            @{Selection='ObservedCharacterSwatches'}
        ) {
            param($Selection)
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/reviewed-customization' -ExpectedTarget $script:world -Body @{
                pawn_id=42; account_id=52; controller_id=62; customizationId=$Selection; confirm='GRANT REVIEWED CUSTOMIZATION'
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DunePlayerReviewedCustomization -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $PawnId -eq 42 -and $AccountId -eq 52 -and $ControllerId -eq 62
            }
        }

        It 'allows previewing reviewed appearance counts without invoking a grant' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/reviewed-customization' -ExpectedTarget $script:world -Body @{
                pawn_id=42; account_id=52; controller_id=62; customizationId='ObservedGearAppearances'; checkOnly=$true
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DuneReviewedGrantQuery -Exactly -Times 1 -ParameterFilter { $World -ceq $script:world -and $ReadOnly }
            Should -Invoke Invoke-DunePlayerReviewedCustomization -Exactly -Times 0
        }

        It 'blocks a reviewed grant outside Appearance' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/reviewed-customization' -Body @{
                pawn_id=42; account_id=52; controller_id=62; customizationId='ObservedSchematicRecipes'; confirm='GRANT REVIEWED CUSTOMIZATION'
            }
            $reply.status | Should -Be 403
            Should -Invoke Get-DuneReviewedCustomization -Exactly -Times 0
        }

        It 'blocks appearance writes for remote <Role> accounts' -TestCases @(
            @{Role='admin'}, @{Role='player'}
        ) {
            param($Role)
            $script:role = $Role
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/grant-skins' -Body @{
                pawn_id=42; account_id=52; kind='armor'
            }
            $reply.status | Should -Be 403
            Should -Invoke Invoke-DunePlayerGrantSkins -Exactly -Times 0
        }

        It 'blocks Owner Appearance writes with a stale target or untrusted origin' {
            $path = '/api/gameplay/players/grant-skins'
            $body = @{pawn_id=42; account_id=52; kind='armor'}
            (Invoke-TestPortalRequest -Method POST -Path $path -ExpectedTarget 'windows' -Body $body).status | Should -Be 409
            Mock Test-DunePortalRequestOrigin { $false }
            (Invoke-TestPortalRequest -Method POST -Path $path -ExpectedTarget $script:world -Body $body).status | Should -Be 403
            Should -Invoke Invoke-DunePlayerGrantSkins -Exactly -Times 0
        }
    }

    It 'keeps the Windows route when Windows is the saved target' {
        Mock Get-DuneBackupLane { @{target = 'windows'; pending = ''} }
        function Test-DuneDemoRequested { $false }
        function Get-DuneDbContext { @{ok = $true; ip = '192.0.2.1'} }
        function Get-DunePlayersLive { @{ok = $true; players = @(@{name = 'Windows character'})} }
        $reply = Invoke-TestPortalRequest
        $reply.status | Should -Be 200
        $reply.body.source | Should -Be 'live'
        $reply.body.players[0].name | Should -Be 'Windows character'
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 0
    }
}
