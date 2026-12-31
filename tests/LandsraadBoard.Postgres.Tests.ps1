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
}
