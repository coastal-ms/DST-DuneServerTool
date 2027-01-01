#!/bin/sh
set -eu
# Arguments remain separate through the user switch. Never print credentials.
saved=/home/dune/server/DuneSandbox/Saved
settings="$saved/UserSettings"
config='/home/dune/.config/Epic/Unreal Engine/Engine/Config'
if [ ! -d "$settings" ] || [ -L "$settings" ]; then
    echo 'The authoritative UserSettings directory is missing or unsupported. No defaults were substituted.' >&2
    exit 1
fi
mkdir -p '/home/dune/.config/Epic/Unreal Engine/Engine'
if [ -e "$config" ] && [ ! -L "$config" ]; then
    echo 'The game configuration directory needs review; existing files were preserved.' >&2
    exit 1
fi
# Per-partition settings are independent snapshots, selected at process start.
# Global edits stay the fallback for files without a map override. Never point
# a running game's INI directory directly at mutable shared settings.
case "${SERVER_INDEX:-}" in ''|*[!0-9]*) echo 'A map partition is required for settings.' >&2; exit 1;; esac
overrides="$settings/.dst-map-settings/$SERVER_INDEX/UserSettings"
effective="$saved/.dst-effective-settings"
for directory in "$settings/.dst-map-settings" "$settings/.dst-map-settings/$SERVER_INDEX" "$overrides" "$effective"; do
    if [ -L "$directory" ] || { [ -e "$directory" ] && [ ! -d "$directory" ]; }; then
        echo 'The map settings directory needs review.' >&2; exit 1
    fi
done
mkdir -p "$effective"
for name in UserGame.ini UserEngine.ini UserServerCustomSettings.ini; do
    source="$settings/$name"
    if [ -L "$overrides/$name" ] || [ -L "$source" ] || [ -L "$effective/$name" ]; then
        echo 'The map settings file needs review.' >&2; exit 1
    fi
    for candidate in "$overrides/$name" "$source" "$effective/$name"; do
        if [ -e "$candidate" ] && [ ! -f "$candidate" ]; then
            echo 'The map settings file is not a regular file.' >&2; exit 1
        fi
    done
    if [ "$name" = UserServerCustomSettings.ini ] && [ -f "$overrides/$name" ]; then source="$overrides/$name"; fi
    if [ -f "$source" ]; then
        temporary=$(mktemp "$effective/.dst-settings.XXXXXX")
        cp "$source" "$temporary"; chmod 600 "$temporary"; mv -f "$temporary" "$effective/$name"
    else
        rm -f "$effective/$name"
    fi
done
# Apply the partition's saved gameplay override to its private Game.ini.
zones_ini="$effective/UserGame.ini"
if [ -f "$zones_ini" ] && grep -qF ";DST-SecurityZones $SERVER_INDEX ${1:-} " "$zones_ini"; then
    zones_temp=$(mktemp "$effective/.dst-zones.XXXXXX")
    if LC_ALL=C awk -v id="$SERVER_INDEX" -v map="${1:-}" '
        FNR==NR {
            sub(/\r$/, "")
            if ($1==";DST-SecurityZones" && $2==id && $3==map) {
                if (NF!=4 || $4 !~ /^(True|False)$/) exit 1
                value=$4
                count++
            }
            next
        }
        {
            if (count != 1) exit 1
            line=tolower($0)
            sub(/^[[:space:]]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
            if (line ~ /^\[/) {
                in_scope=(line=="[/script/dunesandbox.securityzonessubsystem]")
                if (in_scope && !written) {
                    print $0
                    print "m_bAreSecurityZonesEnabled=" value
                    written=1
                    next
                }
            }
            if (in_scope && line ~ /^m_baresecurityzonesenabled[[:space:]]*=/) next
            print $0
        }
        END {
            if (count != 1) exit 1
            if (!written) {
                print ""
                print "[/Script/DuneSandbox.SecurityZonesSubsystem]"
                print "m_bAreSecurityZonesEnabled=" value
            }
        }
    ' "$zones_ini" "$zones_ini" > "$zones_temp"; then
        mv -f "$zones_temp" "$zones_ini"
    else
        rm -f "$zones_temp"
        echo 'The partition Security Zones entry in UserGame.ini needs review.' >&2
        exit 1
    fi
fi
# The managed copy is rebuilt from the user's settings on every map start.
(
    umask 077
    printf '\n[AdminSetting.Global]\n' >> "$effective/UserGame.ini"
    for command in ServiceBroadcast AddItemToInventory KickPlayer SpawnVehicleAt TeleportTo TeleportToExact \
        UpdateAllWaterFillables SkillsSetUnspentSkillPoints SkillsSetModuleLevel CheatScript CleanPlayerInventory \
        ResetProgression AwardXP; do
        printf '+Allowed_GM_Commands=%s\n' "$command" >> "$effective/UserGame.ini"
    done
)
# Only change the private snapshot. A clock marker holds minutes since
# midnight, or -1 for a natural cycle. Missing markers inherit the shared INI.
case "${1:-}" in
    Survival_*|PolarCap_*|DeepDesert_*) family=${1%%_*} ;;
    *) family= ;;
