# Local map UI host. Opening it starts an idle snapshot service, never live reads.
# Opening the map restores its saved Live choice; Stop live persists until Start live.

function Resolve-DuneAtlasAppDirectory {
    param([Parameter(Mandatory)][string]$Root)
    $rootPath = [IO.Path]::GetFullPath($Root)
    if (Test-Path -LiteralPath (Join-Path $rootPath 'server/lib/Config.ps1')) { return $rootPath }
    $sourceApp = Join-Path $rootPath 'app'
    if (Test-Path -LiteralPath (Join-Path $sourceApp 'server/lib/Config.ps1')) { return $sourceApp }
    throw 'DST application directory is unavailable.'
}

function Get-DuneAtlasPython {
    param([Parameter(Mandatory)][string]$AppRoot)
    $candidates = @(
        (Join-Path $AppRoot 'tools\DuneAtlas\python\python.exe'),
        (Join-Path $AppRoot 'tools\python\python.exe')
    )
    if ($env:DST_ATLAS_PYTHON) { $candidates = @($env:DST_ATLAS_PYTHON) + $candidates }
    $command = Get-Command python.exe -ErrorAction SilentlyContinue
    if ($command) { $candidates += $command.Source }
    foreach ($candidate in $candidates) {
        if ($candidate -and $candidate -notmatch '(?i)\\WindowsApps\\' -and
            (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return [IO.Path]::GetFullPath($candidate)
        }
    }
    return Get-DuneAtlasManagedPython -SourceRoot (Join-Path $AppRoot 'tools\DuneAtlas')
}

function Get-DuneAtlasManagedPython {
    param([Parameter(Mandatory)][string]$SourceRoot)
    $manifestPath = Join-Path $SourceRoot 'python-runtime.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { return $null }
    $definition = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    if ($definition.version -notmatch '^\d+\.\d+\.\d+$' -or $definition.architecture -ne 'amd64') { throw 'Invalid map Python runtime definition.' }
    $cache = Join-Path $env:LOCALAPPDATA ('DuneServer\runtime-cache\python-' + $definition.version + '-amd64')
    $target = Join-Path $cache 'python.exe'
    $valid = $true
    foreach ($property in $definition.files.PSObject.Properties) {
        if ($property.Name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' -or $property.Name.Contains('..')) { throw 'Unsafe Python runtime path.' }
        $file = Join-Path $cache $property.Name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-FileHash -LiteralPath $file).Hash -ne [string]$property.Value) { $valid=$false; break }
    }
    if ($valid -and (Test-Path -LiteralPath $target -PathType Leaf)) { return $target }
    $parent = Split-Path -Parent $cache
    [void][IO.Directory]::CreateDirectory($parent)
    $work = Join-Path $parent ('download-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($work)
    $archive = Join-Path $work 'python.zip'
    $downloaded = $false
    foreach ($url in @($definition.url, $definition.fallbackUrl) | Where-Object { $_ }) {
        try {
            $uri = [uri]$url
            if ($uri.Scheme -ne 'https' -or $uri.Host -notin @('github.com','www.python.org')) { throw 'Invalid Python download source.' }
            Invoke-WebRequest -Uri $uri -OutFile $archive -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $archive).Hash -ne $definition.archiveSha256) { throw 'Python download did not match the runtime package.' }
            $downloaded = $true
            break
        } catch { $downloadError = $_.Exception.Message }
    }
    if (-not $downloaded) { throw ('Map Python download failed. Open the map to retry. ' + $downloadError) }
    $expanded = Join-Path $work 'python'
    Expand-Archive -LiteralPath $archive -DestinationPath $expanded -Force
    [IO.File]::WriteAllText((Join-Path $expanded 'python314._pth'), "python314.zip`n.`n..`n", [Text.Encoding]::ASCII)
    foreach ($property in $definition.files.PSObject.Properties) {
        $name = [string]$property.Name
        if ($name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' -or $name.Contains('..')) { throw 'Unsafe Python runtime path.' }
        $file = Join-Path $expanded $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or (Get-FileHash -LiteralPath $file).Hash -ne [string]$property.Value) { throw 'Downloaded Python runtime is incomplete.' }
    }
    [void][IO.Directory]::CreateDirectory($cache)
    foreach ($property in $definition.files.PSObject.Properties) {
        Copy-Item -LiteralPath (Join-Path $expanded $property.Name) -Destination (Join-Path $cache $property.Name) -Force
    }
    # Keep the verified download for optional offline reuse; no machine install.
    return $target
}

function ConvertTo-DuneAtlasSessionUrl {
    param($Value)
    $uri = $null
    if (-not [Uri]::TryCreate([string]$Value, [UriKind]::Absolute, [ref]$uri)) { return $null }
    if ($uri.Scheme -ne 'http' -or $uri.Host -ne '127.0.0.1' -or $uri.Port -lt 1 -or
        $uri.AbsolutePath -ne '/' -or $uri.UserInfo -or $uri.Fragment -or
        $uri.Query -notmatch '^\?key=[A-Za-z0-9_-]{24,128}$') { return $null }
    return $uri.AbsoluteUri
}

