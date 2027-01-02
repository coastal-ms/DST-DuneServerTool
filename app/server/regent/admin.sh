# Invoked by the local DST backend. The request is a validated, positional argument.
set -euo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
[[ $EUID == 0 && $# == 2 ]] || exit 1
work=$(mktemp -d /run/regent.XXXXXXXX)
locked=0
staged=0
cleanup(){
  local rc=$?
  trap - EXIT
  if ((staged)); then
    set +e
    if [[ -f "$work/bin" ]]; then cp -p "$work/bin" "$bin"; else rm -f "$bin"; fi
    if [[ -f "$work/receipt" ]]; then cp -p "$work/receipt" "$receipt"; else rm -f "$receipt"; fi
    if [[ -f "$work/old" ]]; then cp -p "$work/old" "$old"; fi
    if [[ -f "$work/no-cron" ]]; then crontab -r; else crontab "$work/jobs"; fi
    echo 'REGENT: Setup failed. Check the installation and scheduler before resuming.' >&2
  fi
  if ((locked)); then rmdir /run/regent-dst.lock; fi
  rm -rf "$work"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
cat > "$work/runner" <<'RUNNER'
@@RUNNER@@
RUNNER
source "$work/runner"
old=/usr/local/sbin/edrilia-bot
legacyHash=1bcdc6b602f680aa79843eecba6cc4ea0bfd930170f266b954588b64a0b4eb27
oldJob="* * * * * $old tick >/dev/null 2>&1 # Edrilia-Landsraad-v0.4"
req=$2
if [[ "$req" != status ]]; then
  mkdir /run/regent-dst.lock || fail 'A management operation is in progress.'
  locked=1
fi
discover "$1"
target="$bg:$port"
job="* * * * * $bin tick $bg $port >/dev/null 2>&1 # DST-Regent"
for f in "$bin" "$receipt" "$armed" "$old" /etc/edrilia-bot-live; do
  [[ ! -L "$f" && ( ! -e "$f" || -f "$f" ) ]] || fail 'Unexpected bot file type.'
done
[[ ! -e /run/edrilia-night ]] || fail 'Existing temporary scoring job detected.'
if ! LC_ALL=C crontab -l > "$work/jobs" 2>"$work/err"; then
  grep -Eqi 'no crontab|no such file' "$work/err" || fail 'Cannot verify root crontab.'
  touch "$work/no-cron"
fi
# Reject unmanaged or duplicate entries. Never remove unrelated crontab lines.
awk -v job="$job" -v old="$oldJob" '
  $0==job || $0==old {if (++n>1) exit 1; next}
  /regent-bot|edrilia-bot|DST-Regent|Edrilia-Landsraad/ {exit 1}
  {print}
' "$work/jobs" > "$work/clean" || fail 'Unrecognized or duplicate scoring jobs.'
schema=$(db <<'SQL'
SELECT coalesce(string_agg(nspname,','),'none') FROM pg_namespace
 WHERE nspname IN ('regent_landsraad','edrilia_landsraad','regent_archive');
SQL
)
kind=missing
version=0
rev=0
host=0
live=0
scheduled=false
data=null
marker="$armed"
expected="$job"
case "$schema" in
  none|regent_archive)
    [[ ! -e "$old" && ! -e "$bin" && ! -e "$receipt" && ! -e "$armed" && ! -e /etc/edrilia-bot-live ]] &&
      cmp -s "$work/jobs" "$work/clean" || fail 'Incomplete or unrecognized installation.'
    if [[ "$schema" == regent_archive ]]; then
      kind=retained
      rev=$(db <<< "SELECT xmin::text FROM regent_archive.config WHERE singleton AND NOT live AND obj_description('regent_archive'::regnamespace,'pg_namespace')='Regent retained data v1';")
      [[ "$rev" =~ ^[0-9]+$ ]] || fail 'Unrecognized retained data.'
    fi;;
  edrilia_landsraad)
    [[ ! -e "$bin" && ! -e "$receipt" && ! -e "$armed" && -f "$old" && $(digest "$old") == "$legacyHash" &&
       "$port" == 15432 ]] && grep -Fxq "bg=$bg" "$old" && grep -Fxq "$oldJob" "$work/jobs" ||
       fail 'Only a verified Edrilia v0.7 installation can be migrated.'
    kind=legacy
    version=700
    marker=/etc/edrilia-bot-live
    expected="$oldJob";;
  regent_landsraad)
    [[ -f "$bin" && -f "$receipt" && ! -e "$old" && ! -e /etc/edrilia-bot-live ]] ||
      fail 'Incomplete Regent installation.'
    read -r version installedBg installedPort checksum < "$receipt"
    [[ "$version" =~ ^[1-9][0-9]{2,4}$ && "$version" -le "$release" && "$version" -ge 800 &&
       "$installedBg:$installedPort" == "$target" && "$checksum" == "$(digest "$bin")" ]] ||
      fail 'Unknown version, runner change or battlegroup mismatch.'
    if ((version == release)); then
      cmp -s "$bin" "$work/runner" || fail 'Unexpected Regent runner.'
      kind=current
    else kind=upgrade; fi
    if grep -Fxq "$oldJob" "$work/jobs"; then fail 'Conflicting legacy job.'; fi;;
  *) fail 'Multiple bot schemas found. No changes made.';;
