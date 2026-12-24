import { usePortalAccess } from '../auth/portalAccess'
import { isLocalViewer } from '../util/viewer'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Link, useNavigate } from '../router'
import { externalPortVerificationUrl, summarizeTcpPorts } from '../util/portStatusPresentation'
import { PageHeader } from '../components/PageHeader'
import { Icon } from '../components/Icon'
import { CollapsibleCard } from '../components/CollapsibleCard'
import { useStatus } from '../hooks/useStatus'
import { useApi } from '../hooks/useApi'
import { ScheduledRestarts } from './dashboard/ScheduledRestarts'
import { VmMemoryPressureBanner } from './dashboard/VmMemoryPressureBanner'
import type { BgState, BgGameServer } from '../api/types'
import { isShellHost, openShellExternal } from '../util/shellBridge'
import { getLinks, getNextGenWebLink, type DuneLink, type LinksResponse } from '../api/links'
import { api, ApiError } from '../api/client'
import { mapLabel } from '../util/mapLabel'
import { HealthRefreshControl } from '../components/HealthRefreshControl'

const BG_STYLES: Record<BgState | 'unknown', { cls: string; label: string }> = {
  running:  { cls: 'text-success', label: 'Running'  },
  stopped:  { cls: 'text-text-muted', label: 'Stopped'  },
  starting: { cls: 'text-warning', label: 'Starting' },
  stopping: { cls: 'text-warning', label: 'Stopping' },
  updating: { cls: 'text-info',    label: 'Updating' },
  unknown:  { cls: 'text-text-muted', label: 'Unknown'  },
}

const REBOOT_PHASES = {
  confirming: 'Waiting for reboot confirmation',
  'stopping-battlegroup': 'Stopping the battlegroup',
  'restarting-vm': 'Restarting the Hyper-V VM',
  'awaiting-ip': 'Waiting for the VM address',
  'awaiting-ssh': 'Waiting for SSH',
  'waiting-kubernetes': 'Waiting for Kubernetes',
  'waiting-database': 'Waiting for the database and server services',
  'starting-battlegroup': 'Starting the battlegroup',
  'maps-starting': 'Waiting for the game maps to be ready',
  interrupted: 'Reboot stopped before the battlegroup could start. See the command console for details.',
} as const

type RebootProgress = { id: string; phase: keyof typeof REBOOT_PHASES; updatedAt: string }

function fmtUptime(seconds: number): string {
  if (!seconds || seconds <= 0) return '—'
  const d = Math.floor(seconds / 86400)
  const h = Math.floor((seconds % 86400) / 3600)
  const m = Math.floor((seconds % 3600) / 60)
  if (d > 0) return `${d}d ${h}h`
  if (h > 0) return `${h}h ${m}m`
  return `${m}m`
}

// Map a health/phase string to a tone class. Used for Battlegroup Info
// (Healthy/Ready/...) and Game Servers (Running/Starting/...).
function healthClass(v: string | undefined): string {
  if (!v) return 'text-text-dim'
  const s = v.toLowerCase()
  if (/(healthy|ready|running|true)/.test(s)) return 'text-success'
  if (/(starting|reconciling|pending|updating|warning)/.test(s)) return 'text-warning'
  if (/(stopped|stopping|failed|error|unhealthy|crash|false)/.test(s)) return 'text-danger'
  return 'text-text'
}

function findSurvivalServer(servers: BgGameServer[]): BgGameServer | undefined {
  return servers.find(s => /survival[_-]?1/i.test(s.map))
}

function GameServerRow({ s }: { s: BgGameServer }) {
  return (
    <tr className="border-t border-border/30">
      <td className="break-words py-1 pr-3 font-medium" title={s.sietchName ? `${s.sietchName} · ${mapLabel(s.map)}` : s.map}>
        {s.sietchName || mapLabel(s.map)}
      </td>
      <td className={`break-words py-1 pr-3 ${healthClass(s.phase)}`}>
        {s.phase || '—'}
        {s.schedulingMessage && <p className="mt-0.5 text-xs text-warning">{s.schedulingMessage}</p>}
      </td>
      <td className={`break-words py-1 pr-3 ${healthClass(s.ready)}`}>{s.ready || '—'}</td>
      <td className="py-1 pr-3 font-mono tabular-nums">{s.overviewPlayers ?? (s.players || 'Unknown')}</td>
      <td className="py-1 font-mono tabular-nums text-text-dim">{s.age || '—'}</td>
    </tr>
  )
}

