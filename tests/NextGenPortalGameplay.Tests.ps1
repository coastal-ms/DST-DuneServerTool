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
    . "$PSScriptRoot/../app/server/lib/GameplayPlayers.ps1"
    . "$PSScriptRoot/../app/server/lib/Catalog.ps1"
    . "$PSScriptRoot/../app/server/lib/PlayersRead.ps1"
    . "$PSScriptRoot/../app/server/lib/PlayersWrites.ps1"
    . "$PSScriptRoot/../app/server/lib/AugmentCatalog.ps1"
    . "$PSScriptRoot/../app/server/lib/SoloCosmetics.ps1"

    function Invoke-DuneNextGenRequest { param($ExpectedWorld, $Action, $Payload) throw 'Unexpected guest request' }
    function Get-DuneNextGenProgressionTarget { param($World, $PawnId) throw 'Unexpected character lookup' }
    function Get-DuneShortClass { param($Class) $Class }
    function Test-DuneDemoRequested { $false }
    function Invoke-DuneNextGenRepairItems { param($World, $Selection) throw 'Unexpected repair request' }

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
                'players-list' { return @{players = @(@{id = 21; account_id = 11; controller_id = 31; online_status='Offline'; name = 'Test character'; class = 'Mentat'})} }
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

    It 'uses the saved NextGen world for portal player rename as <Role>' -TestCases @(
        @{Role='owner'; Account=42}, @{Role='admin'; Account=42}, @{Role='player'; Account=11}
    ) {
        param($Role, $Account)
        $script:role = $Role
        Mock Invoke-DuneNextGenRequest { @{ok=$true} } -ParameterFilter { $Action -eq 'player-rename' }
        $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/rename' -Body @{
            account_id=$Account; name='Renamed character'
        }
        $reply.status | Should -Be 200 -Because ($reply.body | ConvertTo-Json -Compress)
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -ceq $script:world -and $Action -eq 'player-rename' -and $Payload.accountId -eq $Account
        }
    }

    It 'routes the legacy tag save to the selected battlegroup without falling back to Windows' {
        Mock Invoke-DunePlayerSetTags { @{ok=$true; message='Tags saved.'} }
        $script:role = 'admin'
        $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/tags' -Body @{account_id=42; tags=@('Fixture')}
        $reply.status | Should -Be 200
        (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/tags' -Body @{account_id=42; tags='bad'}).status | Should -Be 400
        Should -Invoke Invoke-DunePlayerSetTags -Exactly -Times 1 -ParameterFilter {
            $World -ceq $script:world -and $AccountId -eq 42 -and $Tags[0] -eq 'Fixture'
        }
    }

    It 'allows a remote Owner to use supported server controls on the saved NextGen target' {
        Register-DuneRoute -Method POST -Path '/api/commands/run/{name}' -Handler {
            param($req, $res)
            Write-DuneJson -Response $res -Body @{world=(Get-DuneSelectedNextGenWorld $req)}
        }
        $reply = Invoke-TestPortalRequest -Method POST -Path '/api/commands/run/restart'
        $reply.status | Should -Be 200
        $reply.body.world | Should -Be $script:world
        (Invoke-TestPortalRequest -Method POST -Path '/api/commands/run/restart' -ExpectedTarget windows).status | Should -Be 409
        (Invoke-TestPortalRequest -Method POST -Path '/api/commands/run/shell-vm').status | Should -Be 403
    }

    It 'keeps a remote Admin service view on the selected backend' {
        $script:role = 'admin'
        Register-DuneRoute -Method GET -Path '/api/pods' -Handler {
            param($req, $res)
            Write-DuneJson -Response $res -Body @{world=(Get-DuneSelectedNextGenWorld $req)}
        }
        $reply = Invoke-TestPortalRequest -Path '/api/pods'
        $reply.status | Should -Be 200
        $reply.body.world | Should -Be $script:world
    }

    It 'denies remote Admin server control <Path> on both server backends' -TestCases @(
        @{Path='/api/commands/run/restart'}, @{Path='/api/commands/run/update'},
        @{Path='/api/map-spinup/hagga/lifecycle'}, @{Path='/api/maps/deepdesert/stop'},
        @{Path='/api/db/world-restart/rollback'}, @{Path='/api/broadcasts/shutdown'},
        @{Path='/api/gameplay/landsraad/restart-bg'}, @{Path='/api/gameplay/market-bot/exec'}
    ) {
        param($Path)
        $script:role = 'admin'
        Register-DuneRoute -Method POST -Path $Path -Handler { throw 'Server control handler must not run' }
        foreach ($target in @($script:world, 'windows')) {
            Mock Get-DuneBackupLane { @{target = $target; pending = ''} }
            (Invoke-TestPortalRequest -Method POST -Path $Path).status | Should -Be 403
        }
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

    Context 'Owner inventory and Appearance actions' {
        BeforeEach {
            . "$PSScriptRoot/../app/server/routes/Catalog.ps1"
            . "$PSScriptRoot/../app/server/routes/PlayersWrites.ps1"
            Mock Get-DuneItemCatalog { @{ok=$true; templates=@('Generic_Item')} }
            Mock Get-DuneVehicleKitCatalog { @{ok=$true; vehicles=@()} }
            Mock Invoke-DunePlayerRestoreDestroyedGear { @{ok=$true; message='Gear restored.'} }
            Mock Invoke-DuneNextGenRepairItems { @{ok=$true; message='Items repaired.'} }
            Mock Invoke-DuneNextGenRequest { @{ok=$true; message='Items granted.'} } -ParameterFilter { $Action -eq 'player-give-items' }
            Mock Get-DuneCosmeticsCatalog { @{ok=$true; templates=@(@{template='Fixture_Armor_Variant'}, @{template='appearance:Fixture'; grant_method='character'})} }
            Mock Test-DuneValidGiveTemplate { @{ok=$true} }
            Mock Test-DuneNextGenProtectedBuildable { $false }
            Mock Get-DuneNextGenGrantVolumes { @() }
            Mock New-DuneNextGenGrantEntry { @{template=$Template; qty=$Quantity; quality=$Quality} }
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

        It 'loads the regular item picker catalog for a remote Owner' {
            (Invoke-TestPortalRequest -Path '/api/catalog/items' -ExpectedTarget $script:world).status | Should -Be 200
            Should -Invoke Get-DuneItemCatalog -Exactly -Times 1
        }

        It 'loads the vehicle kit picker catalog for a remote Owner' {
            (Invoke-TestPortalRequest -Path '/api/catalog/vehicle-kits' -ExpectedTarget $script:world).status | Should -Be 200
            Should -Invoke Get-DuneVehicleKitCatalog -Exactly -Times 1
        }

        It 'grants regular items with quantity and quality through the remote Owner portal' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-item' -Body @{
                pawn_id=42; template='Generic_Item'; qty=2; quality=3; allow_overflow=$false
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
                $ExpectedWorld -ceq $script:world -and $Action -eq 'player-give-item' -and
                $Payload.pawn -eq 42 -and $Payload.template -ceq 'Generic_Item' -and
                $Payload.qty -eq 2 -and $Payload.quality -eq 3 -and -not $Payload.overflow
            }
        }

        It 'routes a bulk grant through the same selected NextGen world' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-items' -Body @{
                pawn_id=42; items=@(@{template='Generic_Item'; qty=2}, @{template='Second_Item'; qty=1})
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
                $ExpectedWorld -ceq $script:world -and $Action -eq 'player-give-items' -and
                $Payload.pawn -eq 42 -and $Payload.items.Count -eq 2
            }
        }

        It 'routes the <Action> repair on the selected NextGen world' -TestCases @(
            @{Action='repair-item'; Body=@{item_id=52}; Key='itemId'; Id=52}
            @{Action='repair-gear'; Body=@{pawn_id=42}; Key='pawn'; Id=42}
        ) {
            param($Action, $Body, $Key, $Id)
            (Invoke-TestPortalRequest -Method POST -Path "/api/gameplay/players/$Action" -Body $Body).status | Should -Be 200
            Should -Invoke Invoke-DuneNextGenRepairItems -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $Selection[$Key] -eq $Id
            }
        }

        It 'routes destroyed gear restoration through the saved NextGen world' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/restore-destroyed' -Body @{pawn_id=42}
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DunePlayerRestoreDestroyedGear -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $PawnId -eq 42
            }
        }

        It 'allows remote <Role> inventory repair for the authorized pawn' -TestCases @(
            @{Role='admin'; Pawn=42}, @{Role='player'; Pawn=21}
        ) {
            param($Role, $Pawn)
            $script:role = $Role
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/repair-gear' -Body @{pawn_id=$Pawn}).status | Should -Be 200
            Should -Invoke Invoke-DuneNextGenRepairItems -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $Selection.pawn -eq $Pawn
            }
        }

        It 'allows a linked Player to grant ordinary inventory only to their own pawn' {
            $script:role = 'player'
            $body = @{pawn_id=21; template='Generic_Item'; qty=3}
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-item' -Body $body).status | Should -Be 200
            $body.pawn_id = 42
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/give-item' -Body $body).status | Should -Be 403
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/repair-gear' -Body @{pawn_id=42}).status | Should -Be 403
            Should -Invoke Invoke-DuneNextGenRepairItems -Exactly -Times 0
            Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
                $ExpectedWorld -ceq $script:world -and $Action -eq 'player-give-item' -and $Payload.pawn -eq 21
            }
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

        It 'routes reviewed schematic grants through the same per-character handler as appearances' {
            $reply = Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/reviewed-customization' -Body @{
                pawn_id=42; account_id=52; controller_id=62; customizationId='ObservedSchematicRecipes'; confirm='GRANT REVIEWED CUSTOMIZATION'
            }
            $reply.status | Should -Be 200
            Should -Invoke Invoke-DunePlayerReviewedCustomization -Exactly -Times 1 -ParameterFilter {
                $World -ceq $script:world -and $PawnId -eq 42 -and $AccountId -eq 52
            }
        }

        It 'allows Admin Appearance grants across players and Player grants to their own character' {
            $script:role = 'admin'
            $foreign = @{pawn_id=42; account_id=52; kind='armor'}
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/grant-skins' -Body $foreign).status | Should -Be 200
            $script:role = 'player'
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/grant-skins' -Body $foreign).status | Should -Be 403
            $own = @{pawn_id=21; account_id=11; kind='armor'}
            (Invoke-TestPortalRequest -Method POST -Path '/api/gameplay/players/grant-skins' -Body $own).status | Should -Be 200
            Should -Invoke Invoke-DunePlayerGrantSkins -Exactly -Times 1 -ParameterFilter { $PawnId -eq 42 }
            Should -Invoke Invoke-DunePlayerGrantSkins -Exactly -Times 1 -ParameterFilter { $PawnId -eq 21 }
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
