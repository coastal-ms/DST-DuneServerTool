. (Join-Path $PSScriptRoot 'SoloCosmetics.ps1')
. (Join-Path $PSScriptRoot 'SoloBlueprintSettings.ps1')
. (Join-Path $PSScriptRoot 'SoloXbox.ps1')
$script:DuneSoloSection = '/Script/DuneSandbox.UserServerCustomSettings'
$script:DuneSoloBackupMapsKey = 'm_BaseBackupToolMapRestriction'
$script:DuneSoloSettingKeys = @(
    $script:DuneSoloBackupMapsKey
    'm_DayLengthMinutes',
    'm_NodeValueToSpiceResourceRatio',
    'm_bAreSecurityZonesEnabled',
    'DifficultyLevel',
    'PVPMode',
    'GatheringAmount',
    'CraftingCost',
    'WaterExtractionRate',
    'CraftingTimeMultiplier',
    'BuildingCostMultiplier',
    'ResourceRespawnSpeed',
    'LootRespawnSpeed',
    'FuelBurnTimeMultiplier',
    'InventoryVolumeMultiplier',
    'PlayerInventoryStartingSize',
    'PlayerDamageToPlayer',
    'PlayerDamageToNPC',
    'PlayerDamageToVehicle',
    'PlayerStaminaDrain',
    'IntelPointsGainMultiplier',
    'NPCHealth',
    'NPCDamageToPlayer',
    'NPCDamageToNPC',
    'NPCRespawnMultiplier',
    'PVPDamageStructures',
    'GlobalXpMultiplier',
    'CombatXp',
    'GatheringXp',
    'MissionXp',
    'ItemDurabilityDrainMultiplier',
    'bEnableItemMaxDurabilityLoss',
    'PlayerShieldDamageAbsorptionMultiplier',
    'NPCShieldDamageAbsorptionMultiplier',
    'HeatBuildupRate',
    'ColdBuildupRate',
    'ThirstMultiplier',
    'DropEquipmentOnDeath',
    'bAllowDynamicBuildingDamage',
    'bAllowSandstorms',
    'bAllowSandworms',
    'SandwormConsequences',
    'PlayerDeathLootRule',
    'bIsBuildingRestrictionsEnabled',
    'FiefdomLimit',
    'BuildingPieceLimitMultiplier',
    'MaxLandclaimSegments',
    'bBuildingInfiniteStability',
    'BaseBackupToolTimeRestriction',
    'LandsraadContributionMultiplier',
    'LandsraadSpecializationXpMultiplier',
    'LandsraadFactionStandingMultiplier',
    'bLandsraadDisableDecreeRerollLimit'
)
$script:DuneSoloReadOnlySettingKeys = @('DifficultyLevel', 'PVPMode')
$script:DuneSoloBooleanSettingKeys = @(
    'm_bAreSecurityZonesEnabled',
    'bEnableItemMaxDurabilityLoss',
    'bAllowDynamicBuildingDamage',
    'bAllowSandstorms',
    'bAllowSandworms',
    'bIsBuildingRestrictionsEnabled',
    'bBuildingInfiniteStability',
    'bLandsraadDisableDecreeRerollLimit'
)
$script:DuneSoloIntegerSettingKeys = @('FiefdomLimit', 'MaxLandclaimSegments', 'PlayerInventoryStartingSize')
$script:DuneSoloSelectSettingOptions = @{
    DropEquipmentOnDeath = @('Default', 'None', 'Backpack', 'All')
    SandwormConsequences = @('Default', 'None', 'Backpack', 'All')
    PlayerDeathLootRule = @('DependsOnSecurityZone', 'NeverAllowOtherPlayers', 'AlwaysAllowOtherPlayers')
}
$script:DuneSoloConsoleSection = 'ConsoleVariables'
$script:DuneSoloConsoleSettings = @(
    [ordered]@{
        key = 'dw.EnableBuildablePlacementAlwaysFilled'
        type = 'bool01'
        default = ''
        label = 'Skip hologram placement'
        help = 'Place filled buildables instead of holograms. Independent of Instant build; leave unchecked to keep hologram placement. Unset leaves the file unchanged.'
        status = 'Available'
    },
    [ordered]@{
        key = 'Hydration.SunExposureEnabled'
        type = 'bool01'
        default = '1'
        label = 'Sun Exposure Enabled'
        help = 'Retail Solo confirmed. Disabled prevents sun exposure and its water drain.'
        status = 'Confirmed'
    },
    [ordered]@{
        key = 'Vehicle.MaxVehiclesPerPlayer'
        type = 'int'
        min = 0
        max = 1000
        default = '10'
        label = 'Maximum Vehicles Per Player'
        help = 'Client-driven vehicle cap. 0 means unlimited.'
        status = 'Confirmed'
    },
    [ordered]@{
        key = 'Dune.DisableShieldOnShooting'
        type = 'bool01'
        default = '1'
        label = 'Shield Drops While Shooting'
        help = 'Retail Solo confirmed. Disabled keeps the player shield raised while firing.'
        status = 'Confirmed'
    },
    [ordered]@{
        key = 'Vehicle.RecoveryTimeLimit'; type = 'float'; min = 0; max = 2147483647; default = ''
        label = 'Vehicle Recovery Time Limit'
        help = 'Coastal tested 1 in Solo. Unset leaves game behavior unchanged.'; status = 'Confirmed'
    },
    [ordered]@{
        key = 'dw.VehicleDurabilityDamageMultiplier'; type = 'float'; min = 0; max = 2147483647; default = ''
        label = 'Vehicle Durability Damage Multiplier'
        help = 'Coastal tested 0.01 in Solo. Unset leaves game behavior unchanged.'; status = 'Confirmed'
    },
    [ordered]@{
        key = 'Dune.GlobalMiningOutputMultiplier'; type = 'float'; min = 0; max = 2147483647; default = '1.0'
        label = 'Global Mining Multiplier'; help = 'Scales hand-mining resource output.'; status = 'Available'
    },
    [ordered]@{
        key = 'Dune.GlobalVehicleMiningOutputMultiplier'; type = 'float'; min = 0; max = 2147483647; default = '1.0'
        label = 'Vehicle Mining Multiplier'; help = 'Scales vehicle-mining resource output.'; status = 'Available'
    },
    [ordered]@{
        key = 'dw.FuelBurningMultiplier'; type = 'float'; min = 0; max = 2147483647; default = '1.0'
        label = 'Fuel Burning Duration'; help = 'Scales how long fuel burns. Relaunch Dune to apply.'; status = 'Available'
    },
    [ordered]@{
        key = 'Vehicle.RelocationEnabled'; type = 'bool01'; default = ''
        label = 'Vehicle Relocation Enabled'
        help = 'Coastal tested Enabled (1) in Solo. Unset leaves game behavior unchanged.'; status = 'Confirmed'
    },
    [ordered]@{
        key = 'Vehicle.RecoveryChassisDurabilityReductionFraction'; type = 'float'; min = 0; max = 1; default = ''
        label = 'Recovery Chassis Durability Reduction Fraction'
        help = 'Coastal tested 0.001 in Solo. Enter a fraction from 0 to 1.'; status = 'Confirmed'
    },
    [ordered]@{
        key = 'Vehicle.RecoveryCurrencyBaseCost'; type = 'int'; min = 0; max = 2147483647; default = ''
        label = 'Vehicle Recovery Currency Base Cost'
        help = 'Coastal tested 100 in Solo. Unset leaves game behavior unchanged.'; status = 'Confirmed'
    }
)

function Test-DuneSoloSupportedPlatform {
    $isWindowsVariable = Get-Variable -Name IsWindows -ErrorAction SilentlyContinue
    if ($isWindowsVariable) { return [bool]$isWindowsVariable.Value }
    return ($env:OS -eq 'Windows_NT')
}

function Assert-DuneSoloSupportedPlatform {
    if (-not (Test-DuneSoloSupportedPlatform)) {
        throw 'Solo Mode is available only on the Windows host running Dune: Awakening.'
    }
}

function Get-DuneSoloStatePath {
    $dir = Join-Path $env:APPDATA 'DuneServer'
    Join-Path $dir 'solo-mode.json'
}

function Get-DuneSoloBackupRoot {
    Join-Path $env:LOCALAPPDATA 'DuneServer\SoloBackups'
}

function Get-DuneSoloBackupPolicy {
    $path=Join-Path $env:APPDATA 'DuneServer\solo-backup-policy.json'
    $directory='';$managed=$false;$roots=@()
    if(Test-Path -LiteralPath $path -PathType Leaf){
        $saved=Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        if($saved.PSObject.Properties.Name -contains 'directory'){$directory=[string]$saved.directory}
        if($saved.PSObject.Properties.Name -contains 'managed'){$managed=$saved.managed -eq $true}
        if($saved.PSObject.Properties.Name -contains 'archiveRoots'){$roots=@($saved.archiveRoots | ForEach-Object {[string]$_})}
    }
    $archiveRoot=if($directory){Join-Path ([IO.Path]::GetFullPath($directory)) 'DST-SoloBackups'}else{''}
    if($archiveRoot -and $roots -notcontains $archiveRoot){$roots+=,$archiveRoot}
    @{managed=$managed;directory=$directory;archiveRoot=$archiveRoot;archiveRoots=@($roots);maximumBackups=50;automaticIntervalMinutes=0;pageSize=25}
}

function Get-DuneSoloBackupCharacter {
    param([string]$Path,[string]$AllowedRoot='',[ref]$CacheValid)
    if($CacheValid){$CacheValid.Value=$false}
    $metadataPath=$Path+'.character.json'
    if(-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)){return $null}
    try {
        Assert-DuneSoloNoReparsePath -Path $Path -AllowedRoot $AllowedRoot
        Assert-DuneSoloNoReparsePath -Path $metadataPath -AllowedRoot $AllowedRoot
        if((Get-Item -LiteralPath $metadataPath).Length -gt 16384){return $null}
        $metadata=Get-Content -LiteralPath $metadataPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $file=Get-Item -LiteralPath $Path
        if($metadata.schema -notin @(1,2) -or $metadata.bytes -ne $file.Length -or
           $metadata.modifiedTicks -ne $file.LastWriteTimeUtc.Ticks -or
           $metadata.sha256 -ne (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash){return $null}
        if($metadata.characterCount -eq 1 -and $metadata.characterName -is [string] -and $metadata.characterName.Length -gt 0 -and $metadata.characterName.Length -le 256){
            if($CacheValid){$CacheValid.Value=$true}
            return $metadata.characterName
        }
        if($CacheValid -and $metadata.schema -eq 2){$CacheValid.Value=$true}
    } catch { }
    return $null
}

function Copy-DuneSoloBackupCharacter {
    param([string]$Source,[string]$Destination,[string]$ArchiveRoot)
    if(-not (Get-DuneSoloBackupCharacter -Path $Source)){return}
    $target=$Destination+'.character.json'
    Assert-DuneSoloNoReparsePath -Path $target -AllowedRoot $ArchiveRoot
    if(-not (Test-Path -LiteralPath $target)){
        [IO.File]::Copy($Source+'.character.json',$target,$false)
    }
}

function Copy-DuneSoloBackupToArchive {
    param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$SourceRoot,[Parameter(Mandatory)][string]$ArchiveRoot)
    $sourceFull=[IO.Path]::GetFullPath($Source);$sourceBase=[IO.Path]::GetFullPath($SourceRoot)
    if(-not (Test-DuneSoloPathWithinRoot -Path $sourceFull -Root $sourceBase)){throw 'Backup source escaped the local backup folder.'}
    Assert-DuneSoloNoReparsePath -Path $sourceFull
    $relative=$sourceFull.Substring($sourceBase.TrimEnd('\').Length+1)
    $destination=[IO.Path]::GetFullPath((Join-Path $ArchiveRoot $relative))
    Assert-DuneSoloNoReparsePath -Path $destination -AllowedRoot $ArchiveRoot
    $hash=(Get-FileHash -LiteralPath $sourceFull -Algorithm SHA256).Hash
    if(Test-Path -LiteralPath $destination -PathType Leaf){
        if((Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -eq $hash){Copy-DuneSoloBackupCharacter -Source $sourceFull -Destination $destination -ArchiveRoot $ArchiveRoot;return $destination}
        $destination=Join-Path (Split-Path $destination) ([IO.Path]::GetFileNameWithoutExtension($destination)+'-'+$hash.ToLowerInvariant()+[IO.Path]::GetExtension($destination))
        Assert-DuneSoloNoReparsePath -Path $destination -AllowedRoot $ArchiveRoot
        if(Test-Path -LiteralPath $destination -PathType Leaf){
            if((Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash -eq $hash){Copy-DuneSoloBackupCharacter -Source $sourceFull -Destination $destination -ArchiveRoot $ArchiveRoot;return $destination}
            throw 'An archived filename collision could not be resolved. Local backup retained.'
        }
    }
    New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
    Assert-DuneSoloNoReparsePath -Path $destination -AllowedRoot $ArchiveRoot
    $temp=$destination+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [IO.File]::Copy($sourceFull,$temp,$false)
        if((Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $hash -or (Get-FileHash -LiteralPath $sourceFull -Algorithm SHA256).Hash -ne $hash){throw 'Archive verification failed. Local backup retained.'}
        [IO.File]::SetLastWriteTimeUtc($temp,(Get-Item -LiteralPath $sourceFull).LastWriteTimeUtc)
        [IO.File]::Move($temp,$destination)
    }finally{if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force}}
    Copy-DuneSoloBackupCharacter -Source $sourceFull -Destination $destination -ArchiveRoot $ArchiveRoot
    return $destination
}

function Invoke-DuneSoloBackupRetention {
    param([Parameter(Mandatory)][string]$DbPath,[ValidateRange(0,50)][int]$Keep=50,[string[]]$PreservePaths=@())
    $policy=Get-DuneSoloBackupPolicy
    if(-not $policy.managed){return}
    if(-not $policy.archiveRoot){throw 'Choose an archive folder before enabling backup management.'}
    $root=Get-DuneSoloProfileBackupRoot -DbPath $DbPath
    if(-not (Test-Path -LiteralPath $root -PathType Container)){return}
    Assert-DuneSoloNoReparsePath -Path $root
    $backups=@(Get-ChildItem -LiteralPath $root -Filter '*.db' -File -Recurse | Where-Object {$_.FullName -notlike '*\.delete-staging\*'} | Sort-Object LastWriteTimeUtc -Descending)
    $removeCount=[Math]::Max(0,$backups.Count-$Keep)
    $candidates=@($backups | Sort-Object LastWriteTimeUtc | Where-Object { $PreservePaths -notcontains $_.FullName } | Select-Object -First $removeCount)
    foreach($backup in $candidates){
        # Never delete an archive. A local copy leaves only after its immutable
        # archive copy has been verified; an unavailable archive fails closed.
        Copy-DuneSoloBackupToArchive -Source $backup.FullName -SourceRoot (Get-DuneSoloBackupRoot) -ArchiveRoot $policy.archiveRoot | Out-Null
        Assert-DuneSoloNoReparsePath -Path $backup.FullName
        Remove-Item -LiteralPath $backup.FullName -Force -ErrorAction Stop
    }
}

function Complete-DuneSoloSettingsBackup {
    param([Parameter(Mandatory)]$Result)
    if(-not (Get-DuneSoloBackupPolicy).managed){return $Result}
    $paths = @($Result.backupPaths | Where-Object { $_ })
    if (-not $paths.Count -and $Result.backupPath) { $paths = @($Result.backupPath) }
    $retained = @()
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $root = Join-Path (Get-DuneSoloBackupRoot) 'settings'
        if (-not (Test-DuneSoloPathWithinRoot -Path $path -Root $root)) { $retained += $path; continue }
        Assert-DuneSoloNoReparsePath -Path $path
        $file = Get-Item -LiteralPath $path
        $prefix = $file.BaseName -replace '-\d{8}-\d{6}.*$', ''
        $previous = Get-ChildItem -LiteralPath $root -Filter '*.ini' -File |
            Where-Object { $_.FullName -ne $file.FullName -and ($_.BaseName -replace '-\d{8}-\d{6}.*$', '') -eq $prefix -and $_.CreationTimeUtc -gt [DateTime]::UtcNow.AddMinutes(-15) } |
            Sort-Object CreationTimeUtc | Select-Object -First 1
        if ($previous) { Remove-Item -LiteralPath $file.FullName -Force; $retained += $previous.FullName }
        else { $retained += $file.FullName }
    }
    if ($paths.Count) {
        if ($Result -is [Collections.IDictionary]) { $Result['backupPaths']=@($retained | Select-Object -Unique); $Result['backupPath']=[string]($retained | Select-Object -First 1) }
        else { $Result | Add-Member -NotePropertyName backupPaths -NotePropertyValue @($retained | Select-Object -Unique) -Force; $Result | Add-Member -NotePropertyName backupPath -NotePropertyValue ([string]($retained | Select-Object -First 1)) -Force }
        $root = Join-Path (Get-DuneSoloBackupRoot) 'settings'
        if (Test-Path -LiteralPath $root) {
            foreach ($old in @(Get-ChildItem -LiteralPath $root -Filter '*.ini' -File | Sort-Object CreationTimeUtc -Descending | Select-Object -Skip 50)) {
                Assert-DuneSoloNoReparsePath -Path $old.FullName
                Copy-DuneSoloBackupToArchive -Source $old.FullName -SourceRoot (Get-DuneSoloBackupRoot) -ArchiveRoot (Get-DuneSoloBackupPolicy).archiveRoot | Out-Null
                Remove-Item -LiteralPath $old.FullName -Force
            }
        }
    }
    return $Result
}

function Set-DuneSoloBackupDirectory {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Directory,[bool]$Managed=$false)
    $profile=Get-DuneSoloProfile
    if(-not $profile.dbPath){throw 'Connect the intended Solo profile before changing backup management.'}
    $current=Get-DuneSoloBackupPolicy
    $directoryValue=if($Managed){$Directory.Trim()}else{[string]$current.directory}
    $archiveRoot=[string]$current.archiveRoot;$roots=@($current.archiveRoots);$copied=0
    if($Managed){
        if(-not $directoryValue -or $directoryValue -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+)'){throw 'Choose an absolute archive folder path.'}
        $directoryValue=[IO.Path]::GetFullPath($directoryValue)
        $archiveRoot=Join-Path $directoryValue 'DST-SoloBackups'
        $localRoot=Get-DuneSoloBackupRoot
        if($archiveRoot.Equals($localRoot,[StringComparison]::OrdinalIgnoreCase) -or (Test-DuneSoloPathWithinRoot -Path $archiveRoot -Root $localRoot) -or (Test-DuneSoloPathWithinRoot -Path $localRoot -Root $archiveRoot)){throw 'Choose an archive outside the default backup folder.'}
        if((Test-DuneSoloPathWithinRoot -Path $profile.dbPath -Root $archiveRoot) -or (Test-DuneSoloPathWithinRoot -Path $archiveRoot -Root (Split-Path $profile.dbPath))){throw 'Choose an archive separate from the live game save.'}
        Assert-DuneSoloNoReparsePath -Path $archiveRoot -AllowedRoot $archiveRoot
        $marker=Join-Path $archiveRoot '.dst-solo-backups'
        if((Test-Path -LiteralPath $archiveRoot) -and -not (Test-Path -LiteralPath $marker) -and @(Get-ChildItem -LiteralPath $archiveRoot -File -Recurse).Count){throw 'Choose an empty archive location or an existing DST archive.'}
        New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null
        if(-not (Test-Path -LiteralPath $marker)){[IO.File]::WriteAllText($marker,'DST Solo backups v1',[Text.UTF8Encoding]::new($false))}
        if(Test-Path -LiteralPath $localRoot){
            foreach($backup in @(Get-ChildItem -LiteralPath $localRoot -File -Recurse | Where-Object {$_.Extension -in @('.db','.ini') -and $_.FullName -notlike '*\.delete-staging\*'})){
                Copy-DuneSoloBackupToArchive -Source $backup.FullName -SourceRoot $localRoot -ArchiveRoot $archiveRoot | Out-Null
                $copied++
            }
        }
        if($roots -notcontains $archiveRoot){$roots+=,$archiveRoot}
    }
    $path=Join-Path $env:APPDATA 'DuneServer\solo-backup-policy.json'
    New-Item -ItemType Directory -Path (Split-Path $path) -Force | Out-Null
    $temp=$path+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [IO.File]::WriteAllText($temp,(@{managed=$Managed;directory=$directoryValue;archiveRoots=@($roots);schemaVersion=2}|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $temp -Destination $path -Force
    }finally{if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force}}
    if($Managed){Invoke-DuneSoloBackupRetention -DbPath $profile.dbPath}
    @{ok=$true;root=(Get-DuneSoloBackupRoot);policy=(Get-DuneSoloBackupPolicy);copied=$copied}
}