function GameServerMobileRow({ s, ageLabel }: { s: BgGameServer; ageLabel: string }) {
  const name = s.sietchName || mapLabel(s.map)
  return (
    <li className="border-t border-border/30 py-3 first:border-t-0 first:pt-1 last:pb-1">
      <div className="flex min-w-0 items-start justify-between gap-3">
        <div className="min-w-0">
          <p className="break-words text-sm font-semibold text-text">{name}</p>
          {s.sietchName && (
            <p className="mt-0.5 break-words text-xs text-text-dim">{mapLabel(s.map)}</p>
          )}
        </div>
        <span className={`shrink-0 text-xs font-medium ${healthClass(s.phase)}`}>
          <span className="sr-only">Phase: </span>
          {s.phase || '—'}
        </span>
      </div>
      {s.schedulingMessage && <p className="mt-1 break-words text-xs text-warning">{s.schedulingMessage}</p>}
      <dl className="mt-2 grid grid-cols-3 gap-3 text-xs">
        <div className="min-w-0">
          <dt className="text-text-dim">Ready</dt>
          <dd className={`mt-0.5 break-words font-medium ${healthClass(s.ready)}`}>{s.ready || '—'}</dd>
        </div>
        <div className="min-w-0">
          <dt className="text-text-dim">Players</dt>
          <dd className="mt-0.5 font-mono tabular-nums text-text">{s.overviewPlayers ?? (s.players || 'Unknown')}</dd>
        </div>
        <div className="min-w-0">
          <dt className="text-text-dim">{ageLabel}</dt>
          <dd className="mt-0.5 font-mono tabular-nums text-text-muted">{s.age || '—'}</dd>
        </div>
      </dl>
    </li>
  )
}

const OVERVIEW_MAP_ORDER = new Map([
  ['overmap', 0],
  ['survival_1', 1],
  ['deepdesert_1', 2],
  ['polarcap_1', 3],
])

export function GameServerList({ servers, ageLabel = "Age" }: { servers: BgGameServer[]; ageLabel?: string }) {
  const rank = (map: string) => OVERVIEW_MAP_ORDER.get(map.trim().toLowerCase()) ?? OVERVIEW_MAP_ORDER.size
  const orderedServers = [...servers].sort((a, b) =>
    rank(a.map) - rank(b.map) || mapLabel(a.map).localeCompare(mapLabel(b.map), undefined, { numeric: true }),
  )
  return (
    <>
      <ul className="md:hidden" data-game-server-layout="stacked">
        {orderedServers.map((server, index) => (
          <GameServerMobileRow
            key={`${server.sietchName || server.map}-${index}`}
            s={server}
            ageLabel={ageLabel}
          />
        ))}
      </ul>
      <div className="hidden min-w-0 md:block" data-game-server-layout="table">
        <table className="w-full table-fixed text-sm leading-snug">
          <colgroup>
            <col className="w-[30%]" />
            <col className="w-[20%]" />
            <col className="w-[18%]" />
            <col className="w-[16%]" />
            <col className="w-[16%]" />
          </colgroup>
          <thead className="text-[10px] uppercase tracking-wider text-text-dim">
            <tr>
              <th className="pb-1 text-left">Map</th>
              <th className="pb-1 text-left">Phase</th>
              <th className="pb-1 text-left">Ready</th>
              <th className="pb-1 text-left">Players</th>
              <th className="pb-1 text-left">{ageLabel}</th>
            </tr>
          </thead>
          <tbody>
            {orderedServers.map((server, index) => (
              <GameServerRow
                key={`${server.sietchName || server.map}-${index}`}
                s={server}
              />
            ))}
          </tbody>
        </table>
      </div>
    </>
  )
}

