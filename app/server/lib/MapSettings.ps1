# Native Funcom per-partition podSpecs userIniConfig overrides. Reads never modify the VM.
$script:DuneMapSettingsFiles=@{server='ServerCustomSettings.ini'}
$script:DuneMapSettingsLabels = @{ Survival = 'Hagga'; DeepDesert = 'Deep Desert'; PolarCap = 'Polar Sink' }
# PSObject-wrapped JSON strings must remain scalar, including inside argument arrays.
function Copy-DuneMapSettingsValue {
    param($Value)
    if($null -eq $Value){return $null}
    if($Value -is [string] -or $Value -is [ValueType]){return $Value}
    if($Value -is [Collections.IDictionary]){$out=@{};foreach($key in $Value.Keys){$out[$key]=Copy-DuneMapSettingsValue $Value[$key]};return $out}
    if($Value -is [Collections.IEnumerable]){return ,@(foreach($item in $Value){Copy-DuneMapSettingsValue $item})}
    $out=@{};foreach($property in $Value.PSObject.Properties){$out[$property.Name]=Copy-DuneMapSettingsValue $property.Value};return $out
}
function Get-DuneRuleLines([string]$Raw) {
    $items=@{};$inside=$false
    foreach($line in ($Raw.TrimStart([char]0xfeff) -split "\r?\n")){
        if($line -match '^\s*\['){$inside=$line.Trim() -eq '[/Script/DuneSandbox.UserServerCustomSettings]'}
        if($inside -and $line -match '^\s*([a-z_][a-z0-9_]*)\s*='){$items[$Matches[1]]=$line}
    }
    return $items
}
function Get-DuneRuleDifference([string]$Raw,[string]$Baseline,[string[]]$Existing) {
    $before=Get-DuneRuleLines $Baseline
    $now=Get-DuneRuleLines $Raw
    foreach($key in $now.Keys){
        if($key -in $Existing -or !$before.ContainsKey($key)){$key;continue}
        $a=($now[$key].Split('=',2)[1].Split(';')[0]).Trim()
        $b=($before[$key].Split('=',2)[1].Split(';')[0]).Trim()
        if($a -ceq $b -or ($a -in 'true','false' -and $a -eq $b)){continue}
        $x=$y=0D
        if([decimal]::TryParse($a,'Float',[cultureinfo]::InvariantCulture,[ref]$x) -and [decimal]::TryParse($b,'Float',[cultureinfo]::InvariantCulture,[ref]$y) -and $x -eq $y){continue}
        $key
    }
}
function Merge-DuneRuleLines([string]$Baseline,[string]$Raw,[string[]]$Keys) {
    if(!$Keys.Count){return $Baseline}
    $local=Get-DuneRuleLines $Raw
    $left=@{}
    foreach($key in $Keys){
        if(!$local.ContainsKey($key)){throw "Missing saved map rule $key."}
        $left[$key]=$local[$key]
    }
    $inside=$false;$found=$false
    $lines=[Collections.Generic.List[string]]::new()
    foreach($line in ($Baseline -split "\r?\n")){
        if($line.TrimStart([char]0xfeff) -match '^\s*\['){
            if($inside){foreach($key in @($left.Keys)){$lines.Add($left[$key]);$left.Remove($key)}}
            $inside=$line.TrimStart([char]0xfeff).Trim() -eq '[/Script/DuneSandbox.UserServerCustomSettings]'
            if($inside){$found=$true}
        }
        if($inside -and $line -match '^\s*([a-z_][a-z0-9_]*)\s*=' -and $Matches[1] -in $Keys){
            $key=$Matches[1];if($left.ContainsKey($key)){$lines.Add($left[$key]);$left.Remove($key)}
        }else{$lines.Add($line)}
    }
    if(!$found){$lines.Add('[/Script/DuneSandbox.UserServerCustomSettings]')}
    foreach($key in ($left.Keys|Sort-Object)){$lines.Add($left[$key])}
    return ($lines -join $(if($Baseline.Contains("`r`n")){"`r`n"}else{"`n"}))
}

function Sync-DuneMapRuleCopies([string]$Ip,$Bg) {
    if(!$Bg.Bg.spec.serverGroup.template.spec.sets){return}
    $store=Get-DuneSavedMapSettings -Ip $Ip -Bg $Bg
    foreach($t in (Get-DuneMapSettingsSnapshot -Ip $Ip).targets){
        $key="partition-$($t.partition).json"
        $pods=$Bg.Bg.spec.serverGroup.template.spec.sets[$t.setIndex].podSpecs
        if(!$store.data.ContainsKey($key) -and !@($pods | Where-Object {$_.index -eq $t.partition -and $_.userIniConfig.files.'ServerCustomSettings.ini'}).Count){continue}
        $row=Get-DuneMapSettingsSnapshot -Ip $Ip -Target $t.id
        if(!$row.needsProjection){continue}
        if($row.saved -and $row.appliedHash -notin @($row.saved.baseAppliedHash,$row.savedHash)){throw 'Map changed outside DST. Review before updating.'}
        $null=Save-DuneMapSettings -Ip $Ip -Request @{target=$t.id;file='server';revision=$row.revision;updates=@{};inherit=!$row.overridden} -Project
    }
}

