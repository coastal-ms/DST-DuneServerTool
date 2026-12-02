BeforeAll {
    . "$PSScriptRoot\_TestHelpers.ps1"
    . "$PSScriptRoot\_PostgresFixture.ps1"
    Import-DstLib 'Gameplay.ps1'
    Import-DstLib 'GameplayPlayers.ps1'

    function Invoke-AmmoFixture([string]$Sql) {
        $path = Join-Path $TestDrive 'ammo-fixture.sql'
        [IO.File]::WriteAllText($path, $Sql)
        $result = Invoke-TestPostgresFile -SqlPath $path
        if ($result.ExitCode -ne 0) { throw $result.Error }
        return $result.Output
    }

    function Test-DunePlayerOffline {
        param($Ip, $PawnId, [switch]$RequireVerifiedStatus)
        return @{ ok = $true }
    }

    function Invoke-DuneSqlQuery {
        param($Ip, $Sql, $ReadOnly, $MaxRows, $TimeoutSec, [switch]$Bulk)
        $output = Invoke-AmmoFixture $Sql
        $rows = @($output | ConvertFrom-Csv)
        if (!$rows.Count) { return @{ ok = $true; columns = @(); rows = @() } }
        $columns = @($rows[0].PSObject.Properties.Name)
        return @{ ok = $true; columns = $columns; rows = @($rows | ForEach-Object {
            ,@($_.PSObject.Properties.Value)
        }) }
    }
}

Describe 'Self-Hosted retail weapon ammo' -Skip:(-not $env:DST_TEST_POSTGRES_PSQL -or -not $env:DST_TEST_POSTGRES_DATABASE) {
    BeforeEach {
        $script:ownsAmmoSchema = $false
        $null = Invoke-AmmoFixture @'
CREATE SCHEMA dune;
CREATE TABLE dune.inventories(id bigint PRIMARY KEY,actor_id bigint,inventory_type int);
CREATE TABLE dune.actor_inventories(inventory_id bigint,component_name_hash bigint);
CREATE TABLE dune.items(id bigint PRIMARY KEY,inventory_id bigint,template_id text,stack_size bigint,quality_level int,stats jsonb);
CREATE TABLE dune.specialization_tracks(player_id bigint,track_type int,xp_amount bigint,level int);
CREATE TABLE dune.player_virtual_currency_balances(player_controller_id bigint,currency_id int,balance bigint);
INSERT INTO dune.inventories VALUES (1,42,15),(2,42,0),(3,77,0);
INSERT INTO dune.items VALUES
    (101,1,'B1C6_Unique_Scattergun2',1,0,'{"FCustomizationStats":[[],{"Variant":"kept"}]}'),
    (102,2,'B1C6_Unique_SmugDmr1',1,0,'{}'),
    (103,2,'B1C4_Unique_Sda1',1,0,'{"FWeaponItemStats":[[],{"CurrentAmmo":7}]}'),
    (104,2,'B1C6_Unique_Scattergun2_Schematic',1,0,'{}'),
    (105,3,'B1C6_Unique_SmugDmr1',1,0,'{}');
'@
        $script:ownsAmmoSchema = $true
    }

    AfterEach {
        if ($script:ownsAmmoSchema) { $null = Invoke-AmmoFixture 'DROP SCHEMA dune CASCADE;' }
    }

    It 'lists and edits dart weapons while preserving power-only, schematic and other-player rows' {
        $detail = Get-DunePlayerDetailLive -Ip '192.0.2.1' -PawnId 42 -ControllerId 1
        $detail.ok | Should -BeTrue
        ($detail.inventory | Where-Object id -eq 101).current_ammo | Should -Be '0'
        ($detail.inventory | Where-Object id -eq 102).current_ammo | Should -Be '0'
        ($detail.inventory | Where-Object id -eq 103).current_ammo | Should -Be 'N/A'
        ($detail.inventory | Where-Object id -eq 104).current_ammo | Should -Be 'N/A'
        $snapshot = Invoke-AmmoFixture 'SELECT id, stats FROM dune.items ORDER BY id;'

        foreach ($id in 103, 104, 105) {
            (Invoke-DunePlayerSetWeaponAmmo -Ip '192.0.2.1' -PawnId 42 -ItemId $id -Ammo 250 -ExpectedAmmo 0).ok |
                Should -BeFalse
        }
        (Invoke-DunePlayerSetWeaponAmmo -Ip '192.0.2.1' -PawnId 42 -ItemId 103 -Ammo 250 -ExpectedAmmo 7).ok |
            Should -BeFalse
        (Invoke-AmmoFixture 'SELECT id, stats FROM dune.items ORDER BY id;') | Should -BeExactly $snapshot

        foreach ($id in 101, 102) {
            $write = Invoke-DunePlayerSetWeaponAmmo -Ip '192.0.2.1' -PawnId 42 -ItemId $id -Ammo 250 -ExpectedAmmo 0
            $write.ok | Should -BeTrue -Because $write.error
            $write.after_ammo | Should -Be 250
        }
        (Invoke-DunePlayerSetWeaponAmmo -Ip '192.0.2.1' -PawnId 42 -ItemId 101 -Ammo 251 -ExpectedAmmo 0).ok |
            Should -BeFalse
        $readBack = Get-DunePlayerDetailLive -Ip '192.0.2.1' -PawnId 42 -ControllerId 1
        ($readBack.inventory | Where-Object id -eq 101).current_ammo | Should -Be '250'
        ($readBack.inventory | Where-Object id -eq 102).current_ammo | Should -Be '250'
        $row = Invoke-AmmoFixture "SELECT stats #>> '{FCustomizationStats,1,Variant}' AS variant FROM dune.items WHERE id=101;" |
            ConvertFrom-Csv
        $row.variant | Should -BeExactly 'kept'
    }
}