function Get-DuneAtlasReadySession {
    param([Parameter(Mandatory)][string]$RuntimeRoot)
    $readyPath = Join-Path $RuntimeRoot 'ready.json'
    if (-not (Test-Path -LiteralPath $readyPath -PathType Leaf)) { return $null }
    try {
        if ((Get-Item -LiteralPath $readyPath).Length -gt 4096) { return $null }
        $ready = [IO.File]::ReadAllText($readyPath) | ConvertFrom-Json
        $processId = 0
        if (-not [int]::TryParse([string]$ready.pid, [ref]$processId) -or $processId -le 0) { return $null }
        $process = Get-CimInstance Win32_Process -Filter "ProcessId=$processId" -ErrorAction Stop
        $entry = Join-Path $RuntimeRoot 'server.py'
        $pattern = '(?:^|\s)"?' + [regex]::Escape($entry) + '"?(?:\s|$)'
        if (-not $process -or [string]$process.CommandLine -notmatch $pattern) { return $null }
        $url = ConvertTo-DuneAtlasSessionUrl $ready.url
        if (-not $url) { return $null }
        $healthUrl = $url.Replace('/?key=', '/state?key=')
        $health = Invoke-RestMethod -Uri $healthUrl -Method Get -TimeoutSec 2 -ErrorAction Stop
        return [ordered]@{ available = $true; url = $url; mode = $(if ($health.live) { 'live' } else { 'snapshot' }); processId = $processId; creationTicks = $process.CreationDate.ToUniversalTime().Ticks.ToString() }
    } catch { return $null }
}