function Get-DuneMapSettingsFields {
    param([string]$File,[AllowEmptyString()][string]$Raw)
    if($File -ne 'server'){throw 'Game.ini and Engine.ini are available only under Global settings.'}
    return @((ConvertFrom-DuneRetailServerSettingsRaw -Raw $Raw).settings | ForEach-Object {
        $field=Copy-DuneRetailServerSettingsMap $_;$field.id=$field.key
        if($field.key -match '(?i)coriolis|season|wipe'){$field.editable=$false}
        $field
    })
}

# Saved files are independent of the active Funcom battlegroup specification.
function Get-DuneSavedMapSettings {
    param([string]$Ip,$Bg)
    $name='dst-saved-map-settings-'+(Get-DuneGameConfigTextSha256 -Value ([string]$Bg.Bg.metadata.uid)).Substring(0,20)
    $cmd="sudo kubectl get configmap '$name' -n '$($Bg.Ns)' --ignore-not-found -o json && printf '\n__DST_MAP_STAGE_READ_OK__\n'"
    $output=(Invoke-V6Ssh -Ip $Ip -Cmd $cmd -TimeoutSec 30)-join "`n"
    if($output -notmatch '(?m)^__DST_MAP_STAGE_READ_OK__\r?$'){throw 'Saved map settings could not be read from the VM. Refresh before saving or restarting.'}
    $json=($output -replace '(?m)^__DST_MAP_STAGE_READ_OK__\r?\n?','').Trim()
    if(-not $json){return @{exists=$false;name=$name;data=@{worldUid=[string]$Bg.Bg.metadata.uid;enabled='true'}}}
    $object=Copy-DuneMapSettingsValue ($json|ConvertFrom-Json)
    if($object.data.worldUid -cne [string]$Bg.Bg.metadata.uid){throw 'Saved map settings belong to another world.'}
    return @{exists=$true;name=$name;data=$object.data;resourceVersion=[string]$object.metadata.resourceVersion}
}
function Install-DuneMapSettingsApplyHook {
    param([string]$Ip)
    $source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '../../tools/VmMapSettings/apply.sh')) -replace "`r",''
    $payload=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($source))
    $cmd='base64 -d | sudo sh -c ''set -eu; umask 077; mkdir -p /usr/local/lib/dune-server; t=$(mktemp /usr/local/lib/dune-server/map-settings.XXXXXX); cat > "$t"; if cmp -s "$t" /usr/local/lib/dune-server/map-settings-apply.sh; then rm "$t"; else chmod 755 "$t"; mv "$t" /usr/local/lib/dune-server/map-settings-apply.sh; fi; echo __DST_MAP_HOOK_READY__'''
    $output=(Invoke-V6Ssh -Ip $Ip -Cmd $cmd -StdinData $payload -TimeoutSec 30)-join "`n"
    if($output -notmatch '(?m)^__DST_MAP_HOOK_READY__\r?$'){throw 'The saved-map restart helper could not be prepared. No active map settings were changed.'}
}
function Set-DuneSavedMapSettingsEnabled {
    param([string]$Ip,[bool]$Enabled)
    $bg=Get-V6Battlegroup -Ip $Ip;$store=Get-DuneSavedMapSettings -Ip $Ip -Bg $bg
    if(-not $store.exists -or $store.data.enabled -ceq $Enabled.ToString().ToLowerInvariant()){return}
    $patch=@(@{op='test';path='/metadata/resourceVersion';value=$store.resourceVersion};@{op='add';path='/data/enabled';value=$Enabled.ToString().ToLowerInvariant()})
    $payload=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $patch -Depth 100 -Compress)))
    $reply=(Invoke-V6Ssh -Ip $Ip -Cmd "base64 -d | sudo kubectl patch configmap '$($store.name)' -n '$($bg.Ns)' --type=json --patch-file=/dev/stdin 2>&1" -StdinData $payload -TimeoutSec 30)-join "`n"
    if($reply -notmatch '\bpatched\b'){throw 'Saved map configuration management change was not confirmed. Refresh before retrying.'}
}
function Sync-DuneSavedMapSettingsForStartup {
    param([string]$Ip)
    if(-not (Test-DuneConfigurationInjectionEnabled)){return @{skipped=$true}}
    $bg=Get-V6Battlegroup -Ip $Ip;$store=Get-DuneSavedMapSettings -Ip $Ip -Bg $bg
    if($bg.Bg.spec.serverGroup.template.spec.sets){
        Sync-DuneMapRuleCopies $Ip $bg
        $store=Get-DuneSavedMapSettings -Ip $Ip -Bg $bg
    }
    if(-not $store.exists){
        $spec=$bg.Bg.spec.serverGroup.template.spec
        if([string]$spec.global.userIniConfig.files.'ServerCustomSettings.ini' -notmatch 'BaseBackupToolTimeRestriction' -and
           !@($spec.sets | Where-Object { $_.userIniConfig.files.'Game.ini' -match ';DST-Backup' }).Count){return @{skipped=$true}}
    }
    # The VM helper compares saved and active files before enforcing the stopped
    # guard for a real write. An unchanged record must not abort an already-live BG.
    Set-DuneSavedMapSettingsEnabled -Ip $Ip -Enabled $true
    Install-DuneMapSettingsApplyHook -Ip $Ip
    $reply=(Invoke-V6Ssh -Ip $Ip -Cmd 'sudo /bin/sh /usr/local/lib/dune-server/map-settings-apply.sh --stopped 2>&1' -TimeoutSec 60)-join "`n"
    if($reply -notmatch '(?m)^DST_MAP_SETTINGS_(APPLIED|UNCHANGED)='){throw "Saved map settings were not applied; battlegroup start was held. $reply"}
    return @{ok=$true}
}

