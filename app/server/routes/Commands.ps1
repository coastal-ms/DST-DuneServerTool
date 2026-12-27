# Commands API — list catalogue (with current availability) and persist layout.

$script:DuneNextGenCommandActions = @{
    'edit' = @{Label='Edit Battlegroup'; Desc='Open the guided battlegroup settings menu'; Mode='Console'; Requires='running'; BattlegroupMenu=$true}
    'edit-advanced' = @{Label='Edit Director'; Desc='Open the battlegroup Director YAML in vi'; Mode='Console'; Requires='running'; DirectorVi=$true}
    'ssh' = @{Label='SSH'; Desc='Open an SSH terminal to the paired NextGen guest'; Requires='running'; OperatorSsh=$true}
    'edit-transfer-rules' = @{DirectorSettings=$true}
    'change-battlegroup-ip' = @{Label='Change Player IP'; Desc='Open NextGen Player access settings'; Requires='none'; Page='/settings?backend=nextgen'}
    'change-vm-ip' = @{Label='NextGen Guest Address'; Desc='Find or reconnect the paired guest after an address change'; Requires='none'; Page='/settings?backend=nextgen'}
    'initial-setup' = @{Label='NextGen Setup'; Desc='Open the NextGen setup wizard'; Requires='none'; Page='/setup?backend=nextgen'}
    'rotate-ssh-key' = @{Label='NextGen Pairing Key'; Desc='Open the NextGen connection and pairing controls'; Requires='none'; Page='/settings?backend=nextgen'}
    'nextgen-connection' = @{Page='/settings?backend=nextgen'}
    'shell-vm' = @{Label='Open Hyper-V Console'; Desc='Open the paired VM console on this Windows PC'; Requires='exists'}
    'shell-pod' = @{Label='Shell to service'; Desc='Open a shell in a running NextGen service'; Requires='running'; OperatorSsh=$true}
    'open-file-browser' = @{Label='Open File Browser'; Desc='Browse files on the paired server'; Requires='running'; Tool='fileBrowser'}
    'open-director' = @{Label='Open Director'; Desc='Open the paired battlegroup Director'; Requires='running'; DisabledWhen='bg-stopped'; Tool='director'}
    'fix-on-demand-maps' = @{Label='Map Lifecycle'; Desc='Choose which maps stay warm or start on demand'; Requires='running'; Page='/map?view=lifecycle'}
    'enable-experimental-swap' = @{Label='Enable Experimental Map Swap'; Desc='Allow swap for maps the next time they start'; Requires='running'; Swap=$true}
    'disable-experimental-swap' = @{Label='Disable Experimental Map Swap'; Desc='Disable swap for maps the next time they start'; Requires='running'; Swap=$false}
    'setup-guide' = @{Label='Self-hosting Setup Guide'; Desc='Open the Funcom self-hosted server guide'; Requires='none'; Guide=$true}
}