function Get-DuneSoloDefaultDataRoot {
    Join-Path $env:LOCALAPPDATA 'DuneSandbox\Saved'
}

function Get-DuneSoloHelperPath {
    $candidates = @()
    if ($script:AppDir) {
        $candidates += (Join-Path $script:AppDir 'tools\solo\DuneSoloDb.exe')
    }
    $candidates += (Join-Path $PSScriptRoot '..\..\tools\DuneSoloDb\bin\Release\net10.0-windows\win-x64\publish\DuneSoloDb.exe')
    foreach ($candidate in $candidates) {
        try {
            $full = [IO.Path]::GetFullPath($candidate)
            if (Test-Path -LiteralPath $full -PathType Leaf) { return $full }
        } catch {}
    }
    return $null
}

function Get-DuneSoloGameplayCatalogPath {
    $candidates = @()
    if ($script:AppDir) {
        $candidates += (Join-Path $script:AppDir 'data\gameplay-item-data.json')
    }
    $candidates += (Join-Path $PSScriptRoot '..\..\data\gameplay-item-data.json')
    foreach ($candidate in $candidates) {
        try {
            $full = [IO.Path]::GetFullPath($candidate)
            if (Test-Path -LiteralPath $full -PathType Leaf) { return $full }
        } catch {}
    }
    throw 'DST item metadata is unavailable. Rebuild or reinstall DST.'
}

function Get-DuneSoloDataFilePath {
    param([Parameter(Mandatory)][string]$Name)
    $candidates = @()
    if ($script:AppDir) {
        $candidates += (Join-Path $script:AppDir "data\$Name")
    }
    $candidates += (Join-Path $PSScriptRoot "..\..\data\$Name")
    foreach ($candidate in $candidates) {
        try {
            $full = [IO.Path]::GetFullPath($candidate)
            if (Test-Path -LiteralPath $full -PathType Leaf) { return $full }
        } catch {}
    }
    throw "DST data file is unavailable: $Name"
}

function Get-DuneSoloAdapterDescriptor {
    param([Parameter(Mandatory)][string]$DbPath)

    $profileDir = Split-Path -Parent ([IO.Path]::GetFullPath($DbPath))
    $channel = [IO.Path]::GetFileName((Split-Path -Parent $profileDir))
    $xbox = Get-DuneSoloXboxBlob -Path $DbPath
    if ($xbox) { $channel = 'Xbox' }
    $manifestName = switch ($channel) {
        'FLS_retail' { 'solo-retail-v1.json' }
        'FLS_beta' { 'solo-legacy-v1.json' }
        'Xbox' { 'solo-retail-v1.json' }
        default { '' }
    }
    if (-not $manifestName) {
        return @{
            id = "unsupported-wrapper-v1-$channel"
            channel = $channel
            manifestPath = ''
            capabilities = @()
            supported = $false
            legacy = $false
        }
    }

    $manifestPath = Get-DuneSoloDataFilePath -Name $manifestName
    $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    return @{
        id = [string]$manifest.id
        channel = $channel
        manifestPath = $manifestPath
        capabilities = @($manifest.capabilities | ForEach-Object { [string]$_ })
        supported = $true
        legacy = ($channel -eq 'FLS_beta')
    }
}

function Assert-DuneSoloAdapterCapability {
    param(
        [Parameter(Mandatory)][hashtable]$Profile,
        [Parameter(Mandatory)][string]$Capability
    )

    $adapter = Get-DuneSoloAdapterDescriptor -DbPath ([string]$Profile.dbPath)
    if (-not $adapter.supported) {
        throw "Solo channel '$($adapter.channel)' has no supported DST adapter."
    }
    if ($adapter.capabilities -notcontains '*' -and
        $adapter.capabilities -notcontains $Capability) {
        throw "Solo adapter '$($adapter.id)' has not proven the '$Capability' capability; no save data was changed."
    }
    return $adapter
}

function Read-DuneSoloState {
    $path = Get-DuneSoloStatePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return @{} }
    try {
        $value = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        return @{
            dataRoot = if ($value.dataRoot) { [string]$value.dataRoot } else { '' }
            dbPath = if ($value.dbPath) { [string]$value.dbPath } else { '' }
            adapter = if ($value.adapter) { [string]$value.adapter } else { '' }
        }
    } catch {
        throw "Solo Mode state is malformed: $($_.Exception.Message)"
    }
}