function Format-DuneMapSettingsLabel {
    param([string]$MapLabel, [int]$Partition, [string]$DisplayName)
    $label = "$MapLabel - partition $Partition"
    if ($DisplayName -and $DisplayName -ne $MapLabel) { return "$label ($DisplayName)" }
    return $label
}

function Get-DuneKubernetesMapSettingsTargets {
    param($Bg)
    $sets=@($bg.Bg.spec.serverGroup.template.spec.sets)
    # Partition IDs, rather than map names or live pods, identify individual instances.
    $targets=@(foreach($world in @($bg.Bg.spec.database.template.spec.deployment.spec.worldPartitions)){
        if([string]$world.map -cnotmatch '^(Survival|DeepDesert|PolarCap)_[1-9][0-9]*$'){continue}
        $display = $script:DuneMapSettingsLabels[$Matches[1]]
        foreach($partition in @($world.partitions)){
            if($partition.disable -eq $true -or $null -eq $partition.id -or [int]$partition.id -le 0){continue}
            $pidValue=[int]$partition.id
            $eligible=@(for($i=0;$i -lt $sets.Count;$i++){
                if([string]$sets[$i].map -ceq [string]$world.map -and $pidValue -in @($sets[$i].partitions)){$i}
            })
            if($eligible.Count -eq 0){$eligible=@(for($i=0;$i -lt $sets.Count;$i++){
                if([string]$sets[$i].map -ceq [string]$world.map -and @($sets[$i].partitions|Where-Object {$null -ne $_}).Count -eq 0){$i}
            })}
            if($eligible.Count -eq 0){continue}
            if($eligible.Count -ne 1){throw "Partition $pidValue has an ambiguous ServerSet assignment. Review the battlegroup configuration."}
            $setIndex=$eligible[0];$customName=$null
            foreach($pod in @($sets[$setIndex].podSpecs|Where-Object {$null -ne $_ -and [int]$_.index -eq $pidValue})){
                foreach($arg in @($pod.arguments)){if([string]$arg -match "Bgd\.ServerDisplayName\s+'([^']*)'"){$customName=$Matches[1];break}}
            }
            @{id="$($bg.Bg.metadata.uid):${setIndex}:$pidValue";label=Format-DuneMapSettingsLabel -MapLabel $display -Partition $pidValue -DisplayName $customName;setIndex=$setIndex;partition=$pidValue;map=[string]$world.map;displayName=$customName}
        }
    })
    if(@($targets.id|Select-Object -Unique).Count -ne $targets.Count){throw 'Duplicate configured partitions must be resolved before editing map settings.'}
    return $targets
}

