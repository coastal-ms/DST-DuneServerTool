# Dune Server — HTTP server (PowerShell HttpListener)
#
# Serves the built React SPA from <DistRoot> and dispatches /api/* and /ws/*
# to route handlers registered via Register-DuneRoute.
#
# Localhost-only. Per-launch GUID token required on every /api/* and /ws/* call.

$script:DuneRoutes      = [System.Collections.Generic.List[object]]::new()
$script:DuneWsRoutes    = [System.Collections.Generic.List[object]]::new()
$script:DuneToken       = [string]::Empty
$script:DuneListener    = $null
$script:DunePrefixUrl   = $null
$script:DuneDistRoot    = $null
$script:DuneWsPool      = $null   # RunspacePool — WS handlers run here so they don't block the main HTTP loop

# --- API handler pool (issue #47): HTTP /api handlers run on a runspace pool so
# a slow handler (SSH/kubectl/backup/install) can't head-of-line-block the
# single-threaded listener and freeze the whole UI. ----------------------------
$script:DuneApiPool      = $null   # RunspacePool for /api handlers
$script:DuneApiGate      = $null   # SemaphoreSlim bounding in-flight handlers (saturation -> 503)
$script:DunePortalLoginGate = $null # tighter admission for expensive PBKDF2 login handlers
$script:DuneApiInFlight  = $null   # synchronized list of {Ps;Handle;Release} for cleanup
$script:DuneApiLockTable = $null   # shared synchronized name -> SemaphoreSlim registry (named locks)
$script:DuneApiCtx       = $null   # immutable server-context injected into every worker
$script:DuneApiMax       = 16      # max concurrent handlers == pool max == gate count
# server/ dir (for the pool's startup dot-sources). Guard the declaration: the
# entrypoint (DuneServer.ps1 / DuneServer-Linux.ps1) sets this BEFORE dot-sourcing
# us, so an unconditional `= $null` here would clobber it back to empty and the API
# handler pool would silently fall back to single-threaded inline dispatch (every
# slow handler then head-of-line-blocks the whole UI — the bug issue #47 fixed).
if (-not (Get-Variable -Name DuneServerDir -Scope Script -ErrorAction SilentlyContinue)) {
    $script:DuneServerDir = $null
}

# ---------- MIME ---------------------------------------------------------------

$script:DuneMimeMap = @{
    '.html' = 'text/html; charset=utf-8'
    '.htm'  = 'text/html; charset=utf-8'
    '.js'   = 'application/javascript; charset=utf-8'
    '.mjs'  = 'application/javascript; charset=utf-8'
    '.css'  = 'text/css; charset=utf-8'
    '.json' = 'application/json; charset=utf-8'
    '.map'  = 'application/json; charset=utf-8'
    '.svg'  = 'image/svg+xml'
    '.png'  = 'image/png'
    '.jpg'  = 'image/jpeg'
    '.jpeg' = 'image/jpeg'
    '.gif'  = 'image/gif'
    '.ico'  = 'image/x-icon'
    '.webp' = 'image/webp'
    '.woff' = 'font/woff'
    '.woff2'= 'font/woff2'
    '.ttf'  = 'font/ttf'
    '.txt'  = 'text/plain; charset=utf-8'
    '.webmanifest' = 'application/manifest+json; charset=utf-8'
}

function Get-DuneMimeType {
    param([string]$Path)
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($script:DuneMimeMap.ContainsKey($ext)) { return $script:DuneMimeMap[$ext] }
    return 'application/octet-stream'
}

# ---------- Routing ------------------------------------------------------------

function Register-DuneRoute {
    param(
        [Parameter(Mandatory)][ValidateSet('GET','POST','PUT','DELETE','PATCH')] [string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][scriptblock]$Handler,
        # Inline routes run ON the listener thread instead of the handler pool.
        # Reserve this for fast handlers that mutate MAIN-runspace lifecycle state
        # (e.g. the listener / app-detach flag) which a worker runspace can't touch.
        [switch]$Inline,
        # Host-filesystem and host-execution surfaces must not be reachable through
        # LAN, mobile bridge, or tunnel requests, even when a proxy connects from
        # loopback. Enforcement happens before dispatch to the handler pool.
        [switch]$LocalOnly
    )
    $sourceFile = ''
    try { $sourceFile = Split-Path -Leaf $MyInvocation.ScriptName } catch {}
    $pattern = '^' + ([regex]::Escape($Path) -replace '\\\{([^/}]+)}', '(?<$1>[^/]+)') + '$'
    $script:DuneRoutes.Add([pscustomobject]@{
        Method  = $Method
        Path    = $Path
        Regex   = [regex]$pattern
        Handler = $Handler
        Inline  = [bool]$Inline
        LocalOnly = [bool]$LocalOnly
        SourceFile = $sourceFile
        Classification = $null
    }) | Out-Null
}

function Test-DuneLocalOnlyRequest {
    param($Request)

    $remote = $null
    try { $remote = $Request.RemoteEndPoint.Address } catch {}
    $isLoopback = $false
    if ($remote) {
        try { $isLoopback = [System.Net.IPAddress]::IsLoopback($remote) } catch { $isLoopback = $false }
    }

    if (-not $isLoopback) { return $false }

    foreach ($header in @(
        'Cf-Access-Authenticated-User-Email',
        'Cf-Ray',
        'Cf-Connecting-Ip',
        'X-Forwarded-For',
        'X-Forwarded-Proto'
    )) {
        try {
            if ($Request.Headers[$header]) { return $false }
        } catch {}
    }
    return $true
}

function Get-DuneSelectedNextGenWorld {
    param($Request)
    if ($null -eq $Request -or $null -eq $Request.Url) { return '' }
    # Set by the authenticated portal dispatcher before either handler path.
    $portalWorld = $Request.PSObject.Properties['DunePortalWorld']
    if ($portalWorld) { return [string]$portalWorld.Value }
    if (Test-DuneNextGenRemoteRead -Path $Request.Url.AbsolutePath -Method $Request.HttpMethod) {
        if (-not (Test-DuneLocalOnlyRequest -Request $Request) -and (Get-Command Get-DuneBackupLane -ErrorAction SilentlyContinue)) {
            $lane = Get-DuneBackupLane
            if ($lane.target -cne 'windows') { return [string]$lane.target }
            return ''
        }
    }
    if ($null -eq $Request.Cookies) { return '' }
    $cookie = $Request.Cookies["DuneNextGen$($Request.Url.Port)"]
    if ($cookie) { return [string]$cookie.Value }
    return ''
}

function Test-DuneNextGenRemoteRead {
    param([string]$Path,[string]$Method)
    return (($Method -ceq 'GET' -and $Path -in @(
        '/api/status','/api/widget/status','/api/map-spinup',
        '/api/v1/maps/catalog','/api/v1/maps/deep-desert',
        '/api/v1/maps/deep-desert/layers/active-spice','/api/v1/maps/deep-desert/layers/public-poi',
        '/api/v1/maps/atlas/view','/api/v1/maps/atlas/resource'
    )) -or ($Method -ceq 'POST' -and $Path -in @('/api/v1/maps/atlas/session','/api/v1/maps/atlas/resource')))
}

function Set-DuneDesktopBackupBackendCookie {
    param($Request, $Response)
    if (-not (Test-DuneLocalOnlyRequest -Request $Request)) { return }
    try {
        $selection = Get-DuneBackupLane
        if (-not $selection.saved) { return }
        $cookieName = "DuneNextGen$($Request.Url.Port)"
        $world = if ($selection.target -ne 'windows' -and $selection.pending -ne 'windows') { $selection.target } else { '' }
        if ((Get-DuneSelectedNextGenWorld $Request) -ceq $world) { return }
        $maxAge = if ($world) { 31536000 } else { 0 }
        $Response.Headers.Add('Set-Cookie', "$cookieName=$world; Path=/; Max-Age=$maxAge; SameSite=Strict")
    } catch {
        # API backup guards still reject a stale selection if the state cannot be read.
    }
}