# GET /api/commands — catalogue + availability + persisted layout (3 sections).
Register-DuneRoute -Method GET -Path '/api/commands' -Handler {
    param($req, $res, $routeParams, $body)
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    $catalogueOnly = $null -ne $req -and $req.QueryString['catalogue'] -ceq '1'
    if ($catalogueOnly) {
        $state = @{vmExists=$false; vmRunning=$false; bgState='unknown'}
    } elseif ($nextGen) {
        $snapshot = Get-DuneNextGenStatusSnapshot -World $nextGen -SkipPortProbe -Dashboard
        $state = @{vmExists=$snapshot.vm.exists; vmRunning=$snapshot.vm.running; bgState=$snapshot.bg.state; vm=$snapshot.vm}
    } else {
        $state = Get-DuneCurrentState
    }
    $layout = Get-DuneCommandLayout
    $nextGenCommands = @('start','stop','restart','backup','import','apply-inis','update','update-with-tanks')
    $hostExports = @('logs-export','operator-logs-export')
    $nextGenVmCommands = @('start-vm','stop-vm','startup','shutdown','reboot')
    if ($nextGen -and (Test-DuneLocalOnlyRequest -Request $req)) { $nextGenCommands += $hostExports + 'update-runtime' }
    $canPowerOnNextGen = $false
    if ($nextGen) {
        $localNextGen = Test-DuneLocalOnlyRequest -Request $req
        $boundVm = $null
        if (-not $catalogueOnly) {
            # A responding guest confirms the VM is running. Verify the saved
            # identity on the host when a hypervisor command is requested.
            $boundVm = if ($snapshot.vm.running -and (Test-DuneNextGenSavedVmBinding -World $nextGen)) {
                @{State='Running'}
            } else {
                Get-DuneNextGenBoundVm -World $nextGen -VerifyUnbound:($snapshot.vm.running -and $localNextGen)
            }
        }
        if ($boundVm) {
            $nextGenCommands += $nextGenVmCommands
            $canPowerOnNextGen = $boundVm.State -in @('Off','Saved')
            if ($canPowerOnNextGen) {
                $state.vmExists = $true
                $state.vmRunning = $false
                $state.bgState = 'stopped'
                $state.vm.exists = $true
                $state.vm.running = $false
                $state.vm.state = [string]$boundVm.State
            }
        }
        $consoleVm = if ($boundVm) { $boundVm } elseif (-not $catalogueOnly -and $localNextGen) {
            Get-DuneNextGenBoundVm -World $nextGen -AllowStaleEndpoint
        }
        if ($catalogueOnly) { $nextGenCommands += $nextGenVmCommands }
    }
    $cmds = foreach ($entry in $script:DuneCommands) {
        if ($entry.Hidden -or ($entry.NextGenOnly -and -not $nextGen) -or
            ($nextGen -and $entry.Name -eq 'change-password')) { continue }
        $c = $entry
        $action = if ($nextGen) { $script:DuneNextGenCommandActions[$c.Name] }
        if ($action) {
            $c = $entry.Clone()
            $c.Mode = 'InApp'
            $c.DisabledWhen = $null
            foreach ($field in $action.Keys) { $c[$field] = $action[$field] }
            if ($action.DirectorSettings -or $action.OperatorSsh -or $action.DirectorVi -or $action.BattlegroupMenu) {
                $c.External = $false
            }
        }
        $av = if ($nextGen -and ($action -or $c.NextGenOnly -or $c.Name -in $hostExports) -and -not $localNextGen) {
            @{available=$false; reason='Open this command from DST on the Windows host.'}
        } elseif ($catalogueOnly) {
            @{available=$false; reason='Checking command availability.'}
        } elseif ($action -and $c.Name -eq 'shell-vm') {
            if ($consoleVm) { @{available=$true; reason=''} }
            else { @{available=$false; reason='DST could not verify the paired Hyper-V VM.'} }
        } elseif ($action -and $c.Requires -eq 'none') {
            Get-DuneCommandAvailability -Command $c -State $state
        } elseif ($nextGen -and -not $action -and $c.Name -notin $nextGenCommands) {
            $reason = if ($c.Name -in $nextGenVmCommands) {
                'DST could not verify the local Hyper-V VM for this NextGen target.'
            } else { 'Use the corresponding NextGen control in Server Settings or Settings.' }
            @{available=$false; reason=$reason}
        } elseif ($nextGen -and -not $snapshot.bg.available -and
            -not ($canPowerOnNextGen -and $c.Name -in @('start-vm','startup'))) {
            @{available=$false; reason=$snapshot.bg.reason}
        } elseif ($nextGen -and $c.Name -eq 'import' -and $state.bgState -ne 'stopped') {
            @{available=$false; reason='Stop the battlegroup before restoring a backup.'}
        } else { Get-DuneCommandAvailability -Command $c -State $state }
        @{
            section      = $c.Section   # original catalogue section, kept as a hint
            key          = $c.Key
            name         = $c.Name
            label        = if ($nextGen -and $c.Name -eq 'update') { 'Update Funcom Server' } elseif ($nextGen -and $c.Name -eq 'operator-logs-export') { 'Export management service logs' } elseif ($c.Label) { $c.Label } else { $c.Name }
            mode         = if ($nextGen -and $c.Name -in $nextGenCommands) { 'InApp' } else { $c.Mode }
            requires     = $c.Requires
            disabledWhen = $c.DisabledWhen
            external     = [bool]$c.External
            desc         = if ($nextGen -and $c.Name -eq 'update') { 'Check for a Funcom game server update and install it in the NextGen VM' } elseif ($nextGen -and $c.Name -eq 'operator-logs-export') { 'Collect recent Director, player gateway, and chat service logs' } else { $c.Desc }
            available    = $av.available
            reason       = $av.reason
        }
    }
    # Force-wrap each per-section array so PS 5.1 ConvertTo-Json emits real
    # JSON arrays even when a section is empty.
    $sectionsOut = @(
        ,([object[]]$layout.sections[0])
        ,([object[]]$layout.sections[1])
        ,([object[]]$layout.sections[2])
    )
    Write-DuneJson -Response $res -Body @{
        state        = $state
        sectionNames = $layout.sectionNames
        sections     = $sectionsOut
        commands     = $cmds
    }
}