function Get-DuneMapSettingsSnapshot {
    param([string]$Ip,[string]$Target,[ValidateSet('server')][string]$File='server')
    $bg=Get-V6Battlegroup -Ip $Ip
    Assert-DuneRetailKubernetesName -Value $bg.Ns -Label 'namespace';Assert-DuneRetailKubernetesName -Value $bg.Name -Label 'battlegroup'
    $sets=@($bg.Bg.spec.serverGroup.template.spec.sets)
    # Partition IDs, rather than map names or live pods, identify individual instances.
    $targets = @(Get-DuneKubernetesMapSettingsTargets -Bg $bg)
    if(-not $Target){return @{targets=$targets}}
    $selected=@($targets|Where-Object {$_.id -ceq $Target})
    if($selected.Count -ne 1){throw 'Choose one supported map instance from this battlegroup.'}
    $selected=$selected[0];$set=$sets[$selected.setIndex];$filename=$script:DuneMapSettingsFiles[$File]
    $pods=@(foreach($pod in @($set.podSpecs)){if($null -ne $pod){Copy-DuneMapSettingsValue $pod}})
    $podIndexes=@(for($i=0;$i -lt $pods.Count;$i++){if([int]$pods[$i].index -eq $selected.partition){$i}})
    if($podIndexes.Count -gt 1){throw 'Duplicate partition overrides must be resolved before editing.'}
    $pod=if($podIndexes.Count){$pods[$podIndexes[0]]}else{@{index=$selected.partition}}
    if($pod.map -and $pod.map -cne $selected.map){throw 'This partition overrides its map assignment. Review its configuration before editing.'}
    $global=Get-DuneRetailServerSettingsSnapshot -Ip $Ip
    if(-not $global.available){throw $global.reason}
    $mount='/home/dune/server/DuneSandbox/Saved/Config/LinuxServer'
    $ini=if($pod.userIniConfig){Copy-DuneMapSettingsValue $pod.userIniConfig}else{@{mountPath=$mount;files=@{}}}
    if($ini.mountPath -cne $mount){throw 'This instance uses an unsupported INI mount path.'}
    if(-not $ini.files){$ini.files=@{}}
    $overridden=$ini.files.Contains($filename)
    $raw=if($File -eq 'server'){[string]$global.raw}else{[string](Get-DuneGameConfig -Ip $Ip)[$File].raw}
    foreach($parent in @($bg.Bg.spec.serverGroup.template.spec.global.userIniConfig,$set.userIniConfig)){
        if($parent){$parent=Copy-DuneMapSettingsValue $parent
            if($parent.files -and $parent.files.Contains($filename)){
                if($parent.mountPath -cne $mount){throw 'An inherited INI uses an unsupported mount path.'}
                $raw=[string]$parent.files[$filename]
            }
        }
    }
    $inheritedRaw=$raw
    if($overridden){$raw=[string]$ini.files[$filename]}
    $appliedHash=Get-DuneGameConfigTextSha256 -Value $(if($overridden){'override:'+$raw}else{'inherit'})
    $store=Get-DuneSavedMapSettings -Ip $Ip -Bg $bg;$key="partition-$($selected.partition).json";$saved=$null;$pending=$false
    if($store.data.ContainsKey($key)){
        $saved=Copy-DuneMapSettingsValue ($store.data[$key]|ConvertFrom-Json)
        if($saved.schema -ne 1 -or $saved.worldUid -cne [string]$bg.Bg.metadata.uid -or $saved.map -cne $selected.map -or [int]$saved.partition -ne $selected.partition -or $saved.inherit -isnot [bool] -or $saved.baseAppliedHash -notmatch '^[a-f0-9]{64}$'){throw 'The saved map file is invalid or belongs to another partition. Restore its recovery copy before applying.'}
        $desiredHash=Get-DuneGameConfigTextSha256 -Value $(if($saved.inherit){'inherit'}else{'override:'+[string]$saved.raw})
        $pending=$desiredHash -cne $appliedHash
        $overridden=-not $saved.inherit;$raw=if($saved.inherit){$inheritedRaw}else{[string]$saved.raw}
    }
    $keys=@()
    if($overridden){
        $keys=if($saved -and $saved.ContainsKey('overrideKeys')){@($saved.overrideKeys)}else{@(Get-DuneRuleDifference $raw $inheritedRaw)}
        $keys=@($keys|Where-Object {$_})
    }
    $parentHash=Get-DuneGameConfigTextSha256 -Value $inheritedRaw
    $needsProjection=($overridden -and (!$saved -or $saved.parentHash -ne $parentHash))
    if($needsProjection){$raw=Merge-DuneRuleLines $inheritedRaw $raw $keys}
    $overridden=$keys.Count -gt 0
    $fields=@(Get-DuneMapSettingsFields -File $File -Raw $raw)
    Set-DuneMapRuleSources -Fields $fields -Keys $keys -GlobalRaw $inheritedRaw
    $revision=Get-DuneGameConfigTextSha256 -Value (@($parentHash,[string]$bg.Bg.metadata.uid,($bg.Bg.spec|ConvertTo-Json -Depth 100 -Compress),$Target,$File,$overridden,$raw,[string]$store.resourceVersion)|ConvertTo-Json -Compress)
    return @{targets=$targets;target=$Target;file=$File;raw=$raw;revision=$revision;overridden=$overridden;fields=$fields;overrideKeys=$keys;parentHash=$parentHash;inheritedRaw=$inheritedRaw;needsProjection=$needsProjection;savedHash=$desiredHash;
        canSave=[bool](Test-DuneConfigurationInjectionEnabled);saveDisabledReason='Configuration management is off. Enable it in Management & recovery before saving.';restartRequired=$pending;pendingRestart=$pending;store=$store;saved=$saved;appliedHash=$appliedHash;bg=$bg;index=$selected.setIndex;map=$selected.map;partition=$selected.partition;pods=$pods;pod=$pod;podIndex=$podIndexes;ini=$ini}
}
function Set-DuneMapRuleSources {
    param($Fields, $Keys, [AllowEmptyString()][string]$GlobalRaw)
    $globalValues = @{}
    foreach ($rule in (Get-DuneMapSettingsFields -File server -Raw $GlobalRaw)) {
        $globalValues[$rule.key] = [string]$rule.value
    }
    foreach ($field in $Fields) {
        $field.mapOverride = $field.key -in $Keys
        $field.globalValue = [string]$globalValues[$field.key]
    }
}
function Get-DuneMapSettingsPublic {
    param([hashtable]$Snapshot)
    $result=@{};foreach($key in 'targets','target','file','raw','revision','overridden','fields','canSave','saveDisabledReason','restartRequired','pendingRestart'){if($Snapshot.ContainsKey($key)){$result[$key]=$Snapshot[$key]}};return $result
}
function Save-DuneMapSettings {
    param([string]$Ip,[hashtable]$Request,[switch]$Project)
    if($Request.file -cne 'server' -or $Request.target -isnot [string] -or $Request.inherit -isnot [bool] -or
        $Request.updates -isnot [hashtable] -or $Request.revision -notmatch '^[a-f0-9]{64}$'){throw 'Review the map, settings group and current revision.'}
    if(-not (Test-DuneConfigurationInjectionEnabled)){throw 'Enable managed server settings before saving per-map overrides.'}
    $current=Get-DuneMapSettingsSnapshot -Ip $Ip -Target $Request.target -File $Request.file
    if($current.revision -cne $Request.revision){throw 'Map settings changed since loading. Refresh and review before saving.'}
    if(!$Project -and $Request.inherit -and !$current.needsProjection -and -not $current.overridden){return Get-DuneMapSettingsPublic $current}
    $keys=@()
    if($Project){$raw=$current.raw;$keys=$current.overrideKeys}
    elseif(-not $Request.inherit){
        foreach($id in $Request.updates.Keys){if(@($current.fields|Where-Object {$_.id -ceq $id -and $_.editable}).Count -ne 1){throw 'This setting requires its existing global or specialized editor.'}}
        $raw=ConvertTo-DuneRetailServerSettingsUpdatedRaw -Raw $current.raw -Updates $Request.updates
        if($raw -ceq $current.raw){return Get-DuneMapSettingsPublic $current}
        $keys=@(Get-DuneRuleDifference $raw $current.raw $current.overrideKeys)
        if(!$keys.Count){$Request.inherit=$true}
        elseif($Request.updates.Values -contains ''){$raw=Merge-DuneRuleLines $current.inheritedRaw $raw $keys}
    }
    $entry=@{schema=1;overrideKeys=@($keys);parentHash=$current.parentHash;worldUid=[string]$current.bg.Bg.metadata.uid;map=$current.map;partition=$current.partition;inherit=$Request.inherit;raw=if($Request.inherit){''}else{$raw};baseAppliedHash=$current.appliedHash}
    $dir=Join-Path (Get-DuneGameConfigClientBackupRoot) 'Map Settings';[void][IO.Directory]::CreateDirectory($dir)
    $backup=Join-Path $dir (([guid]::NewGuid().ToString('N'))+'.json')
    $before=@{namespace=$current.bg.Ns;battlegroup=$current.bg.Name;target=$Request.target;userIniConfig=$current.ini;previousSaved=$current.saved;requestedSaved=$entry;at=[datetime]::UtcNow.ToString('o')}|ConvertTo-Json -Depth 100
    [IO.File]::WriteAllText($backup,$before,[Text.UTF8Encoding]::new($false));if([IO.File]::ReadAllText($backup) -cne $before){throw 'Recovery copy verification failed.'}
    Install-DuneMapSettingsApplyHook -Ip $Ip
    $key="partition-$($current.partition).json";$value=ConvertTo-Json -InputObject $entry -Depth 100 -Compress
    if($current.store.exists){
        $body=@(@{op='test';path='/metadata/resourceVersion';value=$current.store.resourceVersion};@{op='add';path="/data/$key";value=$value};@{op='add';path='/data/enabled';value='true'})
        $cmd="base64 -d | sudo kubectl patch configmap '$($current.store.name)' -n '$($current.bg.Ns)' --type=json --patch-file=/dev/stdin 2>&1"
    }else{
        $data=@{worldUid=[string]$current.bg.Bg.metadata.uid;enabled='true'};$data[$key]=$value
        $body=@{apiVersion='v1';kind='ConfigMap';metadata=@{name=$current.store.name;namespace=$current.bg.Ns};data=$data}
        $cmd='base64 -d | sudo kubectl create -f /dev/stdin 2>&1'
    }
    $payload=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $body -Depth 100 -Compress)))
    $reply=(Invoke-V6Ssh -Ip $Ip -Cmd $cmd -StdinData $payload -TimeoutSec 30)-join "`n"
    if($reply -notmatch '\b(created|patched)\b'){throw 'Saving the map file was not confirmed. Refresh before retrying. Active map settings were not changed.'}
    $fresh=Get-DuneMapSettingsSnapshot -Ip $Ip -Target $Request.target -File $Request.file
    if(($Request.inherit -and $fresh.overridden) -or (-not $Request.inherit -and $fresh.raw -cne $raw)){throw 'The saved map file readback differs. Recovery copy retained; refresh before applying.'}
    return Get-DuneMapSettingsPublic $fresh
}