// Login-readiness heartbeat, driven by the Survival_1 map pod — that's the map
// players actually connect to, so if it isn't Ready you can't log in.
//   ready=True              → green  + "Ready"
//   in a startup phase      → yellow + "Starting"
//   down / missing / failed → red    + "Not Ready"
// Before the first status load (loading, no pods yet) the sensor goes flat.
function survivalHeartbeat(servers: BgGameServer[], loading: boolean): {
  cls: string
  label: string
  beating: boolean
} {
  const sv = findSurvivalServer(servers)
  if (!sv) {
    if (loading) return { cls: 'text-text-dim', label: 'No signal', beating: false }
    return { cls: 'text-danger', label: 'Not Ready', beating: true }
  }
  if (/^(true|ready|yes|ok)$/i.test((sv.ready ?? '').trim())) {
    return { cls: 'text-success', label: 'Ready', beating: true }
  }
  const phase = (sv.phase ?? '').toLowerCase()
  if (/(start|pending|reconcil|creating|init|progress|updating|provision|scaling|waiting|landscape|physics)/.test(phase)) {
    return { cls: 'text-warning', label: 'Starting', beating: true }
  }
  return { cls: 'text-danger', label: 'Not Ready', beating: true }
}

function HeartbeatSensor({ servers, loading }: { servers: BgGameServer[]; loading: boolean }) {
  const hb = survivalHeartbeat(servers, loading)
  return (
    <div className="mt-auto pt-2 border-t border-border/30">
      <div className="flex items-center gap-2"
           title="Login readiness — driven by the Survival_1 map's ready/phase. If it isn't Ready you can't log in. Refreshes every 10s.">
        <Icon
          name="HeartPulse"
          size={30}
          className={`${hb.cls} ${hb.beating ? 'animate-heartbeat' : ''}`}
        />
        <span className="text-[13px] uppercase tracking-wider text-text-dim">Game Ready State</span>
        <span className={`text-[15px] font-medium ml-auto ${hb.cls}`}>{hb.label}</span>
      </div>
    </div>
  )
}

