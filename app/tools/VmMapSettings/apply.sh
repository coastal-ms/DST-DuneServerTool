#!/bin/sh
# Invoked only by an already requested start/restart/update. Never by Save.
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
case "${1:-}" in --stopped|--maintenance) MODE=$1;; *) echo 'An explicit start or maintenance context is required.' >&2; exit 2;; esac
command -v jq >/dev/null || { echo 'jq is required to apply saved map files.' >&2; exit 1; }
umask 077
WORK=$(mktemp -d /tmp/dst-map-apply.XXXXXX)
trap 'rm -rf "$WORK"' EXIT HUP INT TERM
kubectl get battlegroups -A -o json > "$WORK/worlds.json"
jq -e '.items[0]' "$WORK/worlds.json" > "$WORK/original.json"
UID_VALUE=$(jq -r '.metadata.uid' "$WORK/original.json")
NS=$(jq -r '.metadata.namespace' "$WORK/original.json")
NAME=$(jq -r '.metadata.name' "$WORK/original.json")
STORE=dst-saved-map-settings-$(printf '%s' "$UID_VALUE" | sha256sum | cut -c1-20)
kubectl get configmap "$STORE" -n "$NS" --ignore-not-found -o json > "$WORK/store.json"
if [ ! -s "$WORK/store.json" ]; then
    if [ "$MODE" != --stopped ]; then echo DST_MAP_SETTINGS_UNCHANGED=0; exit 0; fi
    jq -n --arg uid "$UID_VALUE" '{data:{worldUid:$uid},metadata:{resourceVersion:""}}' > "$WORK/store.json"