function Test-DuneNextGenRoute {
    param([string]$Path, [string]$Method)

    if ($Path.StartsWith('/api/solo/', [StringComparison]::Ordinal)) {
        # Solo data lives on this PC and has its own profile and save guards.
        foreach ($route in $script:DuneRoutes) {
            if ($route.Method -ceq $Method -and $route.LocalOnly -and
                $route.SourceFile -in @('SoloMode.ps1','SoloMods.ps1','SoloLiveMap.ps1') -and $route.Regex.IsMatch($Path)) { return $true }
        }
        return $false
    }

    # These Windows settings are independent of the selected battlegroup.
    if ($Method -eq 'GET' -and $Path -in @(
        '/api/system/install-location','/api/system/dependencies','/api/system/dependencies/install-status',
        '/api/update/prereleases','/api/gameconfig/backup-folder',
        '/api/portal/checkin-status',
        '/api/remote-access/portal-accounts','/api/mobile/pairing','/api/mobile/bridge-status',
        '/api/fls-token/world','/api/fls-token/status','/api/vm-storage','/api/vm-storage/status'
    )) { return $true }
    if ($Method -eq 'POST' -and (
        $Path -in @('/api/system/install-location/open','/api/system/dependencies/install','/api/update/install','/api/gameconfig/backup-folder/open',
            '/api/browse-path','/api/gameconfig/client/open',
            '/api/autostart','/api/service-mode','/api/portal/open-in-browser','/api/portal/reattach','/api/shutdown',
            '/api/remote-access/portal-accounts','/api/remote-access/portal-accounts/revoke-all-sessions',
            '/api/remote-access/portal-accounts/verify-owner','/api/mobile/bridge-repair',
            '/api/fls-token/rotate','/api/game/launch-preferences','/api/vm-storage/expand','/api/diagnostics/cleanup-old-images') -or
        $Path -match '^/api/remote-access/portal-accounts/[^/]+/(reset-password|revoke-sessions)$'
    )) { return $true }
    if ($Method -eq 'PUT' -and $Path -eq '/api/remote-access/portal-account-mode') { return $true }
    if ($Method -eq 'PUT' -and $Path -eq '/api/config') { return $true }
    if ($Method -in @('GET','PUT') -and $Path -eq '/api/public-ip/local-route') { return $true }
    if ($Method -in @('GET','POST') -and $Path -eq '/api/public-ip/datacenter-id') { return $true }
    if ($Method -in @('GET','PUT') -and $Path -in @('/api/setup/nextgen/recovery','/api/setup/nextgen/director-settings')) { return $true }
    if ($Method -eq 'PUT' -and $Path -eq '/api/setup/nextgen/player-access') { return $true }
    if ($Method -eq 'POST' -and $Path -in @('/api/setup/nextgen/windows-prerequisites','/api/public-ip/resolve')) { return $true }
    if ($Method -eq 'GET' -and $Path -in @('/api/setup/nextgen/public-address','/api/setup/nextgen/p34')) { return $true }
    if ($Method -in @('PUT','DELETE') -and $Path -match '^/api/remote-access/portal-accounts/[^/]+$') { return $true }

    if ($Path -in @('/api/setup/nextgen/status','/api/setup/nextgen/local-vm','/api/setup/nextgen/guest-bundle','/api/setup/nextgen/import-vm','/api/setup/nextgen/profile','/api/setup/nextgen/lifecycle','/api/setup/nextgen/backend',
        '/api/setup/nextgen/lan-host','/api/setup/nextgen/provision','/api/setup/nextgen/connection','/api/setup/nextgen/reconnect','/api/setup/nextgen/pairing-key')) { return $true }
    if ($Method -eq 'GET') {
        return $Path -in @('/api/status','/api/status/reboot-progress','/api/commands','/api/map-spinup','/api/links','/api/config','/api/gameconfig/spicefields',
            '/api/ping','/api/version','/api/v1/platform/status','/api/player-portal/status',
            '/api/diagnostics/vm-memory','/api/diagnostics/vm-health','/api/widget/status',
            '/api/installation','/api/portal-auth/status','/api/setup/hyperv-lan','/api/platform/capabilities','/api/v1/capabilities',
            '/api/v1/inventory/players','/api/v1/inventory/items','/api/v1/inventory/items/occurrences',
            '/api/v1/maps/vm-helper','/api/v1/maps/atlas/view','/api/v1/maps/atlas/resource',
            '/api/v1/maps/catalog','/api/v1/maps/deep-desert','/api/v1/maps/deep-desert/layers/active-spice','/api/v1/maps/deep-desert/layers/public-poi',
            '/api/gameconfig/client','/api/game/launch-preferences','/api/autostart','/api/service-mode','/api/console',
            '/api/update/check','/api/update/migration-notice','/api/gameplay/players','/api/gameplay/players/online','/api/gameplay/players/detail',
            '/api/gameplay/players/teleport-destinations','/api/gameplay/players/stats','/api/gameplay/players/specs','/api/gameplay/players/journey','/api/gameplay/players/tags','/api/gameplay/players/events','/api/gameplay/players/vehicles','/api/gameplay/players/cosmetics-owned','/api/gameplay/augments/catalog',
            '/api/sietches','/api/db/world-restart/status','/api/db/world-restart/research-audit','/api/gameconfig/regis-tanks','/api/gameplay/vehicles/regis-tanks',
            '/api/gameplay/status','/api/gameplay/players/summary','/api/gameplay/players/base-water-summary','/api/gameplay/coriolis/seeds',
            '/api/gameplay/players/fresh-start/snapshots','/api/gameplay/players/fresh-start/snapshots-path',
            '/api/gameplay/players/export','/api/gameplay/players/factions','/api/gameplay/players/codex','/api/gameplay/players/keystones','/api/gameplay/players/dungeons','/api/gameplay/players/char-xp',
            '/api/gameplay/players/player-ids','/api/gameplay/players/trainer-status','/api/gameplay/players/trainers','/api/gameplay/players/partitions',
            '/api/gameplay/tags/catalog','/api/gameplay/contracts',
            '/api/catalog/items','/api/catalog/cosmetics','/api/catalog/vehicle-kits','/api/catalog/character-defs',
            '/api/gameplay/bases','/api/gameplay/bases/export','/api/gameplay/storage','/api/gameplay/storage/items','/api/gameplay/blueprints','/api/gameplay/blueprints/export',
            '/api/gameplay/landsraad/overview','/api/gameplay/landsraad/player-contributions','/api/gameplay/landsraad/rewards','/api/gameplay/landsraad/term-control',
            '/api/gameplay/market/items','/api/gameplay/market/listings','/api/gameplay/market/sales','/api/gameplay/market/stats',
            '/api/gameplay/market/categories','/api/gameplay/market/catalog',
            '/api/gameplay/market-bot/status','/api/gameplay/market-bot/config','/api/gameplay/market-bot/balance','/api/gameplay/market-bot/vendor-snapshot',
            '/api/gameplay/chat-commands','/api/gameplay/welcome-back','/api/player-portal/teleports',
            '/api/gameplay/vehicles','/api/gameplay/vehicles/deletions',
            '/api/gameplay/item-packages','/api/gameplay/progression/presets','/api/gameplay/players/main-quests','/api/gameplay/players/reserve-recovery',
            '/api/gameconfig/experimental/categories','/api/gameconfig/experimental/category','/api/gameconfig/experimental/search',
            '/api/gameconfig','/api/gameconfig/schema','/api/gameconfig/defaults','/api/gameconfig/retail-server-settings','/api/gameconfig/retail-startup-sync',
            '/api/gameconfig/deep-desert-pvp','/api/gameconfig/base-backup-guard','/api/gameconfig/cross-map-restore','/api/gameconfig/time-of-day','/api/gameconfig/landclaim-timer','/api/gameconfig/backups',
            '/api/db/info','/api/db/backup-history','/api/db/backup-schedule','/api/db/backup-mirror','/api/restart-schedule','/api/map-settings','/api/gameconfig/ini-backups',
            '/api/map-spinup/memory','/api/map-spinup/startup-sequence','/api/pods','/api/pods/events') -or
            $Path -match '^/api/gameconfig/spicefields/[1-9][0-9]*/state$' -or
            $Path -match '^/api/gameplay/vehicles/[1-9][0-9]*/integrity$' -or
            $Path -match '^/api/v1/inventory/items/[^/]+/occurrences$' -or
            $Path -match '^/api/maps/(deepdesert|survival|polarsink|arakeen|harkovillage)$'
    }
    if ($Method -eq 'POST') {
        return $Path -in @('/api/v1/maps/vm-helper','/api/v1/maps/vm-helper/resume','/api/v1/maps/vm-helper/control','/api/v1/maps/atlas/session','/api/v1/maps/atlas/resource','/api/status/refresh','/api/diagnostics/bundle','/api/portal/checkin','/api/restart-schedule/check-update','/api/restart-schedule/test-discord','/api/db/backup-download',
            '/api/portal-auth/login','/api/portal-auth/logout','/api/portal-auth/change-password','/api/server/name',
            '/api/db/backup-upload','/api/db/backup-delete','/api/db/backup-bundle/download','/api/db/backup-bundle/upload','/api/db/backup-bundle/restore-names','/api/db/test-connection','/api/db/query',
            '/api/db/backup-mirror','/api/db/backup-mirror/sync','/api/db/backup-mirror/open','/api/commands/layout/reset',
            '/api/gameconfig/ini-backups/download','/api/gameconfig/ini-backups/delete','/api/gameconfig/reload-pods',
            '/api/gameconfig/backup','/api/gameconfig/backups/delete',
            '/api/gameconfig/time-of-day/stage','/api/gameconfig/time-of-day/restore',
            '/api/broadcasts/generic','/api/broadcasts/shutdown','/api/console','/api/update/migration-notice/ack','/api/maps/restart-pods',
            '/api/gameplay/market-bot/config/reset','/api/gameplay/market-bot/balance','/api/gameplay/market-bot/tick','/api/gameplay/market-bot/tick/list','/api/gameplay/market-bot/exec','/api/gameplay/market-bot/seed',
            '/api/gameplay/market-bot/seed/abort','/api/gameplay/market-bot/clear-listings','/api/gameplay/market-bot/clear-legacy-listings',
            '/api/gameplay/market-bot/clear-error','/api/gameplay/chat-commands/teleports',
            '/api/gameplay/chat-commands/teleports/capture','/api/player-portal/teleports','/api/gameplay/blueprints/import','/api/gameplay/storage/repair-all','/api/gameplay/storage/rename','/api/gameplay/storage/give-item',
            '/api/gameplay/storage/give-items','/api/gameplay/storage/delete-item','/api/gameplay/storage/set-item-stack',
            '/api/gameplay/landsraad/set-contribution','/api/gameplay/landsraad/set-thresholds','/api/gameplay/landsraad/set-reward-tier',
            '/api/gameplay/landsraad/set-term-control','/api/gameplay/landsraad/restart-bg',
            '/api/gameplay/vehicles/names','/api/gameplay/vehicles/delete','/api/gameplay/vehicles/deletions',
            '/api/gameplay/vehicles/deletions/process','/api/gameplay/players/rename','/api/gameplay/players/give-solari','/api/gameplay/players/give-scrip','/api/gameplay/players/set-spec-level',
            '/api/gameplay/players/teleport-to-player','/api/gameplay/players/teleport-to-location','/api/gameplay/players/set-respawn',
            '/api/gameplay/players/codex/grant','/api/gameplay/players/unlock-testing-stations',
            '/api/gameplay/players/contracts/complete','/api/gameplay/players/contracts/reverse','/api/gameplay/players/unlock-trainer',
            '/api/gameplay/players/grant-job-skills','/api/gameplay/players/reset-job-skills','/api/gameplay/players/set-starter-class',
            '/api/gameplay/players/delete-tutorials','/api/gameplay/players/wipe-codex','/api/gameplay/players/grant-all-skills',
            '/api/gameplay/players/grant-all-tech',
            '/api/gameplay/players/fill-base-water','/api/gameplay/players/delete-account','/api/gameplay/bases/destroy-claim','/api/gameplay/chat/whisper','/api/gameplay/vehicles/spawn','/api/gameplay/vehicles/regis-tanks','/api/db/world-restart','/api/db/world-restart/rollback',
            '/api/db/world-restart/research-recover','/api/db/world-restart/research-rollback','/api/sietches/config',
            '/api/gameplay/players/fill-water','/api/gameplay/players/set-skill-points','/api/gameplay/players/clean-inventory','/api/gameplay/players/reset-progression',
            '/api/gameplay/players/set-skill-module','/api/gameplay/players/cheat-script','/api/gameplay/players/grant-live',
            '/api/gameplay/players/grant-house-swatches','/api/gameplay/players/repair-orphaned-building-pieces','/api/gameplay/players/max-augment-attributes',
            '/api/gameplay/players/restore-destroyed','/api/gameplay/players/prepare-pattern-upgrading',
            '/api/gameplay/players/award-char-xp','/api/gameplay/players/award-intel',
            '/api/gameplay/players/progression-unlock','/api/gameplay/players/progression-reverse','/api/gameplay/players/give-faction-rep','/api/gameplay/players/set-faction-tier',
            '/api/gameplay/players/fresh-start/snapshot','/api/gameplay/players/fresh-start/restore','/api/gameplay/players/fresh-start/restore-skip-npe',
            '/api/gameplay/coriolis/set-farm-seed','/api/gameplay/coriolis/set-map-seed','/api/gameplay/coriolis/set-partition-seed',
            '/api/gameplay/players/faction/reset','/api/gameplay/players/journey/reset','/api/gameplay/players/journey/reset-story','/api/gameplay/players/journey/wipe',
            '/api/gameplay/players/journey/complete','/api/gameplay/players/contract/complete','/api/gameplay/players/tags','/api/gameplay/players/update-tags',
            '/api/gameplay/players/reserve-recovery','/api/gameplay/players/reserve-recovery/rollback',
            '/api/gameplay/players/apply-spec-level','/api/gameplay/players/grant-max-spec','/api/gameplay/players/reset-spec',
            '/api/gameplay/players/reset-all-specs','/api/gameplay/players/grant-all-keystones','/api/gameplay/players/reset-all-keystones',
            '/api/gameplay/players/grant-building-sets','/api/gameplay/players/grant-skins','/api/gameplay/players/progression/apply-preset','/api/gameplay/players/unlock-main-quest',
            '/api/gameplay/players/reviewed-customization','/api/gameplay/players/refuel-vehicle','/api/gameplay/players/repair-vehicle','/api/gameplay/players/repair-item','/api/gameplay/players/repair-gear','/api/gameplay/players/set-item-durability','/api/gameplay/players/set-item-water',
            '/api/gameplay/players/set-item-stack','/api/gameplay/players/set-weapon-ammo','/api/gameplay/players/delete-item','/api/gameplay/players/give-item','/api/gameplay/players/give-items','/api/gameplay/players/kick') -or
            $Path -cmatch '^/api/links/nextgen/(fileBrowser|director)$' -or
            $Path -match '^/api/commands/run/(start|stop|restart|start-vm|stop-vm|startup|shutdown|reboot|backup|import|logs-export|operator-logs-export|apply-inis|update|update-with-tanks|update-runtime)$' -or
            $Path -match '^/api/commands/run/(initial-setup|rotate-ssh-key|ssh|nextgen-connection|shell-vm|shell-pod|open-file-browser|open-director|edit|edit-advanced|edit-transfer-rules|change-vm-ip|change-battlegroup-ip|fix-on-demand-maps|enable-experimental-swap|disable-experimental-swap|setup-guide)$' -or
            $Path -match '^/api/maps/(deepdesert|survival|polarsink|arakeen|harkovillage)/(start|stop)$' -or
            $Path -match '^/api/map-spinup/([A-Za-z0-9_]+|hagga/lifecycle)$' -or
            $Path -cmatch '^/api/map-spinup/DeepDesert_1-[1-9][0-9]{0,8}\z'
    }
    if ($Method -eq 'PUT') {
        return $Path -in @('/api/gameplay/chat-commands','/api/gameplay/welcome-back','/api/gameconfig','/api/gameconfig/retail-server-settings','/api/gameconfig/retail-startup-sync','/api/gameconfig/deep-desert-pvp',
            '/api/gameconfig/client/lab','/api/gameconfig/client/dir','/api/gameconfig/client/engine','/api/gameconfig/client/apply',
            '/api/gameconfig/regis-tanks','/api/gameconfig/base-backup-guard','/api/gameconfig/cross-map-restore','/api/gameconfig/landclaim-timer','/api/gameplay/market-bot/config',
            '/api/map-settings','/api/db/backup-schedule','/api/map-spinup/memory','/api/map-spinup/startup-sequence','/api/restart-schedule',
            '/api/commands/layout','/api/gameplay/item-packages') -or
            $Path -match '^/api/gameconfig/spicefields/[1-9][0-9]*(/spawning)?$'
    }
    if ($Method -eq 'DELETE') {
        return $Path -in @('/api/v1/maps/vm-helper','/api/gameplay/item-packages','/api/gameplay/chat-commands/teleports',
            '/api/gameplay/chat-commands/teleports/capture','/api/player-portal/teleports') -or
            $Path -cmatch '^/api/gameplay/vehicles/deletions/[a-f0-9]{32}$'
    }
    return $false
}