function Read-DuneMapClocks {
    param([AllowEmptyString()][string]$Raw)
    $values = [ordered]@{global=-1; Survival=$null; DeepDesert=$null}
    $fields = Get-DuneIniEffective -Raw ($Raw.TrimStart([char]0xfeff))
    $prefix = "$script:DuneGcSecTimeOfDay||"
    if ($fields["$($prefix)m_bTimeOfDayEnabled"] -in @('False','0')) {
        $hour = 12.0
        if ($fields.ContainsKey("$($prefix)m_StartTime")) {
            $hour = [double]::Parse($fields["$($prefix)m_StartTime"],[Globalization.CultureInfo]::InvariantCulture)
        }
        if ($hour -lt 0 -or $hour -ge 24 -or [double]::IsNaN($hour)) { throw 'Invalid clock hour in UserGame.ini.' }
        $values.global = [Math]::Min(1439,[int][Math]::Round($hour * 60))
    }
    foreach ($line in ($Raw.TrimStart([char]0xfeff) -split '\r?\n')) {
        if ($line -cnotmatch '^;DST-Clock ' -or $line -cmatch '^;DST-Clock PolarCap ') { continue }
        if ($line -cnotmatch '^;DST-Clock (Survival|DeepDesert) (-1|[0-9]{1,4})$' -or
            [int]$Matches[2] -gt 1439 -or $null -ne $values[$Matches[1]]) { throw 'Invalid or duplicate DST clock entry.' }
        $values[$Matches[1]] = [int]$Matches[2]
    }
    return $values
}