esac
ini="$effective/UserGame.ini"
if [ -n "$family" ] && [ -f "$ini" ] &&
    { [ "$family" = PolarCap ] || grep -qF ";DST-Clock $family " "$ini"; }; then
    temporary=$(mktemp "$effective/.dst-clock.XXXXXX")
    if LC_ALL=C awk -v family="$family" '
        # Polar ignores the selected start hour but honors the freeze switch.
        # Keep it cycling even with a fixed Global clock or legacy Polar marker.
        BEGIN { if (family=="PolarCap") { minute=-1; count=1 } }
        FNR==NR {
            if (family=="PolarCap") next
            if (FNR==1) sub(/^\357\273\277/, "")
            sub(/\r$/, "")
            if ($1==";DST-Clock" && $2==family) {
                if (NF!=3 || length($3)>4 || $3 !~ /^(-1|[0-9]+)$/ || $3+0>1439) exit 1
                minute=$3+0
                count++
            }
            next
        }
        function emit() {
            if (minute==-1) print "m_bTimeOfDayEnabled=True"
            else {
                printf "m_StartTime=%.8f\n", minute/60
                print "m_bTimeOfDayEnabled=False"
            }
            emitted=1
        }
        {
            if (family=="PolarCap" && $0 ~ /^(\357\273\277)?;DST-Clock[ \t]+PolarCap[ \t]/) next
            text=tolower($0)
            sub(/^\357\273\277/, "", text)
            sub(/^[ \t]+/, "", text)
            sub(/[ \t\r]+$/, "", text)
            if (text ~ /^\[/) {
                clock=(text=="[/script/dunesandbox.timeofdaysettings]")
                print
                if (clock && !emitted) emit()
            } else if (!clock || text !~ /^(m_starttime|m_btimeofdayenabled)[ \t]*=/) print
        }
        END {
            if (count!=1) exit 1
            if (!emitted) { print "[/Script/DuneSandbox.TimeOfDaySettings]"; emit() }
        }
    ' "$ini" "$ini" > "$temporary"; then
        mv -f "$temporary" "$ini"
    else
        rm -f "$temporary"
        echo 'Map clock could not be applied. Check the saved clock entries.' >&2
        exit 1
    fi
fi
ln -sfn "$effective" "$config"
# The custom retail INI is a runtime projection of the same authoritative
# file shown in File Browser and Server Settings. Absence clears an old copy.
runtime="$saved/Config/LinuxServer"
mkdir -p "$runtime"
if [ -L "$effective/UserServerCustomSettings.ini" ] || [ -L "$runtime/ServerCustomSettings.ini" ]; then
    echo 'The server settings projection needs review.' >&2
    exit 1
fi
if [ -f "$effective/UserServerCustomSettings.ini" ]; then
    temporary=$(mktemp "$runtime/.dst-server-settings.XXXXXX")
    cp "$effective/UserServerCustomSettings.ini" "$temporary"
    chmod 600 "$temporary"
    mv -f "$temporary" "$runtime/ServerCustomSettings.ini"
else
    rm -f "$runtime/ServerCustomSettings.ini"
fi
# A restored base can still use BuildingSettings' seven-day default. Mirror a
# custom map duration into the private game snapshot unless the operator set
# a seconds override. Leave Funcom's stock 16-hour template alone.
custom="$effective/UserServerCustomSettings.ini"
if [ -n "$family" ] && [ -f "$custom" ]; then
    seconds=$(LC_ALL=C awk '
        {
            line=tolower($0)
            sub(/^\357\273\277/, "", line)
            sub(/[;#].*$/, "", line)
            gsub(/^[ \t]+|[ \t\r]+$/, "", line)
            if (line ~ /^\[/) active=(line=="[/script/dunesandbox.userservercustomsettings]")
            if (!active) next
            if (line ~ /^difficultylevel[ \t]*=/) custom=(line ~ /= *custom$/)
            if (line ~ /^basebackuptooltimerestriction[ \t]*=/) {
                sub(/^[^=]*=[ \t]*/, "", line)
                hours=line
            }
        }
        END {
            if (custom && hours ~ /^([0-9]+([.][0-9]*)?|[.][0-9]+)$/ &&
                hours+0 != 16 && hours*3600 <= 2147483647)
                printf "%.0f", int(hours*3600+0.5)
        }
    ' "$custom")
    if [ -n "$seconds" ] &&
        ! grep -Eiq '^[[:space:]]*m_BaseBackupToolTimeRestrictionInSeconds[[:space:]]*=' "$ini" 2>/dev/null &&
        ! grep -Eiq '^[[:space:]]*dw\.OverrideBaseBackupToolTimeRestrictionInSeconds[[:space:]]*=' "$effective/UserEngine.ini" 2>/dev/null; then
        printf '\n[/Script/DuneSandbox.BuildingSettings]\nm_BaseBackupToolTimeRestrictionInSeconds=%s\n' "$seconds" >> "$ini"
    fi
fi
if [ -L "$settings/.dst-startup-exec-commands" ]; then
    echo 'The startup settings projection needs review.' >&2
    exit 1
fi
commands=
if [ -f "$settings/.dst-startup-exec-commands" ]; then
    IFS= read -r commands < "$settings/.dst-startup-exec-commands" || [ -z "$commands" ]
fi
if [ -n "${DST_SIETCH_NAME:-}" ]; then
    commands="${commands:+$commands, }Bgd.ServerDisplayName '$DST_SIETCH_NAME'"
fi
if [ "${DST_DIRECT_DEEP_DESERT:-}" = 1 ]; then
    commands="${commands:+$commands, }igw.travel.dimensionselection.enabled 0"
fi
if [ -n "$commands" ]; then set -- "$@" "-ExecCmds=$commands"; fi
chown -R dune:nogroup "$saved" /home/dune/.config
update-ca-certificates >/dev/null 2>&1
cd /home/dune/server
# The stock wrapper leaves a waiting shell above the native process. Exec the
# same packaged binary after dropping privileges so shutdown signals reach it.
binary=/home/dune/server/DuneSandbox/Binaries/Linux/DuneSandboxServer-Linux-Shipping
[ -x "$binary" ] || chmod +x "$binary"
# setpriv changes credentials without applying a login user's environment.
# Unreal resolves its per-user INI layer through HOME; retaining /root here
# silently skips the authoritative UserGame.ini/UserEngine.ini directory.
export HOME=/home/dune USER=dune LOGNAME=dune XDG_CONFIG_HOME=/home/dune/.config
exec setpriv --reuid=dune --regid=nogroup --init-groups "$binary" DuneSandbox "$@"