function Initialize-DuneAtlasPython {
    param([string]$SourceRoot, [string]$RuntimeRoot)
    $sourcePython = Join-Path $SourceRoot 'python'
    if (-not (Test-Path -LiteralPath $sourcePython -PathType Container)) {
        $managed = Get-DuneAtlasManagedPython -SourceRoot $SourceRoot
        if (-not $managed) { return }
        $sourcePython = Split-Path -Parent $managed
    }
    $definition = [IO.File]::ReadAllText((Join-Path $RuntimeRoot 'python-runtime.json')) | ConvertFrom-Json
    if ($definition.schemaVersion -ne 1 -or -not $definition.files) { throw 'Invalid Atlas Python package.' }
    $targetPython = Join-Path $RuntimeRoot 'python'
    [void][IO.Directory]::CreateDirectory($targetPython)
    foreach ($property in $definition.files.PSObject.Properties) {
        $name = [string]$property.Name
        if ($name -notmatch '^[A-Za-z0-9_][A-Za-z0-9_.-]*$' -or $name.Contains('..')) { throw 'Unsafe Atlas Python package path.' }
        $source = Join-Path $sourcePython $name
        if (-not (Test-Path -LiteralPath $source -PathType Leaf) -or
            (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne [string]$property.Value) {
            throw 'Atlas Python package verification failed.'
        }
        $target = Join-Path $targetPython $name
        if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or
            (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne [string]$property.Value) {
            Copy-Item -LiteralPath $source -Destination $target -Force
        }
    }
    if (-not (Test-Path -LiteralPath (Join-Path $targetPython 'python.exe') -PathType Leaf)) { throw 'Atlas Python executable is unavailable.' }
}

function Initialize-DuneAtlasRuntime {
    param(
        [Parameter(Mandatory)][string]$AppRoot,
        [Parameter(Mandatory)][string]$DataRoot
    )
    $AppRoot = Resolve-DuneAtlasAppDirectory $AppRoot
    $sourceRoot = [IO.Path]::GetFullPath((Join-Path $AppRoot 'tools\DuneAtlas'))
    $manifestPath = Join-Path $sourceRoot 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) { throw 'Atlas runtime package is unavailable.' }
    $manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or -not $manifest.files) { throw 'Invalid Atlas runtime package.' }
    $bundle = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.Substring(0,16).ToLowerInvariant()
    $runtimeRoot = Join-Path $DataRoot ('runtimes\' + $bundle)
    [void][IO.Directory]::CreateDirectory($runtimeRoot)
    foreach ($property in $manifest.files.PSObject.Properties) {
        $relative = [string]$property.Name
        if ($relative -notmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or
            @($relative.Split('/') | Where-Object { $_ -in @('.', '..') }).Count) { throw 'Unsafe Atlas package path.' }
        $source = Join-Path $sourceRoot $relative.Replace('/', '\')
        if (-not (Test-Path -LiteralPath $source -PathType Leaf) -or
            (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne [string]$property.Value) {
            throw 'Atlas runtime package verification failed.'
        }
        $target = Join-Path $runtimeRoot $relative.Replace('/', '\')
        if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or
            (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne [string]$property.Value) {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
            Copy-Item -LiteralPath $source -Destination $target -Force
        }
    }
    foreach ($bootstrap in $manifest.bootstrapContexts.PSObject.Properties) {
        if ($bootstrap.Name -notin @('bootstrap-context.json','hagga/bootstrap-context.json') -or
            $bootstrap.Value -notin @('runtime-context.json','hagga/runtime-context.json')) { throw 'Invalid Atlas bootstrap.' }
        $target = Join-Path $runtimeRoot ([string]$bootstrap.Value).Replace('/', '\')
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
            Copy-Item -LiteralPath (Join-Path $runtimeRoot $bootstrap.Name.Replace('/', '\')) -Destination $target
        }
    }
    Initialize-DuneAtlasPython -SourceRoot $sourceRoot -RuntimeRoot $runtimeRoot
    return $runtimeRoot
}

function Test-DuneAtlasPendingProcess {
    param([Parameter(Mandatory)][string]$RuntimeRoot)
    $recordPath = Join-Path $RuntimeRoot 'launch.json'
    if (-not (Test-Path -LiteralPath $recordPath -PathType Leaf)) { return $false }
    try {
        $record = [IO.File]::ReadAllText($recordPath) | ConvertFrom-Json
        $processId = 0
        if (-not [int]::TryParse([string]$record.pid, [ref]$processId) -or $processId -le 0) { return $false }
        $process = Get-CimInstance Win32_Process -Filter "ProcessId=$processId" -ErrorAction Stop
        $entry = Join-Path $RuntimeRoot 'server.py'
        $pattern = '(?:^|\s)"?' + [regex]::Escape($entry) + '"?(?:\s|$)'
        return [bool]($process -and [string]$process.CommandLine -match $pattern -and
            $process.CreationDate.ToUniversalTime().Ticks.ToString() -eq [string]$record.creationTicks)
    } catch { return $false }
}

function Test-DuneAtlasProxyPath {
    param([string]$Method, [string]$Path)
    if ($Method -eq 'POST') { return $Path -in @('/preferences','/refresh','/live/start','/live/stop','/viewer') }
    if ($Method -eq 'GET' -and $Path.StartsWith('/tiles/')) { return $null -ne (Get-DuneAtlasTileAddress $Path) }
    return ($Method -eq 'GET' -and ($Path -in @('/','/state','/positions','/tracks','/preferences','/marker-icons','/pois','/gathering','/gathering/HaggaBasin','/gathering/PolarCap_1') -or
        $Path -cmatch '^/gathering/(DeepDesert|HaggaBasin|PolarCap_1)/[A-Za-z]+$' -or
        $Path -cmatch '^/bases/[0-9]{1,20}\.(svg|json)$' -or
        $Path -cmatch '^/icons/[a-z0-9-]+\.(svg|png|webp)$'))
}

function Get-DuneAtlasSession {
    param([string]$World)
    if ($World) { return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-status }
    if (Get-Command Get-DuneVmMapState -ErrorAction SilentlyContinue) {
        $vm=Get-DuneVmMapState
        if ($vm.enabled) { return Get-DuneVmMapRelaySession }
        return @{available=$false;reasonCode='helper-not-enabled'}
    }
    # Each API worker reuses its verified host briefly. Checking and hashing the
    # entire package for every icon stalls Windows PowerShell's request queue.
    $cache = Get-Variable -Name DuneAtlasSessionCache -Scope Script -ValueOnly -ErrorAction SilentlyContinue
    if ($cache -and $cache.appDir -eq [string]$script:AppDir -and $cache.expires -gt [DateTime]::UtcNow) {
        return $cache.session
    }
    $session = Invoke-WithDuneLock -Name 'atlas-service' -Script {
        # The package was verified before this exact host was accepted. A
        # running host needs an identity check, not another full package hash.
        # A dead/replaced host or failed proxy still takes the verified startup
        # path; PID reuse alone must never count as the same host.
        if ($cache -and $cache.appDir -eq [string]$script:AppDir -and $cache.session.processId -gt 0 -and $cache.session.creationTicks) {
            try {
                $process = Get-CimInstance Win32_Process -Filter "ProcessId=$($cache.session.processId)" -ErrorAction Stop
                if ($process -and $process.CreationDate.ToUniversalTime().Ticks.ToString() -eq [string]$cache.session.creationTicks) {
                    return $cache.session
                }
            } catch {}
        }
        Start-DuneAtlasSession
    }
    if ($session.available) {
        $script:DuneAtlasSessionCache = @{ appDir=[string]$script:AppDir; session=$session; expires=[DateTime]::UtcNow.AddSeconds(30) }
    }
    return $session
}

function Get-DuneAtlasPreferenceIdentity {
    param($Request, $Principal, [bool]$Local)
    if ($Local) { return 'local-host' }
    if ($Principal.account.id) {
        $identity='account:'+[string]$Principal.account.id
    } else {
        $browser=''
        try { $browser=[string]$Request.Cookies['dst-atlas-browser'].Value } catch {}
        if ($browser -cnotmatch '^[a-f0-9]{32}$') { $browser=[string]$Request.Headers['X-DST-Atlas-Viewer'] }
        if ($browser -cnotmatch '^[A-Za-z0-9_-]{16,80}$') { throw 'Map browser identity is unavailable.' }
        $identity='browser:'+$browser
    }
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return 'user-'+([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identity)))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Test-DuneAtlasPlayerMarkers {
    param($Principal)
    if ([string]$Principal.type -eq 'linked-player') { return $false }
    return ([string]$Principal.type -in @('local-host','legacy-token') -or
        ([string]$Principal.type -in @('portal-account','legacy-remote','launch-token') -and
         [string]$Principal.role -in @('owner','admin')))
}

function Install-DuneNextGenAtlas {
    param([string]$World)
    $app = Resolve-DuneAtlasAppDirectory $script:AppDir
    $source = Join-Path $app 'tools\DuneAtlas'
    $manifestPath = Join-Path $source 'manifest.json'
    $manifest = Get-Content -LiteralPath $manifestPath -Raw -ErrorAction Stop | ConvertFrom-Json
    if ($manifest.schemaVersion -ne 1 -or -not $manifest.files) { throw 'Invalid shipped map bundle.' }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem -ErrorAction Stop
    $temporary = Join-Path $env:TEMP ('dst-atlas-' + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        $zip = [IO.Compression.ZipFile]::Open($temporary, [IO.Compression.ZipArchiveMode]::Create)
        try {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $manifestPath, 'manifest.json')
            foreach ($entry in $manifest.files.PSObject.Properties) {
                $name = [string]$entry.Name
                if ($name -cnotmatch '^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*$' -or
                    @($name.Split('/') | Where-Object { $_ -in @('.','..') }).Count) { throw 'Invalid shipped map path.' }
                $file = Join-Path $source $name
                if ((Get-FileHash -LiteralPath $file -ErrorAction Stop).Hash -ne $entry.Value) { throw 'A bundled map file did not match its manifest.' }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file, $name)
            }
        } finally { $zip.Dispose() }
        return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-install -SourceFile $temporary
    } finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Get-DuneNextGenAtlasResource {
    param([string]$World, [string]$Path, [string]$Method, $Body, $Request, [string]$Scope='local-host')
    $viewer = ''
    $etag = ''
    $gzip = $false
    if ($Request) {
        $viewerHeader = [string]$Request.Headers['X-DST-Atlas-Viewer']
        if ($viewerHeader -cmatch '^[A-Za-z0-9_-]{16,80}$') { $viewer = $viewerHeader }
        $ifNoneMatch = [string]$Request.Headers['If-None-Match']
        if ($ifNoneMatch -cmatch '^"[a-f0-9]{64}"$') { $etag = $ifNoneMatch }
        $gzip = $Scope -notlike 'player-*' -and [string]$Request.Headers['Accept-Encoding'] -match '(?i)(^|[,\s])gzip([,;\s]|$)'
    }
    Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-resource -Payload @{
        method=$Method;path=$Path;body=$Body;viewer=$viewer;etag=$etag;gzip=$gzip;scope=$Scope
    }
}

function Set-DuneNextGenAtlasCollection {
    param([string]$World, [string]$Action, $Preferences)
    $state = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-status
    if (-not $state.available) { throw 'The VM-hosted Live Map is not ready.' }
    $path = switch ($Action) {
        'enable' {'/live/start'}
        'disable' {'/live/stop'}
        'start' {'/live/start'}
        'stop' {'/live/stop'}
        'refresh' {'/refresh'}
        'preferences' {'/preferences'}
        'status' {return $state}
        default {throw 'Invalid map collection action.'}
    }
    $body = @{}
    if ($Action -in 'enable','disable') { $body.mapsDisabled=($Action -eq 'disable') }
    if ($Action -eq 'preferences') {
        $value = [int]$Preferences.refreshSeconds
        if ($value -notin @(1,3,5,10,30,60)) { throw 'Choose a supported map refresh interval.' }
        $previous = Get-DuneNextGenAtlasResource -World $World -Method GET -Path '/preferences'
        if ($previous.status -ne 200) { throw 'The existing map preferences could not be read.' }
        $previousData = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$previous.data)) | ConvertFrom-Json
        if (-not $previousData) { throw 'Open the map before changing its refresh interval.' }
        foreach ($field in $previousData.PSObject.Properties) { $body[$field.Name] = $field.Value }
        $body.refreshSeconds = $value
    }
    $result = Get-DuneNextGenAtlasResource -World $World -Method POST -Path $path -Body $body
    if ($result.status -eq 409) { throw 'Stop live collection and wait for it to finish before refreshing.' }
    if ($result.status -lt 200 -or $result.status -ge 300) { throw 'The NextGen map could not apply the request.' }
    return Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-status
}

function Write-DuneNextGenAtlasResponse {
    param($Request, $Response, [string]$Path, [string]$Method, $Body, [string]$World, $Principal)
    $local = Test-DuneLocalOnlyRequest -Request $Request
    $scope = 'local-host'
    if (-not $local) {
        if ($Method -ceq 'POST' -and $Path -notin @('/preferences','/viewer')) {
            Write-DuneError -Response $Response -Status 403 -Message 'Open DST on the host to manage live map collection.'
            return
        }
        $scope = if ($Path -eq '/') { 'remote-viewer' }
            else { Get-DuneAtlasPreferenceIdentity -Request $Request -Principal $Principal -Local $false }
        if ($Method -ceq 'POST' -and $Path -eq '/preferences') {
            $expected = [string]$Request.Headers['X-DST-Atlas-Scope']
            if ($expected -and $expected -cne $scope -and $expected -cne ($scope -replace '^user-','player-')) {
                Write-DuneError -Response $Response -Status 409 -Message 'The map account changed. Reload the map before saving selections.'
                return
            }
        }
        if (-not (Test-DuneAtlasPlayerMarkers -Principal $Principal)) {
            $scope = if ($scope -eq 'remote-viewer') {'player-viewer'} else {$scope -replace '^user-','player-'}
        }
    }
    $submitted = $false
    try {
        if ($Method -eq 'GET' -and $Path -cmatch '^/icons/poi-([a-z0-9-]+[.](?:svg|png|webp))$' -and $script:DistRoot) {
            $art = Join-Path $script:DistRoot ('wickmaps\' + $Matches[1])
            $submitted = $true
            Write-DuneFile -Response $Response -Path $art
            return
        }
        $result = Get-DuneNextGenAtlasResource -World $World -Path $Path -Method $Method -Body $Body -Request $Request -Scope $scope
        $bytes = [Convert]::FromBase64String([string]$result.data)
        if ($scope -like 'player-*' -and $result.headers.'Content-Type' -match 'application/json') {
            $safe = Protect-DunePlayerResponseJson -Json ([Text.Encoding]::UTF8.GetString($bytes))
            $bytes = [Text.Encoding]::UTF8.GetBytes($safe)
        }
        $Response.StatusCode = [int]$result.status
        $Response.Headers['Cache-Control'] = 'no-store'
        $Response.Headers['Referrer-Policy'] = 'no-referrer'
        $Response.Headers['X-Content-Type-Options'] = 'nosniff'
        $Response.Headers['Vary'] = 'Accept-Encoding'
        if ($result.headers.'Content-Type') { $Response.ContentType = [string]$result.headers.'Content-Type' }
        if ($result.headers.'Content-Encoding' -eq 'gzip') { $Response.Headers['Content-Encoding'] = 'gzip' }
        if ($result.headers.ETag) { $Response.Headers['ETag'] = [string]$result.headers.ETag }
        $Response.ContentLength64 = $bytes.Length
        $submitted = $true
        if ($bytes.Length) { $Response.OutputStream.Write($bytes,0,$bytes.Length) }
        $Response.OutputStream.Close()
    } catch {
        if (-not $submitted) { Write-DuneError -Response $Response -Status 503 -Message 'The selected NextGen map collector is unavailable.' }
    }
}

function Write-DuneAtlasViewer {
    param($Response, [switch]$Hagga, [switch]$Polar)
    # Collectors can outlive a DST upgrade. Only the host owns the browser UI.
    try {
        $root = Join-Path (Resolve-DuneAtlasAppDirectory $script:AppDir) 'tools\DuneAtlas'
        $manifest = [IO.File]::ReadAllText((Join-Path $root 'manifest.json')) | ConvertFrom-Json
        $name = if ($Hagga) { 'icons/hagga-basin-8k.webp' } elseif ($Polar) { 'icons/polar-sink-relief.webp' } else { 'index.html' }
        $bytes = [IO.File]::ReadAllBytes((Join-Path $root $name))
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '') }
        finally { $sha.Dispose() }
        if ($manifest.schemaVersion -ne 1 -or $hash -ine $manifest.files.$name) {
            throw 'Invalid map viewer.'
        }
    } catch {
        Write-DuneError -Response $Response -Status 503 -Message 'The installed map viewer is missing or damaged.'
        return
    }
    $Response.StatusCode = 200
    $Response.ContentType = if ($Hagga -or $Polar) { 'image/webp' } else { 'text/html; charset=utf-8' }
    $Response.Headers['Cache-Control'] = 'no-store'
    $Response.Headers['Referrer-Policy'] = 'no-referrer'
    $Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $Response.ContentLength64 = $bytes.Length
    try { $Response.OutputStream.Write($bytes,0,$bytes.Length) }
    finally { $Response.OutputStream.Close() }
}

function Get-DuneAtlasTileAddress {
    param([string]$Path)
    if ($Path -cnotmatch '^/tiles/(polar|dd/(?:[0-9]|1[01]))/([0-6])/([0-9]|[1-6][0-9])/([0-9]|[1-6][0-9])[.]webp\z') { return }
    $n = 1 -shl [int]$Matches[2]
    $x = [int]$Matches[3]
    $y = [int]$Matches[4]
    if ($x -ge $n -or $y -ge $n) { return }
    $layout = if ($Matches[1] -eq 'polar') { -1 } else { [int]$Matches[1].Substring(3) }
    @{ seed=$layout; index=(($n*$n-1)/3 + $y*$n + $x) }
}

function Write-DuneAtlasTile {
    param($Response, $Address)
    # The pack index contains 1+4+...+4096 offset/length pairs. The guest
    # does not need the packs and browser requests never contain file paths.
    try {
        $app = Resolve-DuneAtlasAppDirectory $script:AppDir
        $pack = if ($Address.seed -eq -1) { 'polar.dstmap' } else { "dd-$($Address.seed).dstmap" }
        $file = Join-Path $app "resources\atlas-tiles\$pack"
        $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($file))
        try {
            if ($reader.ReadUInt32() -ne 0x32545344 -or $reader.ReadInt32() -ne $Address.seed) { throw 'Invalid tile pack.' }
            $reader.BaseStream.Position = 8 + 8*$Address.index
            $offset = $reader.ReadInt32()
            $length = $reader.ReadInt32()
            $start = 43696
            if ($offset -band 0x40000000) {
                $reader.Dispose()
                $reader = [IO.BinaryReader]::new([IO.File]::OpenRead((Join-Path $app 'resources\atlas-tiles\shared.dstmap')))
                if ([Text.Encoding]::ASCII.GetString($reader.ReadBytes(8)) -cne 'DST2SHRD') { throw 'Invalid shared pack.' }
                $offset -= 0x40000000
                $start = 8
            }
            if ($offset -lt $start -or $length -lt 20 -or $length -gt 262144 -or $offset+$length -gt $reader.BaseStream.Length) { throw 'Invalid tile range.' }
            $reader.BaseStream.Position = $offset
            $bytes = $reader.ReadBytes($length)
            if ($bytes.Length -ne $length -or [Text.Encoding]::ASCII.GetString($bytes,8,4) -cne 'WEBP') { throw 'Invalid WebP.' }
        } finally { $reader.Dispose() }
    } catch {
        Write-DuneError -Response $Response -Status 503 -Message 'Map tile unavailable.'
        return
    }
    $Response.StatusCode = 200
    $Response.ContentType = 'image/webp'
    $Response.Headers['Cache-Control'] = 'private, max-age=3600'
    $Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $Response.ContentLength64 = $bytes.Length
    try { $Response.OutputStream.Write($bytes,0,$bytes.Length) }
    finally { $Response.OutputStream.Close() }
}