function ConvertTo-DuneClockIni {
    param([string]$Raw, $Clocks)
    $natural = $Clocks.global -eq -1
    $hour = ($Clocks.global / 60.0).ToString('0.0#######',[Globalization.CultureInfo]::InvariantCulture)
    $updates = @(
        @{file='game'; section=$script:DuneGcSecTimeOfDay; key='m_StartTime'; value=$hour; remove=$natural},
        @{file='game'; section=$script:DuneGcSecTimeOfDay; key='m_bTimeOfDayEnabled'; value='False'; remove=$natural}
    )
    $clean = $Raw.TrimStart([char]0xfeff) -creplace '(?m)^;DST-Clock (Survival|DeepDesert|PolarCap) [^\r\n]*\r?\n?',''
    $text = $clean
    if ((Read-DuneMapClocks $clean).global -ne $Clocks.global) {
        $text = ConvertTo-DuneIniManaged -Raw $clean -Updates $updates -QuotedKeys (Get-DuneGameConfigQuotedKeys)
    }
    foreach ($key in @('Survival','DeepDesert')) {
        if ($null -ne $Clocks[$key]) { $text = ";DST-Clock $key $($Clocks[$key])`n$text" }
    }
    if ($Raw.StartsWith([string][char]0xfeff,[StringComparison]::Ordinal)) { $text = [string][char]0xfeff + $text }
    return $text
}

function Save-DuneMapSettingsStoreValue {
    param([string]$Ip, $Bg, $Store, [string]$Key, [string]$Value)

    Install-DuneMapSettingsApplyHook -Ip $Ip
    if ($Store.exists) {
        $body = @(
            @{op='test';path='/metadata/resourceVersion';value=$Store.resourceVersion}
            @{op='add';path="/data/$Key";value=$Value}
        )
        $cmd = "base64 -d | sudo kubectl patch configmap '$($Store.name)' -n '$($Bg.Ns)' --type=json --patch-file=/dev/stdin 2>&1"
    } else {
        $data = @{worldUid=[string]$Bg.Bg.metadata.uid;enabled='true'}
        $data[$Key] = $Value
        $body = @{apiVersion='v1';kind='ConfigMap';metadata=@{name=$Store.name;namespace=$Bg.Ns};data=$data}
        $cmd = 'base64 -d | sudo kubectl create -f /dev/stdin 2>&1'
    }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $body -Depth 10 -Compress)))
    $reply = (Invoke-V6Ssh -Ip $Ip -Cmd $cmd -StdinData $encoded -TimeoutSec 30) -join "`n"
    if ($reply -notmatch '\b(created|patched)\b') { throw 'Could not save map settings. Refresh and retry.' }
}

