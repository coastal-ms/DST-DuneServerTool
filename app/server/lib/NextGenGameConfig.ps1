function Get-DuneNextGenIniSnapshot {
    param([Parameter(Mandatory)][string]$World)

    # The settings screens can load together while the maps are starting.
    # Share the live read in progress and keep saves on their own fresh read.
    Invoke-DunePlatformSingleFlight -Key "nextgen-ini:$World" -ResultReuseSec 0 -Script {
        try { Invoke-DuneNextGenRequest -Action ini-read -ExpectedWorld $World }
        catch {
            if ($_.Exception.Message -cne 'The NextGen operation could not complete. Refresh status before retrying.') { throw }
            Start-Sleep -Milliseconds 750
            Invoke-DuneNextGenRequest -Action ini-read -ExpectedWorld $World
        }
    }
}

function ConvertTo-DuneNextGenGameConfig {
    param($Snapshot)

    $result = @{available=$true; source='installed'; authoritative=$true; needsInitialization=$false}
    $paths = @{game='UserGame.ini'; engine='UserEngine.ini'}
    foreach ($file in @('game','engine')) {
        $raw = [string]$Snapshot.files.$file
        $result[$file] = @{
            path = 'Saved/UserSettings/' + $paths[$file]
            raw = $raw
            sections = ConvertTo-DuneIniSectionsApi -Raw $raw
            effective = Get-DuneIniEffective -Raw $raw
            effectiveByKey = Get-DuneIniEffectiveByKey -Raw $raw
            managedSections = Get-DuneIniManagedSectionNames -Raw $raw
        }
    }
    return $result
}

function Get-DuneNextGenRetailConfig {
    param($Snapshot)

    $parsed = ConvertFrom-DuneRetailServerSettingsRaw -Raw ([string]$Snapshot.files.server)
    return @{
        available=$true; readOnly=$false; source='funcom-persistent-user-settings'
        authority='Linux UserSettings/UserServerCustomSettings.ini'
        revision=(Get-DuneRetailServerSettingsTextSha256 -Value ([string]$Snapshot.files.server)); operatorMismatch=$false
        section=$parsed.section; sectionFound=[bool]$parsed.sectionFound
        settings=@($parsed.settings); malformedLines=@($parsed.malformedLines)
        target=@{available=$true; battlegroup=$Snapshot.worldId; stopped=[bool]$Snapshot.stopped
            serverPodCount=[int]$Snapshot.serverPodCount; path='Saved/UserSettings/UserServerCustomSettings.ini'
            gamePath='/home/dune/server/DuneSandbox/Saved/Config/LinuxServer/ServerCustomSettings.ini'}
        writeBehavior=@{supported=$true; requiresStoppedBattlegroup=$false}
        applyBehavior=@{mode='operator-mounted'; restartRequired=$true; note='Saved changes load the next time each map starts.'}
    }
}