# PUT /api/commands/layout — body: { sectionNames: ['a','b','c'], sections: [[],[],[]] }
# Replaces the persisted layout in full. Server normalizes (dedupes commands,
# trims names, parks orphan catalogue entries in section 0).
Register-DuneRoute -Method PUT -Path '/api/commands/layout' -Handler {
    param($req, $res, $routeParams, $body)
    if ($null -eq $body) {
        Write-DuneError -Response $res -Status 400 -Message 'Body required'
        return
    }

    # Body parser returns hashtables on both PS 5.1 and 7+ (see HttpServer.ps1).
    $names    = $null
    $sections = $null
    if ($body -is [System.Collections.IDictionary]) {
        if ($body.Contains('sectionNames')) { $names    = $body['sectionNames'] }
        if ($body.Contains('sections'))     { $sections = $body['sections'] }
    } else {
        if ($body.PSObject.Properties['sectionNames']) { $names    = $body.sectionNames }
        if ($body.PSObject.Properties['sections'])     { $sections = $body.sections }
    }

    if ($null -eq $names -or $null -eq $sections) {
        Write-DuneError -Response $res -Status 400 -Message 'sectionNames and sections are both required'
        return
    }

    try {
        $nameArr = @($names | ForEach-Object { "$_" })
        $secArr  = @()
        foreach ($s in $sections) {
            $secArr += ,@(@($s) | ForEach-Object { "$_" })
        }
        Save-DuneCommandLayout -SectionNames $nameArr -Sections $secArr
        $layout = Get-DuneCommandLayout
        $sectionsOut = @(
            ,([object[]]$layout.sections[0])
            ,([object[]]$layout.sections[1])
            ,([object[]]$layout.sections[2])
        )
        Write-DuneJson -Response $res -Body @{
            ok           = $true
            sectionNames = $layout.sectionNames
            sections     = $sectionsOut
        }
    } catch {
        Write-DuneError -Response $res -Status 400 -Message "Invalid layout: $($_.Exception.Message)"
    }
}

# POST /api/commands/layout/reset — drop the persisted layout file.
Register-DuneRoute -Method POST -Path '/api/commands/layout/reset' -Handler {
    param($req, $res, $routeParams, $body)
    Reset-DuneCommandLayout
    $layout = Get-DuneCommandLayout
    $sectionsOut = @(
        ,([object[]]$layout.sections[0])
        ,([object[]]$layout.sections[1])
        ,([object[]]$layout.sections[2])
    )
    Write-DuneJson -Response $res -Body @{
        ok           = $true
        sectionNames = $layout.sectionNames
        sections     = $sectionsOut
    }
}