function Invoke-DuneAtlasProxy {
    param($Request, $Response, [string]$Path, [string]$Method, $Body, $Principal)
    if (-not (Test-DuneAtlasProxyPath -Method $Method -Path $Path)) {
        Write-DuneError -Response $Response -Status 404 -Message 'Unknown map resource.'
        return
    }
    if ($Path.StartsWith('/tiles/')) {
        Write-DuneAtlasTile -Response $Response -Address (Get-DuneAtlasTileAddress $Path)
        return
    }
    if ($Path -eq '/') {
        Write-DuneAtlasViewer -Response $Response
        return
    }
    if ($Path -ceq '/icons/hagga-basin-8k.webp') {
        Write-DuneAtlasViewer -Response $Response -Hagga
        return
    }
    if ($Path -ceq '/icons/polar-sink-relief.webp') {
        Write-DuneAtlasViewer -Response $Response -Polar
        return
    }
    $world = Get-DuneSelectedNextGenWorld $Request
    if ($world) {
        Write-DuneNextGenAtlasResponse -Request $Request -Response $Response -Path $Path -Method $Method -Body $Body -World $world -Principal $Principal
        return
    }
    $playerView = [string]$Principal.type -eq 'linked-player'
    $handler = $null; $client = $null; $message = $null; $upstream = $null
    try {
        $session = Get-DuneAtlasSession
        if (-not $session.available) { Write-DuneError -Response $Response -Status 503 -Message 'Map host is starting.'; return }
        $local = [Uri](ConvertTo-DuneAtlasSessionUrl $session.url)
        if (-not $local) { throw 'Invalid local session.' }
        $target = $local.GetLeftPart([UriPartial]::Authority) + $Path + $local.Query
        # PS2EXE hosts Windows PowerShell 5.1, which does not load this assembly
        # automatically. Load it before resolving any HttpClient types.
        Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
        $handler = [Net.Http.HttpClientHandler]::new()
        $handler.AllowAutoRedirect = $false; $handler.UseProxy = $false
        $client = [Net.Http.HttpClient]::new($handler)
        $client.Timeout = [TimeSpan]::FromSeconds(15)
        $message = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($Method), $target)
        if ($session.hosting -eq 'vm') { $message.Headers.Host='127.0.0.1:18446' }
        # Derive permission from the authenticated transport, never a browser header.
        $timingAccess = if (Test-DuneLocalOnlyRequest -Request $Request) { 'local' } else { 'remote' }
        [void]$message.Headers.TryAddWithoutValidation('X-DST-Atlas-Timing', $timingAccess)
        # Always replace browser-supplied capability headers with principal facts.
        $playerMarkers = if (Test-DuneAtlasPlayerMarkers -Principal $Principal) { 'allowed' } else { 'denied' }
        [void]$message.Headers.TryAddWithoutValidation('X-DST-Atlas-Players', $playerMarkers)
        # Account identity comes from the dispatch principal, never client headers.
        # The browser cookie is only a preference fallback for legacy token access.
        if ($Path -ne '/') {
            $preferenceIdentity=Get-DuneAtlasPreferenceIdentity -Request $Request -Principal $Principal -Local ($timingAccess -eq 'local')
            $expectedScope=[string]$Request.Headers['X-DST-Atlas-Scope']
            if ($Method -eq 'POST' -and $Path -eq '/preferences' -and $expectedScope -and $expectedScope -cne $preferenceIdentity) {
                Write-DuneError -Response $Response -Status 409 -Message 'The map account changed. Reload the map before saving selections.'
                return
            }
            [void]$message.Headers.TryAddWithoutValidation('X-DST-Atlas-User', $preferenceIdentity)
        }
        $viewer = [string]$Request.Headers['X-DST-Atlas-Viewer']
        if ($viewer -cmatch '^[A-Za-z0-9_-]{16,80}$') {
            [void]$message.Headers.TryAddWithoutValidation('X-DST-Atlas-Viewer', $viewer)
        }
        if ($Method -eq 'GET') {
            $match = ''; $encoding = ''
            try { $match=[string]$Request.Headers['If-None-Match']; $encoding=[string]$Request.Headers['Accept-Encoding'] } catch {}
            if ($match) { [void]$message.Headers.TryAddWithoutValidation('If-None-Match', $match) }
            if (-not $playerView -and $encoding -match '(?i)(^|[,\s])gzip([,;\s]|$)') {
                [void]$message.Headers.TryAddWithoutValidation('Accept-Encoding', 'gzip')
            }
        }
        if ($Method -eq 'POST') {
            $json = if ($null -eq $Body) { '{}' } else { ConvertTo-Json -InputObject $Body -Depth 8 -Compress }
            if ([Text.Encoding]::UTF8.GetByteCount($json) -gt 40960) { Write-DuneError -Response $Response -Status 413 -Message 'Map request too large.'; return }
            $message.Content = [Net.Http.StringContent]::new($json,[Text.Encoding]::UTF8,'application/json')
        }
        $upstream = $client.SendAsync($message).GetAwaiter().GetResult()
        if ([int]$upstream.StatusCode -eq 403 -and (Get-Command Stop-DuneVmMapRelay -ErrorAction SilentlyContinue)) {
            # A VM restart rotates the internal key; reconnect on the next read.
            Stop-DuneVmMapRelay
        }
        $bytes = $upstream.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        $playerGzip = $false
        if ($playerView -and [string]$upstream.Content.Headers.ContentType -match 'application/json') {
            $json = Protect-DunePlayerResponseJson -Json ([Text.Encoding]::UTF8.GetString($bytes))
            $bytes = [Text.Encoding]::UTF8.GetBytes($json)
            # Filter before compression: never send a multi-megabyte plain JSON
            # snapshot over the remote connection to preserve address privacy.
            if ($bytes.Length -gt 1024 -and [string]$Request.Headers['Accept-Encoding'] -match '(?i)(^|[,\s])gzip([,;\s]|$)') {
                $bytes = Compress-DunePlayerMapJson -Bytes $bytes
                $playerGzip = $true
            }
        }
        $Response.StatusCode = [int]$upstream.StatusCode
        if ($upstream.Content.Headers.ContentType) { $Response.ContentType = [string]$upstream.Content.Headers.ContentType }
        $Response.Headers['Cache-Control'] = 'no-store'
        $Response.Headers['Referrer-Policy'] = 'no-referrer'
        $Response.Headers['X-Content-Type-Options'] = 'nosniff'
        $Response.Headers['Vary'] = 'Accept-Encoding'
        if ($upstream.Headers.ETag) { $Response.Headers['ETag'] = $upstream.Headers.ETag.ToString() }
        if ($playerGzip -or 'gzip' -in @($upstream.Content.Headers.ContentEncoding)) { $Response.Headers['Content-Encoding'] = 'gzip' }
        $Response.ContentLength64 = $bytes.Length
        if ($bytes.Length -gt 0) { $Response.OutputStream.Write($bytes,0,$bytes.Length) }
        $Response.OutputStream.Close()
    } catch {
        $script:DuneAtlasSessionCache = $null
        if (Get-Command Stop-DuneVmMapRelay -ErrorAction SilentlyContinue) { Stop-DuneVmMapRelay }
        Write-DuneError -Response $Response -Status 503 -Message 'Map host unavailable.'
    }
    finally {
        if ($upstream) { $upstream.Dispose() }; if ($message) { $message.Dispose() }
        if ($client) { $client.Dispose() } elseif ($handler) { $handler.Dispose() }
    }
}