fi
jq -e --arg uid "$UID_VALUE" '.data.worldUid == $uid' "$WORK/store.json" >/dev/null || { echo 'Saved map files belong to another world.' >&2; exit 1; }
if [ "$(jq -r '.data.enabled // "true"' "$WORK/store.json")" != true ]; then echo DST_MAP_SETTINGS_UNCHANGED=0; exit 0; fi
jq -c '.data | to_entries[] | select(.key | test("^partition-[1-9][0-9]*\\.json$")) | . as $kv | (.value | fromjson) + {_storeKey:$kv.key}' "$WORK/store.json" > "$WORK/entries"
cp "$WORK/original.json" "$WORK/bg.json"
COUNT=0
while IFS= read -r ENTRY; do
    printf '%s' "$ENTRY" > "$WORK/entry.json"
    jq -e --arg uid "$UID_VALUE" '.schema == 1 and .worldUid == $uid and (.inherit|type)=="boolean" and (.raw|type)=="string" and (.partition|type)=="number" and .partition > 0 and (.partition|floor)==.partition and ._storeKey == ("partition-"+(.partition|tostring)+".json") and (.map|test("^(Survival|DeepDesert|PolarCap)_[1-9][0-9]*$")) and (.baseAppliedHash|test("^[a-f0-9]{64}$"))' "$WORK/entry.json" >/dev/null || { echo 'A saved map file is invalid.' >&2; exit 1; }
    PID_VALUE=$(jq -r '.partition' "$WORK/entry.json")
    EXISTS=$(jq --slurpfile e "$WORK/entry.json" '[.spec.database.template.spec.deployment.spec.worldPartitions[]? | select(.map == $e[0].map) | .partitions[]? | select(.id == $e[0].partition and .disable != true)] | length' "$WORK/bg.json")
    if [ "$EXISTS" = 0 ]; then echo "[dst] Ignoring saved settings for removed partition $PID_VALUE." >&2; continue; fi
    jq --slurpfile e "$WORK/entry.json" '.spec.serverGroup.template.spec.sets as $s | [range(0; $s|length) as $i | select($s[$i].map == $e[0].map and (($s[$i].partitions // [] | index($e[0].partition)) != null)) | $i] as $assigned | if ($assigned|length)>0 then $assigned else [range(0;$s|length) as $i | select($s[$i].map == $e[0].map and ($s[$i].partitions // [] | length)==0) | $i] end' "$WORK/bg.json" > "$WORK/sets.json"
    [ "$(jq 'length' "$WORK/sets.json")" = 1 ] || { echo "Ambiguous ServerSet for saved partition $PID_VALUE." >&2; exit 1; }
    INDEX=$(jq '.[0]' "$WORK/sets.json")
    jq --argjson i "$INDEX" --slurpfile e "$WORK/entry.json" '[.spec.serverGroup.template.spec.sets[$i].podSpecs[]? | select(.index == $e[0].partition)]' "$WORK/bg.json" > "$WORK/pods.json"
    [ "$(jq 'length' "$WORK/pods.json")" -le 1 ] || { echo 'Duplicate partition overrides.' >&2; exit 1; }
    jq --argjson id "$PID_VALUE" '.[0] // {index:$id}' "$WORK/pods.json" > "$WORK/pod.json"
    jq -e --slurpfile e "$WORK/entry.json" '(.map == null or .map == $e[0].map) and (.userIniConfig.mountPath == null or .userIniConfig.mountPath == "/home/dune/server/DuneSandbox/Saved/Config/LinuxServer")' "$WORK/pod.json" >/dev/null || { echo 'Map assignment or INI mount changed.' >&2; exit 1; }
    HAS_FILE=$(jq '.userIniConfig.files // {} | has("ServerCustomSettings.ini")' "$WORK/pod.json")
    if [ "$HAS_FILE" = true ]; then ACTUAL=$({ printf 'override:'; jq -j '.userIniConfig.files["ServerCustomSettings.ini"]' "$WORK/pod.json"; } | sha256sum | cut -d' ' -f1); else ACTUAL=$(printf inherit | sha256sum | cut -d' ' -f1); fi
    if [ "$(jq '.inherit' "$WORK/entry.json")" = true ]; then DESIRED=$(printf inherit | sha256sum | cut -d' ' -f1); else DESIRED=$({ printf 'override:'; jq -j '.raw' "$WORK/entry.json"; } | sha256sum | cut -d' ' -f1); fi
    if [ "$ACTUAL" = "$DESIRED" ]; then continue; fi
    [ "$ACTUAL" = "$(jq -r '.baseAppliedHash' "$WORK/entry.json")" ] || { echo "Partition $PID_VALUE was edited after its map file was saved. Refresh and review it before restarting." >&2; exit 1; }
    jq --slurpfile e "$WORK/entry.json" '.userIniConfig //= {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} | .userIniConfig.files //= {} | if $e[0].inherit then del(.userIniConfig.files["ServerCustomSettings.ini"]) else .userIniConfig.files["ServerCustomSettings.ini"] = $e[0].raw end' "$WORK/pod.json" > "$WORK/newpod.json"
    jq --argjson i "$INDEX" --argjson id "$PID_VALUE" --slurpfile pod "$WORK/newpod.json" '.spec.serverGroup.template.spec.sets[$i].podSpecs = ((.spec.serverGroup.template.spec.sets[$i].podSpecs // []) | if any(.[]; .index == $id) then map(if .index == $id then $pod[0] else . end) else . + [$pod[0]] end)' "$WORK/bg.json" > "$WORK/next.json"
    mv "$WORK/next.json" "$WORK/bg.json"
    COUNT=$((COUNT+1))