function Save-DuneNextGenIniUpdates {
    param([string]$World, [object[]]$Updates, [switch]$Lab, $Snapshot)

    if (-not $Snapshot) { $Snapshot = Invoke-DuneNextGenRequest -Action ini-read -ExpectedWorld $World }
    $hasLandsraadEdit = Test-DuneUpdatesHaveLandsraadMember -Updates $Updates
    if ($hasLandsraadEdit) {
        try { $defaults = Invoke-DuneNextGenRequest -Action ini-defaults -ExpectedWorld $World }
        catch {
            throw ('Cannot safely save Landsraad settings because the current server defaults could not be read. No INI files were changed. Start Hagga Basin once and retry. Details: ' + $_.Exception.Message)
        }
        $gameDefaults = [string]$defaults.defaults.game
        Assert-DuneLandsraadSaveDefaults -DefaultsRaw $gameDefaults
    }
    $changes = @{}
    foreach ($file in @('game','engine')) {
        $fileUpdates = @($Updates | Where-Object file -eq $file)
        if (-not $fileUpdates.Count) { continue }
        $raw = [string]$snapshot.files.$file
        if ($Lab) { Assert-DuneLabPathsUnchanged -Raw $raw -Updates $fileUpdates }
        $folded = Convert-DuneSpicefieldUpdates -Raw $raw -Updates $fileUpdates -DefaultsRaw $raw
        # The saved file can still have legacy Data. The installed defaults
        # identify the struct the server reads and supply its required members.
        $structDefaults = if ($file -eq 'game' -and $hasLandsraadEdit) { $gameDefaults } else { $raw }
        $folded = Convert-DuneStructUpdates -Raw $raw -Updates $folded -DefaultsRaw $structDefaults
        $changes[$file] = ConvertTo-DuneIniManaged -Raw $raw -Updates $folded -QuotedKeys (Get-DuneGameConfigQuotedKeys)
    }
    if (-not $changes.Count) { throw 'No supported INI changes were provided.' }
    $saved = Invoke-DuneNextGenRequest -Action ini-write -ExpectedWorld $World -Payload @{
        revision=$snapshot.revision; files=$changes
    }
    foreach ($key in $changes.Keys) {
        if ([string]$saved.files.$key -cne [string]$changes[$key]) { throw "Could not verify the saved $key INI." }
    }
    $result = ConvertTo-DuneNextGenGameConfig -Snapshot $saved
    $result.ok = $true
    $result.applied = $Updates.Count
    $result.backup = $saved.backup
    $result.restartRequired = $true
    $landsraadApply = Update-DuneLandsraadGoalFromConfig -World $World -Updates $Updates -DeferUntilStart:($Snapshot.stopped -eq $true)
    if ($landsraadApply.deferredGoal) { $landsraadApply.deferredGoal = [string]$result.game.effectiveByKey.m_TaskGoalAmount }
    if ($landsraadApply) { $result.landsraadGoalApply = $landsraadApply }
    return $result
}

function Complete-DuneNextGenLandsraadGoal {
    param([string]$World, [string]$ExpectedGoal)

    try {
        $snapshot = Get-DuneNextGenIniSnapshot -World $World
        $values = Get-DuneIniEffectiveByKey -Raw ([string]$snapshot.files.game)
        $goal = [string]$values.m_TaskGoalAmount
        if ($goal -cne $ExpectedGoal) {
            return @{ ok = $false; error = 'The saved Task Goal Amount changed before the current term could be updated.' }
        }
        Update-DuneLandsraadGoalFromConfig -World $World -Updates @(
            @{file='game'; section=$script:DuneGcSecLandsraad; key='m_TaskGoalAmount'; value=$goal}
        )
    } catch {
        @{ ok = $false; error = "Landsraad goal update failed: $($_.Exception.Message)" }
    }
}

function Save-DuneNextGenTwilightLock {
    param([string]$World, $Candidate, [switch]$Restore)

    $hour = "$Candidate".Trim()
    if (-not $Restore -and -not (Test-DuneTwilightCandidateHour -Value $hour)) {
        throw "Candidate must be one of: $($script:DuneTwilightCandidateHours -join ', ')."
    }
    $updates = @(
        @{file='game'; section=$script:DuneGcSecTimeOfDay; key='m_StartTime'; value=$hour; remove=[bool]$Restore},
        @{file='game'; section=$script:DuneGcSecTimeOfDay; key='m_bTimeOfDayEnabled'; value='False'; remove=[bool]$Restore}
    )
    $saved = Save-DuneNextGenIniUpdates -World $World -Updates $updates
    if ($Restore) { Assert-DuneTwilightRestoreReadback -Raw $saved.game.raw }
    else { Assert-DuneTwilightStageReadback -Raw $saved.game.raw -Candidate $hour }
    $result = @{ok=$true; backup=$saved.backup; restartRequired=$true; clientApplied=$false}
    if ($Restore) {
        $result.restored = $true
        $result.message = 'DST-managed twilight overrides removed. Apply server settings to restore the normal cycle.'
    } else {
        $result.staged = $true
        $result.candidate = $hour
        $result.message = 'Time of day saved. Apply server settings to use the selected phase.'
    }
    return $result
}