function Invoke-DuneMapSecurityZones {
    param([string]$World, [string]$Ip, [string]$Target, [hashtable]$Change)
    $storeKey = 'security-zones.json'
    $overrides = @{}
    if ($World) {
        $targets = @(Get-DuneNextGenMapSettingsTargets -World $World)
    } else {
        $bg = Get-V6Battlegroup -Ip $Ip
        Assert-DuneRetailKubernetesName -Value $bg.Ns -Label 'namespace'
        Assert-DuneRetailKubernetesName -Value $bg.Name -Label 'battlegroup'
        $targets = @(Get-DuneKubernetesMapSettingsTargets -Bg $bg)
    }
    $selected = @($targets | Where-Object id -CEQ $Target)
    if ($selected.Count -ne 1) { throw 'Choose a buildable map in the selected battlegroup.' }
    $selected = $selected[0]
    $partition = [string]$selected.partition
    $mode = 'inherit'
    if ($World) {
        $snapshot = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action ini-read
        $raw = [string]$snapshot.files.game
        $pattern = '(?m)^;DST-SecurityZones ' + [regex]::Escape($partition) + ' ' + [regex]::Escape($selected.map) + ' (True|False)\r?$'
        $matchesInFile = [regex]::Matches($raw, $pattern)
        if ($matchesInFile.Count -gt 1) { throw 'This map has duplicate Security Zones overrides in UserGame.ini.' }
        if ($matchesInFile.Count) { $mode = if ($matchesInFile[0].Groups[1].Value -ceq 'True') { 'on' } else { 'off' } }
        $revision = $snapshot.revision
    } else {
        $store = Get-DuneSavedMapSettings -Ip $Ip -Bg $bg
        if ($store.data.ContainsKey($storeKey)) {
            $overrides = Copy-DuneMapSettingsValue (ConvertFrom-Json -InputObject $store.data[$storeKey])
            if ($overrides -isnot [System.Collections.IDictionary]) { throw 'Saved Security Zones settings are invalid.' }
        }
        $saved = $overrides[$partition]
        if ($saved -and $saved.map -ceq $selected.map) { $mode = [string]$saved.mode }
        $revision = Get-DuneGameConfigTextSha256 -Value "$Target|$($store.resourceVersion)"
    }
    $canSave = [bool](Test-DuneConfigurationInjectionEnabled)
    if ($Change) {
        if (-not $canSave) { throw 'Enable Configuration management before saving per-map Security Zones.' }
        if ($Change.revision -cne $revision) { throw 'Map settings changed. Refresh before saving.' }
        if ($Change.mode -cnotin @('inherit','on','off')) { throw 'Choose Inherit Global, On, or Off.' }
        if ($mode -cne $Change.mode) {
            if ($World) {
                $newline = if ($raw.Contains("`r`n")) { "`r`n" } else { "`n" }
                $clean = [regex]::Replace($raw, ($pattern.TrimEnd('$') + '(?:\n|$)'), '')
                if ($Change.mode -cne 'inherit') {
                    $value = if ($Change.mode -ceq 'on') { 'True' } else { 'False' }
                    if ($clean -and -not $clean.EndsWith("`n")) { $clean += $newline }
                    $clean += ";DST-SecurityZones $partition $($selected.map) $value$newline"
                }
                $result = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action ini-write -Payload @{revision=$snapshot.revision;files=@{game=$clean}}
                if ([string]$result.files.game -cne $clean) { throw 'Security Zones save could not be verified.' }
            } else {
                if ($Change.mode -ceq 'inherit') { $null = $overrides.Remove($partition) }
                else { $overrides[$partition] = @{map=$selected.map;mode=$Change.mode} }
                Save-DuneMapSettingsStoreValue -Ip $Ip -Bg $bg -Store $store -Key $storeKey -Value (ConvertTo-Json -InputObject $overrides -Depth 5 -Compress)
            }
            $fresh = Invoke-DuneMapSecurityZones -World $World -Ip $Ip -Target $Target
            if ($fresh.mode -cne $Change.mode) { throw 'Security Zones readback differs. Refresh before retrying.' }
            return $fresh
        }
    }
    return @{mode=$mode;revision=$revision;canSave=$canSave}
}