done < "$WORK/entries"
if jq -e '.data["security-zones.json"] != null' "$WORK/store.json" >/dev/null; then
    jq --slurpfile store "$WORK/store.json" '
      ($store[0].data["security-zones.json"] | fromjson) as $saved |
      def buildable: test("^(Survival|DeepDesert|PolarCap)_[1-9][0-9]*$");
      if ($saved|type != "object") or
         any($saved|to_entries[]; (.key|test("^[1-9][0-9]*$")|not) or
             (.value.map|buildable|not) or (.value.mode != "on" and .value.mode != "off"))
        then error("Invalid saved Security Zones settings") else . end |
      def project($value):
        (.userIniConfig.files["Game.ini"] // "") as $old |
        ($old | sub("\n;DST-SecurityZones-Start\n\\[/Script/DuneSandbox\\.SecurityZonesSubsystem\\]\nm_bAreSecurityZonesEnabled=(True|False)\n;DST-SecurityZones-End\n";"")) as $base |
        if ($base | contains(";DST-SecurityZones-Start")) then error("Security Zones block was edited") else . end |
        (if $value == null then $base
         else
           # Keep the managed clock block last for its existing editor.
           ($base | index("\n;DST-MapMinute ")) as $clock |
           ($clock // ($base|length)) as $offset |
           $base[:$offset] + "\n;DST-SecurityZones-Start\n[/Script/DuneSandbox.SecurityZonesSubsystem]\nm_bAreSecurityZonesEnabled=\(if $value=="on" then "True" else "False" end)\n;DST-SecurityZones-End\n" + $base[$offset:]
         end) as $new |
        if $old == $new then .
        elif $new == "" then del(.userIniConfig.files["Game.ini"]) |
          if .userIniConfig == {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} then del(.userIniConfig) else . end
        else
          .userIniConfig //= {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} |
          if .userIniConfig.mountPath != "/home/dune/server/DuneSandbox/Saved/Config/LinuxServer"
            then error("Map uses a different INI mount") else . end |
          .userIniConfig.files["Game.ini"] = $new
        end;
      .spec.database.template.spec.deployment.spec.worldPartitions as $worlds |
      .spec.serverGroup.template.spec.sets as $sets |
      reduce ($worlds[] | select(.map|buildable) | .map as $map |
          .partitions[] | select(.disable != true) | {map:$map,id:.id} |
          . as $part | $saved[($part.id|tostring)] as $entry |
          select($entry.map == $part.map) | . + {mode:$entry.mode}) as $part ({};
        [range(0; $sets|length) as $i |
          select($sets[$i].map == $part.map and (($sets[$i].partitions // [] | index($part.id)) != null)) | $i] as $fixed |
        (if ($fixed|length)>0 then $fixed else
          [range(0; $sets|length) as $i |
          select($sets[$i].map == $part.map and ($sets[$i].partitions // [] | length)==0) | $i]
        end) as $matches |
        if ($matches|length) != 1 then error("Ambiguous Security Zones partition \($part.id)")
        else .[($matches[0]|tostring)][($part.id|tostring)] = $part.mode end
      ) as $assigned |
      .spec.serverGroup.template.spec.sets |= (
        to_entries | map(
          .key as $index | .value |
          ($assigned[($index|tostring)] // {}) as $by_id |
          (.podSpecs // []) as $pods |
          if ((.map|buildable) and (($pods|length)>0 or ($by_id|length)>0)) then
            .map as $map |
            .podSpecs = (
              ($pods | map(
                . as $pod | $by_id[(.index|tostring)] as $mode |
                if $mode != null and ($pod.map // $map) != $map then error("Security Zones pod map changed") else project($mode) end |
                select(((keys - ["index"])|length)>0 or $pod == .)
              )) +
              [$by_id|to_entries[]|(.key|tonumber) as $id |
                select(all($pods[]; .index != $id)) |
                .value as $mode | {index:$id} | project($mode)]
            ) |
            if (.podSpecs|length)==0 then del(.podSpecs) else . end
          else . end
        )
      )
    ' "$WORK/bg.json" > "$WORK/next.json"
    if ! jq -e --slurpfile new "$WORK/next.json" '. == $new[0]' "$WORK/bg.json" >/dev/null; then
        mv "$WORK/next.json" "$WORK/bg.json"
        COUNT=$((COUNT+1))
    fi
fi
if jq -e '.data["clocks.json"] != null' "$WORK/store.json" >/dev/null; then
    # Keep the rest of each Game.ini verbatim. Replace only the clock block we own.
    jq --slurpfile store "$WORK/store.json" '
      ($store[0].data["clocks.json"] | fromjson) as $c |
      def minute: type == "number" and floor == . and . >= -1 and . < 1440;
      def project($time):
        (.userIniConfig.files["Game.ini"] // "") as $old |
        ($old | sub("\\n;DST-MapMinute [0-9-]+\\n\\[/Script/DuneSandbox.TimeOfDaySettings\\]\\n(m_StartTime=[0-9.]+\\n)?m_bTimeOfDayEnabled=(True|False)\\n;DST-EndClock\\n$";"")) as $rest |
        if ($rest | contains(";DST-MapMinute ")) then error("Clock block was edited") else . end |
        if $time == null then
          if $old == $rest then .
          elif $rest != "" then .userIniConfig.files["Game.ini"] = $rest
          else del(.userIniConfig.files["Game.ini"]) |
            if .userIniConfig == {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} then del(.userIniConfig) else . end
          end
        else
          .userIniConfig //= {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} |
          if .userIniConfig.mountPath != "/home/dune/server/DuneSandbox/Saved/Config/LinuxServer"
            then error("Map uses a different INI mount") else . end |
          .userIniConfig.files["Game.ini"] = ($rest +
            "\n;DST-MapMinute \($time)\n[/Script/DuneSandbox.TimeOfDaySettings]\n" +
            (if $time == -1 then "m_bTimeOfDayEnabled=True\n" else "m_StartTime=\($time / 60)\nm_bTimeOfDayEnabled=False\n" end) +
            ";DST-EndClock\n")
        end;
      if ($c|has("Survival") and has("DeepDesert")) and ([$c.Survival,$c.DeepDesert]|all(. == null or minute)) then . else error("Invalid map clocks") end |
      .spec.serverGroup.template.spec.sets |= map(
        ((.map // "")|split("_")[0]) as $family |
        if ["Survival","DeepDesert","PolarCap"] | index($family) then
          (if $family == "PolarCap" then -1 else $c[$family] end) as $time |
          project($time) |
          if .podSpecs then .podSpecs |= map(if .userIniConfig then project($time) else . end) else . end
        else . end)
    ' "$WORK/bg.json" > "$WORK/next.json"
    if ! jq -e --slurpfile new "$WORK/next.json" '. == $new[0]' "$WORK/bg.json" >/dev/null; then
        mv "$WORK/next.json" "$WORK/bg.json"
        COUNT=$((COUNT+1))
    fi
fi
# Generate a private seconds value only where an operator has not supplied one.
# Keep the clock block last so its independent editor can still remove it.
jq '
  def seconds:
    split("\n") | reduce .[] as $line ({};
      ($line|ascii_downcase|sub("[;#].*$";"")|gsub("[ \t\r]";"")) as $v |
      if ($v|startswith("[")) then .inside=($v=="[/script/dunesandbox.userservercustomsettings]")
      elif .inside and ($v|startswith("difficultylevel=")) then .custom=($v=="difficultylevel=custom")
      elif .inside and ($v|startswith("basebackuptooltimerestriction=")) then .hours=($v|split("=")[1])
      else . end) |
    if .custom and ((.hours//"")|test("^([0-9]+([.][0-9]*)?|[.][0-9]+)$"))
      then (.hours|tonumber) | if .!=16 and .*3600<=2147483647 then (.*3600+0.5|floor) else null end
      else null end;
  def backup($parent;$fallback):
    (.userIniConfig.files // {}) as $f |
    ($f["Game.ini"] // "") as $old |
    ($old | sub("\\n;DST-Backup\\n\\[/Script/DuneSandbox.BuildingSettings\\]\\nm_BaseBackupToolTimeRestrictionInSeconds=[0-9]+\\n;DST-EndBackup\\n";"")) as $rest |
    if ($rest|contains(";DST-Backup")) then error("Backup duration block was edited") else . end |
    (($f["ServerCustomSettings.ini"] // $fallback // "") | seconds) as $s |
    ([$rest,$parent["Game.ini"],$parent["Engine.ini"],$f["Engine.ini"]] | join("\n")) as $explicit |
    (if $s==null or ($explicit|test("(^|\\n)[ \\t]*(m_BaseBackupToolTimeRestrictionInSeconds|dw\\.OverrideBaseBackupToolTimeRestrictionInSeconds)[ \\t]*=";"im"))
     then $rest else "\n;DST-Backup\n[/Script/DuneSandbox.BuildingSettings]\nm_BaseBackupToolTimeRestrictionInSeconds=\($s)\n;DST-EndBackup\n"+$rest end) as $new |
    if $new==$old then . elif $new=="" then del(.userIniConfig.files["Game.ini"])
    else .userIniConfig //= {mountPath:"/home/dune/server/DuneSandbox/Saved/Config/LinuxServer",files:{}} |
      if .userIniConfig.mountPath != "/home/dune/server/DuneSandbox/Saved/Config/LinuxServer" then error("Map uses a different INI mount") else . end |
      .userIniConfig.files["Game.ini"]=$new end;
  .spec.serverGroup.template.spec.global.userIniConfig.files as $g |
  .spec.serverGroup.template.spec.sets |= map(
    if (.map|test("^(Survival|DeepDesert|PolarCap)_")) then
      (.userIniConfig.files // {}) as $set |
      ($set | if .["Game.ini"] then .["Game.ini"] |= sub("\n;DST-Backup\n[^;]+;DST-EndBackup\n";"") else . end) as $manual |
      backup($g;$g["ServerCustomSettings.ini"]) |
      if .podSpecs then .podSpecs |= map(backup(($g // {}) + $manual;null)) else . end
    else . end)
' "$WORK/bg.json" > "$WORK/next.json"
if ! jq -e --slurpfile new "$WORK/next.json" '. == $new[0]' "$WORK/bg.json" >/dev/null; then
    mv "$WORK/next.json" "$WORK/bg.json"
    COUNT=$((COUNT+1))
fi
if [ "$COUNT" = 0 ]; then echo DST_MAP_SETTINGS_UNCHANGED=0; exit 0; fi
if [ "$MODE" = --stopped ]; then
    jq -e '.spec.stop == true' "$WORK/original.json" >/dev/null || { echo 'Battlegroup is not stopped.' >&2; exit 1; }
    kubectl get pods -n "$NS" -l role=igw-server -o json > "$WORK/game-pods.json"
    [ "$(jq '.items|length' "$WORK/game-pods.json")" = 0 ] || { echo 'Wait for all game pods to stop.' >&2; exit 1; }
fi
kubectl get configmap "$STORE" -n "$NS" --ignore-not-found -o json > "$WORK/store-now.json"
[ "$(jq -r '.metadata.resourceVersion' "$WORK/store-now.json")" = "$(jq -r '.metadata.resourceVersion' "$WORK/store.json")" ] || { echo 'Saved map files changed during restart preparation.' >&2; exit 1; }
jq -n --slurpfile old "$WORK/original.json" --slurpfile new "$WORK/bg.json" '[{op:"test",path:"/metadata/uid",value:$old[0].metadata.uid},{op:"test",path:"/spec",value:$old[0].spec},{op:"add",path:"/spec/serverGroup/template/spec/sets",value:$new[0].spec.serverGroup.template.spec.sets}]' > "$WORK/patch.json"
kubectl patch battlegroup "$NAME" -n "$NS" --type=json --patch-file="$WORK/patch.json" >/dev/null
echo "DST_MAP_SETTINGS_APPLIED=$COUNT"