# Staff can use the same character operations as a linked Player, with
# cross-character selection and a small set of staff-only moderation tools.
function Test-DunePortalPlayerAdminWrite {
    param([string]$Path, [string]$Method)
    if ($Method -in @('GET','HEAD')) { return $false }
    if (Get-DunePlayerRoutePolicy -Method $Method -Path $Path) { return $true }
    return $Method -eq 'POST' -and $Path -in @(
        '/api/gameplay/players/teleport-to-player','/api/gameplay/chat/whisper',
        '/api/gameplay/players/repair-vehicle','/api/gameplay/players/refuel-vehicle',
        '/api/gameplay/players/fresh-start/snapshot','/api/gameplay/players/fresh-start/restore',
        '/api/gameplay/players/fresh-start/restore-skip-npe'
    )
}

function Test-DuneNextGenRemoteOwnerRoute {
    param([string]$Path, [string]$Method)

    if ($Path -match '^/api/(gameconfig|map-spinup|map-settings|restart-schedule|sietches|broadcasts|pods)(/|$)') {
        return $true
    }
    if ($Path -in @(
        '/api/commands','/api/server/name',
        '/api/db/info','/api/db/test-connection','/api/db/backup-history','/api/db/backup-schedule',
        '/api/db/backup-delete',
        '/api/db/world-restart/status','/api/db/world-restart','/api/db/world-restart/rollback',
        '/api/status/reboot-progress','/api/update/check','/api/update/migration-notice',
        '/api/maps/restart-pods'
    )) { return $true }
    return (($Method -eq 'GET' -and $Path -match '^/api/maps/[^/]+$') -or
        ($Method -eq 'POST' -and ($Path -match '^/api/maps/[^/]+/(start|stop)$' -or
            $Path -match '^/api/commands/run/(start|stop|restart|start-vm|startup|reboot|backup|import|apply-inis|update|update-with-tanks)$')))
}

function Test-DunePortalOwnerOnlyPath {
    param([string]$Path, [string]$Method = 'GET')

    if ($Path -eq '/api/gameconfig/spicefields' -or $Path.StartsWith('/api/gameconfig/spicefields/')) {
        return $false
    }

    foreach ($prefix in @(
        '/api/gameconfig',
        '/api/map-settings',
        '/api/vm-storage',
        '/api/db',
        '/api/sietches',
        '/api/config',
        '/api/remote-access',
        '/api/public-ip',
        '/api/system',
        '/api/mobile',
        '/api/fls-token',
        '/api/autostart',
        '/api/service-mode',
        '/api/console',
        '/api/restart-schedule',
        '/api/dune-admin-cache'
    )) {
        if ($Path -eq $prefix -or $Path.StartsWith("$prefix/")) { return $true }
    }

    return $Path -in @(
        '/api/server/name',
        '/api/maps/fix-partitions',
        '/api/map-spinup/startup-sequence',
        '/api/map-spinup/hagga/lifecycle',
        '/api/diagnostics/bundle',
        '/api/diagnostics/cleanup-old-images',
        '/api/diagnostics/cleanup-failed-database-operations',
        '/api/gameplay/players/fresh-start/snapshots-path',
        '/api/gameplay/vehicles/names',
        '/api/commands/layout',
        '/api/commands/layout/reset',
        '/api/update/migration-notice',
        '/api/update/prereleases',
        '/api/update/install',
        '/api/update/migration-notice/ack'
    )
}

function Test-DunePortalOwnerOrAdminPath {
    param([string]$Path, [string]$Method = 'GET')
    if ($Path.StartsWith('/api/v1/maps/atlas/')) { return $true }
    return (
        $Method -eq 'GET' -and
        (
            $Path -eq '/api/v1/maps' -or
            $Path.StartsWith('/api/v1/maps/') -or
            $Path -eq '/api/v1/inventory/items' -or
            $Path.StartsWith('/api/v1/inventory/items/')
        )
    )
}

function Test-DunePortalOwnerOrAdminAccess {
    param(
        [bool]$AccountMode,
        [bool]$IsLocalRequest,
        $PortalSessionAuth
    )
    if (-not $AccountMode -or $IsLocalRequest) { return $true }
    return (
        $PortalSessionAuth -and
        [bool]$PortalSessionAuth.ok -and
        [string]$PortalSessionAuth.account.role -in @('owner','admin')
    )
}

function Test-DunePortalOwnerAccess {
    param(
        [bool]$AccountMode,
        [bool]$IsLocalRequest,
        $PortalSessionAuth
    )
    if (-not $AccountMode -or $IsLocalRequest) { return $true }
    return (
        $PortalSessionAuth -and
        [bool]$PortalSessionAuth.ok -and
        [string]$PortalSessionAuth.account.role -eq 'owner'
    )
}

function Test-DuneWorldRestartWriteBlocked {
    param([string]$Method, [string]$Path)
    if ($Method -in @('GET', 'HEAD')) { return $false }
    if ($Path -in @('/api/db/world-restart/rollback', '/api/db/world-restart/research-rollback')) { return $false }
    return [bool](
        (Get-Command Test-DuneWorldRestartMaintenanceActive -ErrorAction SilentlyContinue) -and
        (Test-DuneWorldRestartMaintenanceActive)
    )
}

function Invoke-DuneWorldRestartAdmission {
    param(
        [Parameter(Mandatory)][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][scriptblock]$Action
    )
    if ($Method -in @('GET', 'HEAD') -or
        $Path -in @(
            '/api/db/world-restart',
            '/api/db/world-restart/rollback',
            '/api/db/world-restart/research-recover',
            '/api/db/world-restart/research-rollback'
        ) -or
        -not (Get-Command Invoke-WithDuneLock -ErrorAction SilentlyContinue)) {
        return (& $Action)
    }
    $admittedAction = $Action
    return Invoke-WithDuneLock -Name 'world-restart-admission' -TimeoutSec 300 -Script {
        if (Test-DuneWorldRestartWriteBlocked -Method $Method -Path $Path) {
            return @{ blocked=$true }
        }
        return @{ blocked=$false; value=(& $admittedAction) }
    }
}

function Register-DuneWebSocket {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][scriptblock]$Handler,
        # When set, this WS endpoint is reachable ONLY from a loopback
        # connection on the host itself. Any remote viewer (friend reaching
        # the portal over Tailscale, LAN client, etc.) gets a 403 on upgrade.
        # Use for endpoints that drive arbitrary host-side execution — the
        # free-form Terminal is the canonical case.
        [switch]$LocalOnly
    )
    $sourceFile = ''
    try { $sourceFile = Split-Path -Leaf $MyInvocation.ScriptName } catch {}
    $pattern = '^' + ([regex]::Escape($Path) -replace '\\\{([^/}]+)}', '(?<$1>[^/]+)') + '$'
    $script:DuneWsRoutes.Add([pscustomobject]@{
        Path      = $Path
        Regex     = [regex]$pattern
        Handler   = $Handler
        LocalOnly = [bool]$LocalOnly
        SourceFile = $sourceFile
        Classification = $null
    }) | Out-Null
}