function Get-DuneNextGenMapSettingsTargets {
    param([string]$World)

    $worldStatus = Get-DuneNextGenPreviewStatus -ExpectedWorld $World
    foreach ($map in @($worldStatus.maps | Sort-Object partition)) {
        if ([int]$map.partition -le 0 -or
            $map.map -notmatch '^(Survival|DeepDesert|PolarCap)_[1-9][0-9]*$') { continue }
        $definition = Get-DuneNextGenMapDefinition -Name $map.map
        $label = if ($definition) { $definition.label } else { _Get-DuneSpinUpLabel -Map $map.map }
        $partition = [int]$map.partition
        @{
            id="${World}:$partition"
            label=Format-DuneMapSettingsLabel -MapLabel $label -Partition $partition -DisplayName $map.displayName
            partition=$partition
            map=[string]$map.map
        }
    }
}

function Get-DuneNextGenMapSettings {
    param([string]$World, [string]$Target, [hashtable]$Change)
    $targets = @(Get-DuneNextGenMapSettingsTargets -World $World)
    if (-not $Target) { return @{targets=$targets} }
    $selected = $targets | Where-Object id -CEQ $Target | Select-Object -First 1
    if (-not $selected) { throw 'Choose a map instance in the selected world.' }
    $settings = Invoke-DuneNextGenRequest -Action map-ini-read -ExpectedWorld $World -Partition $selected.partition
    $fields = @(Get-DuneMapSettingsFields -File server -Raw ([string]$settings.raw))
    if ($Change) {
        if ($Change.file -cne 'server' -or $Change.inherit -isnot [bool] -or $Change.updates -isnot [hashtable] -or
            $Change.revision -cne $settings.revision) { throw 'Map settings changed. Review the map and its current settings before saving.' }
        $raw = $null
        if (-not $Change.inherit) {
            foreach ($key in $Change.updates.Keys) {
                if (@($fields | Where-Object { $_.id -ceq $key -and $_.editable }).Count -ne 1) {
                    throw 'This setting requires its existing global or specialized editor.'
                }
            }
            $raw = ConvertTo-DuneRetailServerSettingsUpdatedRaw -Raw ([string]$settings.raw) -Updates $Change.updates
        }
        $settings = Invoke-DuneNextGenRequest -Action map-ini-write -ExpectedWorld $World -Partition $selected.partition -Payload @{
            raw=$raw; revision=$settings.revision
        }
        $fields = @(Get-DuneMapSettingsFields -File server -Raw ([string]$settings.raw))
    }
    Set-DuneMapRuleSources -Fields $fields -Keys @($settings.overrideKeys) -GlobalRaw $settings.globalRaw
    return @{targets=$targets;target=$Target;file='server';raw=$settings.raw;revision=$settings.revision
        overridden=$settings.overridden;canSave=$true;pendingRestart=$settings.pendingRestart;fields=$fields}
}

function ConvertTo-DuneNextGenDeepDesertPvp {
    param($Snapshot)

    $ini = Get-DuneDeepDesertPvpIniState -Raw ([string]$Snapshot.gameIni)
    $selected = @($ini.selectedPartitionIds)
    $configured = @($Snapshot.configuredPartitionIds)
    $instances = @($Snapshot.instances | ForEach-Object {
        @{
            map=$_.map; partitionId=[int]$_.partitionId; dimension=[int]$_.dimension
            phase=$_.phase; ready=[bool]$_.ready; gamePort=[int]$_.gamePort; serverDisplayName=$_.serverDisplayName
            pvpEnabled=([bool]$ini.forceAll -or [int]$_.partitionId -in $selected)
        }
    })
    return @{
        ok=$true; revision=$Snapshot.revision; forceAll=[bool]$ini.forceAll
        enabled=([bool]$ini.forceAll -or $selected.Count -gt 0)
        selectedPartitionIds=$selected
        inactiveSelectedPartitionIds=@($selected | Where-Object { $_ -in $configured -and $_ -notin $instances.partitionId })
        staleSelectedPartitionIds=@($selected | Where-Object { $_ -notin $configured })
        instances=$instances
    }
}