# POST /api/commands/run/{name} — launch a command in a new console window.
# Returns immediately with { ok, pid, name, mode } — the launched process is
# detached and runs independently. Frontend can show "Launched (PID N)" toast.
Register-DuneRoute -Method POST -Path '/api/commands/run/{name}' -Handler {
    param($req, $res, $routeParams, $body)
    $name = $routeParams.name
    $nextGen = Get-DuneSelectedNextGenWorld -Request $req
    if ($name -eq 'update-runtime' -and (-not $nextGen -or -not (Test-DuneLocalOnlyRequest -Request $req))) {
        Write-DuneError -Response $res -Status 403 -Message 'Open Update VM Management Software from the paired DST desktop.'
        return
    }
    if (-not $nextGen -and $name -in @('edit-transfer-rules','nextgen-connection')) {
        Write-DuneError -Response $res -Status 409 -Message 'This command is for a different server backend.'
        return
    }
    if ($nextGen) {
        $nextGenCommand = $name
        $action = $script:DuneNextGenCommandActions[$name]
        if ($action) {
            if (-not (Test-DuneLocalOnlyRequest -Request $req)) {
                Write-DuneError -Response $res -Status 403 -Message 'Open this command from DST on the Windows host.'
                return
            }
            try {
                $result = @{ok=$true;name=$name;mode='InApp'}
                if ($action.Page) { $result.nextGenPage = $action.Page }
                elseif ($action.Tool) { $result.nextGenTool = $action.Tool }
                elseif ($action.DirectorSettings) { $result.nextGenDirectorSettings = $true }
                elseif ($action.BattlegroupMenu -or $action.DirectorVi) {
                    if (-not (Test-DuneLaunchToken -Request $req)) { throw 'Open this editor from the paired DST desktop.' }
                    $settings = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action director-settings-read
                    if ($settings.context.serverSets -isnot [array]) {
                        throw 'In Commands, run Update VM Management Software before opening this editor.'
                    }
                    Open-DuneNextGenOperatorSsh -World $nextGen -User dstoperator -DirectorEditor:([bool]$action.DirectorVi) -BattlegroupEditor:([bool]$action.BattlegroupMenu)
                    $result.mode = 'Console'
                    $result.message = if ($action.DirectorVi) { 'Opened Director YAML in vi.' } else { 'Opened the battlegroup settings menu.' }
                }
                elseif ($action.OperatorSsh) {
                    if (-not (Test-DuneLaunchToken -Request $req)) { throw 'Open SSH from the paired DST desktop.' }
                    if ($null -eq $body) { $result.nextGenEditor = if ($name -eq 'shell-pod') { 'service-shell' } else { 'ssh' } }
                    elseif ($body -is [hashtable] -and $body.user -is [string] -and
                        ($null -eq $body.identity -or $body.identity -is [string])) {
                        $container = if ($name -eq 'shell-pod') {
                            if ($body.container -isnot [string] -or -not $body.container) { throw 'Select a running service.' }
                            $body.container
                        }
                        Open-DuneNextGenOperatorSsh -World $nextGen -User $body.user -Identity $body.identity -Container $container
                        $result.message = 'Opened the NextGen SSH terminal.'
                    } else { throw 'Enter a guest operator username and private key.' }
                }
                elseif ($action.Guide) {
                    Start-Process 'https://duneawakening.com/self-hosted-servers/' -ErrorAction Stop
                    $result.message = 'Opened the self-hosted server guide.'
                } elseif ($action.ContainsKey('Swap')) {
                    $swap = $action.Swap
                    $null = Invoke-WithDuneLock -Name "nextgen-map-memory-$nextGen" -Script {
                        $current = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action map-memory-read
                        if ($current.policy.shared -isnot [bool] -or $current.policy.swap -isnot [bool]) {
                            throw 'The NextGen guest did not report its map memory policy.'
                        }
                        if ($current.policy.swap -ne $swap) {
                            $updated = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action map-memory-save -Payload @{
                                policy=@{shared=$current.policy.shared;swap=$swap}
                            }
                            if ($updated.policy.swap -isnot [bool] -or $updated.policy.swap -ne $swap) {
                                throw 'The NextGen guest did not confirm the swap policy.'
                            }
                        }
                    }
                    $result.message = "Experimental map swap $(if ($swap) {'enabled'} else {'disabled'}). Applies when maps next start."
                } else {
                    $vm = Get-DuneNextGenBoundVm -World $nextGen -AllowStaleEndpoint
                    if (-not $vm) { throw 'DST could not verify the paired Hyper-V VM.' }
                    $hyperVHost = if ($vm.lanHost) { [string]$vm.lanHost } else { 'localhost' }
                    if ($hyperVHost -notmatch '^[a-z0-9][a-z0-9.-]*$' -or [string]$vm.Name -match '["\x00-\x1f]' -or -not $vm.Name) {
                        throw 'The paired Hyper-V VM has an invalid console target.'
                    }
                    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\vmconnect.exe') -ArgumentList @($hyperVHost, ('"{0}"' -f $vm.Name)) -ErrorAction Stop
                    $result.message = 'Opened the paired Hyper-V VM console.'
                }
                Write-DuneJson -Response $res -Body $result
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -eq 'apply-inis') {
            Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp';reviewSettings=$true}
            return
        }
        if ($name -in @('start-vm','stop-vm','startup','shutdown','reboot','update-runtime')) {
            try {
                $result = Invoke-WithDuneLock -Name "nextgen-vm-$nextGen" -Script {
                    $automatic = $null -ne $body -and $body.automatic -eq $true
                    $outcome = Invoke-DuneNextGenVmCommand -World $nextGen -Command $nextGenCommand -Operator -Automatic:$automatic
                    if ($nextGenCommand -eq 'update-runtime' -and $automatic -and $outcome.ok) {
                        Sync-DuneNextGenAtlas -World $nextGen
                    }
                    return $outcome
                }
                Write-DuneJson -Response $res -Body $result
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -in @('update','update-with-tanks')) {
            if (-not (Test-DuneLocalOnlyRequest -Request $req) -and
                [string]$routeParams.portalAccountRole -ne 'owner') {
                Write-DuneError -Response $res -Status 403 -Message 'Updating the server requires an Owner account.'
                return
            }
            try {
                $connection = Get-DuneNextGenConnection -Reconnect
                if (-not $connection.reachable -or -not $connection.control -or $connection.worldId -cne $nextGen) {
                    throw 'Could not reach the selected NextGen server. Check its connection in Settings, then retry.'
                }
                $result = Invoke-WithDuneLock -Name "nextgen-vm-$nextGen" -Script {
                    Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action update-apply -Payload @{
                        tanks=($nextGenCommand -eq 'update-with-tanks')
                    }
                }
                Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp'
                    changed=$result.changed;message=$result.message;installedBuild=$result.installedBuild}
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -in @('logs-export','operator-logs-export')) {
            if (-not (Test-DuneLocalOnlyRequest -Request $req)) {
                Write-DuneError -Response $res -Status 403 -Message 'Export logs from DST on the Windows host.'
                return
            }
            try {
                $desktop = [Environment]::GetFolderPath('DesktopDirectory')
                if (-not $desktop -or -not [IO.Directory]::Exists($desktop)) {
                    throw 'The Windows desktop folder could not be found.'
                }
                $report = Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action logs-export
                $logs = [string]$report.logs
                $prefix = 'DST-NextGen-logs'
                if ($name -eq 'operator-logs-export') {
                    $prefix = 'DST-NextGen-management-logs'
                    $sections = [regex]::Split($logs, '(?m)(?=^=== dst-[a-f0-9]{32}-[a-z0-9-]+ ===\r?$)')
                    $logs = (@($sections | Where-Object { $_ -cmatch '^=== dst-[a-f0-9]{32}-(director|gateway|text-router) ===\r?\n' }) -join '').TrimEnd()
                    if (-not $logs) { throw 'The paired NextGen guest has no management service logs to export.' }
                }
                $filename = '{0}-{1}-{2}.txt' -f $prefix,(Get-Date -Format 'yyyyMMdd-HHmmss'),([Guid]::NewGuid().ToString('N').Substring(0,8))
                $path = Join-Path $desktop $filename
                [IO.File]::WriteAllText($path, $logs, [Text.UTF8Encoding]::new($false))
                Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp';message="Saved $filename to your desktop."}
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -eq 'backup') {
            try {
                $backup = Invoke-WithDuneLock -Name 'backup-backend' -Script {
                    Assert-DuneActiveBackupLane -World $nextGen
                    Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action backup-create
                }
                Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp';message="Backup verified: $($backup.path)"}
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -eq 'import') {
            try {
                if ($null -eq $body) {
                    $snapshot = Get-DuneNextGenStatusSnapshot -World $nextGen
                    if (-not $snapshot.vm.running) {
                        throw 'Start the selected VM before restoring a backup.'
                    }
                    Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp';reviewRestore=$true}
                    return
                }
                if ($body.confirm -cne 'RESTORE') { throw 'Type RESTORE to confirm.' }
                $backup = Invoke-WithDuneLock -Name "nextgen-vm-$nextGen" -Script {
                    Assert-DuneActiveBackupLane -World $nextGen
                    Invoke-DuneNextGenRequest -ExpectedWorld $nextGen -Action backup-restore -Payload @{
                        path=[string]$body.path; confirm=[string]$body.confirm
                    }
                }
                $message = "Restored $($backup.path). Safety backup: $($backup.safetyBackup)."
                if ($backup.restarted) { $message += ' The battlegroup is starting.' }
                if ($backup.restartFailed) { $message += ' The battlegroup could not restart. Check Server Overview.' }
                Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp'
                    message=$message;restartFailed=[bool]$backup.restartFailed}
            } catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message }
            return
        }
        if ($name -notin @('start','stop','restart')) {
            Write-DuneError -Response $res -Status 404 -Message 'This is a legacy command. Use the NextGen controls in Settings.'
            return
        }
        $logRestart = $name -eq 'restart' -and [bool](Get-Command Write-DuneLog -ErrorAction SilentlyContinue)
        $restartTimer = if ($logRestart) { [Diagnostics.Stopwatch]::StartNew() }
        if ($logRestart) { Write-DuneLog 'NextGen Restart BG requested.' }
        try {
            $target = Invoke-WithDuneLock -Name "nextgen-vm-$nextGen" -Script {
                $request = @{ExpectedWorld=$nextGen;Action=$nextGenCommand}
                if ($nextGenCommand -in @('stop','restart')) { $request.Payload = @{operator=$true} }
                Get-DuneNextGenPreviewStatus @request
            }
            $message = switch ($name) {
                start {'NextGen battlegroup started. Maps are loading.'}
                restart {'NextGen battlegroup restarted. Maps are loading.'}
                stop {'NextGen battlegroup stopped.'}
            }
            $state = if ($target.gatewayRunning) {'running'} elseif ($target.worldRunning) {'starting'} else {'stopped'}
            if ($logRestart) { Write-DuneLog ("NextGen Restart BG completed in {0:F1}s. Guest state: {1}." -f $restartTimer.Elapsed.TotalSeconds, $state) }
            Write-DuneJson -Response $res -Body @{ok=$true;name=$name;mode='InApp';message=$message;nextGenBgState=$state}
        } catch {
            if ($logRestart) { Write-DuneLog ("NextGen Restart BG failed after {0:F1}s." -f $restartTimer.Elapsed.TotalSeconds) 'WARN' }
            Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message
        }
        return
    }
    if ($name -eq 'backup') {
        try { Assert-DuneActiveBackupLane }
        catch { Write-DuneError -Response $res -Status 409 -Message $_.Exception.Message; return }
    }
    $cmd  = Get-DuneCommandByName -Name $name
    if (-not $cmd) {
        Write-DuneError -Response $res -Status 404 -Message "Unknown command: $name"
        return
    }

    # Remote callers may only run an explicit allow-list of safe,
    # non-destructive commands. Test-DuneLocalOnlyRequest recognizes direct LAN
    # clients as well as tunnels whose proxy connects from loopback. Keep this
    # list in sync with the Commands page's REMOTE_ALLOWED set.
    $remoteAllowedCommands = @('startup', 'start', 'restart', 'start-vm', 'reboot', 'apply-inis')
    $isRemote = -not (Test-DuneLocalOnlyRequest -Request $req)
    $portalRole = [string]$routeParams.portalAccountRole
    $authorizedOwnerCommand = ($portalRole -eq 'owner' -and $name -in @('stop','update','update-with-tanks'))
    if ($isRemote -and ($name -notin $remoteAllowedCommands) -and -not $authorizedOwnerCommand) {
        Write-DuneError -Response $res -Status 403 -Message "Command '$name' is not available remotely."
        return
    }

    # Server-side availability check — refuse if command isn't currently available.
    $state = Get-DuneCurrentState
    $av    = Get-DuneCommandAvailability -Command $cmd -State $state
    if (-not $av.available) {
        Write-DuneError -Response $res -Status 409 -Message "Command not available: $($av.reason)"
        return
    }

    $disruptiveActions = @{
        shutdown = 'stopping the battlegroup and powering off the VM'
        'stop-vm' = 'gracefully shutting down the VM and its running battlegroup'
        reboot = 'rebooting the VM and battlegroup'
        restart = 'restarting the battlegroup'
        stop = 'stopping the battlegroup'
        'apply-inis' = 'applying INI settings and restarting the battlegroup'
        update = 'updating the battlegroup'
        'update-with-tanks' = 'updating the battlegroup with Tank support'
        import = 'importing a database backup'
        'change-vm-ip' = 'changing the VM network configuration'
        'change-battlegroup-ip' = 'changing the battlegroup player IP'
    }
    if ($disruptiveActions.ContainsKey([string]$name)) {
        if (-not (Test-DuneDisruptiveActionGuard -Req $req -Res $res -Action $disruptiveActions[[string]$name] -ActiveCharactersOnly:($name -eq 'reboot'))) { return }
    }

    try {
        # For commands that restart the battlegroup, force-clear any orphaned
        # *_progress.running flags. Restarting the BG wipes/cycles game state,
        # so an in-flight seed or list-tick from a prior run is moot — and
        # leaving the flag set blocks fresh runs after the restart with
        # "A seed market run is already in progress."
        if ($name -in @('start','restart','startup','reboot')) {
            if (Get-Command Clear-DuneBotStaleRunFlags -ErrorAction SilentlyContinue) {
                try { Clear-DuneBotStaleRunFlags } catch {}
            }
        }

        # Retail's installed User*.ini files are authoritative. Both explicit
        # Apply INIs and a DST-initiated restart push them into the battlegroup,
        # rebuild startup values, then restart through the same guarded helper.
        if ($name -in @('apply-inis', 'restart')) {
            $ctx = Get-DuneGameConfigContext
            if (-not $ctx.ok) {
                Write-DuneError -Response $res -Status $ctx.status -Message $ctx.message
                return
            }
            $r = Invoke-WithDuneLock -Name 'retail-startup-sync' -Script {
                Invoke-DuneBattlegroupRestart -Ip $ctx.ip -ApplyInis:($name -eq 'apply-inis')
            }
            if (-not $r.ok) {
                Write-DuneError -Response $res -Status 502 -Message $r.message
                return
            }
            Write-DuneJson -Response $res -Body @{
                ok      = $true
                name    = $name
                mode    = 'InApp'
                message = $r.message
                started = (Get-Date).ToString('o')
            }
            return
        }

        $result = if ($name -eq 'backup') {
            Invoke-WithDuneLock -Name 'backup-backend' -Script {
                Assert-DuneActiveBackupLane
                Invoke-DuneCommandExternal -Name 'backup'
            }
        } else { Invoke-DuneCommandExternal -Name $name }
        Write-DuneJson -Response $res -Body $result
    } catch {
        Write-DuneError -Response $res -Status 500 -Message "Launch failed: $($_.Exception.Message)"
    }
}