export function Dashboard() {
  const { canAccessOwnerSurfaces } = usePortalAccess()
  const { status, forceRefresh, loading } = useStatus()
  const navigate = useNavigate()

  const vm = status?.vm
  const bgState = (status?.bg?.state ?? 'unknown') as BgState | 'unknown'
  const bg = BG_STYLES[bgState]
  const bgInfo = status?.bg?.info ?? null
  const gameServers = status?.bg?.gameServers ?? []
  const survivalPhase = findSurvivalServer(gameServers)?.phase?.trim() || ''
  const ports = status?.ports

  // Deep Desert / Arakeen / Harko Village — on-demand map pods.
  const bgReady = bgState === 'running'
  const nextGen = vm?.backend === 'nextgen'
  const rebootRequest = useApi<{ progress: RebootProgress | null }>('/api/status/reboot-progress', {
    enabled: !nextGen,
    intervalMs: 2_000,
  })
  const reboot = nextGen ? null : rebootRequest.data?.progress
  const completedReboot = useRef<string | null>(null)
  const mapsReady = reboot?.phase === 'maps-starting'
    && Date.parse(status?.bg?.observedAt ?? '') >= Date.parse(reboot.updatedAt)
    && /^(true|ready|yes|ok)$/i.test(findSurvivalServer(gameServers)?.ready ?? '')
    && gameServers.some(server => /^overmap$/i.test(server.map) && /^(true|ready|yes|ok)$/i.test(server.ready))
  const lastRebootRefresh = useRef<string | null>(null)
  useEffect(() => {
    if (!reboot) return
    if (mapsReady) {
      completedReboot.current = reboot.id
      return
    }
    if (!['awaiting-ssh', 'starting-battlegroup', 'maps-starting'].includes(reboot.phase)) return
    const milestone = `${reboot.id}:${reboot.phase}`
    if (lastRebootRefresh.current === milestone || completedReboot.current === reboot.id) return
    lastRebootRefresh.current = milestone
    void forceRefresh(true)
  }, [reboot, mapsReady, forceRefresh])
  const rebootMessage = reboot && !mapsReady && completedReboot.current !== reboot.id
    ? REBOOT_PHASES[reboot.phase] : null

  // Per-visit toggle for the raw `battlegroup status` text. Local state only,
  // so it resets to hidden whenever the user navigates away from the page.
  const [showRawBg, setShowRawBg] = useState(false)

  // Web Interfaces (File Browser + Director URLs)
  const [links, setLinks] = useState<LinksResponse | null>(null)
  const [linksLoading, setLinksLoading] = useState(false)
  const [linksFailure, setLinksFailure] = useState<{ message: string; retriesLeft: number } | null>(null)
  const retryingNextGenLinks = (linksFailure?.retriesLeft ?? 0) > 0
  const [linkLaunchError, setLinkLaunchError] = useState<string | null>(null)
  const [openingLink, setOpeningLink] = useState<NonNullable<DuneLink['nextGenTool']> | null>(null)

  async function openNextGenTool(tool: NonNullable<DuneLink['nextGenTool']>, copy = false) {
    const desktop = isShellHost()
    const browser = copy || desktop ? null : window.open('about:blank', '_blank')
    if (browser) browser.opener = null
    setOpeningLink(tool)
    setLinkLaunchError(null)
    try {
      if (!copy && !desktop && !browser) throw new Error('Allow pop-ups for DST or use Copy URL.')
      const { url } = await getNextGenWebLink(tool)
      if (copy) await navigator.clipboard.writeText(url)
      else if (browser) browser.location.replace(url)
      else if (!openShellExternal(url)) throw new Error('The desktop browser launcher is unavailable.')
    } catch (failure) {
      browser?.close()
      setLinkLaunchError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setOpeningLink(null)
    }
  }
  const linksRequestPending = useRef(false)
  const refreshedForDirectorStart = useRef(false)

  const refreshLinks = useCallback(async (force = false, retry = false) => {
    if (linksRequestPending.current) return
    linksRequestPending.current = true
    setLinksLoading(true)
    try {
      const r = await getLinks({ force })
      setLinks(r)
      setLinksFailure(null)
    } catch (e) {
      setLinks(null)
      const message = e instanceof Error ? e.message : String(e)
      // Only the NextGen branch of /api/links returns 503 during guest startup.
      const retryable = e instanceof ApiError && e.status === 503
      setLinksFailure(previous => ({
        message,
        retriesLeft: retryable ? Math.max(0, (previous?.retriesLeft ?? 3) - Number(retry)) : 0,
      }))
    } finally {
      linksRequestPending.current = false
      setLinksLoading(false)
    }
  }, [])

  // Resolve again after VM/BG startup instead of retaining the first unavailable
  // response for the whole visit. Keep the cheap cadence and skip busy requests.
  useEffect(() => {
    void refreshLinks()
    const timer = window.setInterval(() => { void refreshLinks() }, 60_000)
    return () => window.clearInterval(timer)
  }, [refreshLinks])

  useEffect(() => {
    if (!linksFailure?.retriesLeft || linksLoading) return
    const timer = window.setTimeout(() => { void refreshLinks(false, true) }, 8_000)
    return () => window.clearTimeout(timer)
  }, [linksFailure, linksLoading, refreshLinks])

  const nextGenDirectorRunning = nextGen && bgInfo?.director === 'Running'
  useEffect(() => {
    if (!nextGenDirectorRunning) {
      refreshedForDirectorStart.current = false
      return
    }
    if (!links || links.director.available || linksLoading || refreshedForDirectorStart.current) return
    refreshedForDirectorStart.current = true
    void refreshLinks()
  }, [nextGenDirectorRunning, links, linksLoading, refreshLinks])

  // Log exports — run-command wrappers
  const [exportBusy, setExportBusy] = useState<string | null>(null)
  const [exportMsg,  setExportMsg]  = useState<string | null>(null)
  const [exportErr,  setExportErr]  = useState<string | null>(null)

  const runExport = useCallback(async (name: string, label: string) => {
    setExportBusy(name); setExportErr(null); setExportMsg(null)
    try {
      const result = await api<{ message?: string }>(`/api/commands/run/${encodeURIComponent(name)}`, { method: 'POST' })
      setExportMsg(result.message ?? `${label} launched in a console window.`)
    } catch (e) {
      setExportErr(e instanceof ApiError ? e.message : String(e))
    } finally {
      setExportBusy(null)
    }
  }, [])

  const copyToClipboard = useCallback((url: string) => {
    void navigator.clipboard?.writeText(url).catch(() => { /* ignore */ })
  }, [])

  // KPI summary — 2 combined cards: Battlegroup+VM, TCP ports+VM IP.
  const vmSubLine = !vm
    ? 'No VM data'
    : !vm.exists
      ? 'VM not found'
      : vm.running
        ? `VM ${vm.state.toLowerCase()} · up ${fmtUptime(vm.uptime)}`
        : `VM ${vm.state.toLowerCase()}`
  const portSummary = summarizeTcpPorts(ports)
  const portsSub = [
    vm?.ip ? `VM ip: ${vm.ip}` : 'No VM ip',
    ports?.publicIp ? `public: ${ports.publicIp}` : null,
  ].filter(Boolean).join(' · ')

  return (
    <>
      <PageHeader
        title="Server Overview"
        icon="LayoutDashboard"
        description="Live VM, battlegroup, and port status."
        actions={<HealthRefreshControl />}
      />

      {rebootMessage && (
        <div role="status" className="card mb-4 flex items-center gap-3 px-4 py-3">
          <Icon name="RefreshCw" size={16} className={reboot?.phase === 'interrupted' ? 'text-danger' : 'text-warning'} />
          <div>
            <p className="text-sm font-semibold">Reboot All</p>
            <p className="text-xs text-text-muted">{rebootMessage}</p>
          </div>
        </div>
      )}

      {retryingNextGenLinks && (
        <div role="status" className="card mb-4 flex items-center gap-3 px-4 py-3">
          <Icon name="RefreshCw" size={16} className="animate-spin text-warning" />
          <div>
            <p className="text-sm font-semibold">Connecting to the server</p>
            <p className="text-xs text-text-muted">Waiting for the guest to respond. DST will retry automatically.</p>
          </div>
        </div>
      )}

      {vm?.backend === 'nextgen' && status?.nextGenUpdate?.running && (
        <div role="status" className="card mb-4 flex items-center gap-3 px-4 py-3 text-sm">
          <Icon name="RefreshCw" size={16} className="animate-spin text-warning" />
          <span>{status.nextGenUpdate.phase === 'rolling-back' ? 'Restoring the previous server build' : 'Server update in progress'}</span>
          <Link to="/commands?task=updates" className="ml-auto text-accent hover:underline">View update progress</Link>
        </div>
      )}

      <VmMemoryPressureBanner vmRunning={Boolean(vm?.running)} />

      <section className="grid grid-cols-1 md:grid-cols-2 gap-4 mb-6">
        <div className="card card-hover p-4">
          <div className="flex items-center justify-between">
            <span className="text-xs uppercase tracking-wider text-text-dim">Battlegroup + VM</span>
            <Icon name="Activity" size={16} className={bg.cls} />
          </div>
          <div className={`mt-2 text-2xl font-semibold ${bg.cls} truncate`}>{bg.label}</div>
          <div className="mt-1 text-xs text-text-dim truncate">{vmSubLine}</div>
          {status?.bg?.reason && bgState === 'unknown' && (
            <div className="mt-1 text-xs text-warning break-words">{status.bg.reason}</div>
          )}
          <div className="mt-3 pt-3 border-t border-border/40 flex items-center justify-between gap-3">
            <span className="text-xs uppercase tracking-wider text-text-dim flex items-center gap-1.5">
              <Icon name="Plug" size={13} className={portSummary.tone} />
              {portSummary.heading}
            </span>
            <span className={`text-sm font-semibold ${portSummary.tone} truncate`}>{portSummary.label}</span>
          </div>
          <div className="mt-1 text-xs text-text-dim truncate">{portsSub || '—'}</div>
          {portSummary.state === 'unknown' && ports?.publicIp && (
            <a
              className="mt-2 inline-flex items-center gap-1 text-xs text-warning hover:underline"
              href={externalPortVerificationUrl(ports.publicIp)}
              target="_blank"
              rel="noopener noreferrer"
            >
              Verify externally <Icon name="ExternalLink" size={12} />
            </a>
          )}
        </div>
        <div className="card card-hover p-4 flex flex-col">
          <div className="flex items-center justify-between">
            <span className="text-xs uppercase tracking-wider text-text-dim">Live Maps</span>
            <Icon name="Map" size={16} className="text-accent" />
          </div>
          <p className="text-sm text-text-muted mt-2 flex-1">
            View live map activity and server observations.
          </p>
          <button className="btn-primary mt-3 self-start shrink-0" onClick={() => navigate('/map?view=live')}>
            <Icon name="ArrowRight" size={15} /> Open Live Maps
          </button>
        </div>
      </section>

      <section className="grid grid-cols-1 lg:grid-cols-2 gap-4 mb-4">
        <CollapsibleCard
          id="dashboard.bgInfo"
          icon="Activity"
          iconClassName="text-accent shrink-0"
          title="Battlegroup info"
          titleClassName="text-sm font-semibold uppercase tracking-wider text-text-muted"
          className=""
          headerClassName="px-4 pt-4 pb-1"
          bodyClassName="px-4 pb-4"
          headerRight={
            <div className="flex items-center gap-2 min-w-0">
              {status?.funcomUpdate?.available && (
                <span
                  className="inline-flex items-center gap-1 text-[10px] font-semibold uppercase tracking-wider text-warning border border-warning/40 bg-warning/10 rounded px-1.5 py-0.5 shrink-0"
                  title={`Funcom server update available (installed build ${status.funcomUpdate.installedBuild || '?'}, latest ${status.funcomUpdate.latestBuild || '?'}). Apply it from Server updates.`}
                >
                  <Icon name="ArrowUpCircle" size={11} /> Update
                </span>
              )}
              {status?.bg?.name && (
                <span className="text-[10px] font-mono text-text-dim truncate" title={status.bg.name}>
                  {status.bg.name}
                </span>
              )}
            </div>
          }
        >
          {!bgInfo ? (
            <p className="text-sm text-text-dim italic">
              {status?.bg?.reason || 'Battlegroup status is unavailable.'}
            </p>
          ) : (
            <dl className="grid grid-cols-[110px_1fr] gap-x-3 gap-y-1 text-sm leading-snug">
              <dt className="text-text-dim" title="Survival_1 game-server phase. This is the login-facing battlegroup status signal.">BG Status</dt>
              <dd className={healthClass(survivalPhase)} title={`Survival_1 phase: ${survivalPhase || 'unknown'}`}>
                {survivalPhase || bgInfo.status || '—'}
              </dd>
              <dt className="text-text-dim">Database</dt>
              <dd className={healthClass(bgInfo.database)}>{bgInfo.database || '—'}</dd>
              <dt className="text-text-dim">Gateway</dt>
              <dd className={healthClass(bgInfo.gateway)}>{bgInfo.gateway || '—'}</dd>
              <dt className="text-text-dim">Director</dt>
              <dd className={healthClass(bgInfo.director)}>{bgInfo.director || '—'}</dd>
              <dt className="text-text-dim">Uptime</dt>
              <dd className="font-mono">{bgInfo.uptime || '—'}</dd>
            </dl>
          )}
          {bgReady && status?.bg?.output && (
            <div className="mt-2 flex justify-end">
              <button
                type="button"
                onClick={() => setShowRawBg(v => !v)}
                className="text-[10px] uppercase tracking-wider text-text-dim hover:text-text border border-border/40 hover:border-border rounded px-2 py-0.5 transition-colors"
                title="Show the raw `battlegroup status` output from the VM. Resets when you leave this page."
              >
                {showRawBg ? 'Hide raw output' : 'Show raw output'}
              </button>
            </div>
          )}
          {showRawBg && status?.bg?.output && (
            <pre className="mt-2 text-[10px] font-mono bg-bg-dim border border-border rounded p-2 max-h-64 overflow-auto whitespace-pre-wrap break-words text-text-dim">{status.bg.output}</pre>
          )}
        </CollapsibleCard>

        <CollapsibleCard
          id="dashboard.gameServers"
          icon="ServerCog"
          iconClassName="text-accent shrink-0"
          title="Game servers"
          titleClassName="text-sm font-semibold uppercase tracking-wider text-text-muted"
          className=""
          headerClassName="px-4 pt-4 pb-1"
          bodyClassName="px-4 pb-4 flex flex-col"
          headerRight={
            <div className="flex items-center gap-2">
              {gameServers.length > 0 && (
                <span className="text-[10px] text-text-dim">{gameServers.length} pod{gameServers.length === 1 ? '' : 's'}</span>
              )}
              <button
                type="button"
                onClick={() => { void forceRefresh() }}
                disabled={loading}
                className="p-1.5 rounded-md border border-border text-text-muted hover:text-text hover:bg-bg-dim transition-colors disabled:opacity-50"
                title="Refresh server status"
              >
                <Icon name="RefreshCw" size={18} className={loading ? 'animate-spin' : ''} />
              </button>
            </div>
          }
        >
          {gameServers.length === 0 ? (
            <p className="text-sm text-text-dim italic">{status?.bg?.reason || 'No game servers reported.'}</p>
          ) : (
            <GameServerList servers={gameServers} />
          )}
          <HeartbeatSensor servers={gameServers} loading={loading} />
        </CollapsibleCard>
      </section>

      <section className="mb-4">
        <CollapsibleCard
          id="dashboard.webInterfaces"
          icon="Link2"
          iconClassName="text-accent shrink-0"
          title="Web interfaces"
          titleClassName="text-sm font-semibold uppercase tracking-wider text-text-muted"
          className=""
          headerClassName="px-5 pt-5 pb-2"
          bodyClassName="px-5 pb-5"
          headerRight={
            <button
              className="btn-secondary"
              onClick={() => { void refreshLinks(true) }}
              disabled={linksLoading}
              title="Re-resolve Director port via SSH"
            >
              <Icon name="RefreshCw" size={14} className={linksLoading ? 'animate-spin' : ''} />
            </button>
          }
        >
          {linkLaunchError && <p className="mb-2 text-sm text-danger break-words" role="alert">{linkLaunchError}</p>}
          {retryingNextGenLinks ? (
            <p className="text-sm text-text-dim italic">Checking availability…</p>
          ) : linksFailure ? (
            <p className="text-sm text-danger break-words" role="alert">{linksFailure.message}</p>
          ) : !links ? (
            <p className="text-sm text-text-dim italic">Loading…</p>
          ) : (
            <ul className="space-y-2 text-sm">
              {([
                { key: 'fb',  label: 'File Browser',         link: links.fileBrowser, icon: 'FolderOpen' },
                { key: 'dir', label: 'Battlegroup Director', link: links.director,    icon: 'Compass' },
              ] as const).map(row => (
                <li key={row.key} className="flex items-center justify-between gap-3">
                  <div className="min-w-0">
                    <div className="flex items-center gap-2">
                      <Icon name={row.icon} size={14} className={row.link.available ? 'text-success' : 'text-text-dim'} />
                      <span className="font-medium">{row.label}</span>
                    </div>
                    {row.link.url ? (
                      <a
                        href={row.link.url}
                        target="_blank"
                        rel="noreferrer"
                        className="text-xs text-text-dim font-mono hover:text-accent truncate block"
                      >
                        {row.link.url}
                      </a>
                    ) : (
                      <div className="text-xs text-text-dim italic">
                        {nextGen && row.key === 'dir' && !row.link.available && (bgState === 'starting' || nextGenDirectorRunning)
                          ? 'Loading'
                          : (typeof row.link.reason === 'string' && row.link.reason) || (row.link.available ? 'Ready to open' : 'Unavailable')}
                      </div>
                    )}
                  </div>
                  {row.link.nextGenTool ? (
                    <div className="flex gap-1 shrink-0">
                      <button className="btn-secondary" type="button" title="Copy URL"
                        disabled={!row.link.available || openingLink !== null}
                        onClick={() => { if (row.link.nextGenTool) void openNextGenTool(row.link.nextGenTool, true) }}>
                        <Icon name="Copy" size={14} />
                      </button>
                      <button className="btn-primary" type="button" disabled={!row.link.available || openingLink !== null}
                        onClick={() => { if (row.link.nextGenTool) void openNextGenTool(row.link.nextGenTool) }}>
                        <Icon name="ExternalLink" size={14} /> {openingLink === row.link.nextGenTool ? 'Opening…' : 'Open'}
                      </button>
                    </div>
                  ) : <div className="flex gap-1 shrink-0">
                    <button
                      className="btn-secondary"
                      disabled={!row.link.url}
                      onClick={() => row.link.url && copyToClipboard(row.link.url)}
                      title="Copy URL"
                    >
                      <Icon name="Copy" size={14} />
                    </button>
                    <a
                      className={`btn-primary ${!row.link.url ? 'opacity-50 pointer-events-none' : ''}`}
                      href={row.link.url ?? '#'}
                      target="_blank"
                      rel="noreferrer"
                    >
                      <Icon name="ExternalLink" size={14} /> Open
                    </a>
                  </div>}
                </li>
              ))}
            </ul>
          )}
        </CollapsibleCard>
      </section>

      {canAccessOwnerSurfaces && <section className="mb-4">
        <ScheduledRestarts />
      </section>}

      {isLocalViewer() && <section className="grid grid-cols-1 lg:grid-cols-2 gap-4 mb-4">
        <CollapsibleCard
          id="dashboard.logExports"
          icon="FileText"
          iconClassName="text-accent shrink-0"
          title="Log exports"
          titleClassName="text-sm font-semibold uppercase tracking-wider text-text-muted"
          className=""
          headerClassName="px-5 pt-5 pb-2"
          bodyClassName="px-5 pb-5"
        >
          <p className="text-xs text-text-dim mb-3">
            {nextGen ? 'Collects recent battlegroup logs and writes them to your desktop.' : 'Collects logs from every pod and writes them to your desktop. Each export opens a console window.'}
          </p>
          <div className="flex flex-wrap gap-2">
            <button
              className="btn-primary"
              disabled={!bgReady || exportBusy !== null}
              onClick={() => { void runExport('logs-export', 'Battlegroup log export') }}
              title={!bgReady ? 'Battlegroup must be running' : 'Export battlegroup pod logs'}
            >
              <Icon name={exportBusy === 'logs-export' ? 'Loader2' : 'Download'} size={14} className={exportBusy === 'logs-export' ? 'animate-spin' : ''} />
              Battlegroup logs
            </button>
            <button
              className="btn-primary"
              disabled={!bgReady || exportBusy !== null}
              onClick={() => { void runExport('operator-logs-export', nextGen ? 'Management service log export' : 'Operator log export') }}
              title={!bgReady ? 'Battlegroup must be running' : nextGen ? 'Export Director, gateway, and chat service logs' : 'Export operator pod logs'}
            >
              <Icon name={exportBusy === 'operator-logs-export' ? 'Loader2' : 'Download'} size={14} className={exportBusy === 'operator-logs-export' ? 'animate-spin' : ''} />
              {nextGen ? 'Management service logs' : 'Operator logs'}
            </button>
          </div>
          {exportMsg && <p className="mt-3 text-xs text-text-muted border-l-2 border-accent pl-2">{exportMsg}</p>}
          {exportErr && <p className="mt-3 text-xs text-danger break-words">{exportErr}</p>}
        </CollapsibleCard>
      </section>}

      {vm?.error && (
        <section className="card p-4 text-xs text-warning break-words">
          <span className="font-semibold">VM error:</span> {vm.error}
          {/required permission|access (?:is )?denied/i.test(vm.error) && (
            <span className="block mt-1 text-text-muted">
              Hyper-V cmdlets need administrator rights. Re-launch Dune Server Tool with elevation.
            </span>
          )}
        </section>
      )}
    </>
  )
}
