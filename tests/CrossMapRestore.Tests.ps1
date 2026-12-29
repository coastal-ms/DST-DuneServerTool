BeforeAll {
    . "$PSScriptRoot/../app/server/HttpServer.ps1"
    . "$PSScriptRoot/../app/server/lib/Database.ps1"
    $script:AppDir = Join-Path $PSScriptRoot '../app'
    $script:DuneRoutes = [Collections.Generic.List[object]]::new()
    . "$PSScriptRoot/../app/server/routes/CrossMapRestore.ps1"
    $script:restorePath = '/api/gameconfig/cross-map-restore'
    $script:readRestore = ($script:DuneRoutes | Where-Object Method -eq 'GET').Handler
    $script:saveRestore = ($script:DuneRoutes | Where-Object Method -eq 'PUT').Handler
    function Invoke-DuneNextGenRequest { param($ExpectedWorld, $Action, $Payload) throw 'Unexpected guest request' }
}

Describe 'Cross-map base restoration routes' {
    BeforeEach {
        Mock Write-DuneJson { $Body }
        Mock Write-DuneError { @{status=$Status;message=$Message} }
        Mock Get-DuneSelectedNextGenWorld { $null }
        Mock Get-DuneDbContext { @{ok=$true;ip='fixture'} }
        Mock Invoke-DuneSqlRawStdin { '{"ok":true,"available":true,"enabled":false}' }
    }

    It 'allows both methods through the existing owner-only settings surface' {
        Test-DuneNextGenRoute -Path $script:restorePath -Method GET | Should -BeTrue
        Test-DuneNextGenRoute -Path $script:restorePath -Method PUT | Should -BeTrue
        Test-DuneNextGenRemoteOwnerRoute -Path $script:restorePath -Method PUT | Should -BeTrue
        Test-DunePortalOwnerOnlyPath -Path $script:restorePath -Method PUT | Should -BeTrue
    }

    It 'reads the Kubernetes setting with an explicitly read-only transaction' {
        (& $script:readRestore $null $null $null $null).enabled | Should -BeFalse
        Should -Invoke Invoke-DuneSqlRawStdin -Exactly -Times 1 -ParameterFilter {
            $Ip -eq 'fixture' -and $Sql -match '^BEGIN READ ONLY;' -and $Sql -match "action constant text := 'status';"
        }
    }

    It 'dispatches Kubernetes enable and disable through the same transaction' {
        & $script:saveRestore $null $null $null @{enabled=$true} | Out-Null
        & $script:saveRestore $null $null $null @{enabled=$false} | Out-Null
        Should -Invoke Invoke-DuneSqlRawStdin -Exactly -Times 1 -ParameterFilter {
            $Sql -match '^BEGIN READ WRITE;' -and $Sql -match "action constant text := 'enable';"
        }
        Should -Invoke Invoke-DuneSqlRawStdin -Exactly -Times 1 -ParameterFilter {
            $Sql -match '^BEGIN READ WRITE;' -and $Sql -match "action constant text := 'disable';"
        }
    }

    It 'uses the selected Ubuntu battlegroup without falling through to Kubernetes' {
        Mock Get-DuneSelectedNextGenWorld { 'sh-123456-testaa' }
        Mock Invoke-DuneNextGenRequest { @{ok=$true;available=$true;enabled=$false} }
        & $script:readRestore $null $null $null $null | Out-Null
        & $script:saveRestore $null $null $null @{enabled=$false} | Out-Null
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -eq 'sh-123456-testaa' -and $Action -eq 'cross-map-restore-read'
        }
        Should -Invoke Invoke-DuneNextGenRequest -Exactly -Times 1 -ParameterFilter {
            $ExpectedWorld -eq 'sh-123456-testaa' -and $Action -eq 'cross-map-restore-save' -and $Payload.enabled -eq $false
        }
        Should -Invoke Invoke-DuneSqlRawStdin -Exactly -Times 0
    }

    It 'rejects string values before contacting either backend' {
        (& $script:saveRestore $null $null $null @{enabled='false'}).status | Should -Be 400
        Should -Invoke Invoke-DuneSqlRawStdin -Exactly -Times 0
    }
}