function Save-DuneSoloState {
    param(
        [Parameter(Mandatory)][string]$DataRoot,
        [Parameter(Mandatory)][string]$DbPath,
        [string]$Adapter = ''
    )

    $statePath = Get-DuneSoloStatePath
    $dir = Split-Path -Parent $statePath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if (-not $Adapter) {
        $Adapter = [string](Get-DuneSoloAdapterDescriptor -DbPath $DbPath).id
    }
    $payload = [ordered]@{
        dataRoot = [IO.Path]::GetFullPath($DataRoot)
        dbPath = [IO.Path]::GetFullPath($DbPath)
        adapter = $Adapter
        updatedAt = (Get-Date).ToUniversalTime().ToString('o')
    }
    $temp = "$statePath.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $json = $payload | ConvertTo-Json -Depth 4
        [IO.File]::WriteAllText($temp, $json, (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temp -Destination $statePath -Force
    } finally {
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
    return $payload
}

function Test-DuneSoloPathWithinRoot {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root
    )
    try {
        $fullPath = [IO.Path]::GetFullPath($Path)
        $fullRoot = [IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
        return $fullPath.StartsWith($fullRoot, [StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function Resolve-DuneSoloDataRoot {
    param([Parameter(Mandatory)][string]$SelectedPath)

    $current = [IO.Path]::GetFullPath($SelectedPath)
    if (-not (Test-Path -LiteralPath $current -PathType Container)) {
        throw "Selected Solo folder does not exist: $current"
    }
    for ($i = 0; $i -lt 8 -and $current; $i++) {
        $hasConfig = Test-Path -LiteralPath (Join-Path $current 'Config') -PathType Container
        $hasCloud = Test-Path -LiteralPath (Join-Path $current 'Cloud') -PathType Container
        if ($hasConfig -or $hasCloud -or ([IO.Path]::GetFileName($current) -eq 'Saved')) {
            return $current
        }
        $parent = Split-Path -Parent $current
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
    return [IO.Path]::GetFullPath($SelectedPath)
}

function Find-DuneSoloProfiles {
    param([Parameter(Mandatory)][string]$DataRoot)

    $root = [IO.Path]::GetFullPath($DataRoot)
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { return @() }
    if ([IO.Path]::GetFileName($root) -eq 'wgs') { return @(Find-DuneSoloXboxProfiles -DataRoot $root) }

    $searchRoot = Join-Path $root 'Cloud\PlayerClientStorage'
    if (-not (Test-Path -LiteralPath $searchRoot -PathType Container)) {
        $searchRoot = $root
    }
    $files = @(Get-ChildItem -LiteralPath $searchRoot -Filter 'game.db' -File -Recurse -ErrorAction SilentlyContinue |
        Select-Object -First 20)
    $profiles = foreach ($file in $files) {
        $profileDir = Split-Path -Parent $file.FullName
        $channelDir = Split-Path -Parent $profileDir
        $adapter = Get-DuneSoloAdapterDescriptor -DbPath $file.FullName
        [pscustomobject]@{
            id = [IO.Path]::GetFileName($profileDir)
            platform = 'steam'
            dataRoot = $DataRoot
            channel = [IO.Path]::GetFileName($channelDir)
            adapter = [string]$adapter.id
            legacy = [bool]$adapter.legacy
            dbPath = $file.FullName
            modifiedAt = $file.LastWriteTimeUtc.ToString('o')
            bytes = [long]$file.Length
        }
    }
    return @($profiles | Sort-Object `
        @{ Expression = { if ($_.channel -eq 'FLS_retail') { 0 } elseif ($_.channel -eq 'FLS_beta') { 1 } else { 2 } } }, `
        @{ Expression = { $_.modifiedAt }; Descending = $true })
}

function Get-DuneSoloDiscovery {
    param([string]$SelectedPath = '', [ValidateSet('auto','steam','xbox')][string]$Platform = 'auto')

    Assert-DuneSoloSupportedPlatform
    if (-not $SelectedPath.Trim()) {
        $roots = @()
        if ($Platform -ne 'xbox') { $roots += Get-DuneSoloDefaultDataRoot }
        if ($Platform -ne 'steam') { $roots += @(Get-DuneSoloXboxRoots) }
        $profiles = @($roots | ForEach-Object { Find-DuneSoloProfiles -DataRoot $_ })
        $suggested = if ($profiles.Count -eq 1) { [string]$profiles[0].dbPath } else { '' }
        return @{ ok = $true; dataRoot = if ($roots.Count -eq 1) { $roots[0] } else { '' }; settingsPath = ''; profiles = $profiles; suggestedDbPath = $suggested }
    }
    $selectedFull = [IO.Path]::GetFullPath($SelectedPath)
    $dataRoot = Resolve-DuneSoloDataRoot -SelectedPath $selectedFull
    $ancestor = $selectedFull
    for ($i = 0; $i -lt 5 -and $ancestor; $i++) {
        if ([IO.Path]::GetFileName($ancestor) -eq 'wgs') { $dataRoot = $ancestor; break }
        $ancestor = Split-Path -Parent $ancestor
    }
    $profiles = @(Find-DuneSoloProfiles -DataRoot $dataRoot)
    $directDb = Join-Path $selectedFull 'game.db'
    $suggestedDb = ''
    if (Test-Path -LiteralPath $directDb -PathType Leaf) {
        $suggestedDb = $directDb
    } elseif (@($profiles | Where-Object channel -eq 'FLS_retail').Count -eq 1) {
        $suggestedDb = [string]@($profiles | Where-Object channel -eq 'FLS_retail')[0].dbPath
    } elseif ($profiles.Count -eq 1) {
        $suggestedDb = [string]$profiles[0].dbPath
    }
    return @{
        ok = $true
        dataRoot = $dataRoot
        settingsPath = Join-Path $dataRoot 'Config\Windows\ServerCustomSettings.ini'
        profiles = $profiles
        suggestedDbPath = $suggestedDb
    }
}

function Get-DuneSoloGameProcesses {
    $names = @('DuneSandbox', 'DuneSandbox_BE', 'DuneSandbox-Win64-Shipping', 'DuneSandbox-WinGDK-Shipping', 'AppDuneAwakeningShipping')
    $found = @()
    foreach ($name in $names) {
        try {
            $found += @(Get-Process -Name $name -ErrorAction SilentlyContinue | ForEach-Object {
                [pscustomobject]@{ name = $_.ProcessName; pid = [int]$_.Id }
            })
        } catch {}
    }
    return @($found | Sort-Object pid -Unique)
}

function Assert-DuneSoloGameClosed {
    $processes = @(Get-DuneSoloGameProcesses)
    if ($processes.Count -gt 0) {
        $names = ($processes | ForEach-Object { "$($_.name) (PID $($_.pid))" }) -join ', '
        throw "Dune: Awakening is still running: $names. Close the game completely before writing Solo data."
    }
}

function Invoke-DuneSoloHelper {
    param(
        [Parameter(Mandatory)][ValidateSet('inspect','diagnostics','journey-nodes','codex','activity','grant-codex','character-xp','faction-progression','set-specialization','reset-specialization-rewards','backup','backup-character','backup-characters','restore','grant-items','delete-item','edit-item','delete-item-group','import-blueprint','list-blueprints','export-blueprint','cross-map-restore-status','cross-map-restore-save','set-currencies','rename-character','fill-water','set-weapon-ammo','repair-equipment','max-augment-attributes','max-specializations','complete-fremen','complete-npe','reset-post-npe','enable-skills','set-progression-points','unlock-main-quest','unlock-trainer','unlock-testing-stations','grant-legitimate-customization')][string]$Command,
        [Parameter(Mandatory)][hashtable]$Arguments
    )

    $helper = Get-DuneSoloHelperPath
    if($Arguments['safety-backup'] -or $Command -eq 'backup'){
        $backupProfile=Get-DuneSoloProfile
        Invoke-DuneSoloBackupRetention -DbPath $backupProfile.dbPath -Keep 49 -PreservePaths @([string]$Arguments['input'])
    }
    foreach ($key in @('input','target')) {
        if ($Arguments[$key] -and (Get-DuneSoloXboxBlob -Path ([string]$Arguments[$key]))) {
            if ($Command -notin @('inspect','diagnostics','journey-nodes','codex','activity','backup','backup-character','backup-characters','list-blueprints','export-blueprint')) {
                $prepared = New-DuneSoloXboxMutation -Command $Command -Arguments $Arguments
                $committed = Commit-DuneSoloXboxMutation -Prepared $prepared
                $result = $prepared.result
                $result | Add-Member -NotePropertyName containerBackup -NotePropertyValue $committed.containerBackup -Force
                return $result
            }
            if ($Command -eq 'backup') { Backup-DuneSoloXboxAccount -Blob (Get-DuneSoloXboxBlob -Path $Arguments[$key]) | Out-Null }
        }
    }
    if (-not $helper) {
        throw 'DuneSoloDb.exe is unavailable. Rebuild or reinstall DST with Solo Mode support.'
    }
    # Every mutation retains its own exact before-state. A save path and a
    # recent timestamp do not prove continuity after game activity/recreation.
    [void]$Arguments.Remove('reuse-recovery-snapshot')
    if ((Get-DuneSoloBackupPolicy).managed -and $Arguments['safety-backup'] -and $Command -notmatch '^(restore|reset-|delete-|edit-item|import-blueprint)') {
        $profile = Get-DuneSoloProfile
        $automaticDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'automatic'
        New-Item -ItemType Directory -Path $automaticDir -Force | Out-Null
        Assert-DuneSoloNoReparsePath -Path $automaticDir
        $Arguments['safety-backup'] = Join-Path $automaticDir ('game-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff') + '-' + [guid]::NewGuid().ToString('N') + '.db')
    }
    $cli = @('--command', $Command)
    foreach ($key in ($Arguments.Keys | Sort-Object)) {
        $cli += "--$key"
        $cli += [string]$Arguments[$key]
    }
    $output = @(& $helper @cli 2>&1)
    $exitCode = $LASTEXITCODE
    $raw = ($output -join "`n").Trim()
    $result = $null
    if ($raw) {
        try { $result = $raw | ConvertFrom-Json } catch {}
    }
    if ($exitCode -ne 0) {
        $message = if ($result -and $result.error) { [string]$result.error } elseif ($raw) { $raw } else { "DuneSoloDb failed with exit code $exitCode." }
        throw $message
    }
    if (-not $result -or -not $result.ok) {
        throw 'DuneSoloDb returned an invalid result.'
    }
    if ($Arguments['safety-backup'] -or $Command -eq 'backup') {
        try { Invoke-DuneSoloBackupRetention -DbPath (Get-DuneSoloProfile).dbPath }
        catch { $result | Add-Member -NotePropertyName backupWarning -NotePropertyValue "The change succeeded, but old backups could not be pruned: $($_.Exception.Message)" -Force }
    }
    return $result
}

function Assert-DuneSoloProgressionAdapter {
    param([Parameter(Mandatory)][hashtable]$Profile)
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath ([string]$Profile.dbPath)
    Assert-DuneSoloAdapterCapability -Profile $Profile -Capability 'progression' | Out-Null
}

function Invoke-DuneSoloProgressionAction {
    param(
        [Parameter(Mandatory)][ValidateSet('max-specializations','complete-fremen','complete-npe','reset-post-npe','enable-skills')][string]$Action,
        [Parameter(Mandatory)][string]$Confirm,
        [Parameter(Mandatory)][string]$ExpectedConfirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne $ExpectedConfirm) {
        throw 'Confirm the offline Solo progression action before continuing.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before changing progression.'
    }
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-$Action-$stamp.db"
    $arguments = @{
        input = $profile.dbPath
        'safety-backup' = $safety
        adapter = $adapter.manifestPath
    }
    if ($Action -eq 'reset-post-npe') {
        $arguments['reset-catalog'] = Get-DuneSoloDataFilePath -Name 'post-npe-reset.json'
    } elseif ($Action -eq 'max-specializations') {
        $arguments['keystones'] = Get-DuneSoloDataFilePath -Name 'dune-keystones.json'
    } elseif ($Action -eq 'enable-skills') {
        $arguments['skills'] = Get-DuneSoloDataFilePath -Name 'dune-skills-catalog.json'
        $arguments['tags'] = Get-DuneSoloDataFilePath -Name 'dune-tags.json'
    }
    return Invoke-DuneSoloHelper -Command $Action -Arguments $arguments
}

function Unlock-DuneSoloMainQuest {
    param([Parameter(Mandatory)][string]$Quest, [string]$Confirm, [switch]$IncludeFactionContracts, [ValidateSet('auto','poison','no-poison','clear-journal','restore-journal')][string]$WarProfiteer = 'auto')
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'UNLOCK SOLO MAIN QUEST') { throw 'Confirm the Solo Journey unlock before continuing.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    Invoke-DuneSoloHelper -Command 'unlock-main-quest' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = Join-Path $safetyDir "game-before-main-quest-$stamp.db"
        adapter = $adapter.manifestPath
        tags = Get-DuneSoloDataFilePath -Name 'dune-tags.json'
        quest = $Quest
        'include-faction-contracts' = ([bool]$IncludeFactionContracts).ToString()
        'war-profiteer' = $WarProfiteer
    }
}

function Unlock-DuneSoloTestingStations {
    param([Parameter(Mandatory)][ValidateSet('all','DA_Dgn_024_Darkness','DA_Dgn_089_Radiation','DA_Dgn_136_Fire','DA_Dgn_152_Electric','DA_Dgn_195_Poison','DA_Dgn_Pit','DA_Dgn_Facility')][string]$Station, [string]$Confirm, [ValidateRange(1,999)][int]$ChallengeLevel)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'UNLOCK SOLO TESTING STATIONS') { throw 'Confirm the Solo Testing Station unlock before continuing.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $arguments = @{
        input = $profile.dbPath
        'safety-backup' = Join-Path $safetyDir "game-before-testing-stations-$stamp.db"
        adapter = $adapter.manifestPath
        station = $Station
    }
    if ($PSBoundParameters.ContainsKey('ChallengeLevel')) { $arguments['challenge-level'] = $ChallengeLevel }
    Invoke-DuneSoloHelper -Command 'unlock-testing-stations' -Arguments $arguments
}

function Unlock-DuneSoloTrainer {
    param([Parameter(Mandatory)][ValidateSet('Swordmaster','Trooper','Mentat','BeneGesserit','Planetologist')][string]$Job, [string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'UNLOCK SOLO TRAINER') { throw 'Confirm the Solo trainer unlock before continuing.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    Invoke-DuneSoloHelper -Command 'unlock-trainer' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = Join-Path $safetyDir "game-before-trainer-$stamp.db"
        adapter = $adapter.manifestPath
        tags = Get-DuneSoloDataFilePath -Name 'dune-tags.json'
        job = $Job
    }
}

function Set-DuneSoloProgressionPoints {
    param(
        [Parameter(Mandatory)][long]$SkillPoints,
        [Parameter(Mandatory)][long]$Intel,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO PROGRESSION POINTS') {
        throw 'Confirm the offline Solo progression-point change before continuing.'
    }
    if ($SkillPoints -lt 0 -or $SkillPoints -gt 2000000000) {
        throw 'Skill points must be between 0 and 2000000000.'
    }
    if ($Intel -lt 0 -or $Intel -gt 2000000000) {
        throw 'Intel points must be between 0 and 2000000000.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before changing progression points.'
    }
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-set-progression-points-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'set-progression-points' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
        adapter = $adapter.manifestPath
        'skill-points' = $SkillPoints
        intel = $Intel
    }
}

function Fill-DuneSoloWaterContainer {
    param(
        [Parameter(Mandatory)][long]$ItemId,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'FILL SOLO WATER') {
        throw 'Confirm the offline water-container fill before continuing.'
    }
    Assert-DuneSoloGameClosed
    if ($ItemId -le 0) { throw 'Choose a water container to fill.' }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before filling a water container.'
    }
    $adapter = Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'water-fill'
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-fill'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-water-fill-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'fill-water' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
        'item-id' = $ItemId
        adapter = $adapter.manifestPath
    }
}

function Rename-DuneSoloCharacter {
    param([string]$Name, [string]$ExpectedName, [string]$Confirm)

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -cne 'RENAME SOLO CHARACTER') { throw 'Confirm the offline character rename before continuing.' }
    Assert-DuneSoloGameClosed
    $Name = $Name.Trim()
    if (!$Name -or $Name -match '[\p{Cc}]' -or [Text.Encoding]::UTF8.GetByteCount($Name) -gt 256) {
        throw 'Enter a character name of at most 256 UTF-8 bytes without control characters.'
    }
    if ([string]::IsNullOrWhiteSpace($ExpectedName)) {
        throw 'Refresh the connected Solo profile to read the current character picker name.'
    }
    $profile = Get-DuneSoloProfile
    if (!$profile.dbPath -or !(Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before renaming the character.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'rename-character' | Out-Null
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-rename'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    Assert-DuneSoloNoReparsePath -Path $safetyDir
    $stamp = [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff')
    Invoke-DuneSoloHelper -Command 'rename-character' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = Join-Path $safetyDir "game-before-rename-$stamp.db"
        'expected-name-base64' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($ExpectedName))
        'name-base64' = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Name))
    }
}

function Set-DuneSoloCurrencies {
    param(
        [Parameter(Mandatory)][long]$Solari,
        [Parameter(Mandatory)][long]$Scrip,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO CURRENCIES') {
        throw 'Confirm the offline currency write before continuing.'
    }
    Assert-DuneSoloGameClosed
    foreach ($entry in @(@{ name = 'Solari'; value = $Solari }, @{ name = 'Landsraad Scrip'; value = $Scrip })) {
        if ($entry.value -lt 0 -or $entry.value -gt 2000000000) {
            throw "$($entry.name) must be between 0 and 2000000000."
        }
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before setting currencies.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'currencies' | Out-Null
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-currency'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-currency-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'set-currencies' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
        solari = $Solari
        scrip = $Scrip
    }
}

function Invoke-DuneSoloGiveItems {
    param(
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][object[]]$Items,
        [Parameter(Mandatory)][string]$Confirm,
        [bool]$ModdedStorageCapacity = $false
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'GIVE SOLO ITEMS') {
        throw 'Confirm the offline item grant before continuing.'
    }

    Assert-DuneSoloGameClosed
    if (-not $Destination.Trim()) { throw 'Choose a Solo inventory destination.' }
    if ($Items.Count -lt 1 -or $Items.Count -gt 200) {
        throw 'Grant between 1 and 200 item templates per operation.'
    }

    $normalized = @()
    foreach ($item in $Items) {
        $template = ''
        $quantity = 0
        $quality = 0
        $augments = @()
        if ($item -is [hashtable]) {
            if ($item.ContainsKey('templateId')) { $template = [string]$item.templateId }
            if ($item.ContainsKey('quantity')) { $quantity = [int]$item.quantity }
            if ($item.ContainsKey('quality')) { $quality = [int]$item.quality }
            if ($item.ContainsKey('augments')) { $augments = @($item.augments) }
        } else {
            if ($item.PSObject.Properties.Name -contains 'templateId') { $template = [string]$item.templateId }
            if ($item.PSObject.Properties.Name -contains 'quantity') { $quantity = [int]$item.quantity }
            if ($item.PSObject.Properties.Name -contains 'quality') { $quality = [int]$item.quality }
            if ($item.PSObject.Properties.Name -contains 'augments') { $augments = @($item.augments) }
        }
        $template = $template.Trim()
        if (-not $template) { throw 'Item id is required.' }
        if ($template -match '^\d+$') {
            throw "Invalid item id '$template' - choose an item class from the catalog, not a number."
        }
        if ($quantity -lt 1 -or $quantity -gt 100000) {
            throw "Quantity for $template must be between 1 and 100000."
        }
        if ($quality -lt 0 -or $quality -gt 5) {
            throw "Quality for $template must be between 0 and 5."
        }
        $augments = @(ConvertTo-DuneAugmentSelections -Augments $augments)
        if ($augments.Count -gt 0 -and $quantity -ne 1) {
            throw 'Pre-augmented grants require a quantity of 1.'
        }
        $normalized += [ordered]@{
            templateId = $template.Trim()
            quantity = $quantity
            quality = $quality
            augments = @($augments)
        }
    }

    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before giving items.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'item-grant' | Out-Null
    $profileBackupRoot = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $safetyDir = Join-Path $profileBackupRoot 'pre-grant'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-item-grant-$stamp.db"
    $plan = [ordered]@{
        destination = $Destination.Trim()
        moddedStorageCapacity = $ModdedStorageCapacity
        items = @($normalized)
    }
    $planPath = Join-Path $env:TEMP "dune-solo-grant-$([guid]::NewGuid().ToString('N')).json"
    try {
        $json = $plan | ConvertTo-Json -Depth 8 -Compress
        [IO.File]::WriteAllText($planPath, $json, (New-Object Text.UTF8Encoding($false)))
        return Invoke-DuneSoloHelper -Command 'grant-items' -Arguments @{
            input = $profile.dbPath
            'safety-backup' = $safety
            plan = $planPath
            catalog = Get-DuneSoloGameplayCatalogPath
            'augment-catalog' = Get-DuneAugmentCatalogPath
        }
    } finally {
        Remove-Item -LiteralPath $planPath -Force -ErrorAction SilentlyContinue
    }
}

function Set-DuneSoloWeaponAmmo {
    param(
        [Parameter(Mandatory)][long]$ItemId,
        [Parameter(Mandatory)][long]$Ammo,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO WEAPON AMMO') {
        throw 'Confirm the offline weapon ammo update before continuing.'
    }
    Assert-DuneSoloGameClosed
    if ($ItemId -le 0) { throw 'Choose a ranged weapon.' }
    if ($Ammo -lt 0 -or $Ammo -gt 2000000000) {
        throw 'Ammo must be between 0 and 2000000000.'
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before changing weapon ammo.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'weapon-ammo' | Out-Null
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-ammo'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-weapon-ammo-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'set-weapon-ammo' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
        'item-id' = $ItemId
        ammo = $Ammo
        catalog = Get-DuneSoloGameplayCatalogPath
    }
}

function Set-DuneSoloInventoryItem {
    param([long]$ItemId,[string]$Revision,[string]$Field,[string]$Values,[string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'EDIT SOLO ITEM') { throw 'Confirm the Solo inventory edit.' }
    Assert-DuneSoloGameClosed
    if ($ItemId -le 0 -or $Revision -notmatch '^[a-f0-9]{64}$' -or $Field -notin @('stack','water','durability')) { throw 'Refresh and select a valid inventory item.' }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) { throw 'Connect a valid Solo save.' }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'item-edit' | Out-Null
    $dir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-item-edit'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $request = Join-Path $dir ('edit-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        [IO.File]::WriteAllText($request, $Values, [Text.UTF8Encoding]::new($false))
        Invoke-DuneSoloHelper -Command 'edit-item' -Arguments @{
            input=$profile.dbPath; 'safety-backup'=(Join-Path $dir ('game-before-edit-' + [guid]::NewGuid().ToString('N') + '.db'))
            catalog=(Get-DuneSoloGameplayCatalogPath); 'item-id'=$ItemId; revision=$Revision; field=$Field; 'values-file'=$request
        }
    } finally { Remove-Item -LiteralPath $request -Force -ErrorAction SilentlyContinue }
}

