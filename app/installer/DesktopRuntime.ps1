# Runs from Setup's private temporary directory before DST files are touched.
[CmdletBinding()]
param([switch]$Acquire)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Test-DstRuntimeList([string[]]$Lines) {
    $core = $false
    $desktop = $false
    foreach ($line in $Lines) {
        if ($line -cmatch '^(Microsoft[.]NETCore[.]App|Microsoft[.]WindowsDesktop[.]App) (10[.]0[.][0-9]+) \[') {
            if ([version]$Matches[2] -lt [version]'10.0.10') { continue }
            if ($Matches[1] -eq 'Microsoft.NETCore.App') { $core = $true }
            else { $desktop = $true }
        }
    }
    return ($core -and $desktop)
}

function Test-DstDesktopRuntime {
    $programs = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $hostPath = if ($arch -eq 'ARM64') { 'dotnet\x64\dotnet.exe' } else { 'dotnet\dotnet.exe' }
    $exe = Join-Path $programs $hostPath
    if (-not [IO.File]::Exists($exe)) { return $false }
    $lines = & $exe --list-runtimes
    return ($LASTEXITCODE -eq 0 -and (Test-DstRuntimeList $lines))
}

function Get-DstDesktopPackage {
    $catalog = Invoke-RestMethod -Uri 'https://builds.dotnet.microsoft.com/dotnet/release-metadata/10.0/releases.json' -TimeoutSec 25
    $version = [string]$catalog.'latest-runtime'
    if ($version -cnotmatch '^10[.]0[.][0-9]+$' -or [version]$version -lt [version]'10.0.10') { throw 'Invalid runtime version.' }
    $uri = "https://builds.dotnet.microsoft.com/dotnet/WindowsDesktop/$version/windowsdesktop-runtime-$version-win-x64.exe"
    $files = @($catalog.releases | Where-Object { $_.windowsdesktop.version -eq $version } |
        ForEach-Object { $_.windowsdesktop.files } | Where-Object { $_.rid -eq 'win-x64' -and $_.url -ceq $uri })
    if ($files.Count -ne 1 -or $files[0].hash -notmatch '^[a-fA-F0-9]{128}$') { throw 'Invalid runtime metadata.' }
    return $files[0]
}

function Save-DstDesktopPackage([string]$Path) {
    $package = Get-DstDesktopPackage
    Invoke-WebRequest -UseBasicParsing -Uri $package.url -OutFile $Path -MaximumRedirection 0 -TimeoutSec 240
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA512).Hash -ine $package.hash) { throw 'Runtime checksum mismatch.' }
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw 'Microsoft signature check failed.'
    }
}

function Invoke-DstDesktopPrerequisite {
    if (Test-DstDesktopRuntime) { return 0 }
    if (-not $Acquire) { return 10 }
    $path = Join-Path $PSScriptRoot ("desktop-{0}.exe" -f [guid]::NewGuid().ToString('N'))
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Save-DstDesktopPackage $path
        $process = Start-Process -FilePath $path -ArgumentList '/install','/quiet','/norestart' -Wait -PassThru -WindowStyle Hidden
        if ($process.ExitCode -eq 3010) { return 3010 }
        if ($process.ExitCode -eq 0 -and (Test-DstDesktopRuntime)) { return 0 }
        return 12
    } finally {
        if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    try { exit (Invoke-DstDesktopPrerequisite) }
    catch { Write-Warning $_.Exception.Message; exit 11 }
}