function Start-DuneAtlasSession {
    param(
        [string]$AppRoot = $script:AppDir,
        [string]$DataRoot = $(Join-Path $env:LOCALAPPDATA 'DuneServer\atlas')
    )
    if (-not $AppRoot) { return @{ available=$false; reasonCode='package-unavailable' } }
    $AppRoot = Resolve-DuneAtlasAppDirectory $AppRoot
    $python = Get-DuneAtlasPython -AppRoot $AppRoot
    if (-not $python) { return @{ available=$false; reasonCode='runtime-unavailable' } }
    $runtimeRoot = Initialize-DuneAtlasRuntime -AppRoot $AppRoot -DataRoot $DataRoot
    $privatePython = Join-Path $runtimeRoot 'python\python.exe'
    if (Test-Path -LiteralPath $privatePython -PathType Leaf) { $python = $privatePython }
    $existing = Get-DuneAtlasReadySession -RuntimeRoot $runtimeRoot
    if ($existing) { return $existing }
    # A slow health response does not prove that the owned host has stopped.
    if (Test-DuneAtlasPendingProcess -RuntimeRoot $runtimeRoot) {
        return @{ available=$false; reasonCode='startup-pending' }
    }
    $entry = Join-Path $runtimeRoot 'server.py'
    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $python
    $startInfo.Arguments = '"' + $entry + '"'
    $startInfo.WorkingDirectory = $runtimeRoot
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.WindowStyle = [Diagnostics.ProcessWindowStyle]::Hidden
    $startInfo.EnvironmentVariables['DST_ATLAS_APP_ROOT'] = $AppRoot
    $startInfo.EnvironmentVariables['DST_ATLAS_PORT'] = '0'
    $startInfo.EnvironmentVariables['DST_ATLAS_SNAPSHOT_ROOT'] = Join-Path $DataRoot 'snapshots'
    $startInfo.EnvironmentVariables['DST_ATLAS_PREFERENCES_ROOT'] = Join-Path $DataRoot 'settings'
    $startInfo.EnvironmentVariables['DST_ATLAS_ASSET_ROOT'] = Join-Path $DataRoot 'assets\icons'
    $startInfo.EnvironmentVariables['DST_ATLAS_PROFILE_ROOT'] = Join-Path $DataRoot 'profiles'
    $startInfo.EnvironmentVariables['PYTHONUTF8'] = '1'
    $hostProcess = [Diagnostics.Process]::GetCurrentProcess()
    try {
        $startInfo.EnvironmentVariables['DST_ATLAS_HOST_PID'] = $hostProcess.Id.ToString()
        $startInfo.EnvironmentVariables['DST_ATLAS_HOST_CREATED'] = $hostProcess.StartTime.ToFileTimeUtc().ToString()
    } finally { $hostProcess.Dispose() }
    [void][IO.Directory]::CreateDirectory($startInfo.EnvironmentVariables['DST_ATLAS_ASSET_ROOT'])
    $ownedProcess = [Diagnostics.Process]::Start($startInfo)
    try {
        $identity = Get-CimInstance Win32_Process -Filter "ProcessId=$($ownedProcess.Id)" -ErrorAction Stop
        $record = @{ pid=$ownedProcess.Id; creationTicks=$identity.CreationDate.ToUniversalTime().Ticks.ToString() }
        [IO.File]::WriteAllText((Join-Path $runtimeRoot 'launch.json'), ($record | ConvertTo-Json -Compress))
        $deadline = [DateTime]::UtcNow.AddSeconds(8)
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            if ($ownedProcess.HasExited) { throw 'Atlas snapshot service did not start.' }
            $ready = Get-DuneAtlasReadySession -RuntimeRoot $runtimeRoot
            if ($ready) { return $ready }
            if ([DateTime]::UtcNow -ge $deadline) { break }
            Start-Sleep -Milliseconds 100
        }
        return @{ available=$false; reasonCode='startup-pending' }
    } finally { $ownedProcess.Dispose() }
}

# Called only by the paired desktop after its management bundle has verified.
function Sync-DuneNextGenAtlas {
    param([Parameter(Mandatory)][string]$World)
    Invoke-WithDuneLock -Name "nextgen-atlas-$World" -Script {
        $current = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action atlas-status
        if ($current.enabled -ne $true) { return }
        if ($current.updateAvailable -or $current.reasonCode -eq 'package-unavailable') {
            $current = Install-DuneNextGenAtlas -World $World
        }
        if (-not $current.enabled -or $current.phase -ne 'ready' -or $current.updateAvailable) {
            throw 'The VM map helper update has not verified yet.'
        }
    }
}
