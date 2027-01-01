# Sietches — list / add / remove additional Survival_1 shards.
#
# Wraps app/lib/K8s.ps1 (Get-V6SietchList, Set-V6SietchConfig, Get-V6SietchNames).
# K8s.ps1 in turn needs Db-Postgres.ps1 (Invoke-V6Ssh + Get-V6SshKeyPath).
# Both are loaded lazily via the dot-source block below — same pattern as
# Maps.ps1.

$script:DuneSietchRamPerGB  = 12   # README: ~12 GB per sietch
$script:DuneSietchBaseGB    = 6    # database + RabbitMQ + control plane

$script:DuneK8sPath = $null
foreach ($candidate in @(
    (Join-Path $PSScriptRoot '..\..\lib\K8s.ps1'),
    (Join-Path (Split-Path -Parent $PSScriptRoot) '..\lib\K8s.ps1')
)) {
    $full = $null
    try { $full = (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path } catch {}
    if ($full) { $script:DuneK8sPath = $full; break }
}
if ($script:DuneK8sPath -and -not (Get-Command Get-V6SietchList -ErrorAction SilentlyContinue)) {
    . $script:DuneK8sPath
}

function Get-DuneSietchContext {
    $ctx = @{ ok = $true }
    try { $vm = Get-DuneVmStatus } catch {
        return @{ ok=$false; status=503; message="VM status unavailable: $($_.Exception.Message)" }
    }
    if (-not $vm)        { return @{ ok=$false; status=503; message='VM status unavailable.' } }
    if (-not $vm.exists) { return @{ ok=$false; status=503; message='VM does not exist on this host.' } }
    if (-not $vm.running){ return @{ ok=$false; status=503; message="VM state: $($vm.state) - start the VM first." } }
    if (-not $vm.ip)     { return @{ ok=$false; status=503; message='VM is running but has no IP yet.' } }

    $cfg = Read-DuneConfig
    if (-not $cfg.SshKey -or -not (Test-Path -LiteralPath $cfg.SshKey)) {
        return @{ ok=$false; status=503; message='SSH key not configured. Set SshKey in dune-server.config or via Settings.' }
    }
    $ctx.vm = $vm
    return $ctx
}

function _Get-DuneVmAssignedRamGB {
    try {
        $hv = ConvertTo-DuneHyperVCimSplat -HyperV (Get-DuneHyperVSplat)
        $vm = Get-VM -Name 'dune-awakening' @hv -ErrorAction Stop
        return [math]::Round($vm.MemoryAssigned / 1GB, 1)
    } catch { return 0 }
}

function _Get-DuneHostRamGB {
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        return [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
    } catch { return 0 }
}

function Get-DuneSietchOverview {
    $ctx = Get-DuneSietchContext
    if (-not $ctx.ok) { return @{ ok=$false; status=$ctx.status; message=$ctx.message } }

    try {
        $info = Get-V6SietchList -Ip $ctx.vm.ip
    } catch {
        return @{ ok=$false; status=502; message="kubectl query failed: $($_.Exception.Message)" }
    }
    $names = @{}
    try { $names = Get-V6SietchNames -Ip $ctx.vm.ip } catch { $names = @{} }

    $vmRam   = _Get-DuneVmAssignedRamGB
    $hostRam = _Get-DuneHostRamGB
    $count   = [int]$info.SietchCount
    $estimatedAfterAddGB = $script:DuneSietchBaseGB + ($script:DuneSietchRamPerGB * ($count + 1))
    $willExceedHost = ($hostRam -gt 0 -and $estimatedAfterAddGB -gt $hostRam)

    return @{
        ok               = $true
        ns               = $info.Ns
        name             = $info.Name
        sietchCount      = $count
        desertCount      = [int]$info.DesertCount
        desertInstances  = @($info.DesertInstances | Where-Object { $null -ne $_ })
        named            = [bool]($names.Keys.Count -gt 0)
        sietches         = @($info.Sietches | ForEach-Object {
            $partId = [int]$_.PartitionId
            @{
                setIndex     = $_.SetIndex
                sietchNumber = $_.SietchNumber
                map          = $_.Map
                partitionId  = $partId
                partitions   = @($_.Partitions)
                replicas     = $_.Replicas
                memoryLimit  = $_.Memory
                name         = if ($names.ContainsKey($partId)) { [string]$names[$partId] } else { $null }
            }
        })
        vmRamGB              = $vmRam
        hostRamGB            = $hostRam
        ramPerSietchGB       = $script:DuneSietchRamPerGB
        baseInfraGB          = $script:DuneSietchBaseGB
        estimatedAfterAddGB  = $estimatedAfterAddGB
        willExceedHostRam    = [bool]$willExceedHost
        maxPartitionId       = [int]$info.MaxPartitionId
    }
}

# Toggle the GLOBAL Bgd.ServerDisplayName line in the live UserEngine.ini (the
# same file DST's Game Config > Server Display Name manages, at
# .../Saved/UserSettings/UserEngine.ini). CommentOut=$true disables the global
# name so per-sietch names win; $false re-enables it (Funcom global-name cascade).
function Set-DuneSietchGlobalNameOverride {
    param([Parameter(Mandatory)][string]$Ip, [Parameter(Mandatory)][bool]$CommentOut)
    if ($CommentOut) {
        $sed = 's/^\([[:space:]]*\)\(Bgd\.ServerDisplayName[[:space:]]*=\)/\1;\2/'
    } else {
        $sed = 's/^\([[:space:]]*\);\+[[:space:]]*\(Bgd\.ServerDisplayName[[:space:]]*=\)/\1\2/'
    }
    # The PVC path is root-only, so resolve the dir AND run sed as root (the whole
    # script under `sudo bash`) - an unsudo'd `ls` returns nothing and the edit
    # silently no-ops.
    $remote = @"
dir=`$(ls -t /var/lib/rancher/k3s/storage/*/Saved/UserSettings/UserGame.ini 2>/dev/null | head -1 | xargs -r dirname)
f="`$dir/UserEngine.ini"
if [ -f "`$f" ]; then sed -i '$sed' "`$f" && echo ok || echo sed_failed; else echo no_ini; fi
"@
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($remote))
    return ((Invoke-V6Ssh -Ip $Ip -Cmd "echo $b64 | base64 -d | sudo bash" -TimeoutSec 30) -join ' ').Trim()
}