esac
if [[ "$kind" != missing && "$kind" != retained ]]; then
  if [[ -f "$marker" ]]; then host=1; fi
  if rc-service crond status </dev/null >/dev/null 2>&1 && grep -Fxq "$expected" "$work/jobs"; then scheduled=true; fi
  query=$(cat <<'STATUS_SQL'
@@STATUS@@
STATUS_SQL
)
  if [[ "$kind" == legacy ]]; then
    query=${query//regent_landsraad/edrilia_landsraad}
    query=${query//regent_rates/edrilia_split_presets_v07}
  fi
  # Inspect settings and history in one read-only snapshot.
  row=$(db <<< "BEGIN READ ONLY; SET LOCAL statement_timeout='12s'; $query ROLLBACK;")
  IFS='|' read -r rev live data <<< "$row"
  [[ "$rev" =~ ^[0-9]+$ && "$live" =~ ^[01]$ && "$data" == '{'* ]] || fail 'Unsupported scoring settings or schema.'
fi
if [[ "$req" == status ]]; then
  manage=false
  if [[ "$kind" == current || "$kind" == legacy || "$kind" == upgrade ]]; then manage=true; fi
  printf '{"ok":true,"kind":"%s","target":"%s","revision":"%s","manage":%s,"hostLive":%s,"scheduler":%s,"data":%s}\n' \
    "$kind" "$target" "$rev" "$manage" "$([[ "$host" == 1 ]] && echo true || echo false)" "$scheduled" "$data"
  exit
fi
[[ "$req" == "$target:"* ]] || fail 'Selected database changed.'
request=${req#"$target:"}
op=${request%%:*}
case "$op" in
  install|migrate|restore|upgrade|repair|uninstall)
    [[ "$request" == "$op:$kind:$rev" && "$host$live" == 00 ]] || fail 'Refresh and pause scoring before setup.'
    case "$op:$kind" in
      install:missing|restore:retained|migrate:legacy|repair:current|upgrade:upgrade|uninstall:current|uninstall:upgrade) ;;
      *) fail 'Installation state changed.';;
    esac
    if [[ "$op" != uninstall ]]; then
      rc-service crond status </dev/null >/dev/null 2>&1 || fail 'Start the scheduler before installing.'
      echo "$job" >> "$work/clean"
    fi
    if [[ -f "$bin" ]]; then cp -p "$bin" "$work/bin"; cp -p "$receipt" "$work/receipt"; fi
    if [[ "$op" == migrate ]]; then
      cp -p "$old" "$work/old"
      # Keep an inert backup outside the executable path.
      mkdir -p /var/backups
      backup=$(mktemp /var/backups/regent-v07.XXXXXXXX)
      cat "$old" > "$backup"
    fi
    if [[ -f "$work/no-cron" ]]; then
      if crontab -l >/dev/null 2>&1; then fail 'Cron changed during setup.'; fi
    else
      crontab -l > "$work/check"
      cmp -s "$work/jobs" "$work/check" || fail 'Cron changed during setup.'
    fi
    staged=1
    if [[ "$op" == uninstall ]]; then
      rm -f "$bin" "$receipt"
    else
      cp "$work/runner" "$bin"
      chmod 700 "$bin"
      printf '%s %s %s %s\n' "$release" "$bg" "$port" "$(digest "$bin")" > "$receipt"
    fi
    crontab "$work/clean"
    crontab -l > "$work/check"
    cmp -s "$work/check" "$work/clean" || fail 'Could not verify scheduler.'
    if [[ "$op" == migrate ]]; then rm -f "$old"; fi
    db -v op="$op" -v rev="$rev" <<'SCHEMA_SQL'
