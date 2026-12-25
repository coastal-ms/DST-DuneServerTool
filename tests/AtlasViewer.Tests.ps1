BeforeAll {
    $script:AppDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'app'
    . "$AppDir/server/lib/Atlas.ps1"
    $routes = @{}
    function Register-DuneRoute($Method,$Path,$Handler) { $routes["$Method $Path"] = $Handler }
    function Get-DuneRouteRequestPrincipal { @{type='local-host'} }
    function Get-DuneSelectedNextGenWorld { 'existing-guest' }
    function Test-DuneLocalOnlyRequest { $true }
    function Invoke-DuneNextGenRequest($ExpectedWorld,$Action,$Payload) {
        $script:received = @($ExpectedWorld,$Action,$Payload.path)
        @{status=200;headers=@{};data='e30='}
    }
    function Write-DuneError($Response,$Status,$Message) { $Response.StatusCode = $Status }
    . "$AppDir/server/routes/Atlas.ps1"
}
Describe 'Atlas viewer delivery' {
    BeforeEach {
        $script:received = $null
        $res = @{Headers=@{};OutputStream=[IO.MemoryStream]::new()}
    }
    It 'serves the installed viewer even when the guest has an older page' {
        & $routes['GET /api/v1/maps/atlas/view'] @{} $res @{} $null
        $received | Should -BeNullOrEmpty
        $res.StatusCode | Should -Be 200
        $res.Headers['Cache-Control'] | Should -Be 'no-store'
        $res.ContentType | Should -Match 'text/html'
        $html = [Text.Encoding]::UTF8.GetString($res.OutputStream.ToArray())
        $html | Should -Match 'id="nativeZoom"'
        $html | Should -Not -Match 'rotateX\('
        $html -ceq [IO.File]::ReadAllText("$AppDir/tools/DuneAtlas/index.html") | Should -BeTrue
    }
    It 'serves the new Hagga artwork without needing a guest upgrade' {
        & $routes['GET /api/v1/maps/atlas/resource'] @{Headers=@{};QueryString=@{path='/icons/hagga-basin-8k.webp'}} $res @{} $null
        $received | Should -BeNullOrEmpty
        $res.ContentType | Should -Be 'image/webp'
        $res.StatusCode | Should -Be 200
        $res.ContentLength64 | Should -Be (Get-Item "$AppDir/tools/DuneAtlas/icons/hagga-basin-8k.webp").Length
    }
    It 'serves the HD Polar Sink map even with an older guest' {
        & $routes['GET /api/v1/maps/atlas/resource'] @{Headers=@{};QueryString=@{path='/icons/polar-sink-relief.webp'}} $res @{} $null
        $received | Should -BeNullOrEmpty
        $res.ContentType | Should -Be 'image/webp'
        $res.StatusCode | Should -Be 200
        $res.ContentLength64 | Should -Be (Get-Item "$AppDir/tools/DuneAtlas/icons/polar-sink-relief.webp").Length
    }
    It 'still routes state to the selected collector' {
        & $routes['GET /api/v1/maps/atlas/resource'] @{Headers=@{};QueryString=@{path='/state'}} $res @{} $null
        $received -join ',' | Should -Be 'existing-guest,atlas-resource,/state'
        $res.StatusCode | Should -Be 200
    }
    It 'reads all seven levels for all twelve layouts locally' {
        foreach ($seed in 0..11) {
            foreach ($level in 0..6) {
                $last = (1 -shl $level) - 1
                $path = "/tiles/dd/$seed/$level/$last/$last.webp"
                $res = @{Headers=@{};OutputStream=[IO.MemoryStream]::new()}
                & $routes['GET /api/v1/maps/atlas/resource'] @{Headers=@{};QueryString=@{path=$path}} $res @{} $null
                $res.ContentType | Should -Be 'image/webp'
                $bytes = $res.OutputStream.ToArray()
                [BitConverter]::ToUInt16($bytes,26) | Should -Be 256
                [BitConverter]::ToUInt16($bytes,28) | Should -Be 256
            }
        }
        $received | Should -BeNullOrEmpty
    }
    It 'serves one fixed Polar layout across all zoom levels without a seed' {
        foreach ($level in 0..6) {
            $last = (1 -shl $level) - 1
            $path = "/tiles/polar/$level/$last/$last.webp"
            $res = @{Headers=@{};OutputStream=[IO.MemoryStream]::new()}
            & $routes['GET /api/v1/maps/atlas/resource'] @{Headers=@{};QueryString=@{path=$path}} $res @{} $null
            $res.ContentType | Should -Be 'image/webp'
            [BitConverter]::ToUInt16($res.OutputStream.ToArray(),26) | Should -Be 256
        }
        Test-DuneAtlasProxyPath GET '/tiles/polar/11/6/0/0.webp' | Should -BeFalse
        Test-DuneAtlasProxyPath GET '/tiles/polar/6/64/0.webp' | Should -BeFalse
        $received | Should -BeNullOrEmpty
    }
    It 'rejects out of bounds tile paths and all tile writes' {
        foreach ($tail in '12/0/0/0','0/7/0/0','0/0/1/0','11/6/0/64','1/2/../1','1/2/-1/0') {
            Test-DuneAtlasProxyPath GET "/tiles/dd/$tail.webp" | Should -BeFalse
        }
        Test-DuneAtlasProxyPath POST '/tiles/dd/0/0/0/0.webp' | Should -BeFalse
    }
    It 'does not fall back to guest HTML if the host viewer fails verification' {
        $original = $script:AppDir
        try {
            $script:AppDir = $TestDrive
            New-Item -ItemType File -Force "$TestDrive/server/lib/Config.ps1","$TestDrive/tools/DuneAtlas/index.html" | Out-Null
            Copy-Item "$original/tools/DuneAtlas/manifest.json" "$TestDrive/tools/DuneAtlas"
            & $routes['GET /api/v1/maps/atlas/view'] @{} $res @{} $null
            $res.StatusCode | Should -Be 503
            $received | Should -BeNullOrEmpty
        } finally { $script:AppDir = $original }
    }
}