function Remove-DuneSoloInventoryItem {
    param(
        [Parameter(Mandatory)][long]$ItemId,
        [Parameter(Mandatory)][long]$ExpectedStackSize,
        [Parameter(Mandatory)][long]$Quantity,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'DELETE SOLO ITEM') {
        throw 'Confirm the offline Solo item deletion before continuing.'
    }
    Assert-DuneSoloGameClosed
    if ($ItemId -le 0) { throw 'Choose a Solo inventory item.' }
    if ($ExpectedStackSize -lt 0) { throw 'Expected stack size cannot be negative.' }
    if ($Quantity -lt 0 -or $Quantity -gt $ExpectedStackSize -or
        ($ExpectedStackSize -gt 0 -and $Quantity -eq 0)) {
        throw 'Delete quantity must match an empty stack or be between 1 and the current stack size.'
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before deleting an item.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'item-delete' | Out-Null
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-item-delete'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-item-delete-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'delete-item' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
        'item-id' = $ItemId
        'expected-stack-size' = $ExpectedStackSize
        quantity = $Quantity
        catalog = Get-DuneSoloGameplayCatalogPath
    }
}

function Remove-DuneSoloInventoryGroup {
    param([Parameter(Mandatory)][string]$TemplateId,
          [Parameter(Mandatory)][string]$Destination,
          [Parameter(Mandatory)][long]$ExpectedCount,
          [Parameter(Mandatory)][long]$ExpectedTotal,
          [Parameter(Mandatory)][string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'DELETE SOLO ITEM GROUP') { throw 'Confirm the Solo item group deletion.' }
    Assert-DuneSoloGameClosed
    if ($ExpectedCount -le 0 -or $ExpectedTotal -lt 0) { throw 'Refresh and review the selected item total.' }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before deleting items.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'item-delete' | Out-Null
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-item-delete'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $safety = Join-Path $safetyDir ('game-before-item-group-delete-' + [guid]::NewGuid().ToString('N') + '.db')
    Invoke-DuneSoloHelper -Command 'delete-item-group' -Arguments @{
        input = $profile.dbPath; 'safety-backup' = $safety
        'template-id' = $TemplateId; destination = $Destination
        'expected-count' = $ExpectedCount; 'expected-total' = $ExpectedTotal
        catalog = Get-DuneSoloGameplayCatalogPath
    }
}

function Invoke-DuneSoloCrossMapRestore {
    param([switch]$Save, [bool]$Enabled)

    Assert-DuneSoloSupportedPlatform
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or (Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath).channel -ne 'FLS_retail') {
        return @{ok=$true;available=$false;message='This Solo save does not have a verified cross-map restore adapter.'}
    }
    if (-not $Save) {
        return Invoke-DuneSoloHelper -Command 'cross-map-restore-status' -Arguments @{input=$profile.dbPath}
    }

    $backupRoot = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    return Invoke-DuneSoloHelper -Command 'cross-map-restore-save' -Arguments @{
        input=$profile.dbPath
        enabled=[string]$Enabled
        'safety-backup'=Join-Path $backupRoot "game-before-cross-map-$([guid]::NewGuid().ToString('N')).db"
    }
}

function Get-DuneSoloBlueprints {
    Assert-DuneSoloSupportedPlatform
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before listing blueprints.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'blueprint-read' | Out-Null
    return Invoke-DuneSoloHelper -Command 'list-blueprints' -Arguments @{
        input = $profile.dbPath
    }
}

function Export-DuneSoloBlueprint {
    param([Parameter(Mandatory)][long]$Id)

    Assert-DuneSoloSupportedPlatform
    if ($Id -le 0) {
        throw 'Choose a saved Solo blueprint to export.'
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before exporting a blueprint.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'blueprint-read' | Out-Null
    return Invoke-DuneSoloHelper -Command 'export-blueprint' -Arguments @{
        input = $profile.dbPath
        id = $Id
    }
}

function Import-DuneSoloBlueprint {
    param(
        [Parameter(Mandatory)]$Blueprint,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'IMPORT SOLO BLUEPRINT') {
        throw 'Confirm the offline blueprint import before continuing.'
    }
    Assert-DuneSoloGameClosed
    if ($null -eq $Blueprint) {
        throw 'Choose a portable blueprint file to import.'
    }

    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before importing a blueprint.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'blueprint-import' | Out-Null
    $profileBackupRoot = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $safetyDir = Join-Path $profileBackupRoot 'pre-blueprint'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-blueprint-import-$stamp.db"
    $blueprintPath = Join-Path $env:TEMP "dune-solo-blueprint-$([guid]::NewGuid().ToString('N')).json"
    try {
        $json = $Blueprint | ConvertTo-Json -Depth 12 -Compress
        [IO.File]::WriteAllText($blueprintPath, $json, (New-Object Text.UTF8Encoding($false)))
        return Invoke-DuneSoloHelper -Command 'import-blueprint' -Arguments @{
            input = $profile.dbPath
            'safety-backup' = $safety
            blueprint = $blueprintPath
        }
    } finally {
        Remove-Item -LiteralPath $blueprintPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-DuneSoloMaxAugmentAttributes {
    param([Parameter(Mandatory)][string]$Confirm)

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'MAX SOLO AUGMENT ATTRIBUTES') {
        throw 'Confirm the offline augment update before continuing.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before maximizing augment attributes.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'augment-max' | Out-Null
    $profileBackupRoot = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $safetyDir = Join-Path $profileBackupRoot 'pre-augment'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-augment-max-$stamp.db"
    return Invoke-DuneSoloHelper -Command 'max-augment-attributes' -Arguments @{
        input = $profile.dbPath
        'safety-backup' = $safety
    }
}

function Get-DuneSoloProfile {
    $state = Read-DuneSoloState
    $dataRoot = if ($state.dataRoot) { [string]$state.dataRoot } else { Get-DuneSoloDefaultDataRoot }
    $profiles = @(Find-DuneSoloProfiles -DataRoot $dataRoot)
    $dbPath = if ($state.dbPath) { [string]$state.dbPath } else { '' }
    if ($dbPath -and [IO.Path]::GetFileName($dataRoot) -eq 'wgs') {
        $container = Split-Path -Parent $dbPath
        $current = @($profiles | Where-Object { (Split-Path -Parent $_.dbPath) -ieq $container })
        if ($current.Count -eq 1) { $dbPath = [string]$current[0].dbPath }
    }
    if ($dbPath -and -not (Test-DuneSoloPathWithinRoot -Path $dbPath -Root $dataRoot)) {
        throw 'Saved Solo database path is outside the configured data root.'
    }
    if (-not $dbPath) {
        $retailProfiles = @($profiles | Where-Object channel -eq 'FLS_retail')
        if ($retailProfiles.Count -eq 1) {
            $dbPath = [string]$retailProfiles[0].dbPath
        } elseif ($profiles.Count -eq 1) {
            $dbPath = [string]$profiles[0].dbPath
        }
    }
    $adapter = if ($dbPath) { Get-DuneSoloAdapterDescriptor -DbPath $dbPath } else { $null }
    $settingsPath = if ($adapter -and $adapter.channel -eq 'Xbox') { Join-Path (Get-DuneSoloDefaultDataRoot) 'Config\WinGDK\ServerCustomSettings.ini' } else { Join-Path $dataRoot 'Config\Windows\ServerCustomSettings.ini' }
    return @{
        dataRoot = $dataRoot
        dbPath = $dbPath
        settingsPath = $settingsPath
        adapter = if ($adapter) { [string]$adapter.id } else { '' }
        channel = if ($adapter) { [string]$adapter.channel } else { '' }
        legacyAdapter = if ($adapter) { [bool]$adapter.legacy } else { $false }
        profiles = $profiles
    }
}

function Connect-DuneSoloProfile {
    param(
        [Parameter(Mandatory)][string]$SelectedPath,
        [string]$DbPath = ''
    )

    Assert-DuneSoloSupportedPlatform
    $discovery = Get-DuneSoloDiscovery -SelectedPath $SelectedPath
    $dataRoot = [string]$discovery.dataRoot
    $profiles = @($discovery.profiles)
    if (-not $DbPath -and $discovery.suggestedDbPath) {
        $DbPath = [string]$discovery.suggestedDbPath
    }
    if ($DbPath) {
        $DbPath = [IO.Path]::GetFullPath($DbPath)
        $xbox = Get-DuneSoloXboxBlob -Path $DbPath -ResolveCurrentGame
        if ($xbox) {
            $DbPath = $xbox.dbPath
            $dataRoot = Split-Path -Parent $xbox.account
        }
        if (-not (Test-DuneSoloPathWithinRoot -Path $DbPath -Root $dataRoot)) {
            throw 'Selected Solo database is outside the chosen data root.'
        }
        if (-not (Test-Path -LiteralPath $DbPath -PathType Leaf)) {
            throw "Selected Solo database was not found: $DbPath"
        }
    } elseif ($profiles.Count -eq 1) {
        $DbPath = [string]$profiles[0].dbPath
    } elseif ($profiles.Count -eq 0) {
        throw 'No game.db was found below the selected Solo data folder.'
    } else {
        throw "Found $($profiles.Count) Solo saves. Select one profile explicitly."
    }

    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $DbPath
    if (-not $adapter.supported) {
        throw "Selected Solo channel '$($adapter.channel)' has no supported DST adapter."
    }
    $inspection = Invoke-DuneSoloHelper -Command inspect -Arguments @{
        input = $DbPath
        catalog = Get-DuneSoloGameplayCatalogPath
        adapter = $adapter.manifestPath
    }
    Save-DuneSoloState -DataRoot $dataRoot -DbPath $DbPath -Adapter $adapter.id | Out-Null
    if ($script:DuneSoloLoaderRoot -and (Get-Command Set-DuneSoloModPlatform -ErrorAction SilentlyContinue)) {
        $modPlatform = if ($adapter.channel -eq 'Xbox') { 'xbox' } else { 'steam' }
        Set-DuneSoloModPlatform -Platform $modPlatform
    }
    return Get-DuneSoloStatus
}

function Get-DuneSoloStatus {
    $runtime = Get-DuneSoloRuntime
    if (-not $runtime.supported) {
        return @{
            ok = $true
            supported = $false
            platform = $runtime.platform
            connected = $false
            dataRoot = ''
            dbPath = ''
            profileToken = ''
            settingsPath = ''
            adapter = ''
            channel = ''
            legacyAdapter = $false
            profiles = @()
            gameRunning = $false
            processes = @()
            helperAvailable = $false
            inspection = $null
            inspectionError = 'Solo Mode is available only on Windows.'
            backupRoot = ''
        }
    }
    $profile = Get-DuneSoloProfile
    $processes = @($runtime.processes)
    $connected = [bool]($profile.dbPath -and (Test-Path -LiteralPath $profile.dbPath -PathType Leaf))
    $inspection = $null
    $inspectionError = ''
    if ($connected) {
        try {
            $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
            if (-not $adapter.supported) {
                throw "Selected Solo channel '$($adapter.channel)' has no supported DST adapter."
            }
            $inspection = Invoke-DuneSoloHelper -Command inspect -Arguments @{
                input = $profile.dbPath
                catalog = Get-DuneSoloGameplayCatalogPath
                adapter = $adapter.manifestPath
            }
        } catch {
            $inspectionError = $_.Exception.Message
        }
    }
    return @{
        ok = $true
        supported = $true
        platform = $runtime.platform
        connected = $connected
        dataRoot = $profile.dataRoot
        dbPath = $profile.dbPath
        profileToken = if ($profile.dbPath) { Get-DuneSoloProfileToken -DbPath $profile.dbPath } else { '' }
        settingsPath = $profile.settingsPath
        adapter = $profile.adapter
        channel = $profile.channel
        legacyAdapter = [bool]$profile.legacyAdapter
        profiles = @($profile.profiles)
        gameRunning = ($processes.Count -gt 0)
        processes = $processes
        helperAvailable = [bool]$runtime.helperAvailable
        cosmeticOwnership = Get-DuneSoloCosmeticOwnership -Inspection $inspection
        inspection = $inspection
        inspectionError = $inspectionError
        backupRoot = Get-DuneSoloBackupRoot
    }
}

function Get-DuneSoloRuntime {
    $supported = Test-DuneSoloSupportedPlatform
    $processes = @()
    if ($supported) {
        $processes = @(Get-DuneSoloGameProcesses)
    }
    return @{
        ok = $true
        supported = $supported
        platform = [Runtime.InteropServices.RuntimeInformation]::OSDescription
        gameRunning = ($processes.Count -gt 0)
        processes = $processes
        helperAvailable = ($supported -and [bool](Get-DuneSoloHelperPath))
    }
}

function Get-DuneSoloNativeSettingsPath {
    param([Parameter(Mandatory)]$Profile)

    if ($Profile.channel -eq 'FLS_retail' -and $Profile.dbPath) {
        # 1.5.20 loads this storage file before the machine-local INI, and
        # migrates the local INI only when the storage file is absent.
        $cloudPath = Join-Path (Split-Path -Parent ([string]$Profile.dbPath)) 'SOLO\ServerCustomSettings.ini'
        Assert-DuneSoloConfigPath -Path $cloudPath
        if (Test-Path -LiteralPath $cloudPath -PathType Leaf) { return $cloudPath }
    }
    return [string]$Profile.settingsPath
}

function Get-DuneSoloDifficulty {
    param([string]$Raw, $Values)
    $profiles = Get-DuneWorldProfiles
    foreach ($profile in $profiles.Values) {
        foreach ($key in @($profile.Keys)) {
            if ($key -notin $script:DuneSoloSettingKeys) { $profile.Remove($key) }
        }
    }
    $difficulty = @{value=[string]$Values['DifficultyLevel']}
    Read-DuneWorldProfile $Raw $difficulty $Values $profiles
    return $difficulty
}

function Get-DuneSoloSharedGameFields {
    # These scalar controls use their native local Game.ini section in Retail Solo.
    if (-not (Get-Command Get-DuneGameConfigSchemaApi -ErrorAction SilentlyContinue)) { return }
    $keys = @(
        'UpdateRateInSeconds', 'm_bCrossMapRespawnDropItems',
        'm_bHydrationEnabled', 'm_BiomeTierUpdateRateSeconds',
        'm_bShouldPlayersDropLootOnDeath', 'm_bShouldPlayersLoseItemsOnDeath',
        'm_bShouldNpcDropLootOnDeath', 'm_RepairCostWeight', 'm_RecyclerOutputWeight',
        'm_BuildingBlueprintMaxExtensions', 'm_bBuildingRestrictionLimitsEnabled',
        'm_BaseBackupToolTimeRestrictionInSeconds', 'm_BaseBackupMaxExtensions',
        'm_BuildingBlueprintSnapToOriginBaseBackupMaxAllowedDistance',
        'PlayerInventoryStartingVolumeCapacity',
        'm_PrimeRateInSeconds', 'm_bIsSpiceAddictionEnabled', 'm_bIsSpiceVisionEnabled',
        'm_bSpawningActive', 'm_bPlayerMustWitnessBloom', 'm_bAreRandomEncountersEnabled'
    )
    foreach ($group in Get-DuneGameConfigSchemaApi) {
        $fields = @($group.fields | Where-Object {
            $_.file -eq 'game' -and $_.key -in $keys -and -not $_.structKey -and
                $group.category -notlike 'Experimental*' -and $_.label -notmatch '\(Experimental\)'
        })
        if ($fields.Count) { @{category=$group.category;fields=$fields} }
    }
}

function Read-DuneSoloSettings {
    param([string]$Path = '', [switch]$NativeValues)

    Assert-DuneSoloSupportedPlatform
    $settingsProfile = Get-DuneSoloProfile
    $explicitPath = [bool]$Path
    if (-not $Path) { $Path = Get-DuneSoloNativeSettingsPath -Profile $settingsProfile }
    $values = @{}
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $inside = $false
        foreach ($line in [IO.File]::ReadAllLines($Path)) {
            if ($line -match '^\s*\[(.+)\]\s*$') {
                $inside = ($Matches[1] -eq $script:DuneSoloSection)
                continue
            }
            if ($inside -and $line -match '^\s*([^;#][^=]*?)\s*=(.*)$') {
                $values[$Matches[1].Trim()] = $Matches[2].Trim()
            }
        }
    }
    $configPath = $Path
    if (-not $explicitPath -or ($settingsProfile.settingsPath -and $Path -ne [string]$settingsProfile.settingsPath -and
        $Path -eq (Get-DuneSoloNativeSettingsPath -Profile $settingsProfile))) { $configPath = [string]$settingsProfile.settingsPath }
    $gamePath = Join-Path (Split-Path -Parent $configPath) 'Game.ini'
    $landclaimOverrides = @()
    $allowedBackupMaps = ''
    $backupMapsPresent = $false
    $retailOverrides = $settingsProfile.dbPath -and (Get-DuneSoloAdapterDescriptor -DbPath $settingsProfile.dbPath).channel -in @('FLS_retail','Xbox')
    if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
        $inside = $false
        $landclaimOverrides = @(foreach ($line in [IO.File]::ReadAllLines($gamePath)) {
            if ($line -match '^\s*\[(.+)\]\s*$') { $inside = ($Matches[1] -eq '/Script/DuneSandbox.BuildingSettings') }
            elseif ($inside -and $line -match '^\s*m_MaxNumLandclaimSegments\s*=(.*)$') { $Matches[1].Trim() }
            elseif ($inside -and $line -match '^\s*m_BaseBackupToolMapRestriction\s*=(.*)$') {
                $allowedBackupMaps = $Matches[1].Trim()
                $backupMapsPresent = $true
            }
        })
    }
    $sharedGroups = if ($retailOverrides) { @(Get-DuneSoloSharedGameFields) } else { @() }
    $entries = foreach ($key in $script:DuneSoloSettingKeys) {
        if ($key -eq $script:DuneSoloBackupMapsKey) {
            if ($retailOverrides) {
                [pscustomobject]@{ key = $key; value = $allowedBackupMaps; present = $backupMapsPresent; needsApply = $false }
            }
            continue
        }
        if ($key -eq 'm_DayLengthMinutes') {
            $dayLength = ''
            $dayLengthPresent = $false
            $insideTimeOfDay = $false
            if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
                foreach ($line in [IO.File]::ReadAllLines($gamePath)) {
                    if ($line -match '^\s*\[(.+)\]\s*$') { $insideTimeOfDay = $Matches[1] -eq '/Script/DuneSandbox.TimeOfDaySettings' }
                    elseif ($insideTimeOfDay -and $line -match '^\s*m_DayLengthMinutes\s*=(.*)$') { $dayLength = $Matches[1].Trim(); $dayLengthPresent = $true }
                }
            }
            [pscustomobject]@{ key = $key; value = $dayLength; present = $dayLengthPresent; needsApply = $false }
            continue
        }
        if ($key -eq 'm_NodeValueToSpiceResourceRatio') {
            $spiceValue = ''
            $insideSpice = $false
            if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
                foreach ($line in [IO.File]::ReadAllLines($gamePath)) {
                    if ($line -match '^\s*\[(.+)\]\s*$') { $insideSpice = $Matches[1] -eq '/Script/DuneSandbox.SpiceHarvestingSystem' }
                    elseif ($insideSpice -and $line -match '^\s*m_NodeValueToSpiceResourceRatio\s*=(.*)$') { $spiceValue = $Matches[1].Trim() }
                }
            }
            [pscustomobject]@{ key = $key; value = $spiceValue; present = ($spiceValue -ne ''); needsApply = $false }
            continue
        }
        if ($key -eq 'm_bAreSecurityZonesEnabled') {
            $securityValue = ''
            $insideSecurity = $false
            if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
                foreach ($line in [IO.File]::ReadAllLines($gamePath)) {
                    if ($line -match '^\s*\[(.+)\]\s*$') { $insideSecurity = $Matches[1] -eq '/Script/DuneSandbox.SecurityZonesSubsystem' }
                    elseif ($insideSecurity -and $line -match '^\s*m_bAreSecurityZonesEnabled\s*=(.*)$') { $securityValue = $Matches[1].Trim() }
                }
            }
            [pscustomobject]@{ key = $key; value = $securityValue; present = ($securityValue -ne ''); needsApply = $false }
            continue
        }
        if ($key -eq 'PlayerInventoryStartingSize') {
            $inventoryValue = ''
            $insideInventory = $false
            if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
                foreach ($line in [IO.File]::ReadAllLines($gamePath)) {
                    if ($line -match '^\s*\[(.+)\]\s*$') { $insideInventory = $Matches[1] -eq '/Script/DuneSandbox.InventorySystemSettings' }
                    elseif ($insideInventory -and $line -match '^\s*PlayerInventoryStartingSize\s*=(.*)$') { $inventoryValue = $Matches[1].Trim() }
                }
            }
            [pscustomobject]@{ key = $key; value = $inventoryValue; present = ($inventoryValue -ne ''); needsApply = $false }
            continue
        }
        $sharedLandclaim = -not $NativeValues -and $retailOverrides -and $key -eq 'MaxLandclaimSegments' -and $landclaimOverrides.Count -gt 0
        $effectiveValue = if ($sharedLandclaim) { [string]$landclaimOverrides[-1] }
            elseif ($values.ContainsKey($key)) { [string]$values[$key] } else { '' }
        [pscustomobject]@{
            key = $key
            value = $effectiveValue
            present = ($values.ContainsKey($key) -or $sharedLandclaim)
            needsApply = ($retailOverrides -and $key -eq 'MaxLandclaimSegments' -and $effectiveValue -ne '' -and
                ($landclaimOverrides.Count -ne 1 -or -not $values.ContainsKey($key) -or $effectiveValue -ne [string]$values[$key]))
        }
    }
    if ($sharedGroups.Count) {
        $gameOverrides = if (Test-Path -LiteralPath $gamePath -PathType Leaf) {
            Get-DuneIniEffective -Raw ([IO.File]::ReadAllText($gamePath))
        } else { @{} }
        $entries = @($entries) + @(foreach ($group in $sharedGroups) {
            foreach ($field in $group.fields) {
                $qualified = "$($field.section)||$($field.key)"
                [pscustomobject]@{key=$field.key;value=[string]$gameOverrides[$qualified];present=$gameOverrides.ContainsKey($qualified);needsApply=$false}
            }
        })
    }
    $difficulty = $null
    if (Get-Command Get-DuneWorldProfiles -ErrorAction SilentlyContinue) {
        $raw = if (Test-Path -LiteralPath $Path -PathType Leaf) { [IO.File]::ReadAllText($Path) } else { '' }
        $difficulty = Get-DuneSoloDifficulty $raw $values
    }
    return @{
        ok = $true
        path = $Path
        exists = (Test-Path -LiteralPath $Path -PathType Leaf)
        section = $script:DuneSoloSection
        difficulty = $difficulty
        additionalGameFields = @($sharedGroups)
        entries = @($entries)
    }
}

