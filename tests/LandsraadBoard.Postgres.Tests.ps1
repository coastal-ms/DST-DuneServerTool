# Reuse DST's guarded disposable PostgreSQL fixture. Everything rolls back,
# including the test schemas. Never connect through the game VM helpers.
Describe 'Regent board validation' -Skip:(-not $env:DST_TEST_POSTGRES_PSQL -or -not $env:DST_TEST_POSTGRES_DATABASE) {
    BeforeAll {
        . "$PSScriptRoot/_PostgresFixture.ps1"
        $server = Join-Path $PSScriptRoot '../app/server'
        . "$server/lib/Landsraad.ps1"
        Mock Invoke-DuneLandsraadQuery { @{ok=$true; text=$Sql; truncated=$false} }
        function ConvertTo-DuneRowMaps {
            [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification='Match the DST helper.')]
            param($Result)
            return ,@(@{faction='Atreides'; sql=$Result.text}, @{faction='Harkonnen'; sql=$Result.text})
        }
        $preview = (Get-DuneLandsraadSimulation test Both Normal persistent Normal).candidates[0].sql
        $schema = Get-Content "$server/regent/schema.sql" -Raw
        $tick = Get-Content "$server/regent/tick.sql" -Raw
        # Keep the actual queries inside the fixture's single transaction.
        $schema = $schema -replace '(?m)^BEGIN;\s*','' -replace 'COMMIT;\s*\z',''
        $tick = $tick -replace '(?m)^BEGIN;\s*','' -replace 'COMMIT;\s*\z',''
        $fixture = Get-Content "$PSScriptRoot/fixtures/RegentBoard.sql" -Raw
    }

    It 'agrees on 25 positive goals and rejects one zero goal without scoring' {
        $path = Join-Path $TestDrive 'board.sql'
        $test = $fixture.Replace('@@SCHEMA@@',$schema).Replace('@@PREVIEW@@',$preview).Replace('@@TICK@@',$tick)
        [IO.File]::WriteAllText($path, $test)
        $result = Invoke-TestPostgresFile -SqlPath $path -TuplesOnly
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'no active board'
        $result.Output | Should -Match 'board checks passed'
    }

    It 'allows paused saves between terms but still gates activation on readiness and a valid board' {
        $package = Get-DuneRegentPackage
        $guard = [regex]::Match($package,'(?m)^\s*scoring_guard="([^"]+)"').Groups[1].Value
        $guard | Should -Not -BeNullOrEmpty
        $guard = $guard.Replace('$schema','regent_landsraad')
        $sql = $fixture.Split('@@SCHEMA@@', [StringSplitOptions]::None)[0] + $schema + @'

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM regent_landsraad.config WHERE @@ENABLE@@) THEN
        RAISE EXCEPTION 'Valid control board blocked';
    END IF;
    UPDATE dune.landsraad_decree_term SET end_time=now();
    UPDATE regent_landsraad.config SET minutes=30,live=false WHERE @@SAVE@@;
    IF NOT FOUND OR EXISTS (SELECT FROM regent_landsraad.config WHERE live OR minutes<>30) THEN
        RAISE EXCEPTION 'Paused save failed between terms';
    END IF;
    IF EXISTS (SELECT FROM regent_landsraad.config WHERE @@ENABLE@@) THEN
        RAISE EXCEPTION 'Activation allowed between terms';
    END IF;
    UPDATE dune.landsraad_decree_term SET end_time=now()+interval '1 day';
    UPDATE dune.farm_state SET ready=false;
    UPDATE regent_landsraad.config SET minutes=15,live=false WHERE @@SAVE@@;
    IF NOT FOUND OR EXISTS (SELECT FROM regent_landsraad.config WHERE @@VICTORY@@) THEN
        RAISE EXCEPTION 'Unexpected save or activation while map unavailable';
    END IF;
    UPDATE regent_landsraad.config SET live=true;
    IF EXISTS (SELECT FROM regent_landsraad.config WHERE @@SAVE@@) THEN
        RAISE EXCEPTION 'Live save bypassed readiness';
    END IF;
    IF EXISTS (SELECT FROM regent_landsraad.history) OR EXISTS (SELECT FROM dune.landsraad_task_faction_contributions) THEN
        RAISE EXCEPTION 'Configuration changed scoring data';
    END IF;
END $$;
SELECT 'paused settings passed';
ROLLBACK;
'@
        $sql = $sql.Replace('@@SAVE@@',$guard.Replace('$op','save')).Replace('@@ENABLE@@',$guard.Replace('$op','enable')).Replace('@@VICTORY@@',$guard.Replace('$op','enable-victory'))
        $path = Join-Path $TestDrive 'settings.sql'
        [IO.File]::WriteAllText($path, $sql)
        $result = Invoke-TestPostgresFile -SqlPath $path -TuplesOnly
        $result.ExitCode | Should -Be 0 -Because $result.Error
        $result.Output | Should -Match 'paused settings passed'
    }
}
