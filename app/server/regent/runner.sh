#!/bin/bash
# Regent 0.8.0. DST embeds the matching turn query at packaging time.
set -euo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
bin=/usr/local/sbin/regent-bot
armed=/etc/regent-live
receipt=/etc/regent.release
release=800
fail(){ echo "REGENT: $*" >&2; exit 1; }
digest(){ sha256sum "$1" | cut -d ' ' -f1; }
discover(){
  port=$1
  [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && ((port<=65535)) || fail 'Invalid database port.'
  local pods candidates
  pods=$(timeout 8 k3s kubectl get pods -A --no-headers </dev/null) || fail 'Cannot read Kubernetes pods.'
  candidates=$(awk '$2 ~ /-db-dbdepl-sts-[0-9]+$/ {print $1,$2,$3,$4}' <<< "$pods")
  [[ -n "$candidates" && "$candidates" != *$'\n'* ]] || fail 'Expected exactly one database pod. Check the selected VM.'
  read -r ns pod ready state <<< "$candidates"
  bg=${pod%-db-dbdepl-sts-*}
  [[ "$bg" =~ ^[a-z0-9][a-z0-9-]*$ && "$ns" == "funcom-seabass-$bg" &&
     "$state" == Running && "$ready" =~ ^[1-9][0-9]*/[1-9][0-9]*$ && "${ready%/*}" == "${ready#*/}" ]] ||
    fail 'Database pod is not ready or has an unsupported layout.'
}
db(){
  timeout 28 k3s kubectl exec -i -n "$ns" "$pod" -- psql -X -qAt -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$port" -U dune -d dune "$@"
}
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $EUID == 0 && $# == 3 && $1 == tick ]] || exit 1
  [[ -f "$armed" ]] || exit 0
  [[ ! -e /run/regent-dst.lock && ! -L "$armed" && -f "$receipt" ]] || exit 0
  [[ $(cat "$receipt") == "$release $2 $3 $(digest "$bin")" ]] || fail 'Unverified release.'
  discover "$3"
  [[ "$bg" == "$2" ]] || fail 'Battlegroup changed.'
  db <<'TURN_SQL'
@@TICK@@
TURN_SQL
fi