# Kick off a clean battlegroup restart detached so the HTTP request returns
# promptly; the UI polls Server Health for the result (~2-3 min to converge).
function _Invoke-DuneSietchRestart {
    param([Parameter(Mandatory)][string]$Ip)
    $cmd = 'nohup /home/dune/.dune/bin/battlegroup restart >/tmp/dst-sietch-restart.log 2>&1 & echo started'
    return ((Invoke-V6Ssh -Ip $Ip -Cmd $cmd -TimeoutSec 30) -join ' ').Trim()
}

function Get-DuneK8sDeepDesertAvailabilityPatch {
    param($Bg, [int]$Partition, [bool]$Enabled)
    $instances = @(Get-V6ConfiguredDeepDesertInstancesFromBg -Bg $Bg)
    $target = @($instances | Where-Object partitionId -eq $Partition)
    if ($target.Count -ne 1 -or -not $target[0].canDisable) {
        throw 'Only an existing additional Deep Desert partition can be enabled or disabled.'
    }
    $active = @($instances | Where-Object { if ($_.partitionId -eq $Partition) { $Enabled } else { $_.enabled } })
    if (-not @($active | Where-Object dimension -eq 0).Count) { throw 'The original Deep Desert must remain enabled.' }
    $sets = @($Bg.spec.serverGroup.template.spec.sets)
    $indexes = @(for ($index=0; $index -lt $sets.Count; $index++) {
        if ($sets[$index].map -ceq 'DeepDesert_1') { $index }
    })
    if ($indexes.Count -ne 1 -or -not $Bg.metadata.resourceVersion -or -not $Bg.metadata.uid) {
        throw 'The Deep Desert server set could not be verified.'
    }
    $disabled = @(Get-V6DisabledDeepDesertIds -Bg $Bg | Where-Object { $_ -ne $Partition })
    if (-not $Enabled) { $disabled += $Partition }
    $annotation = ConvertTo-Json -InputObject @($disabled | Sort-Object) -Compress
    $key = $script:V6DisabledDeepDeserts.Replace('/', '~1')
    $setPath = "/spec/serverGroup/template/spec/sets/$($indexes[0])"
    $ini = [string]$Bg.spec.utilities.director.spec.configFiles.files.'director.ini'
    if (-not $ini) { throw 'The current Director settings could not be read.' }
    $pickerPatch = Get-V6OverlandTravelPickerPatch -Bg $Bg -DirectTravel ($active.Count -eq 1)
    return @(
        @{op='test'; path='/metadata/uid'; value=[string]$Bg.metadata.uid}
        @{op='test'; path='/metadata/resourceVersion'; value=[string]$Bg.metadata.resourceVersion}
        if ($null -eq $Bg.metadata.annotations) {
            @{op='add'; path='/metadata/annotations'; value=@{$script:V6DisabledDeepDeserts=$annotation}}
        } else {
            @{op='add'; path="/metadata/annotations/$key"; value=$annotation}
        }
        @{op='add'; path="$setPath/partitions"; value=@($active | ForEach-Object partitionId)}
        @{op='replace'; path=$script:V6DirectorIniPointer; value=(Set-V6DeepDesertRoutingIni -Ini $ini -ActiveCount $active.Count)}
        if ($pickerPatch) { $pickerPatch }
    )
}