function Set-DuneSoloSettings {
    param(
        [Parameter(Mandatory)][hashtable]$Settings,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'APPLY SOLO SETTINGS') {
        throw 'Type APPLY SOLO SETTINGS to confirm the offline write.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath) { throw 'Connect a Solo save before applying settings.' }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'native-settings' | Out-Null

    $allowed = @{}
    foreach ($key in $script:DuneSoloSettingKeys) { $allowed[$key] = $true }
    $shared = @{}
    if ((Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath).channel -in @('FLS_retail','Xbox')) {
        foreach ($group in Get-DuneSoloSharedGameFields) {
            foreach ($field in $group.fields) {
                $shared[$field.key] = $field
                $allowed[$field.key] = $true
            }
        }
    }
    $fileEdits = @()
    $choice = $Settings['DifficultyLevel']
    if ($Settings.ContainsKey('DifficultyLevel') -and $choice -cnotin @('Easy','Medium','Hard','Custom')) {
        throw 'Choose a supported Solo difficulty.'
    }
    $restoring = $choice -ceq 'Custom'
    $covered = if ($restoring) { (Get-DuneWorldProfiles).Easy } else { @{} }
    $normalized = @{}
    foreach ($key in $Settings.Keys) {
        $name = [string]$key
        if (-not $allowed.ContainsKey($name)) { throw "Unsupported Solo setting: $name" }
        $value = [string]$Settings[$key]
        if ($name -eq $script:DuneSoloBackupMapsKey) {
            $tuple = '\([ \t]*Name[ \t]*=[ \t]*"[^"\x00-\x1F]+"[ \t]*\)'
            if ($value.Length -gt 4096 -or $value -notmatch "\A[ \t]*\([ \t]*(?:$tuple(?:[ \t]*,[ \t]*$tuple)*)?[ \t]*\)[ \t]*\z") {
                throw 'Choose a valid list of maps for the Solo Base Backup Tool.'
            }
            $normalized[$name] = $value.Trim()
            continue
        }
        if ($value.Length -gt 128 -or $value -match '[\r\n\x00-\x08\x0B\x0C\x0E-\x1F]') {
            throw "Invalid value for Solo setting $name."
        }
        $trimmed = $value.Trim()
        if ($shared.ContainsKey($name)) {
            $field = $shared[$name]
            if ($trimmed -ne '') {
                if ($field.type -eq 'bool' -and $trimmed -cnotin @('True','False')) {
                    throw "$($field.label) must be True or False."
                }
                if ($field.type -in @('int','float')) {
                    $number = 0.0
                    if (-not [double]::TryParse($trimmed, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
                        [double]::IsNaN($number) -or [double]::IsInfinity($number) -or
                        ($field.type -eq 'int' -and ($trimmed -notmatch '^-?\d+$' -or $number -lt [int]::MinValue -or $number -gt [int]::MaxValue)) -or
                        ($field.ContainsKey('min') -and $number -lt $field.min) -or
                        ($field.ContainsKey('max') -and $number -gt $field.max)) {
                        throw "$($field.label) is outside the supported range."
                    }
                }
            }
            $fileEdits += @{section=$field.section;key=$field.key;value=$trimmed;remove=($trimmed -eq '')}
            continue
        }
        if ($name -eq 'm_DayLengthMinutes' -and $trimmed -eq '') {
            $normalized[$name] = ''
            continue
        }
        if ($name -ceq 'DifficultyLevel') { $normalized[$name]='Custom'; continue }
        if ($restoring -and $covered.ContainsKey($name) -and $trimmed -eq '') { $normalized[$name]=''; continue }
        if ($script:DuneSoloReadOnlySettingKeys -contains $name) {
            throw "Solo setting $name is controlled by the game and cannot be written by DST."
        }
        if ($script:DuneSoloBooleanSettingKeys -contains $name) {
            if ($trimmed -cnotin @('True', 'False')) {
                throw "Solo setting $name must be True or False."
            }
        } elseif ($script:DuneSoloSelectSettingOptions.ContainsKey($name)) {
            if ($trimmed -cnotin @($script:DuneSoloSelectSettingOptions[$name])) {
                throw "Solo setting $name has an unsupported option."
            }
        } elseif ($script:DuneSoloIntegerSettingKeys -contains $name) {
            if ($trimmed -notmatch '^-?\d+$') {
                throw "Solo setting $name must be a whole number."
            }
        } elseif ($trimmed -notmatch '^-?(?:\d+(?:\.\d*)?|\.\d+)$') {
            throw "Solo setting $name must be a number."
        }
        if ($name -eq 'm_DayLengthMinutes') {
            $minutes = [double]::Parse($trimmed, [Globalization.CultureInfo]::InvariantCulture)
            if ([double]::IsNaN($minutes) -or [double]::IsInfinity($minutes) -or $minutes -le 0) {
                throw 'Day length must be a finite number greater than zero.'
            }
        }
        $normalized[$name] = $trimmed
    }
    if ($fileEdits.Count) {
        $gamePath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $gamePath
        $other = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
        Assert-DuneSoloGameClosed
        $existing = Test-Path -LiteralPath $gamePath -PathType Leaf
        $bytes = if ($existing) { [IO.File]::ReadAllBytes($gamePath) } else { [byte[]]@() }
        $text = (New-Object Text.UTF8Encoding($false, $true)).GetString([byte[]]$bytes).TrimStart([char]0xFEFF)
        $backup = ''
        if ($existing) {
            $backupDir = Join-Path (Get-DuneSoloBackupRoot) 'settings'
            New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
            $backup = Join-Path $backupDir "Game-$([guid]::NewGuid().ToString('N')).ini"
            [IO.File]::WriteAllBytes($backup, [byte[]]$bytes)
        }
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xef -and $bytes[1] -eq 0xbb -and $bytes[2] -eq 0xbf
        $updated = Set-DuneIniValuesInPlace -Raw $text -Updates $fileEdits -QuotedKeys @{}
        $effective = Get-DuneIniEffective -Raw $updated
        foreach ($edit in $fileEdits) {
            if ([string]$effective["$($edit.section)||$($edit.key)"] -cne $edit.value) {
                throw "Unable to verify the staged Solo setting $($edit.key)."
            }
        }
        if ($existing -ne (Test-Path -LiteralPath $gamePath -PathType Leaf) -or
            ($existing -and (Get-FileHash -LiteralPath $gamePath).Hash -cne (Get-FileHash -LiteralPath $backup).Hash)) {
            throw 'Game.ini changed during the Solo settings update. Refresh settings before applying again.'
        }
        Write-DuneSoloBlueprintFile -Path $gamePath -Text $updated -Bom $bom
        return @{ok=$true;settings=(Read-DuneSoloSettings);backupPath=$backup;paths=@($other.paths | Where-Object { $_ }) + @($gamePath);backupPaths=@($other.backupPaths | Where-Object { $_ }) + @($backup | Where-Object { $_ })}
    }
    if ($normalized.Count -eq 0) { throw 'No Solo settings were provided.' }
    if ($normalized.ContainsKey($script:DuneSoloBackupMapsKey)) {
        $gamePath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $gamePath
        $allowedMaps = [string]$normalized[$script:DuneSoloBackupMapsKey]
        $normalized.Remove($script:DuneSoloBackupMapsKey)
        $otherResult = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
        Assert-DuneSoloGameClosed
        $gameBackup = Set-DuneSoloLandclaimOverride -Path $gamePath -Value $allowedMaps -Key $script:DuneSoloBackupMapsKey
        $settings = Read-DuneSoloSettings
        $backupMapsEntry = $settings.entries | Where-Object key -eq $script:DuneSoloBackupMapsKey
        if ($backupMapsEntry.value -cne $allowedMaps) { throw 'Base backup map settings verification failed.' }
        return @{ ok = $true; settings = $settings; backupPath = $gameBackup; paths = @($otherResult.paths) + @($gamePath); backupPaths = @($otherResult.backupPaths) + @($gameBackup | Where-Object { $_ }) }
    }
    if ($normalized.ContainsKey('m_DayLengthMinutes')) {
        $dayLength = [string]$normalized['m_DayLengthMinutes']
        $dayPath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $dayPath
        $normalized.Remove('m_DayLengthMinutes')
        $otherResult = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
        $dayBackup = Set-DuneSoloLandclaimOverride -Path $dayPath -Value $dayLength -Section '/Script/DuneSandbox.TimeOfDaySettings' -Key 'm_DayLengthMinutes' -Remove:($dayLength -eq '')
        $settings = Read-DuneSoloSettings
        $dayEntry = @($settings.entries | Where-Object key -eq 'm_DayLengthMinutes')[0]
        if ([string]$dayEntry.value -ne $dayLength -or ($dayLength -eq '' -and $dayEntry.present)) { throw 'Day length Game.ini verification failed.' }
        return @{ ok = $true; settings = $settings; backupPath = $dayBackup; paths = @($otherResult.paths) + @($dayPath); backupPaths = @($otherResult.backupPaths) + @($dayBackup | Where-Object { $_ }) }
    }
    if ($normalized.ContainsKey('m_NodeValueToSpiceResourceRatio')) {
        $spiceValue = [string]$normalized['m_NodeValueToSpiceResourceRatio']
        $spiceNumber = [double]::Parse($spiceValue, [Globalization.CultureInfo]::InvariantCulture)
        if (-not [double]::IsNaN($spiceNumber) -and -not [double]::IsInfinity($spiceNumber) -and $spiceNumber -gt 0) {
            $spicePath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
            Assert-DuneSoloConfigPath -Path $spicePath
            $normalized.Remove('m_NodeValueToSpiceResourceRatio')
            $otherResult = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
            $spiceBackup = Set-DuneSoloLandclaimOverride -Path $spicePath -Value $spiceValue -Section '/Script/DuneSandbox.SpiceHarvestingSystem' -Key 'm_NodeValueToSpiceResourceRatio'
            $settings = Read-DuneSoloSettings
            if ([string](@($settings.entries | Where-Object key -eq 'm_NodeValueToSpiceResourceRatio')[0].value) -ne $spiceValue) { throw 'Spice yield Game.ini verification failed.' }
            return @{ ok = $true; settings = $settings; backupPath = $spiceBackup; paths = @($otherResult.paths) + @($spicePath); backupPaths = @($otherResult.backupPaths) + @($spiceBackup | Where-Object { $_ }) }
        }
        throw 'Spice harvest ratio must be a finite number greater than zero.'
    }
    if ($normalized.ContainsKey('m_bAreSecurityZonesEnabled')) {
        $securityValue = [string]$normalized['m_bAreSecurityZonesEnabled']
        $securityPath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $securityPath
        $normalized.Remove('m_bAreSecurityZonesEnabled')
        $otherResult = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
        $securityBackup = Set-DuneSoloLandclaimOverride -Path $securityPath -Value $securityValue -Section '/Script/DuneSandbox.SecurityZonesSubsystem' -Key 'm_bAreSecurityZonesEnabled'
        $settings = Read-DuneSoloSettings
        if ([string](@($settings.entries | Where-Object key -eq 'm_bAreSecurityZonesEnabled')[0].value) -ne $securityValue) { throw 'Security zones Game.ini verification failed.' }
        return @{ ok = $true; settings = $settings; backupPath = $securityBackup; paths = @($otherResult.paths) + @($securityPath); backupPaths = @($otherResult.backupPaths) + @($securityBackup | Where-Object { $_ }) }
    }
    if ($normalized.ContainsKey('PlayerInventoryStartingSize')) {
        $slots = [string]$normalized['PlayerInventoryStartingSize']
        if ([int64]$slots -lt 1 -or [int64]$slots -gt [int]::MaxValue) { throw 'PlayerInventoryStartingSize must be a positive 32-bit whole number.' }
        $inventoryPath = Join-Path (Split-Path -Parent (@(Get-DuneSoloEnginePaths -Profile $profile)[0])) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $inventoryPath
        $normalized.Remove('PlayerInventoryStartingSize')
        $otherResult = if ($normalized.Count) { Set-DuneSoloSettings -Settings $normalized -Confirm $Confirm } else { $null }
        $inventoryBackup = Set-DuneSoloLandclaimOverride -Path $inventoryPath -Value $slots -Section '/Script/DuneSandbox.InventorySystemSettings' -Key 'PlayerInventoryStartingSize'
        $settings = Read-DuneSoloSettings
        if ([string](@($settings.entries | Where-Object key -eq 'PlayerInventoryStartingSize')[0].value) -ne $slots) { throw 'Inventory Game.ini verification failed.' }
        return @{ ok = $true; settings = $settings; backupPath = $inventoryBackup; paths = @($otherResult.paths) + @($inventoryPath); backupPaths = @($otherResult.backupPaths) + @($inventoryBackup | Where-Object { $_ }) }
    }

    # Native settings remain authoritative for their named controls. Landclaim
    # segments additionally require the client's BuildingSettings override.
    $gamePath = ''
    if ($normalized.ContainsKey('MaxLandclaimSegments') -and
        (Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath).channel -in @('FLS_retail','Xbox')) {
        if ([int64]$normalized['MaxLandclaimSegments'] -lt 1) { throw 'MaxLandclaimSegments must be at least 1.' }
        $enginePath = @(Get-DuneSoloEnginePaths -Profile $profile)[0]
        $gamePath = Join-Path (Split-Path -Parent $enginePath) 'Game.ini'
        Assert-DuneSoloConfigPath -Path $gamePath
    }
    $path = Get-DuneSoloNativeSettingsPath -Profile $profile
    Assert-DuneSoloConfigPath -Path $path
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $sourceHash = if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash } else { '' }
    $lines = if (Test-Path -LiteralPath $path -PathType Leaf) { [IO.File]::ReadAllLines($path) } else { @() }
    $profileComment = $null
    if ($choice) {
        $original = @{}
        $insideSolo = $false
        foreach ($line in $lines) {
            if ($line -match '^\s*\[(.+)\]\s*$') { $insideSolo = $Matches[1] -eq $script:DuneSoloSection }
            elseif ($insideSolo -and $line -match '^\s*([^;#=]+?)\s*=(.*)$') { $original[$Matches[1].Trim()]=$Matches[2].Trim() }
        }
        $difficulty = Get-DuneSoloDifficulty ($lines -join "`n") $original
        if ($difficulty.profileError) { throw $difficulty.profileError }
        $savedCustom = $difficulty.customValues
        if (!$restoring) {
            if (!$savedCustom) {
                $savedCustom = @{}
                foreach ($key in $difficulty.profiles.Easy.Keys) { $savedCustom[$key] = [string]$original[$key] }
            }
            foreach ($key in $difficulty.profiles[$choice].Keys) { $normalized[$key]=$difficulty.profiles[$choice][$key] }
            $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($savedCustom | ConvertTo-Json -Compress)))
            $profileComment = "; DST-WorldRules-v1=${choice}:$encoded"
        } elseif ($savedCustom) {
            foreach ($key in $savedCustom.Keys) {
                if (!$normalized.ContainsKey($key)) {
                    if ($savedCustom[$key] -match '[\r\n\x00]') { throw 'Invalid saved Custom entry.' }
                    $normalized[$key]=$savedCustom[$key]
                }
            }
        }
        $lines = @($lines | Where-Object { $_ -notmatch $script:DuneProfileComment })
    }
    $result = New-Object System.Collections.Generic.List[string]
    $inside = $false
    $foundSection = $false
    $written = @{}
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            if ($inside) {
                foreach ($key in $script:DuneSoloSettingKeys) {
                    if ($normalized.ContainsKey($key) -and -not $written.ContainsKey($key)) {
                        if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                        $written[$key] = $true
                    }
                }
            }
            $inside = ($Matches[1] -eq $script:DuneSoloSection)
            if ($inside) { $foundSection = $true }
            $result.Add($line)
            continue
        }
        if ($inside -and $line -match '^\s*([^;#][^=]*?)\s*=') {
            $key = $Matches[1].Trim()
            if ($normalized.ContainsKey($key)) {
                if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                $written[$key] = $true
                continue
            }
        }
        $result.Add($line)
    }
    if ($inside) {
        foreach ($key in $script:DuneSoloSettingKeys) {
            if ($normalized.ContainsKey($key) -and -not $written.ContainsKey($key)) {
                if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                $written[$key] = $true
            }
        }
    }
    if (-not $foundSection) {
        if ($result.Count -gt 0 -and $result[$result.Count - 1] -ne '') { $result.Add('') }
        $result.Add("[$script:DuneSoloSection]")
        foreach ($key in $script:DuneSoloSettingKeys) {
            if ($normalized.ContainsKey($key)) {
                if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
            }
        }
    }

    if ($profileComment) { $result.Add($profileComment) }
    $backupRoot = Join-Path (Get-DuneSoloBackupRoot) 'settings'
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $settingsOwner = (Get-DuneSoloProfileToken -DbPath $profile.dbPath).Substring(0, 12)
    $settingsStore = if ($path -eq [string]$profile.settingsPath) { 'local' } else { 'cloud' }
    $backupPath = Join-Path $backupRoot "ServerCustomSettings-$settingsOwner-$settingsStore-$stamp.ini"
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Copy-Item -LiteralPath $path -Destination $backupPath -ErrorAction Stop
    }

    $temp = Join-Path $dir ".ServerCustomSettings.$([guid]::NewGuid().ToString('N')).tmp"
    $replaceBackup = Join-Path $dir ".ServerCustomSettings.$([guid]::NewGuid().ToString('N')).previous"
    $targetExisted = Test-Path -LiteralPath $path -PathType Leaf
    $replaced = $false
    $usedRetainedBackup = $false
    $created = $false
    try {
        $hasBom = $false
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $bytes = [IO.File]::ReadAllBytes($path)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        }
        [IO.File]::WriteAllLines($temp, $result.ToArray(), (New-Object System.Text.UTF8Encoding($hasBom)))
        $writtenHash = (Get-FileHash -LiteralPath $temp -Algorithm SHA256 -ErrorAction Stop).Hash
        $currentPath = Get-DuneSoloNativeSettingsPath -Profile (Get-DuneSoloProfile)
        $currentHash = if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash } else { '' }
        if ($currentPath -cne $path -or $currentHash -cne $sourceHash) { throw 'The Solo settings or selected save changed during this request. Finish cloud sync, refresh settings and retry.' }
        if ($targetExisted) {
            try {
                Invoke-DuneSoloFileReplace -Source $temp -Destination $path -Backup $replaceBackup
            } catch {
                $replaceError = $_.Exception.GetBaseException()
                # The existing copy allows an atomic retry without asking Windows
                # to create a second backup beside the live settings file.
                # ERROR_ACCESS_DENIED or ERROR_UNABLE_TO_REMOVE_REPLACED.
                if ($replaceError.HResult -notin @(0x80070005, 0x80070497) -or
                    (Test-Path -LiteralPath $replaceBackup) -or
                    -not (Test-Path -LiteralPath $temp -PathType Leaf) -or
                    -not (Test-Path -LiteralPath $path -PathType Leaf) -or
                    -not (Test-Path -LiteralPath $backupPath -PathType Leaf) -or
                    (Get-DuneSoloNativeSettingsPath -Profile (Get-DuneSoloProfile)) -cne $path -or
                    (Get-FileHash -LiteralPath $backupPath -Algorithm SHA256 -ErrorAction Stop).Hash -cne $sourceHash -or
                    (Get-FileHash -LiteralPath $temp -Algorithm SHA256 -ErrorAction Stop).Hash -cne $writtenHash -or
                    (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -cne $sourceHash) {
                    throw
                }
                try {
                    Invoke-DuneSoloFileReplace -Source $temp -Destination $path
                } catch {
                    $retryError = $_.Exception.GetBaseException()
                    throw "Could not replace Solo settings at '$path'. Windows error $('{0:X8}' -f $retryError.HResult): $($retryError.Message) Original backup: $backupPath"
                }
                $usedRetainedBackup = $true
            }
            $replaced = $true
        } else {
            Move-Item -LiteralPath $temp -Destination $path
            $created = $true
        }
        $verified = Read-DuneSoloSettings -Path $path -NativeValues
        foreach ($entry in $verified.entries) {
            if ($normalized.ContainsKey($entry.key) -and ([string]$normalized[$entry.key] -ne [string]$entry.value)) {
                throw "Solo setting verification failed for $($entry.key)."
            }
        }
        $gameBackup = ''
        if ($gamePath) {
            $gameBackup = Set-DuneSoloLandclaimOverride -Path $gamePath -Value $normalized['MaxLandclaimSegments']
            foreach ($entry in $verified.entries) {
                if ($entry.key -eq 'MaxLandclaimSegments') {
                    $entry.value = $normalized['MaxLandclaimSegments']
                    $entry.needsApply = $false
                }
            }
        }
        Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction SilentlyContinue
        return @{
            ok = $true
            settings = $verified
            backupPath = if (Test-Path -LiteralPath $backupPath) { $backupPath } else { '' }
            paths = @($path, $gamePath | Where-Object { $_ })
            backupPaths = @($backupPath, $gameBackup | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
        }
    } catch {
        if (($replaced -or $created) -and (Test-Path -LiteralPath $path -PathType Leaf) -and
            (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -cne $writtenHash) {
            throw "Solo settings changed again after the write. Newer settings were preserved; review the settings and retained backup before retrying: $backupPath"
        }
        if ($replaced -and $usedRetainedBackup) {
            try {
                [IO.File]::Copy($backupPath, $replaceBackup)
                if ((Get-FileHash -LiteralPath $replaceBackup -Algorithm SHA256 -ErrorAction Stop).Hash -cne $sourceHash) {
                    throw 'The retained backup no longer matches the original settings.'
                }
                if ((Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -cne $writtenHash) {
                    throw 'The settings changed during recovery and the newer file was preserved.'
                }
                Invoke-DuneSoloFileReplace -Source $replaceBackup -Destination $path
            } catch {
                throw "Solo settings recovery failed: $($_.Exception.Message) Original backup: $backupPath"
            } finally {
                Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction SilentlyContinue
            }
        } elseif ($replaced -and (Test-Path -LiteralPath $replaceBackup -PathType Leaf)) {
            $failedCopy = Join-Path $dir ".ServerCustomSettings.$([guid]::NewGuid().ToString('N')).failed"
            try {
                [IO.File]::Replace($replaceBackup, $path, $failedCopy, $true)
            } finally {
                Remove-Item -LiteralPath $failedCopy -Force -ErrorAction SilentlyContinue
            }
        } elseif ($created -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        }
        throw
    } finally {
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}

function Assert-DuneSoloConfigPath {
    param([Parameter(Mandatory)][string]$Path)
    $ancestor = [IO.Path]::GetFullPath($Path)
    while ($ancestor) {
        if ((Test-Path -LiteralPath $ancestor) -and ((Get-Item -LiteralPath $ancestor -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Refusing a Solo configuration path containing a reparse point.'
        }
        $ancestor = Split-Path -Parent $ancestor
    }
}

function Set-DuneSoloLandclaimOverride {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [ValidateSet('/Script/DuneSandbox.TimeOfDaySettings','/Script/DuneSandbox.BuildingSettings','/Script/DuneSandbox.InventorySystemSettings','/Script/DuneSandbox.SecurityZonesSubsystem','/Script/DuneSandbox.SpiceHarvestingSystem')][string]$Section = '/Script/DuneSandbox.BuildingSettings',
        [ValidateSet('m_BaseBackupToolMapRestriction','m_DayLengthMinutes','m_MaxNumLandclaimSegments','PlayerInventoryStartingSize','m_bAreSecurityZonesEnabled','m_NodeValueToSpiceResourceRatio')][string]$Key = 'm_MaxNumLandclaimSegments',
        [switch]$Remove)
    if ($Remove -and -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $existed = Test-Path -LiteralPath $Path -PathType Leaf
    $bom = $false
    $lines = @()
    if ($existed) {
        $bytes = [IO.File]::ReadAllBytes($Path)
        if ($bytes.Length -ge 2 -and (($bytes[0] -eq 255 -and $bytes[1] -eq 254) -or ($bytes[0] -eq 254 -and $bytes[1] -eq 255))) {
            throw 'Solo Game.ini must use UTF-8 encoding.'
        }
        $text = (New-Object Text.UTF8Encoding($false, $true)).GetString($bytes).TrimStart([char]0xFEFF)
        $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
        $lines = @($text -split '\r\n|\n|\r')
        # A terminal line break is a terminator, not another blank record.
        # The writer adds it below; retaining the split sentinel grows the INI
        # on every save. Keep all genuine blank lines chosen by the operator.
        if ($lines.Count -gt 0 -and $lines[-1] -eq '') {
            $lines = @($lines | Select-Object -SkipLast 1)
        }
    }
    $result = New-Object System.Collections.Generic.List[string]
    $inside = $false
    $written = $false
    $removed = $false
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            if ($inside -and -not $written -and -not $Remove) { $result.Add("$key=$Value"); $written = $true }
            $inside = ($Matches[1] -eq $section)
        } elseif ($inside -and $line -match ('^\s*' + [regex]::Escape($key) + '\s*=')) {
            $removed = $true
            if (-not $written -and -not $Remove) { $result.Add("$key=$Value"); $written = $true }
            continue
        }
        $result.Add($line)
    }
    if ($Remove -and -not $removed) { return '' }
    if (-not $written -and -not $Remove) {
        if (-not $inside) { $result.Add(''); $result.Add("[$section]") }
        $result.Add("$key=$Value")
    }
    $backup = ''
    if ($existed) {
        $backupRoot = Join-Path (Get-DuneSoloBackupRoot) 'settings'
        New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
        $backup = Join-Path $backupRoot "Game-$([guid]::NewGuid().ToString('N')).ini"
        Copy-Item -LiteralPath $Path -Destination $backup -ErrorAction Stop
    }
    Write-DuneSoloBlueprintFile -Path $Path -Text (($result.ToArray() -join [Environment]::NewLine) + [Environment]::NewLine) -Bom $bom
    return $backup
}

function Get-DuneSoloEnginePaths {
    param([Parameter(Mandatory)][hashtable]$Profile)
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath ([string]$Profile.dbPath)
    if ($adapter.channel -notin @('FLS_retail','Xbox')) {
        throw "Solo Engine settings require the supported Retail adapter; found '$($adapter.channel)'."
    }
    if ($adapter.channel -eq 'Xbox') { return @((Join-Path (Get-DuneSoloDefaultDataRoot) 'Config\WinGDK\Engine.ini')) }
    return @(
        (Join-Path ([string]$Profile.dataRoot) 'Config\Windows\Engine.ini')
    )
}

function Invoke-DuneSoloFileReplace {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [string]$Backup
    )
    if ($Backup) {
        [IO.File]::Replace($Source, $Destination, $Backup, $true)
    } else {
        [IO.File]::Replace($Source, $Destination, [NullString]::Value, $true)
    }
}

function Read-DuneSoloConsoleSettings {
    param([string]$Path = '')

    Assert-DuneSoloSupportedPlatform
    $profile = Get-DuneSoloProfile
    $profileDir = if ($profile.dbPath) { Split-Path -Parent ([string]$profile.dbPath) } else { '' }
    $channel = if ($profileDir) { (Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath).channel } else { '' }
    if ($channel -notin @('FLS_retail','Xbox')) {
        return @{
            ok = $true
            supported = $false
            adapter = $channel
            path = ''
            exists = $false
            section = $script:DuneSoloConsoleSection
            entries = @()
        }
    }
    $paths = @(Get-DuneSoloEnginePaths -Profile $profile)
    # Retail creates and updates Config\Windows\Engine.ini. The stale
    # WindowsClient file is not mirrored because Retail did not consume it.
    if (-not $Path) { $Path = $paths[0] }

    $values = @{}
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $inside = $false
        foreach ($line in [IO.File]::ReadAllLines($Path)) {
            if ($line -match '^\s*\[(.+)\]\s*$') {
                $inside = ($Matches[1] -eq $script:DuneSoloConsoleSection)
                continue
            }
            if ($inside -and $line -match '^\s*([^;#][^=]*?)\s*=(.*)$') {
                $values[$Matches[1].Trim()] = $Matches[2].Trim()
            }
        }
    }
    $sharedConsole = @{}
    if (Get-Command Get-DuneGameConfigSchemaApi -ErrorAction SilentlyContinue) {
        foreach ($group in Get-DuneGameConfigSchemaApi) {
            foreach ($field in $group.fields) {
                if ($field.file -eq 'engine' -and $field.section -eq $script:DuneSoloConsoleSection) {
                    $sharedConsole[$field.key] = @{label=$field.label;category=$group.category}
                }
            }
        }
    }
    $entries = foreach ($field in $script:DuneSoloConsoleSettings) {
        $key = [string]$field.key
        $sharedField = $sharedConsole[$key]
        [pscustomobject]@{
            key = $key
            value = if ($values.ContainsKey($key)) { [string]$values[$key] } else { [string]$field.default }
            present = $values.ContainsKey($key)
            type = [string]$field.type
            default = [string]$field.default
            min = if ($field.Contains('min')) { [double]$field.min } else { $null }
            max = if ($field.Contains('max')) { [double]$field.max } else { $null }
            label = if ($sharedField) { [string]$sharedField.label } else { [string]$field.label }
            category = if ($sharedField) { [string]$sharedField.category } else { '' }
            help = [string]$field.help
            status = [string]$field.status
        }
    }
    return @{
        ok = $true
        supported = $true
        adapter = $channel
        path = $Path
        paths = $paths
        exists = (Test-Path -LiteralPath $Path -PathType Leaf)
        section = $script:DuneSoloConsoleSection
        entries = @($entries)
    }
}

function Set-DuneSoloConsoleSettings {
    param(
        [Parameter(Mandatory)][hashtable]$Settings,
        [Parameter(Mandatory)][string]$Confirm,
        [string]$Path = '',
        [switch]$SingleFile
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'APPLY SOLO CONSOLE SETTINGS') {
        throw 'Confirm the Solo Engine.ini write before continuing.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath) { throw 'Connect a Solo save before applying console settings.' }
    $paths = @(Get-DuneSoloEnginePaths -Profile $profile)

    $schema = @{}
    foreach ($field in $script:DuneSoloConsoleSettings) { $schema[[string]$field.key] = $field }
    $normalized = @{}
    foreach ($rawKey in $Settings.Keys) {
        $key = [string]$rawKey
        if (-not $schema.ContainsKey($key)) { throw "Unsupported Solo console setting: $key" }
        $value = ([string]$Settings[$rawKey]).Trim()
        $field = $schema[$key]
        if ($value -eq '') {
            $normalized[$key] = ''
            continue
        }
        if ($field.type -eq 'bool01') {
            if ($value -notin @('0', '1')) { throw "$key must be 0 or 1." }
        } elseif ($field.type -eq 'int') {
            $number = 0
            if (-not [int]::TryParse($value, [ref]$number) -or
                $number -lt [int]$field.min -or $number -gt [int]$field.max) {
                throw "$key must be between $($field.min) and $($field.max)."
            }
            $value = [string]$number
        } elseif ($field.type -eq 'float') {
            $number = 0.0
            if (-not [double]::TryParse($value, [Globalization.NumberStyles]::Float,
                    [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
                [double]::IsNaN($number) -or [double]::IsInfinity($number) -or
                $number -lt [double]$field.min -or $number -gt [double]$field.max) {
                throw "$key must be a finite number between $($field.min) and $($field.max)."
            }
            # Validate numerically without replacing the user's decimal text;
            # trailing zeroes and existing precision must survive an apply.
        }
        $normalized[$key] = $value
    }
    if ($normalized.Count -eq 0) { throw 'No Solo console settings were provided.' }

    if (-not $SingleFile) {
        $completed = New-Object System.Collections.Generic.List[object]
        try {
            foreach ($targetPath in $paths) {
                $write = Set-DuneSoloConsoleSettings -Settings $normalized `
                    -Confirm $Confirm -Path $targetPath -SingleFile
                [void]$completed.Add($write)
            }
        } catch {
            $writeError = $_
            $rollbackErrors = New-Object System.Collections.Generic.List[string]
            for ($index = $completed.Count - 1; $index -ge 0; $index--) {
                $write = $completed[$index]
                try {
                    if ($write.targetExisted -and $write.backupPath) {
                        $rollbackTemp = "$($write.path).$([guid]::NewGuid().ToString('N')).rollback"
                        $failedCopy = "$($write.path).$([guid]::NewGuid().ToString('N')).failed"
                        try {
                            Copy-Item -LiteralPath $write.backupPath -Destination $rollbackTemp -ErrorAction Stop
                            Invoke-DuneSoloFileReplace -Source $rollbackTemp `
                                -Destination $write.path -Backup $failedCopy
                        } finally {
                            Remove-Item -LiteralPath $rollbackTemp, $failedCopy -Force -ErrorAction SilentlyContinue
                        }
                    } elseif (Test-Path -LiteralPath $write.path -PathType Leaf) {
                        Remove-Item -LiteralPath $write.path -Force -ErrorAction Stop
                    }
                } catch {
                    [void]$rollbackErrors.Add("$($write.path): $($_.Exception.Message)")
                }
            }
            if ($rollbackErrors.Count -gt 0) {
                throw "Solo Engine.ini write failed ($($writeError.Exception.Message)); rollback failed: $($rollbackErrors -join '; ')"
            }
            throw $writeError
        }
        return @{
            ok = $true
            settings = Read-DuneSoloConsoleSettings
            paths = $paths
            backupPaths = @($completed | ForEach-Object { [string]$_.backupPath } | Where-Object { $_ })
            backupPath = [string](@($completed | ForEach-Object { $_.backupPath } | Where-Object { $_ } | Select-Object -First 1)[0])
        }
    }
    if (-not $Path) { throw 'Solo Engine.ini target path is required.' }
    $path = [IO.Path]::GetFullPath($Path)

    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $lines = if (Test-Path -LiteralPath $path -PathType Leaf) { [IO.File]::ReadAllLines($path) } else { @() }
    $result = New-Object System.Collections.Generic.List[string]
    $inside = $false
    $foundSection = $false
    $written = @{}
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(.+)\]\s*$') {
            if ($inside) {
                foreach ($key in $normalized.Keys) {
                    if (-not $written.ContainsKey($key)) {
                        if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                        $written[$key] = $true
                    }
                }
            }
            $inside = ($Matches[1] -eq $script:DuneSoloConsoleSection)
            if ($inside) { $foundSection = $true }
            $result.Add($line)
            continue
        }
        if ($inside -and $line -match '^\s*([^;#][^=]*?)\s*=') {
            $key = $Matches[1].Trim()
            if ($normalized.ContainsKey($key)) {
                if (-not $written.ContainsKey($key)) {
                    if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                    $written[$key] = $true
                }
                continue
            }
        }
        $result.Add($line)
    }
    if ($inside) {
        foreach ($key in $normalized.Keys) {
            if (-not $written.ContainsKey($key)) {
                if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") }
                $written[$key] = $true
            }
        }
    }
    if (-not $foundSection -and @($normalized.Values | Where-Object { $_ -ne '' }).Count) {
        if ($result.Count -gt 0 -and $result[$result.Count - 1] -ne '') { $result.Add('') }
        $result.Add("[$script:DuneSoloConsoleSection]")
        foreach ($key in $normalized.Keys) { if ($normalized[$key] -ne '') { $result.Add("$key=$($normalized[$key])") } }
    }

    $backupRoot = Join-Path (Get-DuneSoloBackupRoot) 'settings'
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $targetFolder = [IO.Path]::GetFileName((Split-Path -Parent $path))
    $backupPath = Join-Path $backupRoot "Engine-$targetFolder-$stamp-$([guid]::NewGuid().ToString('N')).ini"
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Copy-Item -LiteralPath $path -Destination $backupPath -ErrorAction Stop
    }

    $temp = Join-Path $dir ".Engine.$([guid]::NewGuid().ToString('N')).tmp"
    $replaceBackup = Join-Path $dir ".Engine.$([guid]::NewGuid().ToString('N')).previous"
    $targetExisted = Test-Path -LiteralPath $path -PathType Leaf
    $replaced = $false
    try {
        $hasBom = $false
        if ($targetExisted) {
            $bytes = [IO.File]::ReadAllBytes($path)
            $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        }
        [IO.File]::WriteAllLines($temp, $result.ToArray(), (New-Object Text.UTF8Encoding($hasBom)))
        if ($targetExisted) {
            Invoke-DuneSoloFileReplace -Source $temp -Destination $path -Backup $replaceBackup
            $replaced = $true
        } else {
            Move-Item -LiteralPath $temp -Destination $path -ErrorAction Stop
        }
        $verified = Read-DuneSoloConsoleSettings -Path $path
        foreach ($key in $normalized.Keys) {
            $entry = @($verified.entries | Where-Object key -eq $key)
            $expectedPresent = $normalized[$key] -ne ''
            if ($entry.Count -ne 1 -or [bool]$entry[0].present -ne $expectedPresent -or
                ($expectedPresent -and [string]$normalized[$key] -ne [string]$entry[0].value)) {
                throw "Solo console setting verification failed for $key."
            }
            $occurrences = 0
            $verifyInside = $false
            foreach ($line in [IO.File]::ReadAllLines($path)) {
                if ($line -match '^\s*\[(.+)\]\s*$') {
                    $verifyInside = ($Matches[1] -eq $script:DuneSoloConsoleSection)
                    continue
                }
                if ($verifyInside -and
                    $line -match ('^\s*' + [regex]::Escape($key) + '\s*=')) {
                    $occurrences++
                }
            }
            if ($occurrences -ne [int]$expectedPresent) {
                throw "Solo console setting verification found $occurrences copies of $key."
            }
        }
        Remove-Item -LiteralPath $replaceBackup -Force -ErrorAction SilentlyContinue
        return @{
            ok = $true
            settings = $verified
            path = $path
            targetExisted = $targetExisted
            backupPath = if (Test-Path -LiteralPath $backupPath) { $backupPath } else { '' }
        }
    } catch {
        $writeError = $_
        if ($targetExisted -and $replaced -and (Test-Path -LiteralPath $replaceBackup -PathType Leaf)) {
            $failedCopy = Join-Path $dir ".Engine.$([guid]::NewGuid().ToString('N')).failed"
            try {
                Invoke-DuneSoloFileReplace -Source $replaceBackup `
                    -Destination $path -Backup $failedCopy
                Remove-Item -LiteralPath $failedCopy -Force -ErrorAction SilentlyContinue
            } catch {
                throw "Solo Engine.ini write failed ($($writeError.Exception.Message)); rollback also failed. Recovery file retained at $replaceBackup"
            }
        } elseif (-not $targetExisted -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            try {
                Remove-Item -LiteralPath $path -Force -ErrorAction Stop
            } catch {
                throw "Solo Engine.ini write failed ($($writeError.Exception.Message)); the newly created file could not be removed."
            }
        }
        throw $writeError
    } finally {
        # A failed rollback must retain replaceBackup for manual recovery.
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}

function New-DuneSoloSaveBackup {
    Assert-DuneSoloSupportedPlatform
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before creating a backup.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'backup' | Out-Null
    $dir = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $output = Join-Path $dir "game-$stamp.db"
    return Invoke-DuneSoloHelper -Command backup -Arguments @{ input = $profile.dbPath; output = $output }
}

function Get-DuneSoloProfileBackupRoot {
    param([Parameter(Mandatory)][string]$DbPath,[string]$BackupRoot='')

    $fullDb = [IO.Path]::GetFullPath($DbPath)
    $profileDir = Split-Path -Parent $fullDb
    $channelDir = Split-Path -Parent $profileDir
    $profileId = ([IO.Path]::GetFileName($profileDir) -replace '[^A-Za-z0-9._-]', '_')
    $channel = ([IO.Path]::GetFileName($channelDir) -replace '[^A-Za-z0-9._-]', '_')
    $token = Get-DuneSoloProfileToken -DbPath $fullDb
    if(-not $BackupRoot){$BackupRoot=Get-DuneSoloBackupRoot}
    Join-Path $BackupRoot "$channel-$profileId-$($token.Substring(0, 12))"
}

function Get-DuneSoloProfileToken {
    param([Parameter(Mandatory)][string]$DbPath)

    $fullDb = [IO.Path]::GetFullPath($DbPath)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($fullDb.ToLowerInvariant()))
        return ([BitConverter]::ToString($hashBytes) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Assert-DuneSoloExpectedProfile {
    param([Parameter(Mandatory)][string]$ExpectedProfileToken)

    if (-not $ExpectedProfileToken.Trim()) {
        throw 'Missing expected Solo profile token. Refresh Solo Mode and try again.'
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath) {
        throw 'No active Solo profile is connected.'
    }
    $actual = Get-DuneSoloProfileToken -DbPath $profile.dbPath
    if ($actual -ne $ExpectedProfileToken.Trim().ToLowerInvariant()) {
        throw 'The active Solo save changed since this page loaded. Xbox saving or cloud sync can change the save-file connection. Close Dune, wait for sync to finish, then click Connect and validate for your intended save and retry. This request made no changes.'
    }
}

function Get-DuneSoloBackups {
    Assert-DuneSoloSupportedPlatform
    $profile=Get-DuneSoloProfile
    if(-not $profile.dbPath){return @()}
    $policy=Get-DuneSoloBackupPolicy
    $locations=@(@{root=(Get-DuneSoloBackupRoot);prefix='';source='local'})
    for($index=0;$index -lt $policy.archiveRoots.Count;$index++){$locations+=@{root=[string]$policy.archiveRoots[$index];prefix="archive/$index/";source='archive'}}
    $backups=@();$missingLabels=@();$labelSources=@()
    foreach($location in $locations){
        $root=Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath -BackupRoot $location.root
        if(-not (Test-Path -LiteralPath $root -PathType Container)){continue}
        Assert-DuneSoloNoReparsePath -Path $root -AllowedRoot $location.root
        foreach($file in @(Get-ChildItem -LiteralPath $root -Filter '*.db' -File -Recurse -ErrorAction Stop)){
            if($file.FullName -like '*\.delete-staging\*'){continue}
            Assert-DuneSoloNoReparsePath -Path $file.FullName -AllowedRoot $location.root
            $cacheValid=$false
            $character = Get-DuneSoloBackupCharacter -Path $file.FullName -AllowedRoot $location.root -CacheValid ([ref]$cacheValid)
            $labelSources+=@{path=$file.FullName;root=$location.root}
            if(-not $cacheValid){$missingLabels+=$file.FullName}
            $backups+=[pscustomobject]@{characterName=$character;name=$file.Name;relativePath=$location.prefix+$file.FullName.Substring($root.TrimEnd('\').Length+1);bytes=[long]$file.Length;createdAt=$file.CreationTimeUtc.ToString('o');modifiedAt=$file.LastWriteTimeUtc.ToString('o');source=$location.source}
        }
    }
    if($missingLabels.Count){
        $manifest=Join-Path ([IO.Path]::GetTempPath()) ('dst-backup-labels-'+[guid]::NewGuid().ToString('N')+'.json')
        try {
            # One helper invocation for the history, not one process per file.
            ConvertTo-Json -InputObject @($missingLabels) -Compress | Set-Content -LiteralPath $manifest -Encoding UTF8
            Invoke-DuneSoloHelper -Command backup-characters -Arguments @{input=$manifest} | Out-Null
            for($i=0;$i -lt $backups.Count;$i++){
                $backups[$i].characterName=Get-DuneSoloBackupCharacter -Path $labelSources[$i].path -AllowedRoot $labelSources[$i].root
            }
        } catch { } finally {Remove-Item -LiteralPath $manifest -ErrorAction SilentlyContinue}
    }
    return @($backups | Sort-Object modifiedAt -Descending)
}

function Resolve-DuneSoloBackupReference {
    param([Parameter(Mandatory)][string]$RelativePath)
    $profile=Get-DuneSoloProfile;$root=Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $allowed=Get-DuneSoloBackupRoot;$relative=$RelativePath
    if($RelativePath -match '^archive[\\/]([0-9]+)[\\/](.+)$'){
        $index=[long]$matches[1];$relative=$matches[2];$policy=Get-DuneSoloBackupPolicy
        if($index -ge $policy.archiveRoots.Count){throw 'Unknown Solo backup archive.'}
        $allowed=[string]$policy.archiveRoots[$index]
        $root=Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath -BackupRoot $allowed
    }
    if([IO.Path]::IsPathRooted($relative) -or [IO.Path]::GetExtension($relative) -ne '.db' -or $relative -match '(^|[\\/])\.delete-staging([\\/]|$)'){throw 'Choose a valid Solo backup file.'}
    $path=[IO.Path]::GetFullPath((Join-Path $root $relative))
    if(-not (Test-DuneSoloPathWithinRoot -Path $path -Root $root)){throw 'Backup path is outside the connected Solo profile backup directory.'}
    if(-not (Test-Path -LiteralPath $path -PathType Leaf)){throw 'Solo backup was not found.'}
    Assert-DuneSoloNoReparsePath -Path $path -AllowedRoot $allowed
    return $path
}

function Assert-DuneSoloNoReparsePath {
    param([Parameter(Mandatory)][string]$Path,[string]$AllowedRoot='')
    $full=[IO.Path]::GetFullPath($Path)
    $roots=@([IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'DuneServer')))
    if($AllowedRoot){$roots+=,[IO.Path]::GetFullPath($AllowedRoot)}
    $allowed=$false
    foreach($root in $roots){if($full.Equals($root,[StringComparison]::OrdinalIgnoreCase) -or (Test-DuneSoloPathWithinRoot -Path $full -Root $root)){$allowed=$true;break}}
    if(-not $allowed){throw 'Solo backup path is outside the DST backup directories.'}
    $current=$full
    while($current){
        if((Test-Path -LiteralPath $current) -and ((Get-Item -LiteralPath $current -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Refusing a Solo backup path containing a reparse point.'}
        $parent=Split-Path -Parent $current;if($parent -eq $current){break};$current=$parent
    }
}

function Remove-DuneSoloBackup {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$Confirm
    )

    if ($Confirm -ne 'DELETE SOLO BACKUP') {
        throw 'Confirm the Solo backup deletion before continuing.'
    }
    $result = Remove-DuneSoloBackups -RelativePaths @($RelativePath) `
        -Confirm 'DELETE SOLO BACKUPS'
    return @{
        ok = $true
        deleted = $RelativePath
        deletedCount = $result.deletedCount
    }
}

function Remove-DuneSoloBackupFile {
    param([Parameter(Mandatory)][string]$Path)
    Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
}

function Remove-DuneSoloBackups {
    param(
        [Parameter(Mandatory)][string[]]$RelativePaths,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'DELETE SOLO BACKUPS') {
        throw 'Confirm the selected Solo backup deletions before continuing.'
    }
    $requested = @($RelativePaths |
        ForEach-Object { ([string]$_).Trim() } |
        Where-Object { $_ } |
        Select-Object -Unique)
    if ($requested.Count -lt 1 -or $requested.Count -gt 100) {
        throw 'Select between 1 and 100 Solo backups to delete.'
    }
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath) { throw 'Connect a Solo profile before deleting backups.' }
    $root = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $listed = @{}
    foreach ($entry in @(Get-DuneSoloBackups)) {
        $listed[[string]$entry.relativePath] = $entry
    }
    $targets = New-Object System.Collections.Generic.List[object]
    foreach ($relativePath in $requested) {
        if($relativePath -match '^archive[\/]'){throw 'Archived backups are preserved; delete actions apply only to local backups.'}
        if ([IO.Path]::IsPathRooted($relativePath)) {
            throw 'Choose valid relative Solo backup paths.'
        }
        if ([IO.Path]::GetExtension($relativePath) -ne '.db') {
            throw 'Only Solo .db backup files can be deleted.'
        }
        $target = [IO.Path]::GetFullPath((Join-Path $root $relativePath))
        if (-not (Test-DuneSoloPathWithinRoot -Path $target -Root $root)) {
            throw 'Backup path is outside the connected Solo profile backup directory.'
        }
        $entry = @($listed.Keys | Where-Object {
            $_.Equals($relativePath, [StringComparison]::OrdinalIgnoreCase)
        })
        if ($entry.Count -ne 1 -or -not (Test-Path -LiteralPath $target -PathType Leaf)) {
            throw "Solo backup was not found in the connected profile backup list: $relativePath"
        }
        Assert-DuneSoloNoReparsePath -Path $target
        [void]$targets.Add([pscustomobject]@{
            relativePath = $relativePath
            original = $target
            staged = ''
        })
    }

    $stageParent = Join-Path $root '.delete-staging'
    if (Test-Path -LiteralPath $stageParent) {
        Assert-DuneSoloNoReparsePath -Path $stageParent
    }
    $stageRoot = Join-Path $stageParent ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stageRoot -Force -ErrorAction Stop | Out-Null
    Assert-DuneSoloNoReparsePath -Path $stageRoot
    $moved = New-Object System.Collections.Generic.List[object]
    try {
        for ($index = 0; $index -lt $targets.Count; $index++) {
            $target = $targets[$index]
            $staged = Join-Path $stageRoot ('{0:D3}-{1}' -f $index, [IO.Path]::GetFileName($target.original))
            Move-Item -LiteralPath $target.original -Destination $staged -ErrorAction Stop
            $target.staged = $staged
            [void]$moved.Add($target)
        }
    } catch {
        $moveError = $_
        $rollbackErrors = New-Object System.Collections.Generic.List[string]
        for ($index = $moved.Count - 1; $index -ge 0; $index--) {
            $target = $moved[$index]
            try {
                if (Test-Path -LiteralPath $target.staged -PathType Leaf) {
                    Move-Item -LiteralPath $target.staged -Destination $target.original -ErrorAction Stop
                }
            } catch {
                [void]$rollbackErrors.Add("$($target.relativePath): $($_.Exception.Message)")
            }
        }
        if ($rollbackErrors.Count -gt 0) {
            throw "Solo backup staging failed ($($moveError.Exception.Message)); rollback failed: $($rollbackErrors -join '; '). Recovery directory: $stageRoot"
        }
        Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
        throw $moveError
    }

    $deleted = New-Object System.Collections.Generic.List[string]
    $retained = New-Object System.Collections.Generic.List[string]
    foreach ($target in $targets) {
        try {
            Remove-DuneSoloBackupFile -Path $target.staged
            [void]$deleted.Add([string]$target.relativePath)
        } catch {
            [void]$retained.Add([string]$target.relativePath)
        }
    }
    if ($retained.Count -gt 0) {
        throw "Solo backup deletion was partial. Permanently deleted: $($deleted -join ', '). Retained for recovery: $($retained -join ', '). Recovery directory: $stageRoot"
    }
    Remove-Item -LiteralPath $stageRoot -Force -ErrorAction SilentlyContinue
    if ((Test-Path -LiteralPath $stageParent -PathType Container) -and
        @(Get-ChildItem -LiteralPath $stageParent -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        Remove-Item -LiteralPath $stageParent -Force -ErrorAction SilentlyContinue
    }
    foreach ($target in $targets) {
        if (Test-Path -LiteralPath $target.original) {
            throw "Solo backup deletion could not be verified: $($target.relativePath)"
        }
    }
    return @{
        ok = $true
        deleted = @($deleted)
        deletedCount = $deleted.Count
    }
}

function Restore-DuneSoloBackup {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$Confirm
    )

    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'RESTORE SOLO SAVE') {
        throw 'Type RESTORE SOLO SAVE to confirm the offline restore.'
    }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) {
        throw 'Connect a valid Solo save before restoring.'
    }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'restore' | Out-Null
    $root = Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath
    $backup = Resolve-DuneSoloBackupReference -RelativePath $RelativePath
    $safetyDir = Join-Path $root 'pre-restore'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff')
    $safety = Join-Path $safetyDir "game-before-restore-$stamp.db"
    return Invoke-DuneSoloHelper -Command restore -Arguments @{
        input = $backup
        target = $profile.dbPath
        'safety-backup' = $safety
    }
}