@@SCHEMA@@
SCHEMA_SQL
    staged=0;;
  pause|save|enable|enable-victory)
    [[ "$kind" == current || "$kind" == legacy || "$kind" == upgrade ]] || fail 'Install Regent first.'
    [[ "$request" =~ ^(pause|save|enable|enable-victory):[0-9]{1,10}:[01]:[01]:(Atreides|Harkonnen|Both):(2|4|8|12|20):(2|4|8|12|20):(true|false):[1-9][0-9]{0,3}:(true|false)$ ]] || exit 1
    IFS=: read -r op revision wasHost wasLive side a h pause minutes win <<< "$request"
    [[ "$revision:$wasHost:$wasLive" == "$rev:$host:$live" && "$minutes" -le 1440 ]] || fail 'Scoring settings changed.'
    guard="singleton AND xmin::text='$rev' AND live=($live=1)"
    if [[ "$op" == pause ]]; then
      assignments='live=false'
    else
      [[ "$host" == "$live" && "$kind" != upgrade ]] || fail 'Pause and upgrade first.'
      # Only an already-paused save may proceed between terms. The host switch matches live above.
      scoring_guard="enabled AND (
        ('$op' = 'save' AND NOT live) OR (
          EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND map='Survival_1')
          AND NOT EXISTS (SELECT FROM dune.farm_state WHERE alive AND ready AND connected_players IS NULL)
          AND EXISTS (SELECT FROM $schema.preview WHERE term_id IS NOT NULL AND players IS NOT NULL)
        ))"
      guard="$guard AND $scoring_guard"
      if [[ "$op" == save ]]; then
        rates="atreides_pct=$a,harkonnen_pct=$h"
        if [[ "$a" == "$h" ]]; then rates="pct=$a,atreides_pct=NULL,harkonnen_pct=NULL"; fi
        assignments="live=false,side='$side',$rates,minutes=$minutes,pause_empty=$pause,allow_win=$win"
      else
        [[ "$live" == 0 && "$scheduled" == true && "$op:$win" =~ ^(enable:false|enable-victory:true)$ ]] || fail 'Check the scheduler and victory permission.'
        guard="$guard AND side='$side' AND coalesce(atreides_pct,pct)=$a AND coalesce(harkonnen_pct,pct)=$h
          AND pause_empty=$pause AND minutes=$minutes AND allow_win=$win"
        assignments='live=true'
      fi
    fi
    result=$(db <<SQL
BEGIN;
SET LOCAL lock_timeout='2s';
SET LOCAL statement_timeout='8s';
UPDATE $schema.config SET $assignments WHERE $guard RETURNING 1;
COMMIT;
SQL
)
    [[ "$result" == 1 ]] || fail 'Board or settings changed. Refresh before retrying.'
    if [[ "$op" == enable* ]]; then touch "$marker"; else rm -f "$marker"; fi;;
  *) fail 'Unsupported request.';;
esac
echo REGENT_OK