function Set-DuneK8sDeepDesertDatabaseAvailability {
    param([string]$Ip, $Info, [int]$Partition, [int]$Dimension, [bool]$Enabled)
    $name = [string]$Info.Name
    $namespace = [string]$Info.Ns
    if ($name -cnotmatch '^sh-[a-z0-9-]+$' -or $namespace -cne "funcom-seabass-$name" -or
        $Info.Bg.status.phase -cne 'Stopped') {
        throw 'The selected Kubernetes battlegroup could not be verified as stopped.'
    }
    $blocked = (-not $Enabled).ToString().ToLowerInvariant()
    $sql = @"
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '12s';
DO `$dst`$
BEGIN
    IF EXISTS (SELECT FROM pg_stat_activity WHERE datname=current_database()
        AND application_name LIKE 'DuneSandbox%' AND pid <> pg_backend_pid()) THEN
        RAISE EXCEPTION 'Game server connections are still active';
    END IF;
    IF $blocked AND EXISTS (
        SELECT FROM dune.player_state ps JOIN dune.actors a ON a.id=ps.player_pawn_id
        JOIN dune.world_partition wp ON wp.partition_id=a.partition_id
        WHERE wp.partition_id=$Partition AND NOT wp.blocked
    ) THEN
        RAISE EXCEPTION 'Characters remain in the selected partition';
    END IF;
    UPDATE dune.world_partition SET blocked=$blocked
    WHERE partition_id=$Partition AND map='DeepDesert_1' AND dimension_index=$Dimension;
    IF NOT FOUND THEN RAISE EXCEPTION 'Saved Deep Desert identity does not match'; END IF;
END `$dst`$;
COMMIT;
SELECT 'verified';
"@
    $pod = "$name-db-dbdepl-sts-0"
    $port = Get-V6DbPort
    $result = Invoke-V6Ssh -Ip $Ip -Cmd "sudo kubectl exec -i -n '$namespace' '$pod' -- psql -X -qAt -U dune -d dune -p $port -v ON_ERROR_STOP=1" -StdinData ($sql + "`n") -TimeoutSec 25 -SeparateStreams
    if ($result.exitCode -ne 0 -or ([string]$result.stdout).Trim() -cne 'verified') {
        if ($result.stderr -match 'Characters remain in the selected partition') {
            throw 'Move characters out of the Deep Desert partition before disabling it.'
        }
        throw 'PostgreSQL could not verify the selected Deep Desert availability change.'
    }
}

function Set-DuneK8sDeepDesertEnabled {
    param([int]$Partition, [bool]$Enabled)
    $ctx = Get-DuneSietchContext
    if (-not $ctx.ok) { return $ctx }
    $ip = $ctx.vm.ip
    $info = Get-V6Battlegroup -Ip $ip
    $uid = [string]$info.Bg.metadata.uid
    $resume = $info.Bg.status.phase -cne 'Stopped'
    $null = Get-DuneK8sDeepDesertAvailabilityPatch -Bg $info.Bg -Partition $Partition -Enabled $Enabled
    $backup = Invoke-DuneVerifiedSafetyBackup -Ip $ip -StemPrefix 'dst-deep-desert-availability' -ProofLabel 'DST_DESERT_BACKUP'
    if (-not $backup.ok) { throw $backup.error }
    if ($resume) {
        $stop = Invoke-DuneBackupShell -Ip $ip -Script '/home/dune/.dune/bin/battlegroup stop' -TimeoutSec 600
        if ($null -eq $stop -or $stop.rc -ne 0) { throw 'The battlegroup did not stop cleanly. No Deep Desert settings were changed.' }
    }

    $databaseAttempted = $false
    $safeToStart = $false
    try {
        $stopped = Get-V6Battlegroup -Ip $ip
        if ($stopped.Bg.metadata.uid -cne $uid -or $stopped.Bg.status.phase -cne 'Stopped') {
            throw 'The selected Kubernetes battlegroup changed during shutdown.'
        }
        $safeToStart = $true
        $patch = Get-DuneK8sDeepDesertAvailabilityPatch -Bg $stopped.Bg -Partition $Partition -Enabled $Enabled
        $target = Get-V6ConfiguredDeepDesertInstancesFromBg -Bg $stopped.Bg | Where-Object partitionId -eq $Partition
        $databaseAttempted = $true
        Set-DuneK8sDeepDesertDatabaseAvailability -Ip $ip -Info $stopped -Partition $Partition -Dimension $target.dimension -Enabled $Enabled
        $result = _Invoke-V6BgJsonPatch -Ip $ip -Info $stopped -Patches $patch
        if (-not $result.Success) { throw 'Kubernetes did not confirm the new Deep Desert routing settings.' }
    } catch {
        if ($databaseAttempted) {
            $safeToStart = $false
            $latest = Get-V6Battlegroup -Ip $ip
            if ($latest.Bg.metadata.uid -cne $uid) { throw 'The battlegroup changed. Deep Desert recovery requires the verified safety backup.' }
            $saved = Get-V6ConfiguredDeepDesertInstancesFromBg -Bg $latest.Bg | Where-Object partitionId -eq $Partition
            if (-not $saved -or $saved.dimension -ne $target.dimension) { throw 'The Deep Desert identity changed during recovery.' }
            Set-DuneK8sDeepDesertDatabaseAvailability -Ip $ip -Info $latest -Partition $Partition -Dimension $saved.dimension -Enabled $saved.enabled
            $safeToStart = $true
        }
        throw
    } finally {
        if ($resume -and $safeToStart) {
            $start = Invoke-DuneBackupShell -Ip $ip -Script '/home/dune/.dune/bin/battlegroup start' -TimeoutSec 600
            if ($null -eq $start -or $start.rc -ne 0) { throw 'The battlegroup did not start cleanly. Check Server Overview before starting it again.' }
        }
    }
    return @{ok=$true; backup=$backup.path; message='Deep Desert availability saved.'}
}