function Restore-DuneSoloBackupFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if($Confirm -ne 'RESTORE SOLO SAVE'){throw 'Confirm the Solo backup restore.'}
    Assert-DuneSoloGameClosed
    $profile=Get-DuneSoloProfile
    if(-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)){throw 'Connect a valid Solo save before restoring.'}
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'restore' | Out-Null
    if($Path -notmatch '^(?:[A-Za-z]:[\\/]|\\\\[^\\]+\\[^\\]+)' -or [IO.Path]::GetExtension($Path) -ne '.db'){throw 'Choose a Solo .db backup file.'}
    $source=[IO.Path]::GetFullPath($Path)
    if(-not (Test-Path -LiteralPath $source -PathType Leaf)){throw 'The selected backup file was not found.'}
    Assert-DuneSoloNoReparsePath -Path $source -AllowedRoot (Split-Path $source)
    $dir=Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-restore'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $safety=Join-Path $dir ('game-before-restore-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff')+'-'+[guid]::NewGuid().ToString('N')+'.db')
    Invoke-DuneSoloHelper -Command restore -Arguments @{input=$source;target=$profile.dbPath;'safety-backup'=$safety}
}
function Export-DuneSoloDiagnostics {
    Assert-DuneSoloSupportedPlatform
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) { throw 'Connect a valid Solo save before exporting diagnostics.' }
    $result = Invoke-DuneSoloHelper -Command 'diagnostics' -Arguments @{ input = $profile.dbPath }
    Add-Member -InputObject $result.report -NotePropertyName dstVersion -NotePropertyValue $script:DuneToolVersion -Force
    Add-Member -InputObject $result.report -NotePropertyName channel -NotePropertyValue $profile.channel -Force
    return @{ ok = $true; filename = ('DST-Solo-Diagnostics-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss') + '.json'); report = $result.report }
}

