#!/bin/sh
# Drop a director scale request only when every requested partition is still unscheduled.
set -eu

ns=$1
bg=$2
map=$3
suffix=$4
kube() { sudo -n kubectl -n "$ns" --request-timeout=8s "$@"; }
skip() { echo DST_WARM_CANCEL_SKIPPED; exit 0; }

scale_name="$bg-$suffix"
set_name="$bg-sg-$suffix"

scale=$(kube get serversetscales "$scale_name" --ignore-not-found -o json)
[ -n "$scale" ] || skip
desired=$(printf '%s' "$scale" | jq -c '.spec.partitions // [] | sort')
[ "$desired" != '[]' ] || skip
version=$(printf '%s' "$scale" | jq -er '.metadata.resourceVersion')
replicas=$(printf '%s' "$scale" | jq -er '.spec.replicas | numbers')
[ "$replicas" -gt 0 ] || skip

set=$(kube get serversets "$set_name" --ignore-not-found -o json)
[ -n "$set" ] || skip
uid=$(printf '%s' "$set" | jq -er --arg bg "$bg" --arg map "$map" \
  'select(.metadata.labels.battlegroup == $bg and .spec.map == $map) | .metadata.uid') || skip

pods=$(kube get pods -l "role=igw-server,battlegroup=$bg" -o json)
if ! printf '%s' "$pods" | jq -e --arg uid "$uid" --arg name "$set_name" \
  --argjson desired "$desired" --argjson replicas "$replicas" '
    [.items[] | select(any(.metadata.ownerReferences[]?;
      .controller == true and .kind == "ServerSet" and .uid == $uid))] as $pods |
    ($pods | length) == $replicas and
    ($pods | map(.metadata.name | select(startswith($name + "-pod-")) |
      ltrimstr($name + "-pod-") | tonumber) | sort) == $desired and
    all($pods[];
      .metadata.deletionTimestamp == null and .status.phase == "Pending" and
      (.spec.nodeName // "") == "" and
      any(.status.conditions[]?;
        .type == "PodScheduled" and .status == "False" and .reason == "Unschedulable"))
  ' >/dev/null; then
  skip
fi

# Reconfirm the floor and ownership after the runtime snapshot. The scale version
# test rejects a director update that arrived after we inspected its request.
current=$(kube get battlegroup "$bg" -o json)
printf '%s' "$current" | jq -e --arg map "$map" '
  [.spec.serverGroup.template.spec.sets[]? | select(.map == $map)] |
  length == 1 and .[0].dedicatedScaling == true and .[0].replicas == 0
' >/dev/null || skip
printf '%s' "$current" | jq -er '.spec.utilities.director.spec.configFiles.files["director.ini"]' |
  awk -v map="$map" '
    /^[[:space:]]*\[/ {
      section=$0
      sub(/^[[:space:]]*\[[[:space:]]*/, "", section)
      sub(/[[:space:]]*\].*$/, "", section)
    }
    section == map && /^[[:space:]]*MinServers[[:space:]]*=/ {
      value=$0
      sub(/^[^=]*=[[:space:]]*/, "", value)
      sub(/[;#].*$/, "", value)
      gsub(/[[:space:]]/, "", value)
    }
    END { exit (value == "0" && length(value) == 1 ? 0 : 1) }
  ' || skip

patch=$(jq -nc --arg version "$version" '[
  {op:"test", path:"/metadata/resourceVersion", value:$version},
  {op:"replace", path:"/spec/replicas", value:0},
  {op:"replace", path:"/spec/partitions", value:[]}
]')
result=$(kube patch serversetscales "$scale_name" --type=json -p "$patch" -o json)
printf '%s' "$result" | jq -e '.spec.replicas == 0 and .spec.partitions == []' >/dev/null
echo DST_WARM_CANCELLED