# Reconfigure Hagga (Survival_1) to run exactly $Count sietches, optionally naming
# each, then clean-restart the battlegroup. Single entry point for the Sietches
# config page. When $ApplyNames is false, clear the per-partition names and
# re-enable the global INI name.
function Set-DuneSietchConfig {
    param(
        [Parameter(Mandatory)][int]$Count,
        [string[]]$Names,
        [int]$DesertCount = 0,
        [bool]$ApplyNames = $false,
        [hashtable]$DesertNames,
        [switch]$DesertNamesOnly
    )
    $ctx = Get-DuneSietchContext
    if (-not $ctx.ok) { return @{ ok=$false; status=$ctx.status; message=$ctx.message } }
    if ($Count -lt 1 -or $Count -gt 6) { return @{ ok=$false; status=400; message='Sietch count must be between 1 and 6.' } }

    $useNames = $ApplyNames
    $crdNames = if ($useNames) { $Names } else { $null }

    try {
        # 1. INI: checked -> comment out global name (per-sietch names win);
        #    unchecked/revert -> re-enable it (Funcom global-name cascade).
        $iniState = if (-not $DesertNamesOnly -and -not $DesertNames.Count) {
            Set-DuneSietchGlobalNameOverride -Ip $ctx.vm.ip -CommentOut $useNames
        }

        # 2. CRD: set active+max servers to N (+ per-partition names or clear).
        $config = @{Ip=$ctx.vm.ip;Count=$Count;DesertCount=$DesertCount;Names=$crdNames;DesertNames=$DesertNames;DesertNamesOnly=$DesertNamesOnly}
        $res = Set-V6SietchConfig @config
        if (-not $res.Success) {
            $why = if ($res.Error) { $res.Error } else { 'the battlegroup rejected the change.' }
            return @{ ok=$false; status=502; message="Apply sietch config failed: $why"; raw=$res.Raw }
        }
        if (-not $DesertNamesOnly -and $DesertNames.Count) {
            $iniState = Set-DuneSietchGlobalNameOverride -Ip $ctx.vm.ip -CommentOut $useNames
        }

        # 3. Clean battlegroup restart (detached; UI polls Server Health).
        $restart = _Invoke-DuneSietchRestart -Ip $ctx.vm.ip

        $noun = if ($Count -ne 1) { "$Count Hagga sietches" } else { '1 Hagga sietch' }
        return @{
            ok       = $true
            count    = $res.Count
            sietches = $res.Sietches
            named    = $useNames
            iniState = $iniState
            restart  = $restart
            message  = if ($DesertNamesOnly) {
                'Saved Deep Desert display names. Watch Server Health as the battlegroup restarts.'
            } else { "Configured $noun. A clean battlegroup restart is underway - watch Server Health; it takes a couple of minutes to come back." }
        }
    } catch {
        return @{ ok=$false; status=500; message="Apply sietch config failed: $($_.Exception.Message)" }
    }
}