function Set-DuneSoloFactionProgression {
    param([string]$Faction, [string]$Action, [long]$Amount, [string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO FACTION PROGRESSION') { throw 'Confirm the Solo faction change before continuing.' }
    if ($Faction -notin @('atreides','harkonnen')) { throw 'Choose Atreides or Harkonnen.' }
    if ($Action -notin @('ch3_start','rank19_eligible','rank20','add-reputation','set-reputation')) { throw 'Choose a valid faction action.' }
    if ($Amount -lt 0 -or $Amount -gt 12475) { throw 'Reputation must be between 0 and 12475.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $safety = Join-Path $safetyDir ('game-before-faction-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff') + '.db')
    return Invoke-DuneSoloHelper -Command 'faction-progression' -Arguments @{ input = $profile.dbPath; 'safety-backup' = $safety; adapter = $adapter.manifestPath; nodes = (Get-DuneSoloDataFilePath -Name 'dune-progression-nodes.json'); faction = $Faction; action = $Action; amount = $Amount }
}

function Set-DuneSoloCharacterXp {
    param([string]$Action, [long]$Amount, [string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO CHARACTER XP') { throw 'Confirm the Solo character XP change before continuing.' }
    if ($Action -notin @('add','set')) { throw 'Choose Add or Set character XP.' }
    if ($Amount -lt 0 -or $Amount -gt 344440) { throw 'Character XP must be between 0 and 344440.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $safety = Join-Path $safetyDir ('game-before-character-xp-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff') + '.db')
    return Invoke-DuneSoloHelper -Command 'character-xp' -Arguments @{ input = $profile.dbPath; 'safety-backup' = $safety; adapter = $adapter.manifestPath; levels = (Get-DuneSoloDataFilePath -Name 'character-xp-levels.json'); action = $Action; amount = $Amount }
}

function Set-DuneSoloSpecialization {
    param([string]$Track, [long]$Level, [string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'SET SOLO SPECIALIZATION') { throw 'Confirm the Solo specialization edit before continuing.' }
    if ($Level -lt 0 -or $Level -gt 100) { throw 'Specialization level must be from 0 to 100.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $safety = Join-Path $safetyDir ('game-before-set-specialization-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff') + '.db')
    return Invoke-DuneSoloHelper -Command 'set-specialization' -Arguments @{ input = $profile.dbPath; 'safety-backup' = $safety; adapter = $adapter.manifestPath; track = $Track; level = $Level }
}

function Reset-DuneSoloSpecializationRewards {
    param([string]$Track, [string]$Confirm)
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'RESET SOLO SPECIALIZATION REWARDS') { throw 'Confirm the Solo specialization reward reset before continuing.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    Assert-DuneSoloProgressionAdapter -Profile $profile
    $adapter = Get-DuneSoloAdapterDescriptor -DbPath $profile.dbPath
    $safetyDir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-progression'
    New-Item -ItemType Directory -Path $safetyDir -Force | Out-Null
    $safety = Join-Path $safetyDir ('game-before-reset-specialization-rewards-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff') + '.db')
    return Invoke-DuneSoloHelper -Command 'reset-specialization-rewards' -Arguments @{ input = $profile.dbPath; 'safety-backup' = $safety; adapter = $adapter.manifestPath; keystones = (Get-DuneSoloDataFilePath -Name 'dune-keystones.json'); track = $Track }
}

function Repair-DuneSoloEquipment {
    param([string]$Confirm, [string]$Destination = 'carried')
    Assert-DuneSoloSupportedPlatform
    if ($Confirm -ne 'REPAIR SOLO EQUIPMENT') { throw 'Confirm the offline equipment repair.' }
    Assert-DuneSoloGameClosed
    $profile = Get-DuneSoloProfile
    if (-not $profile.dbPath -or -not (Test-Path -LiteralPath $profile.dbPath -PathType Leaf)) { throw 'Connect a valid Solo save before repairing equipment.' }
    Assert-DuneSoloAdapterCapability -Profile $profile -Capability 'equipment-repair' | Out-Null
    $dir = Join-Path (Get-DuneSoloProfileBackupRoot -DbPath $profile.dbPath) 'pre-repair'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $backup = Join-Path $dir ('game-before-repair-' + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmssfff') + '.db')
    Invoke-DuneSoloHelper -Command 'repair-equipment' -Arguments @{destination=$Destination;input=$profile.dbPath;'safety-backup'=$backup;catalog=Get-DuneSoloGameplayCatalogPath}
}