function New-DuneDispatchPrincipal {
    param(
        [Parameter(Mandatory)]$Request,
        [bool]$IsLocalRequest,
        [bool]$AccountMode,
        [bool]$LaunchAccess,
        $PortalSessionAuth,
        $LegacyRemoteAuth,
        [string]$Authentication = ''
    )
    if (Get-Command New-DuneRequestPrincipal -ErrorAction SilentlyContinue) {
        return New-DuneRequestPrincipal `
            -Request $Request `
            -IsLocalRequest $IsLocalRequest `
            -AccountMode $AccountMode `
            -LaunchAccess $LaunchAccess `
            -PortalSessionAuth $PortalSessionAuth `
            -LegacyRemoteAuth $LegacyRemoteAuth `
            -Authentication $Authentication
    }
    return [ordered]@{
        schemaVersion = 1
        type = if ($IsLocalRequest) { 'local-host' } else { 'legacy-token' }
        id = if ($IsLocalRequest) { 'local-host' } else { 'legacy-token' }
        role = if ($IsLocalRequest) { 'local-host' } else { 'owner' }
        account = $null
        session = $null
        linkedCharacter = $null
        scopes = @()
        transport = [ordered]@{ kind = if ($IsLocalRequest) { 'loopback' } else { 'direct-remote' } }
        context = [ordered]@{ isLocal = $IsLocalRequest; isRemote = -not $IsLocalRequest }
        authentication = $Authentication
    }
}

function Add-DuneRouteContractContext {
    param(
        [Parameter(Mandatory)]$Route,
        [Parameter(Mandatory)][hashtable]$RouteParams,
        [Parameter(Mandatory)]$Principal,
        [Parameter(Mandatory)][string]$RequestId
    )
    $RouteParams['requestPrincipal'] = $Principal
    $RouteParams['registeredPath'] = [string]$Route.Path
    $RouteParams['requestId'] = $RequestId
    if (Get-Command Get-DuneRouteClassification -ErrorAction SilentlyContinue) {
        $classification = Get-DuneRouteClassification $Route
        $RouteParams['routeClassification'] = $classification
        $RouteParams['routeCapabilityId'] = [string]$classification.capabilityId
    }
}

function Test-DuneDispatchPrincipalAccess {
    param([Parameter(Mandatory)]$Route, [Parameter(Mandatory)]$Principal)
    if (-not (Get-Command Test-DuneRoutePrincipalAccess -ErrorAction SilentlyContinue)) { return ([string]$Principal.type -ne 'linked-player') }
    return [bool](Test-DuneRoutePrincipalAccess -Route $Route -Principal $Principal)
}

# Initialize the WebSocket handler runspace pool. WS sessions can be
# long-lived (terminal, log streams) and would block the single-threaded
# HTTP main loop. Min=1 / Max=8 covers multiple terminals + ambient streams.
function Initialize-DuneWsPool {
    if ($script:DuneWsPool) { return }
    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $pool = [runspacefactory]::CreateRunspacePool(1, 8, $iss, $Host)
    $pool.Open()
    $script:DuneWsPool = $pool
}

# Fire-and-forget dispatch of a WebSocket handler scriptblock. The handler
# runs in a runspace from the pool — .NET types loaded into the AppDomain
# (Pty.Net, DuneServer.PtySink, WebSockets) are visible, but PS functions
# from main runspace's lib/*.ps1 are NOT. Pass any state via arguments.
function Invoke-DuneWsHandlerAsync {
    param(
        [Parameter(Mandatory)][scriptblock]$Handler,
        [Parameter(Mandatory)]$WebSocket,
        [Parameter(Mandatory)][hashtable]$RouteParams
    )
    Initialize-DuneWsPool
    $ps = [powershell]::Create()
    $ps.RunspacePool = $script:DuneWsPool
    [void]$ps.AddScript({
        param($handlerText, $ws, $routeParams)
        try {
            $h = [scriptblock]::Create($handlerText)
            & $h $ws $routeParams
        } catch {
            Write-Host "[ws-handler] $($_.Exception.Message)" -ForegroundColor Red
        } finally {
            try {
                if ($ws -and $ws.State -eq [System.Net.WebSockets.WebSocketState]::Open) {
                    $ws.CloseAsync(
                        [System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure,
                        'closing', [System.Threading.CancellationToken]::None
                    ).GetAwaiter().GetResult()
                }
            } catch {}
            try { $ws.Dispose() } catch {}
        }
    }).AddArgument($Handler.ToString()).AddArgument($WebSocket).AddArgument($RouteParams)
    [void]$ps.BeginInvoke()
}

# ---------- Named locks (issue #47) --------------------------------------------
#
# Once handlers run concurrently, two simultaneous read-modify-write mutations of
# the same resource (director.ini, config file, backup cron, on-demand CRD scale,
# installs) can clobber each other. Invoke-WithDuneLock serializes them by name.
#
# The registry MUST be a single object shared across every worker runspace, so it
# is created once in Initialize-DuneApiPool and injected into workers via the
# server context. Get-DuneLock lazily creates a per-name SemaphoreSlim under a
# SyncRoot monitor (synchronized hashtables make single ops atomic, but
# check-then-add is two ops and would otherwise race two locks into existence).

function Get-DuneLock {
    param([Parameter(Mandatory)][string]$Name)
    if (-not $script:DuneApiLockTable) {
        $script:DuneApiLockTable = [System.Collections.Hashtable]::Synchronized(@{})
    }
    $table = $script:DuneApiLockTable
    [System.Threading.Monitor]::Enter($table.SyncRoot)
    try {
        if (-not $table.ContainsKey($Name)) {
            $table[$Name] = [System.Threading.SemaphoreSlim]::new(1, 1)
        }
        return $table[$Name]
    } finally {
        [System.Threading.Monitor]::Exit($table.SyncRoot)
    }
}

function Invoke-WithDuneLock {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Script,
        [int]$TimeoutSec = 30
    )
    $sem = Get-DuneLock -Name $Name
    if (-not $sem.Wait($TimeoutSec * 1000)) {
        throw "Resource '$Name' is busy (timed out after ${TimeoutSec}s waiting for the lock)."
    }
    try { & $Script } finally { [void]$sem.Release() }
}

# ---------- API handler runspace pool (issue #47) ------------------------------

# Build the pool whose worker runspaces have every lib function + route handler
# available (same dot-source order as DuneServer.ps1). Each runspace pays the
# dot-source cost once (pooled, reused across requests). All Add-Type calls in
# those files are lazy (inside functions) so dot-sourcing has no AppDomain side
# effects beyond defining functions + harmless route re-registration.
function Initialize-DuneApiPool {
    param([string]$ServerDir = $script:DuneServerDir)
    if ($script:DuneApiPool) { return }
    if (-not $ServerDir -or -not (Test-Path -LiteralPath $ServerDir)) {
        throw "Initialize-DuneApiPool: server dir not found ('$ServerDir')."
    }

    # Shared cross-runspace coordination objects (created ONCE).
    $script:DuneApiGate      = [System.Threading.SemaphoreSlim]::new($script:DuneApiMax, $script:DuneApiMax)
    $script:DunePortalLoginGate = [System.Threading.SemaphoreSlim]::new(2, 2)
    $script:DuneApiInFlight  = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    if (-not $script:DuneApiLockTable) {
        $script:DuneApiLockTable = [System.Collections.Hashtable]::Synchronized(@{})
    }
    $cursorSecret = $null
    if (Get-Command Get-DuneApiCursorSecret -ErrorAction SilentlyContinue) {
        $cursorSecret = Get-DuneApiCursorSecret
    }

    # Immutable snapshot of the main-runspace $script: vars that route handlers
    # read but that are set by DuneServer.ps1's bootstrap / Start-DuneHttpServer
    # (i.e. NOT defined by dot-sourcing the lib files). Everything else the
    # handlers use is defined per-runspace by the startup dot-sources.
    $script:DuneApiCtx = @{
        Token         = $script:DuneToken
        PrefixUrl     = $script:DunePrefixUrl
        Listener      = $script:DuneListener
        DistRoot      = $script:DuneDistRoot
        ToolVersion   = $script:DuneToolVersion
        BuildMetadataPresent = [bool]$script:DuneBuildMetadataPresent
        BuildCommit   = [string]$script:DuneBuildCommit
        BuildPrerelease = [bool]$script:DuneBuildPrerelease
        BuildTag      = [string]$script:DuneBuildTag
        PwshExe       = $script:PwshExe
        MainScript    = $script:MainScript
        AppDir        = $script:AppDir
        ServerDir     = $ServerDir
        LogPath       = $script:DuneLogPath
        IsCompiledExe = $script:DuneIsCompiledExe
        LockTable     = $script:DuneApiLockTable
        CursorSecret  = $cursorSecret
        PlatformSnapshotState = $script:DunePlatformSnapshotState
    }

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $duneLog = Join-Path $ServerDir 'lib\DuneLog.ps1'
    if (Test-Path -LiteralPath $duneLog) { [void]$iss.StartupScripts.Add($duneLog) }
    # Bootstrap.ps1 must load BEFORE the alphabetical lib loop so the
    # Read-Config shim + Db-Postgres dot-source are in place by the time
    # BackupSchedule.ps1, Broadcast.ps1, etc. are sourced (they call into
    # Invoke-V6Ssh, Get-V6SshKeyPath, and friends at load time).
    $bootstrap = Join-Path $ServerDir 'lib\Bootstrap.ps1'
    if (Test-Path -LiteralPath $bootstrap) { [void]$iss.StartupScripts.Add($bootstrap) }
    [void]$iss.StartupScripts.Add((Join-Path $ServerDir 'HttpServer.ps1'))
    $libDir = Join-Path $ServerDir 'lib'
    if (Test-Path -LiteralPath $libDir) {
        foreach ($f in (Get-ChildItem -Path $libDir -Filter '*.ps1' | Sort-Object Name)) {
            if ($f.Name -ieq 'DuneLog.ps1')   { continue }
            if ($f.Name -ieq 'Bootstrap.ps1') { continue }
            [void]$iss.StartupScripts.Add($f.FullName)
        }
    }
    $routesDir = Join-Path $ServerDir 'routes'
    if (Test-Path -LiteralPath $routesDir) {
        foreach ($f in (Get-ChildItem -Path $routesDir -Filter '*.ps1' | Sort-Object Name)) {
            [void]$iss.StartupScripts.Add($f.FullName)
        }
    }

    # One warm worker is enough for the first dashboard request. Additional
    # workers are created on demand, avoiding a second full startup-script load
    # before the listener begins accepting requests.
    $pool = [runspacefactory]::CreateRunspacePool(1, $script:DuneApiMax, $iss, $Host)
    $pool.Open()
    $script:DuneApiPool = $pool
    if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
        Write-DuneLog "API handler pool ready (1..$($script:DuneApiMax) runspaces)"
    }
}

# Reclaim a gate permit exactly once, no matter which thread gets here first
# (worker finally, or the main-loop sweep). Double-release would over-count the
# SemaphoreSlim and throw, so guard with a one-shot flag under a monitor.
function Complete-DuneApiRelease {
    param([Parameter(Mandatory)]$Release)
    try {
        [System.Threading.Monitor]::Enter($Release)
        if (-not $Release.Done) {
            $Release.Done = $true
            if ($Release.LoginGate) { [void]$Release.LoginGate.Release() }
            if ($Release.Gate) { [void]$Release.Gate.Release() }
        }
    } catch {
    } finally {
        try { [System.Threading.Monitor]::Exit($Release) } catch {}
    }
}

# Fire-and-forget dispatch of one /api handler onto the pool. The listener
# thread has already done the (fast, CPU-only) token check + route match; the
# worker reads/parses the body (off the accept loop, so a slow upload can't stall
# it) and runs the handler. The worker ALWAYS closes the response so a failed or
# throwing handler never leaves the client hanging.
function Invoke-DuneApiHandlerAsync {
    param(
        [Parameter(Mandatory)][scriptblock]$Handler,
        [Parameter(Mandatory)]$Request,
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)][hashtable]$RouteParams
    )

    $loginGate = $null
    $requestPath = ''
    try { $requestPath = [string]$Request.Url.AbsolutePath } catch {}
    if ($requestPath -eq '/api/portal-auth/login') {
        $loginGate = $script:DunePortalLoginGate
        if (-not $loginGate -or -not $loginGate.Wait(0)) {
            try { Write-DuneError -Response $Response -Status 429 -Message 'Too many login attempts. Try again shortly.' } catch {}
            return
        }
    }

    # Saturation guard: never queue behind a full pool. If every permit is held
    # (e.g. many hung SSH calls during a VM outage) answer 503 immediately so the
    # UI gets a fast, honest error instead of an unbounded wait.
    if (-not $script:DuneApiGate.Wait(0)) {
        if ($loginGate) { [void]$loginGate.Release() }
        try { Write-DuneError -Response $Response -Status 503 -Message 'Server busy: handler pool saturated. Try again shortly.' } catch {}
        # Remote portal audit (issue #74): saturation on a remote write
        # never reaches the worker's finally block, so log here.
        try {
            if ($RouteParams -and $RouteParams.ContainsKey('remoteEmail') -and $RouteParams.remoteEmail) {
                $m = ''; try { $m = [string]$Request.HttpMethod } catch {}
                if ($m -and $m -ne 'GET' -and $m -ne 'HEAD') {
                    $p = ''; try { $p = [string]$Request.Url.AbsolutePath } catch {}
                    Write-DuneRemoteAudit -Role ([string]$RouteParams.remoteRole) -Email ([string]$RouteParams.remoteEmail) -Method $m -Path $p -Status 503 -Note 'pool-saturated'
                }
            }
        } catch {}
        return
    }

    $release = [pscustomobject]@{ Gate = $script:DuneApiGate; LoginGate = $loginGate; Done = $false }

    $ps = [powershell]::Create()
    $ps.RunspacePool = $script:DuneApiPool
    [void]$ps.AddScript({
        param($handlerText, $req, $res, $routeParams, $ctx, $release)
        try {
            # Inject main-runspace server context into BOTH scopes. Functions
            # defined by the startup dot-sources read these as $script:X (which,
            # for a dot-sourced top-level scope, resolves to global); we set both
            # to be unambiguous. Done per-invocation AFTER startup scripts ran so
            # HttpServer.ps1's own `$script:DuneToken = ''` init can't clobber it.
            foreach ($pair in @(
                ,@('DuneToken',        $ctx.Token)
                ,@('DunePrefixUrl',    $ctx.PrefixUrl)
                ,@('DuneListener',     $ctx.Listener)
                ,@('DuneDistRoot',     $ctx.DistRoot)
                ,@('DuneToolVersion',  $ctx.ToolVersion)
                ,@('DuneBuildMetadataPresent', $ctx.BuildMetadataPresent)
                ,@('DuneBuildCommit',  $ctx.BuildCommit)
                ,@('DuneBuildPrerelease', $ctx.BuildPrerelease)
                ,@('DuneBuildTag',     $ctx.BuildTag)
                ,@('PwshExe',          $ctx.PwshExe)
                ,@('MainScript',       $ctx.MainScript)
                ,@('AppDir',           $ctx.AppDir)
                ,@('DuneServerDir',    $ctx.ServerDir)
                ,@('DuneLogPath',      $ctx.LogPath)
                ,@('DuneIsCompiledExe',$ctx.IsCompiledExe)
                ,@('DuneApiLockTable', $ctx.LockTable)
                ,@('DuneApiCursorSecret', $ctx.CursorSecret)
                ,@('DunePlatformSnapshotState', $ctx.PlatformSnapshotState)
            )) {
                Set-Variable -Name $pair[0] -Value $pair[1] -Scope Global -ErrorAction SilentlyContinue
                Set-Variable -Name $pair[0] -Value $pair[1] -Scope Script -ErrorAction SilentlyContinue
            }

            # Read + parse the request body here (off the listener thread).
            $body = $null
            if ($req.HasEntityBody) {
                if ($req.ContentLength64 -gt 26214400) {   # 25 MB hard cap
                    Write-DuneError -Response $res -Status 413 -Message 'Request body too large.'
                    return
                }
                $reader = [System.IO.StreamReader]::new($req.InputStream, $req.ContentEncoding)
                try { $raw = $reader.ReadToEnd() } finally { $reader.Dispose() }
                if ($raw -and $req.ContentType -like 'application/json*') {
                    $body = ConvertFrom-DuneRequestJson -Raw $raw
                } else {
                    $body = $raw
                }
            }

            $method = [string]$req.HttpMethod
            $path = [string]$req.Url.AbsolutePath
            if ($method -notin @('GET', 'HEAD') -and
                $path -notin @('/api/db/world-restart/rollback', '/api/db/world-restart/research-rollback') -and
                (Get-Command Test-DuneWorldRestartMaintenanceActive -ErrorAction SilentlyContinue) -and
                (Test-DuneWorldRestartMaintenanceActive)) {
                Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
                return
            }

            $h = [scriptblock]::Create($handlerText)
            $invoke = {
                if ([string]$routeParams.requestPrincipal.type -eq 'linked-player' -and
                    -not (Test-DunePlayerRequestAccess -Request $req -Response $res -RouteParams $routeParams -Body $body)) { return }
                & $h $req $res $routeParams $body
            }
            $admitted = Invoke-DuneWorldRestartAdmission -Method $method -Path $path -Action $invoke
            if ($admitted -is [System.Collections.IDictionary] -and $admitted.blocked) {
                Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
            }
        } catch {
            # Off-thread failure: best-effort 500. If the handler already started
            # the response this throws and is swallowed; the finally still closes.
            try {
                $res.StatusCode = 500
                $bytes = [System.Text.Encoding]::UTF8.GetBytes("Server error: $($_.Exception.Message)")
                $res.OutputStream.Write($bytes, 0, $bytes.Length)
            } catch {}
            try {
                if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
                    Write-DuneLog "api-handler error: $($_.Exception.Message)" 'ERROR'
                }
            } catch {}
        } finally {
            try { $res.OutputStream.Close() } catch {}
            # Remote portal audit log (issue #74): when this worker handled
            # a write (non-GET) /api/remote/* request, append one line with
            # the final status code. Reads are NOT audit-logged. Listener-
            # thread denials (401/403/503) are logged in Invoke-DuneContext
            # directly because the worker never starts for those.
            try {
                if ($routeParams -and $routeParams.ContainsKey('remoteEmail') -and $routeParams.remoteEmail) {
                    $m = ''
                    try { $m = [string]$req.HttpMethod } catch {}
                    if ($m -and $m -ne 'GET' -and $m -ne 'HEAD') {
                        $p = ''
                        try { $p = [string]$req.Url.AbsolutePath } catch {}
                        $sc = 0
                        try { $sc = [int]$res.StatusCode } catch {}
                        if (Get-Command Write-DuneRemoteAudit -ErrorAction SilentlyContinue) {
                            Write-DuneRemoteAudit -Role ([string]$routeParams.remoteRole) -Email ([string]$routeParams.remoteEmail) -Method $m -Path $p -Status $sc
                        }
                    }
                }
            } catch {}
            try { $res.Close() } catch {}
            # Centralized, monitor-guarded release covers both the general API
            # permit and the login-specific permit exactly once. The main-loop
            # completion sweep calls the same helper defensively.
            Complete-DuneApiRelease -Release $release
        }
    }).AddArgument($Handler.ToString()).AddArgument($Request).AddArgument($Response).AddArgument($RouteParams).AddArgument($script:DuneApiCtx).AddArgument($release)

    try {
        $handle = $ps.BeginInvoke()
        [void]$script:DuneApiInFlight.Add([pscustomobject]@{ Ps = $ps; Handle = $handle; Release = $release })
    } catch {
        # Couldn't even start the pipeline — reclaim the permit and answer now so
        # the client isn't left hanging on a request we never ran.
        Complete-DuneApiRelease -Release $release
        try { $ps.Dispose() } catch {}
        try { Write-DuneError -Response $Response -Status 503 -Message 'Server busy: could not dispatch handler.' } catch {}
    }
}

# Reap finished worker pipelines: EndInvoke + Dispose, and defensively reclaim
# any permit a worker somehow failed to release (e.g. an aborted runspace).
# Called each iteration of the accept loop and during shutdown. Per-entry
# try/catch so one faulted EndInvoke can't abort the whole sweep.
function Clear-DuneApiCompleted {
    if (-not $script:DuneApiInFlight) { return }
    $done = @()
    foreach ($e in @($script:DuneApiInFlight.ToArray())) {
        if ($e.Handle -and $e.Handle.IsCompleted) { $done += $e }
    }
    foreach ($e in $done) {
        try { [void]$e.Ps.EndInvoke($e.Handle) } catch {}
        try { $e.Ps.Dispose() } catch {}
        Complete-DuneApiRelease -Release $e.Release
        try { [void]$script:DuneApiInFlight.Remove($e) } catch {}
    }
}

# ---------- Responses ----------------------------------------------------------

# Parse incoming JSON request body into a [hashtable] that works on both
# Windows PowerShell 5.1 (no -AsHashtable) and PowerShell 7+. Falls back to
# the raw string on parse failure so callers can still inspect it.
function ConvertFrom-DuneRequestJson {
    param([Parameter(Mandatory)][string]$Raw)
    if (-not $Raw -or -not $Raw.Trim()) { return $null }
    # PS 7+: prefer -AsHashtable when available.
    $hasAsHashtable = (Get-Command ConvertFrom-Json).Parameters.ContainsKey('AsHashtable')
    if ($hasAsHashtable) {
        try { return ($Raw | ConvertFrom-Json -AsHashtable) } catch { return $Raw }
    }
    # PS 5.1: parse to PSCustomObject, then convert recursively to [hashtable].
    try {
        $obj = $Raw | ConvertFrom-Json
        return (ConvertTo-DuneHashtable -InputObject $obj)
    } catch {
        return $Raw
    }
}

function ConvertTo-DuneHashtable {
    param($InputObject)
    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $out = @{}
        foreach ($k in $InputObject.Keys) { $out[[string]$k] = ConvertTo-DuneHashtable $InputObject[$k] }
        return $out
    }
    if ($InputObject -is [System.Management.Automation.PSCustomObject]) {
        $out = @{}
        foreach ($p in $InputObject.PSObject.Properties) { $out[$p.Name] = ConvertTo-DuneHashtable $p.Value }
        return $out
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [string])) {
        return ,@($InputObject | ForEach-Object { ConvertTo-DuneHashtable $_ })
    }
    return $InputObject
}

function Write-DuneJson {
    param(
        [Parameter(Mandatory)] $Response,
        [Parameter(Mandatory)] $Body,
        [int]$Status = 200
    )
    $Response.StatusCode = $Status
    $Response.ContentType = 'application/json; charset=utf-8'
    $Response.Headers['Cache-Control'] = 'no-store'
    $json  = if ($null -eq $Body) { 'null' } else { $Body | ConvertTo-Json -Depth 12 -Compress }
    if ($Response.PSObject.Properties['DunePlayerResponse'] -and $Response.DunePlayerResponse) {
        $json = Protect-DunePlayerResponseJson -Json $json
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.OutputStream.Close()
}

function Write-DuneError {
    param($Response, [int]$Status, [string]$Message)
    Write-DuneJson -Response $Response -Status $Status -Body @{ error = $Message }
}

function Write-DuneFile {
    param(
        $Response,
        [string]$Path,
        # When set, treat the file as the remote-portal index.html and
        # string-replace the <!-- DUNE_REMOTE_BOOTSTRAP --> marker with a
        # tiny <script> tag that exposes the per-launch DuneToken to the
        # remote SPA. Issue #74: this is how the SPA gets the token without
        # the user having to paste it on a phone.
        [switch]$InjectRemoteToken,
        # Inject this specific token instead of the per-launch DuneToken. Used by
        # the magic-link path (public Funnel browser portal) to inject the STABLE
        # remote token so the SPA keeps authenticating across server restarts.
        [string]$TokenOverride
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Write-DuneError -Response $Response -Status 404 -Message 'Not found'
        return
    }
    $Response.StatusCode  = 200
    $Response.ContentType = Get-DuneMimeType $Path

    # Cache hashed assets aggressively, anything else not at all.
    if ($Path -match '\\assets\\.+\-[A-Za-z0-9_-]{6,}\.(?:js|css|woff2?|png|jpg|svg)$' -or $Path -match '[\\/]item-icons[\\/][a-f0-9]{20}\.webp$') {
        $Response.Headers['Cache-Control'] = 'public, max-age=31536000, immutable'
    } else {
        $Response.Headers['Cache-Control'] = 'no-cache'
    }

    if ($InjectRemoteToken) {
        # index.html is small (~1 KB); read it as text, do the replacement,
        # then emit UTF-8 bytes. Never cached (we already set no-cache above).
        $html = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        $injTok = if ($TokenOverride) { $TokenOverride } else { $script:DuneToken }
        $tokenLiteral = if ($injTok) { ($injTok -replace '"','\"') } else { '' }
        $script = '<script>window.__duneRemoteToken="' + $tokenLiteral + '";</script>'
        $html = $html -replace '<!--\s*DUNE_REMOTE_BOOTSTRAP\s*-->', $script
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($html)
        $Response.ContentLength64 = $bytes.Length
        $Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $Response.OutputStream.Close()
        return
    }

    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $Response.ContentLength64 = $stream.Length
        $stream.CopyTo($Response.OutputStream)
    } finally {
        $stream.Dispose()
        $Response.OutputStream.Close()
    }
}

# ---------- Static SPA serving -------------------------------------------------

function Resolve-DuneStaticPath {
    param([string]$UrlPath)
    if ([string]::IsNullOrEmpty($UrlPath) -or $UrlPath -eq '/') {
        return (Join-Path $script:DuneDistRoot 'index.html')
    }
    $rel = $UrlPath.TrimStart('/')
    if ($rel.Contains('..')) { return $null }
    $full = Join-Path $script:DuneDistRoot $rel
    $normalized = [System.IO.Path]::GetFullPath($full)
    $rootNorm   = [System.IO.Path]::GetFullPath($script:DuneDistRoot)
    if (-not $normalized.StartsWith($rootNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $null
    }
    return $normalized
}

# ---------- Token --------------------------------------------------------------

function Test-DuneLegacyCloudflareLaunchTokenRequest {
    param($Request)

    # Only the full portal receives the per-launch token after a verified
    # Cloudflare Access browser request. Do not treat native service-token,
    # Tailscale bridge, or genuine desktop traffic as this legacy browser path.
    $email = ''
    try { $email = [string]$Request.Headers['Cf-Access-Authenticated-User-Email'] } catch {}
    if (-not $email) { return $false }
    return -not (Test-DuneLocalOnlyRequest -Request $Request)
}

function Test-DuneToken {
    param($Request)
    $hdr = $Request.Headers['X-Dune-Token']
    if (-not $hdr) { $hdr = $Request.QueryString['t'] }

    # Per-launch token (desktop portal + local API). Empty == dev-mode escape hatch.
    if ([string]::IsNullOrEmpty($script:DuneToken)) { return $true }
    if ($hdr -eq $script:DuneToken) {
        if (Test-DuneLegacyCloudflareLaunchTokenRequest -Request $Request) {
            try {
                if (-not (Test-DuneLegacyCloudflarePortalEnabled)) { return $false }
            } catch {
                return $false
            }
        }
        return $true
    }

    # Permanent remote token (the paired mobile app / friend magic link). The
    # per-launch token rotates every start, so the phone holds this stable one
    # instead. Loaded once and cached in this (main-loop) runspace.
    if ([string]::IsNullOrEmpty($script:DuneRemoteToken)) {
        try {
            if (Get-Command Get-DuneRemoteToken -ErrorAction SilentlyContinue) {
                $script:DuneRemoteToken = [string](Get-DuneRemoteToken)
            }

        } catch {}
    }
    if (-not [string]::IsNullOrEmpty($script:DuneRemoteToken) -and $hdr -eq $script:DuneRemoteToken) {
        return $true
    }
    return $false
}

function Test-DuneLaunchToken {
    param($Request)
    if ([string]::IsNullOrEmpty($script:DuneToken)) { return $true }
    $provided = ''
    try { $provided = [string]$Request.Headers['X-Dune-Token'] } catch {}
    if (-not $provided) {
        try { $provided = [string]$Request.QueryString['t'] } catch {}
    }
    return ($provided -eq $script:DuneToken)
}

function Test-DuneAccountModeLaunchAccess {
    param($Request)
    if (-not (Test-DuneLaunchToken -Request $Request)) { return $false }
    if (Test-DuneLocalOnlyRequest -Request $Request) { return $true }
    try {
        $cloudflare = Test-DuneRemoteRequest -Request $Request
        return [bool]$cloudflare.ok
    } catch {
        return $false
    }
}

# ---------- Main loop ----------------------------------------------------------

function Start-DuneHttpServer {
    param(
        [Parameter(Mandatory)][string]$DistRoot,
        [int]$PreferredPort = 47823,
        [string]$Token = ''
    )

    $script:DuneDistRoot = (Resolve-Path -LiteralPath $DistRoot).Path
    $script:DuneToken    = $Token

    # Find a free port starting at $PreferredPort.
    $port = $PreferredPort
    $listener = $null
    while ($port -lt ($PreferredPort + 50)) {
        try {
            $l = [System.Net.HttpListener]::new()
            $prefix = "http://127.0.0.1:$port/"
            $l.Prefixes.Add($prefix)
            $l.Start()
            $listener = $l
            $script:DunePrefixUrl = $prefix
            break
        } catch {
            try { $l.Close() } catch {}
            $port++
        }
    }
    if (-not $listener) {
        throw "Could not bind HTTP listener in range $PreferredPort..$($PreferredPort + 49)"
    }
    $script:DuneListener = $listener
    if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
        Write-DuneLog "HTTP listening on $script:DunePrefixUrl"
    } else {
        Write-Host "[dune-http] Listening on $script:DunePrefixUrl" -ForegroundColor Cyan
    }

    # Persist actual URL (with token) for external tools.
    $actualUrl = if ($Token) { "{0}?t={1}" -f $script:DunePrefixUrl, [Uri]::EscapeDataString($Token) } else { $script:DunePrefixUrl }
    try {
        $stateDir = Join-Path $env:LOCALAPPDATA 'DuneServer'
        if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
        Set-Content -LiteralPath (Join-Path $stateDir 'last-url.txt') -Value $actualUrl -Encoding UTF8 -Force
    } catch { }

    # Link the app-window + console lifecycle to this listener now that it's
    # bound: closing the app window stops the server, and apply the user's
    # chosen console presentation (minimized vs. system tray). No-op in
    # browser-fallback mode (nothing to watch).
    if (Get-Command Start-DuneConsoleLifecycle -ErrorAction SilentlyContinue) {
        try { Start-DuneConsoleLifecycle -Listener $listener } catch {
            if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
                Write-DuneLog "Console lifecycle init failed: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    # Build the /api handler pool now that the listener is bound and all the
    # main-runspace context vars are set. If it fails for any reason, fall back
    # to the legacy inline dispatch so the server still works (just single
    # threaded) rather than not starting at all.
    $script:DuneApiPoolEnabled = $false
    try {
        Initialize-DuneApiPool -ServerDir $script:DuneServerDir
        $script:DuneApiPoolEnabled = $true
    } catch {
        if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
            Write-DuneLog "API handler pool init failed; falling back to inline dispatch: $($_.Exception.Message)" 'WARN'
        }
    }

    $httpReady = [Threading.ManualResetEventSlim]::new($false)
    if (Get-Command Start-DuneUsageCountReporter -ErrorAction SilentlyContinue) {
        try { Start-DuneUsageCountReporter -ServerDir $script:DuneServerDir -HttpReady $httpReady } catch {}
    }
    if (-not ((Get-Command Test-DuneSoloInstallation -ErrorAction SilentlyContinue) -and (Test-DuneSoloInstallation)) -and (Get-Command Start-DunePlatformCacheStartup -ErrorAction SilentlyContinue)) {
        try {
            [void](Start-DunePlatformCacheStartup -ServerDir $script:DuneServerDir -HttpReady $httpReady)
        } catch {
            Write-DuneLog "Platform cache background startup could not be queued: $($_.Exception.Message)" 'WARN'
        }
    }

    # Launch the in-process scheduled-restart loop. It lives in this process, so
    # it only fires while DST is open and running (the UI states this). Failure
    # to start must not block the server from accepting requests.
    if (-not ((Get-Command Test-DuneSoloInstallation -ErrorAction SilentlyContinue) -and (Test-DuneSoloInstallation)) -and (Get-Command Start-DuneRestartScheduler -ErrorAction SilentlyContinue)) {
        try { Start-DuneRestartScheduler -ServerDir $script:DuneServerDir -HttpReady $httpReady } catch {
            if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
                Write-DuneLog "restart scheduler launch failed: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    try {
        while ($listener.IsListening) {
            # Reap finished worker pipelines from the previous wait.
            try { Clear-DuneApiCompleted } catch {}
            try {
                $ctxTask = $listener.GetContextAsync()
                if (-not $httpReady.IsSet) {
                    $httpReady.Set()
                    if (Get-Command Write-DuneStartupLog -ErrorAction SilentlyContinue) {
                        Write-DuneStartupLog 'HTTP accept loop ready'
                    }
                }
                $ctx = $ctxTask.GetAwaiter().GetResult()
            } catch [System.Net.HttpListenerException] {
                break  # Listener was Stop()ed externally (e.g., tray Quit)
            } catch [System.ObjectDisposedException] {
                break
            } catch {
                if (-not $listener.IsListening) { break }
                throw
            }
            try {
                Invoke-DuneContext -Ctx $ctx
            } catch {
                try {
                    $ctx.Response.StatusCode = 500
                    $msg = "Server error: $($_.Exception.Message)"
                    $bytes = [System.Text.Encoding]::UTF8.GetBytes($msg)
                    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
                    $ctx.Response.OutputStream.Close()
                } catch {}
                if (Get-Command Write-DuneLog -ErrorAction SilentlyContinue) {
                    Write-DuneLog "request handler error: $($_.Exception.Message)" 'ERROR'
                } else {
                    Write-Host "[dune-http] $($_.Exception.Message)" -ForegroundColor Red
                }
            }
        }
    } finally {
        $backgroundStopped = $true
        if (Get-Command Stop-DunePlatformCacheStartup -ErrorAction SilentlyContinue) {
            if ($script:DunePlatformStartupWorker) {
                try {
                    $backgroundStopped = (Stop-DunePlatformCacheStartup) -and $backgroundStopped
                } catch {
                    $backgroundStopped = $false
                    Write-DuneLog "Platform cache shutdown failed: $($_.Exception.Message)" 'WARN'
                }
            }
        }
        if (Get-Command Stop-DuneRestartScheduler -ErrorAction SilentlyContinue) {
            try {
                $backgroundStopped = (Stop-DuneRestartScheduler) -and $backgroundStopped
            } catch {
                $backgroundStopped = $false
                Write-DuneLog "Restart scheduler shutdown failed: $($_.Exception.Message)" 'WARN'
            }
        }
        if (Get-Command Stop-DuneUsageCountReporter -ErrorAction SilentlyContinue) {
            try { Stop-DuneUsageCountReporter } catch {}
        }
        if ($backgroundStopped) { $httpReady.Dispose() }
        # Wait briefly for in-flight handlers to finish, then reap + tear down.
        try {
            $deadline = (Get-Date).AddSeconds(5)
            while ($script:DuneApiInFlight -and $script:DuneApiInFlight.Count -gt 0 -and (Get-Date) -lt $deadline) {
                Clear-DuneApiCompleted
                if ($script:DuneApiInFlight.Count -gt 0) { Start-Sleep -Milliseconds 100 }
            }
        } catch {}
        try { $listener.Stop() } catch { }
        try { $listener.Close() } catch { }
    }
}

function Stop-DuneHttpServer {
    if ($script:DuneListener) {
        try { $script:DuneListener.Stop() } catch {}
        try { $script:DuneListener.Close() } catch {}
        $script:DuneListener = $null
    }
    if ($script:DuneWsPool) {
        try { $script:DuneWsPool.Close() } catch {}
        try { $script:DuneWsPool.Dispose() } catch {}
        $script:DuneWsPool = $null
    }
    if ($script:DuneApiPool) {
        try { Clear-DuneApiCompleted } catch {}
        try { $script:DuneApiPool.Close() } catch {}
        try { $script:DuneApiPool.Dispose() } catch {}
        $script:DuneApiPool = $null
    }
}

function Get-DuneServerUrl {
    if (-not $script:DunePrefixUrl) { return $null }
    if ([string]::IsNullOrEmpty($script:DuneToken)) { return $script:DunePrefixUrl }
    return ("{0}?t={1}" -f $script:DunePrefixUrl, [Uri]::EscapeDataString($script:DuneToken))
}

function Invoke-DuneContext {
    param($Ctx)
    $req = $Ctx.Request
    $res = $Ctx.Response
    $rawPath = $req.Url.AbsolutePath
    $method  = $req.HttpMethod
    $requestId = if (Get-Command New-DuneRequestId -ErrorAction SilentlyContinue) {
        New-DuneRequestId
    } else {
        [guid]::NewGuid().ToString('N')
    }
    try { $res.Headers['X-Dune-Request-Id'] = $requestId } catch {}

    # WebSocket upgrades — dispatched onto a runspace pool so the main loop
    # can keep accepting HTTP requests while the WS session runs.
    if ($req.IsWebSocketRequest) {
        if ((Get-DuneSelectedNextGenWorld -Request $req) -and $rawPath -cne '/ws/terminal') {
            $res.StatusCode = 409
            $res.OutputStream.Close()
            return
        }
        $wsAllowed = $false
        $accountMode = $false
        $sessionAuth = $null
        try { $accountMode = [bool](Test-DunePortalAccountModeEnabled) } catch {}
        if ($accountMode) {
            $wsAllowed = Test-DuneAccountModeLaunchAccess -Request $req
            if (-not $wsAllowed) {
                try { $sessionAuth = Get-DunePortalSessionAuth -Request $req } catch {}
                $wsAllowed = [bool]($sessionAuth -and $sessionAuth.ok -and -not $sessionAuth.mustChangePassword)
                if ($wsAllowed -and -not (Test-DunePortalRequestOrigin -Request $req)) { $wsAllowed = $false }
            }
        } else {
            $wsAllowed = Test-DuneToken -Request $req
        }
        if (-not $wsAllowed) {
            $res.StatusCode = 401
            $res.OutputStream.Close()
            return
        }
        if ((Get-Command Test-DuneSoloInstallation -ErrorAction SilentlyContinue) -and (Test-DuneSoloInstallation)) {
            Write-DuneError -Response $res -Status 409 -Message 'Dedicated-server connections require the Self-Hosted + Solo installation.'
            return
        }
        foreach ($r in $script:DuneWsRoutes) {
            $m = $r.Regex.Match($rawPath)
            if ($m.Success) {
                if ($r.LocalOnly) {
                    $remote = $null
                    try { $remote = $req.RemoteEndPoint.Address } catch {}
                    $isLoopback = $false
                    if ($remote) {
                        try { $isLoopback = [System.Net.IPAddress]::IsLoopback($remote) } catch { $isLoopback = $false }
                    }
                    # SECURITY: the mobile/remote bridge and the tunnel transport
                    # both connect from 127.0.0.1, so RemoteEndPoint alone marks a
                    # TUNNELED request as loopback and would wrongly allow it.
                    # Any Cloudflare / proxy edge header means the request arrived
                    # through the tunnel (never present on a genuine host-local
                    # request), so treat it as NON-local regardless of the socket
                    # address. Keeps the free-form Terminal host-only even though
                    # the full dashboard is now reachable remotely.
                    $isTunneled = $false
                    foreach ($h in @('Cf-Access-Authenticated-User-Email','Cf-Ray','Cf-Connecting-Ip','X-Forwarded-For','X-Forwarded-Proto')) {
                        try { if ($req.Headers[$h]) { $isTunneled = $true; break } } catch {}
                    }
                    if ((-not $isLoopback) -or $isTunneled) {
                        Write-Host "[ws] 403 local-only path '$rawPath' from $remote (tunneled=$isTunneled)" -ForegroundColor Yellow
                        $res.StatusCode = 403
                        $res.OutputStream.Close()
                        return
                    }
                }
                $routeParams = @{}
                foreach ($g in $r.Regex.GetGroupNames()) {
                    if ($g -notmatch '^\d+$') { $routeParams[$g] = $m.Groups[$g].Value }
                }
                $isLocalRequest = Test-DuneLocalOnlyRequest -Request $req
                $wsAuthentication = if ($accountMode) { 'portal-session-or-launch-token' } else { 'token' }
                $wsPrincipal = New-DuneDispatchPrincipal `
                    -Request $req `
                    -IsLocalRequest $isLocalRequest `
                    -AccountMode $accountMode `
                    -LaunchAccess $wsAllowed `
                    -PortalSessionAuth $sessionAuth `
                    -Authentication $wsAuthentication
                if (-not (Test-DuneDispatchPrincipalAccess -Route $r -Principal $wsPrincipal)) {
                    $res.StatusCode = 403
                    $res.OutputStream.Close()
                    return
                }
                Add-DuneRouteContractContext -Route $r -RouteParams $routeParams -Principal $wsPrincipal -RequestId $requestId
                try {
                    $wsTask = $Ctx.AcceptWebSocketAsync([NullString]::Value)
                    $wsCtx  = $wsTask.GetAwaiter().GetResult()
                } catch {
                    Write-Host "[ws] accept failed: $($_.Exception.Message)" -ForegroundColor Red
                    return
                }
                Invoke-DuneWsHandlerAsync -Handler $r.Handler -WebSocket $wsCtx.WebSocket -RouteParams $routeParams
                return
            }
        }
        $res.StatusCode = 404
        $res.OutputStream.Close()
        return
    }

    # ---------- Remote portal (issue #74) ------------------------------------
    # Two distinct surfaces gated by Cloudflare Access:
    #   /api/remote/*  — JSON API, requires CF Access header + ACL match
    #                    AND DuneToken (defense in depth).
    #   /remote/*      — SPA HTML/assets, requires CF Access header + ACL.
    #                    Token reaches the SPA via index.html injection.
    # All other /api/* and /api/remote-access/* fall through to the
    # standard DuneToken gate below.
    $isRemoteApi = $rawPath.StartsWith('/api/remote/')
    $isRemoteSpa = $rawPath.StartsWith('/remote/') -or $rawPath -eq '/remote'
    if ($isRemoteApi -or $isRemoteSpa) {
        $legacyRemoteEnabled = $false
        try { $legacyRemoteEnabled = [bool](Test-DuneLegacyCloudflarePortalEnabled) } catch {}
        $accountMode = $false
        try { $accountMode = [bool](Test-DunePortalAccountModeEnabled) } catch {}
        if (-not $legacyRemoteEnabled -or $accountMode) {
            Write-DuneError -Response $res -Status 404 -Message 'Not found.'
            return
        }
        $auth = $null
        try { $auth = Test-DuneRemoteRequest -Request $req } catch {
            $auth = @{ ok = $false; status = 500; message = "Auth middleware error: $($_.Exception.Message)" }
        }
        if (-not $auth.ok) {
            $note = if ($auth.status -eq 401) { 'auth-required' } elseif ($auth.status -eq 403) { 'not-authorized' } else { 'auth-error' }
            $emailHdr = ''
            try { $emailHdr = ($req.Headers['Cf-Access-Authenticated-User-Email']) } catch {}
            try {
                Write-DuneRemoteAudit -Role '-' -Email $emailHdr -Method $method -Path $rawPath -Status $auth.status -Note $note
            } catch {}
            Write-DuneError -Response $res -Status $auth.status -Message $auth.message
            return
        }

        if ($isRemoteApi) {
            # /api/remote/* — also require the per-launch DuneToken (defense
            # in depth — a same-Windows-box attacker forging the CF header
            # still hits this wall because the token only lives in DST's RAM).
            if (-not (Test-DuneToken -Request $req)) {
                try { Write-DuneRemoteAudit -Role $auth.role -Email $auth.email -Method $method -Path $rawPath -Status 401 -Note 'token-missing' } catch {}
                Write-DuneError -Response $res -Status 401 -Message 'Invalid or missing token'
                return
            }
            foreach ($r in $script:DuneRoutes) {
                if ($r.Method -ne $method) { continue }
                $m = $r.Regex.Match($rawPath)
                if ($m.Success) {
                    if ($r.LocalOnly) {
                        Write-DuneError -Response $res -Status 403 -Message 'This API is available only from the host machine.'
                        return
                    }
                    $remotePrincipal = New-DuneDispatchPrincipal `
                        -Request $req `
                        -IsLocalRequest $false `
                        -AccountMode $false `
                        -LegacyRemoteAuth $auth `
                        -Authentication 'cloudflare-access-token'
                    if (-not (Test-DuneDispatchPrincipalAccess -Route $r -Principal $remotePrincipal)) {
                        Write-DuneError -Response $res -Status 403 -Message 'Capability access denied.'
                        return
                    }
                    $routeParams = @{}
                    foreach ($g in $r.Regex.GetGroupNames()) {
                        if ($g -notmatch '^\d+$') { $routeParams[$g] = $m.Groups[$g].Value }
                    }
                    $routeParams['remoteEmail'] = $auth.email
                    $routeParams['remoteRole']  = $auth.role
                    Add-DuneRouteContractContext -Route $r -RouteParams $routeParams -Principal $remotePrincipal -RequestId $requestId
                    if ((Get-Command Test-DuneSoloInstallation -ErrorAction SilentlyContinue) -and (Test-DuneSoloServerApiPath -Path $rawPath -Method $method) -and (Test-DuneSoloInstallation)) {
                        Write-DuneError -Response $res -Status 409 -Message 'Dedicated-server tools require the Self-Hosted + Solo installation.'
                        return
                    }
                    if (Test-DuneWorldRestartWriteBlocked -Method $method -Path $rawPath) {
                        Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
                        return
                    }
                    if ($script:DuneApiPoolEnabled -and -not $r.Inline) {
                        Invoke-DuneApiHandlerAsync -Handler $r.Handler -Request $req -Response $res -RouteParams $routeParams
                        return
                    }
                    $body = $null
                    if ($req.HasEntityBody) {
                        $reader = [System.IO.StreamReader]::new($req.InputStream, $req.ContentEncoding)
                        try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
                        if ($body -and $req.ContentType -like 'application/json*') {
                            $body = ConvertFrom-DuneRequestJson -Raw $body
                        }
                    }
                    $invoke = { & $r.Handler $req $res $routeParams $body }
                    $admitted = Invoke-DuneWorldRestartAdmission -Method $method -Path $rawPath -Action $invoke
                    if ($admitted -is [System.Collections.IDictionary] -and $admitted.blocked) {
                        Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
                    }
                    # Inline path also gets audit-logged for writes (the
                    # worker path is handled in Invoke-DuneApiHandlerAsync).
                    if ($method -ne 'GET' -and $method -ne 'HEAD') {
                        try { Write-DuneRemoteAudit -Role $auth.role -Email $auth.email -Method $method -Path $rawPath -Status ([int]$res.StatusCode) } catch {}
                    }
                    return
                }
            }
            try { Write-DuneRemoteAudit -Role $auth.role -Email $auth.email -Method $method -Path $rawPath -Status 404 -Note 'no-route' } catch {}
            Write-DuneError -Response $res -Status 404 -Message "No route for $method $rawPath"
            return
        }

        # /remote/* SPA serving (GET/HEAD only). Token injection happens in
        # Write-DuneFile when the served file is index.html.
        if ($method -ne 'GET' -and $method -ne 'HEAD') {
            Write-DuneError -Response $res -Status 405 -Message 'Method not allowed'
            return
        }
        $filePath = Resolve-DuneStaticPath -UrlPath $rawPath
        $serveIndex = $false
        if ($filePath -and (Test-Path -LiteralPath $filePath -PathType Leaf)) {
            $serveIndex = ($filePath -match '\\index\.html$')
            Write-DuneFile -Response $res -Path $filePath -InjectRemoteToken:$serveIndex
            return
        }
        # SPA fallback (client-side router URLs like /remote/maps) — serve
        # the SPA's index.html with the token injection.
        $indexPath = Join-Path $script:DuneDistRoot 'index.html'
        if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
            Write-DuneFile -Response $res -Path $indexPath -InjectRemoteToken
            return
        }
        Write-DuneError -Response $res -Status 404 -Message 'Static asset not found'
        return
    }

    # API routes
    if ($rawPath.StartsWith('/api/')) {
        $accountMode = $false
        try { $accountMode = [bool](Test-DunePortalAccountModeEnabled) } catch {}
        $publicPortalAuth = $rawPath -in @('/api/portal-auth/status', '/api/portal-auth/login')
        $portalSessionAuth = $null
        $launchAccess = $false
        $isLocalRequest = Test-DuneLocalOnlyRequest -Request $req

        $isPortalAuthBody = $rawPath.StartsWith('/api/portal-auth/') -or $rawPath.StartsWith('/api/remote-access/portal-account')
        if ($isPortalAuthBody -and $req.HasEntityBody -and
            ($req.ContentLength64 -lt 0 -or $req.ContentLength64 -gt 4096)) {
            Write-DuneError -Response $res -Status 413 -Message 'Request body too large.'
            return
        }

        if (-not $publicPortalAuth) {
            if ($accountMode) {
                $launchAccess = Test-DuneAccountModeLaunchAccess -Request $req
                try { $portalSessionAuth = Get-DunePortalSessionAuth -Request $req } catch { $portalSessionAuth = @{ ok = $false } }
                if (-not $launchAccess -and -not $portalSessionAuth.ok) {
                    Clear-DunePortalSessionCookie $res
                    Write-DuneError -Response $res -Status 401 -Message 'Authentication required.'
                    return
                }
                if ($portalSessionAuth.ok -and $portalSessionAuth.mustChangePassword -and $rawPath -notin @('/api/portal-auth/change-password','/api/portal-auth/logout')) {
                    Write-DuneError -Response $res -Status 403 -Message 'Password change required.'
                    return
                }
                if ($portalSessionAuth.ok -and $method -notin @('GET','HEAD') -and -not (Test-DunePortalRequestOrigin -Request $req)) {
                    Write-DuneError -Response $res -Status 403 -Message 'Request origin rejected.'
                    return
                }
            } elseif (-not (Test-DuneToken -Request $req)) {
                Write-DuneError -Response $res -Status 401 -Message 'Invalid or missing token'
                return
            }
        }
        if ((Test-DunePortalOwnerOnlyPath -Path $rawPath -Method $method) -and
            -not (Test-DunePortalOwnerAccess `
                -AccountMode $accountMode `
                -IsLocalRequest $isLocalRequest `
                -PortalSessionAuth $portalSessionAuth)) {
            Write-DuneError -Response $res -Status 403 -Message 'Owner access required.'
            return
        }
        if ((Test-DunePortalOwnerOrAdminPath -Path $rawPath -Method $method) -and
            -not ($portalSessionAuth.ok -and $portalSessionAuth.account.role -eq 'player' -and
                (($method -eq 'GET' -and ($rawPath.StartsWith('/api/v1/maps/') -or
                    $rawPath -eq '/api/v1/inventory/items' -or $rawPath.StartsWith('/api/v1/inventory/items/'))) -or
                 ($method -eq 'POST' -and $rawPath -in @('/api/v1/maps/atlas/session','/api/v1/maps/atlas/resource')))) -and
            -not (Test-DunePortalOwnerOrAdminAccess `
                -AccountMode $accountMode `
                -IsLocalRequest $isLocalRequest `
                -PortalSessionAuth $portalSessionAuth)) {
            Write-DuneError -Response $res -Status 403 -Message 'Owner or Admin access required.'
            return
        }
        $playerSession = $portalSessionAuth.ok -and $portalSessionAuth.account.role -eq 'player'
        $portalRole = if (-not $isLocalRequest -and $portalSessionAuth.ok) { [string]$portalSessionAuth.account.role }
        $playerAdminWrite = $false
        $portalGameplayRead = $false
        $portalServiceRead = $false
        $portalOwnerRoute = $false
        $portalStatusRefresh = $false
        $portalMapWarm = $false
        $portalMapRead = $false
        if ($portalRole -in @('owner','admin')) {
            $playerAdminWrite = Test-DunePortalPlayerAdminWrite -Path $rawPath -Method $method
            $portalStatusRefresh = $method -eq 'POST' -and $rawPath -eq '/api/status/refresh'
            $portalMapRead = $method -eq 'GET' -and $rawPath -match '^/api/maps/[^/]+$'
            $portalMapWarm = $method -eq 'POST' -and $rawPath -match '^/api/maps/[^/]+/start$'
            if ($portalRole -eq 'admin' -and $method -notin @('GET','HEAD') -and -not $playerAdminWrite -and
                -not $portalStatusRefresh -and -not $portalMapWarm -and -not $rawPath.StartsWith('/api/portal-auth/')) {
                Write-DuneError -Response $res -Status 403 -Message 'Owner access required for server controls.'
                return
            }
            $portalGameplayRead = $method -eq 'GET' -and $rawPath -match '^/api/(gameplay|v1/inventory|catalog)(/|$)'
            $portalServiceRead = $method -eq 'GET' -and $rawPath -in @('/api/pods','/api/pods/events','/api/links')
            $portalOwnerRoute = $portalRole -eq 'owner' -and (
                (Test-DuneNextGenRemoteOwnerRoute -Path $rawPath -Method $method) -or
                ($rawPath.StartsWith('/api/gameplay/') -and $rawPath -ne '/api/gameplay/players/cheat-script')
            )

            # The host's selected battlegroup is authoritative for browser sessions.
            if (($playerAdminWrite -or $portalGameplayRead -or $portalOwnerRoute -or $portalServiceRead -or
                    $portalStatusRefresh -or $portalMapWarm -or $portalMapRead -or $rawPath.StartsWith('/api/gameplay/') -or
                    $rawPath.StartsWith('/api/commands/run/')) -and
                (Get-Command Get-DuneBackupLane -ErrorAction SilentlyContinue)) {
                $target = [string](Get-DuneBackupLane).target
                $portalWorld = if ($target -cne 'windows') { $target } else { '' }
                $req | Add-Member -NotePropertyName DunePortalWorld -NotePropertyValue $portalWorld -Force
            }
        }
        $nextGenWorld = if (-not $playerSession) { Get-DuneSelectedNextGenWorld -Request $req }
        $expectedTarget = [string]$req.Headers['X-Dune-Server-Target']
        $selectedTarget = if ($nextGenWorld) { $nextGenWorld } else { 'windows' }
        if (-not $playerSession -and $expectedTarget -and $expectedTarget -cne $selectedTarget) {
            Write-DuneError -Response $res -Status 409 -Message 'The selected server changed. Reload DST before continuing.'
            return
        }
        if ($nextGenWorld -and -not $isPortalAuthBody) {
            $remoteRead = -not $isLocalRequest -and (Test-DuneNextGenRemoteRead -Path $rawPath -Method $method)
            if (-not $remoteRead -and -not $portalGameplayRead -and -not $portalServiceRead -and -not $playerAdminWrite -and
                -not $portalOwnerRoute -and -not $portalStatusRefresh -and -not $portalMapWarm -and -not $portalMapRead -and
                (-not $isLocalRequest -or -not (Test-DuneLaunchToken -Request $req))) {
                Write-DuneError -Response $res -Status 403 -Message 'NextGen is available to the local DST desktop.'
                return
            }
            if ($nextGenWorld -cnotmatch '^sh-[a-f0-9]+-[a-z]{6}$' -or
                -not (Test-DuneNextGenRoute -Path $rawPath -Method $method)) {
                Write-DuneError -Response $res -Status 409 -Message 'This feature is unavailable for the selected NextGen target.'
                return
            }
        }
        foreach ($r in $script:DuneRoutes) {
            if ($r.Method -ne $method) { continue }
            $m = $r.Regex.Match($rawPath)
            if ($m.Success) {
                if ($r.LocalOnly -and -not $isLocalRequest) {
                    Write-DuneError -Response $res -Status 403 -Message 'This API is available only from the host machine.'
                    return
                }
                $authentication = if ($publicPortalAuth) {
                    'none'
                } elseif ($portalSessionAuth -and $portalSessionAuth.ok) {
                    'portal-session'
                } elseif ($accountMode) {
                    'launch-token'
                } else {
                    'token'
                }
                $principal = New-DuneDispatchPrincipal `
                    -Request $req `
                    -IsLocalRequest $isLocalRequest `
                    -AccountMode $accountMode `
                    -LaunchAccess $launchAccess `
                    -PortalSessionAuth $portalSessionAuth `
                    -Authentication $authentication
                if (-not (Test-DuneDispatchPrincipalAccess -Route $r -Principal $principal)) {
                    Write-DuneError -Response $res -Status 403 -Message 'Capability access denied.'
                    return
                }
                if ($principal.type -eq 'linked-player' -and $rawPath -notlike '/api/portal-auth/*') {
                    $selectedTarget = 'windows'
                    if (Get-Command Get-DuneBackupLane -ErrorAction SilentlyContinue) {
                        $selectedTarget = [string](Get-DuneBackupLane).target
                    }
                    if ($expectedTarget -and $expectedTarget -cne $selectedTarget) {
                        Write-DuneError -Response $res -Status 409 -Message 'The selected server changed. Reload DST before continuing.'
                        return
                    }
                    $playerWorld = if ($selectedTarget -ne 'windows') { $selectedTarget } else { '' }
                    if ($playerWorld -and -not (Test-DuneNextGenRoute -Path $rawPath -Method $method)) {
                        Write-DuneError -Response $res -Status 409 -Message 'This feature is unavailable for the selected NextGen target.'
                        return
                    }
                    $req | Add-Member -NotePropertyName DunePortalWorld -NotePropertyValue $playerWorld -Force
                }
                $routeParams = @{}
                foreach ($g in $r.Regex.GetGroupNames()) {
                    if ($g -notmatch '^\d+$') { $routeParams[$g] = $m.Groups[$g].Value }
                }
                if ($portalSessionAuth -and $portalSessionAuth.ok) {
                    $routeParams['portalAccountRole'] = [string]$portalSessionAuth.account.role
                }
                Add-DuneRouteContractContext -Route $r -RouteParams $routeParams -Principal $principal -RequestId $requestId
                if ((Get-Command Test-DuneSoloInstallation -ErrorAction SilentlyContinue) -and (Test-DuneSoloServerApiPath -Path $rawPath -Method $method) -and (Test-DuneSoloInstallation)) {
                    Write-DuneError -Response $res -Status 409 -Message 'This feature requires a Self-Hosted + Solo installation.'
                    return
                }
                if (Test-DuneWorldRestartWriteBlocked -Method $method -Path $rawPath) {
                    Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
                    return
                }

                # Non-inline routes dispatch to the handler pool so a slow handler
                # can't block the accept loop. The worker reads the body itself.
                if ($script:DuneApiPoolEnabled -and -not $r.Inline) {
                    Invoke-DuneApiHandlerAsync -Handler $r.Handler -Request $req -Response $res -RouteParams $routeParams
                    return
                }
                if ($rawPath -eq '/api/portal-auth/login' -and -not $script:DuneApiPoolEnabled) {
                    Write-DuneError -Response $res -Status 503 -Message 'Login service is temporarily unavailable.'
                    return
                }

                # Inline path (control routes, or pool-disabled fallback): read +
                # parse the body on the listener thread, then run the handler.
                $body = $null
                if ($req.HasEntityBody) {
                    $reader = [System.IO.StreamReader]::new($req.InputStream, $req.ContentEncoding)
                    try { $body = $reader.ReadToEnd() } finally { $reader.Dispose() }
                    if ($body -and $req.ContentType -like 'application/json*') {
                        $body = ConvertFrom-DuneRequestJson -Raw $body
                    }
                }
                $invoke = {
                    if ([string]$routeParams.requestPrincipal.type -eq 'linked-player' -and
                        -not (Test-DunePlayerRequestAccess -Request $req -Response $res -RouteParams $routeParams -Body $body)) { return }
                    & $r.Handler $req $res $routeParams $body
                }
                $admitted = Invoke-DuneWorldRestartAdmission -Method $method -Path $rawPath -Action $invoke
                if ($admitted -is [System.Collections.IDictionary] -and $admitted.blocked) {
                    Write-DuneError -Response $res -Status 423 -Message 'World Restart maintenance is active. Wait for completion or use its rollback control.'
                }
                return
            }
        }
        Write-DuneError -Response $res -Status 404 -Message "No route for $method $rawPath"
        return
    }

    # Static SPA serving (GET only)
    if ($method -ne 'GET' -and $method -ne 'HEAD') {
        Write-DuneError -Response $res -Status 405 -Message 'Method not allowed'
        return
    }

    # Once account login is enabled, retire any previously shared browser
    # magic-link credential from the address bar before serving the SPA.
    try {
        if ((Test-DunePortalAccountModeEnabled) -and $req.QueryString['key']) {
            $res.StatusCode = 302
            $res.Headers['Location'] = $rawPath
            $res.Headers['Cache-Control'] = 'no-store'
            $res.OutputStream.Close()
            return
        }
    } catch {}

    # When the full portal is reached through the Cloudflare tunnel by an
    # authenticated, allow-listed user (CF Access identity verified against the
    # remote ACL), inject the per-launch token into index.html so the portal's
    # API calls authenticate -- the same mechanism the /remote/ portal uses.
    # This makes the FULL dashboard usable remotely. A genuine local request
    # (the desktop app, which carries no CF Access header) is unaffected and
    # keeps its existing token path. The free-form Terminal stays host-only via
    # the LocalOnly tunnel guard above.
    $injectForRemote = $false
    $injectTokenOverride = ''

    # Magic-link auth for the PUBLIC browser portal (e.g. over Tailscale Funnel,
    # which is public and adds no identity header). A request carrying
    # ?key=<remoteToken> -- or the dune_key cookie set from a prior one -- gets the
    # STABLE remote token injected so the SPA authenticates, and we set the cookie
    # so navigation/reloads without ?key stay authed. Same trust as the phone QR:
    # whoever has the link has access. The token rotates only on demand, not per
    # launch, so the portal keeps working across restarts.
    try {
        $accountMode = $false
        try { $accountMode = [bool](Test-DunePortalAccountModeEnabled) } catch {}
        $rt = ''
        if (Get-Command Get-DuneRemoteToken -ErrorAction SilentlyContinue) { $rt = [string](Get-DuneRemoteToken) }
        if ($rt -and -not $accountMode) {
            $providedKey = ''
            try { $providedKey = [string]$req.QueryString['key'] } catch {}
            if (-not $providedKey) {
                try { $ck = $req.Cookies['dune_key']; if ($ck) { $providedKey = [string]$ck.Value } } catch {}
            }
            if ($providedKey -and $providedKey -eq $rt) {
                $injectForRemote = $true
                $injectTokenOverride = $rt
                try { $res.Headers['Set-Cookie'] = "dune_key=$rt; Path=/; HttpOnly; SameSite=Lax" } catch {}
            }
        } elseif ($accountMode) {
            try { $res.Headers['Set-Cookie'] = 'dune_key=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure; HttpOnly; SameSite=Strict' } catch {}
        }
    } catch {}

    # When the full portal is reached through the Cloudflare tunnel by an
    # authenticated, allow-listed user (CF Access identity verified against the
    # remote ACL), inject the per-launch token into index.html so the portal's
    # API calls authenticate -- the same mechanism the /remote/ portal uses.
    try {
        if (-not $injectForRemote -and $req.Headers['Cf-Access-Authenticated-User-Email']) {
            $auth = Test-DuneRemoteRequest -Request $req
            $injectForRemote = [bool]$auth.ok
        }
    } catch {}

    $filePath = Resolve-DuneStaticPath -UrlPath $rawPath
    if ($filePath -and (Test-Path -LiteralPath $filePath -PathType Leaf)) {
        $isIndex = ($filePath -match '\\index\.html$')
        if ($isIndex) { Set-DuneDesktopBackupBackendCookie -Request $req -Response $res }
        Write-DuneFile -Response $res -Path $filePath -InjectRemoteToken:($injectForRemote -and $isIndex) -TokenOverride $injectTokenOverride
        return
    }

    # SPA fallback — serve index.html for client-side routes
    $indexPath = Join-Path $script:DuneDistRoot 'index.html'
    if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
        Set-DuneDesktopBackupBackendCookie -Request $req -Response $res
        Write-DuneFile -Response $res -Path $indexPath -InjectRemoteToken:$injectForRemote -TokenOverride $injectTokenOverride
        return
    }

    Write-DuneError -Response $res -Status 404 -Message 'Static asset not found'
}