function Invoke-DuneMapClocks {
    param([string]$World,[string]$Ip,$Change)
    $status = @{Survival='stopped';DeepDesert='stopped'}
    if ($World) {
        $snapshot = Invoke-DuneNextGenRequest -ExpectedWorld $World -Action ini-read
        $raw = [string]$snapshot.files.game
        $values = Read-DuneMapClocks $raw
        $identity = $World
    } else {
        $bg = Get-V6Battlegroup -Ip $Ip
        $store = Get-DuneSavedMapSettings -Ip $Ip -Bg $bg
        $identity = [string]$bg.Bg.metadata.uid
        $paths = Resolve-DuneTwilightLiveGameConfigTarget -Ip $Ip
        $values = Read-DuneMapClocks (Read-DuneTwilightLiveGameConfig -Ip $Ip -Path $paths.game)
        if ($store.data['clocks.json']) {
            $saved = ConvertFrom-Json -InputObject $store.data['clocks.json']
            foreach ($key in @('Survival','DeepDesert')) { $values[$key] = $saved.$key }
        }
    }
    $revision = Get-DuneGameConfigTextSha256 -Value ($identity + ($values | ConvertTo-Json -Compress))
    if ($Change) {
        if ($Change.revision -cne $revision) { throw 'Clock settings changed. Refresh before saving.' }
        $next = [ordered]@{}
        foreach ($key in @('global','Survival','DeepDesert')) {
            if (!$Change.clocks.ContainsKey($key)) { throw "Missing clock for $key." }
            $minute = $Change.clocks[$key]
            if ($null -eq $minute -and $key -ne 'global') { $next[$key]=$null; continue }
            if (($minute -isnot [int] -and $minute -isnot [long]) -or $minute -lt -1 -or $minute -gt 1439) { throw "Invalid clock for $key." }
            $next[$key] = [int]$minute
        }
        $json = $next | ConvertTo-Json -Compress
        if ($World) {
            $text = ConvertTo-DuneClockIni $raw $next
            if (((Read-DuneMapClocks $text)|ConvertTo-Json -Compress) -cne $json) { throw 'Unable to verify the new clock settings.' }
            $result = Invoke-DuneNextGenRequest -Action ini-write -ExpectedWorld $World -Payload @{revision=$snapshot.revision;files=@{game=$text}}
            if ($result.files.game -cne $text) { throw 'Clock save could not be verified.' }
        } else {
            $overrides = [ordered]@{Survival=$next.Survival;DeepDesert=$next.DeepDesert} | ConvertTo-Json -Compress
            Save-DuneMapSettingsStoreValue -Ip $Ip -Bg $bg -Store $store -Key 'clocks.json' -Value $overrides
            if ($values.global -ne $next.global) {
                if ($next.global -eq -1) {
                    $null = Invoke-DuneTwilightLockRestore -Ip $Ip
                } else {
                    $hour = ($next.global / 60.0).ToString('0.0#######',[Globalization.CultureInfo]::InvariantCulture)
                    $null = Invoke-DuneTwilightLockStage -Ip $Ip -Candidate $hour -CustomTime
                }
            }
        }
        $fresh = Invoke-DuneMapClocks -World $World -Ip $Ip
        if (($fresh.clocks | ConvertTo-Json -Compress) -cne $json) { throw 'Clock readback differs. Refresh before retrying.' }
        return $fresh
    }
    if ($World) {
        $maps = (Get-DuneNextGenPreviewStatus -ExpectedWorld $World).maps
        foreach ($map in $maps) {
            $key = ([string]$map.map -split '_')[0]
            if (!$status.ContainsKey($key) -or $map.state -ne 'running' -or $status[$key] -eq 'pending') { continue }
            try {
                $active = Invoke-DuneNextGenRequest -Action map-ini-read -ExpectedWorld $World -Partition $map.partition
                if ($null -eq $active.clockIni) { $status[$key]='unknown'; continue }
                $expected = if ($null -eq $values[$key]) { $values.global } else { $values[$key] }
                if ((Read-DuneMapClocks $active.clockIni).global -ne $expected) { $status[$key]='pending' }
                elseif ($status[$key] -ne 'unknown') { $status[$key]='loaded' }
            } catch { $status[$key]='unknown' }
        }
    } else {
        foreach ($set in $bg.Bg.spec.serverGroup.template.spec.sets) {
            $key = ([string]$set.map -split '_')[0]
            if (!$status.ContainsKey($key) -or $status[$key] -eq 'pending') { continue }
            $expected = if ($null -eq $values[$key]) { $values.global } else { $values[$key] }
            $ini = [string]$set.userIniConfig.files.'Game.ini'
            $running = @($bg.Bg.status.servers | Where-Object {
                $_.partitionMap -eq $set.map -and $_.phase -in @('Running','Starting','Pending')
            })
            if ($bg.Bg.spec.stop -or !$running.Count) { continue }
            if (($null -ne $values[$key] -and !$ini.Contains(";DST-MapMinute $expected`n")) -or
                ($null -eq $values[$key] -and $ini.Contains(';DST-MapMinute '))) { $status[$key]='pending' }
            elseif (@($running | Where-Object { $_.phase -ne 'Running' -or [string]$_.ready -ne 'True' }).Count) { $status[$key]='unknown' }
            elseif ($status[$key] -ne 'unknown') { $status[$key]='loaded' }
        }
    }
    return @{clocks=$values;revision=$revision;status=$status}
}
