$ErrorActionPreference='Stop'
$tileRoot=Join-Path $PSScriptRoot '..\resources\atlas-tiles'
$tileManifest=[IO.File]::ReadAllText((Join-Path $tileRoot 'manifest.json')) | ConvertFrom-Json
$tileFiles=@('shared.dstmap','polar.dstmap') + @(0..11 | ForEach-Object { "dd-$_.dstmap" })
if ($tileManifest.format -cne 'DST2' -or $tileManifest.files.Count -ne 14 -or
    (Compare-Object $tileFiles $tileManifest.files.file) -or
    (Compare-Object $tileFiles @(Get-ChildItem -LiteralPath $tileRoot -Filter '*.dstmap' -File | ForEach-Object Name))) {
    throw 'Unexpected Atlas terrain inventory.'
}
foreach ($tileFile in $tileManifest.files) {
    if ((Get-FileHash -LiteralPath (Join-Path $tileRoot $tileFile.file) -Algorithm SHA256).Hash -ine $tileFile.sha256) {
        throw "Invalid Atlas tile pack: $($tileFile.file)"
    }
}
$root=Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\VmMapHelper'
$definition=[IO.File]::ReadAllText((Join-Path $root 'manifest.json')) | ConvertFrom-Json
if ($definition.schemaVersion -ne 1) { throw 'Invalid VM map package manifest.' }
$expected=@($definition.files.PSObject.Properties.Name | Sort-Object)
$actual=@(Get-ChildItem -LiteralPath $root -File | Where-Object { $_.Extension -in @('.py','.ps1') -and $_.Name -notlike 'test_*' } | ForEach-Object Name | Sort-Object)
if (($expected -join '|') -cne ($actual -join '|')) { throw 'VM map package inventory does not match its manifest.' }
foreach ($entry in $definition.files.PSObject.Properties) {
    if ($entry.Name -notmatch '^[A-Za-z0-9_.-]+$' -or $entry.Name.Contains('..') -or
        (Get-FileHash -LiteralPath (Join-Path $root $entry.Name) -Algorithm SHA256).Hash -ine [string]$entry.Value) {
        throw "VM map package verification failed: $($entry.Name)"
    }
}

$atlasRoot=Join-Path (Split-Path -Parent $root) 'DuneAtlas'
$atlasDefinition=[IO.File]::ReadAllText((Join-Path $atlasRoot 'manifest.json')) | ConvertFrom-Json
$controller=Join-Path $PSScriptRoot '..\..\nextgen\runtime\atlas_control.py'
$digest=(Get-FileHash -LiteralPath (Join-Path $atlasRoot 'manifest.json') -Algorithm SHA256).Hash.ToLowerInvariant()
if ([IO.File]::ReadAllText($controller) -cnotmatch ('(?m)^MANIFEST_SHA = "' + $digest + '"\r?$')) {
    throw 'NextGen Atlas manifest digest mismatch. Run tools/atlas/update-manifest.py.'
}
foreach ($entry in $atlasDefinition.files.PSObject.Properties) {
    if ([IO.Path]::IsPathRooted($entry.Name) -or $entry.Name.Contains('..') -or $entry.Name.Contains(':') -or
        (Get-FileHash -LiteralPath (Join-Path $atlasRoot $entry.Name) -Algorithm SHA256).Hash -ine [string]$entry.Value) {
        throw "VM map asset verification failed: $($entry.Name)"
    }
}
