import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { NextGenMapMemory } from './dashboard/NextGenMapMemory'
import {
  DndContext,
  PointerSensor,
  KeyboardSensor,
  useSensor,
  useSensors,
  closestCenter,
  type DragEndEvent,
} from '@dnd-kit/core'
import {
  SortableContext,
  arrayMove,
  sortableKeyboardCoordinates,
  useSortable,
  rectSortingStrategy,
} from '@dnd-kit/sortable'
import { CSS } from '@dnd-kit/utilities'
import { PageHeader } from '../components/PageHeader'
import { Icon } from '../components/Icon'
import { ApiError } from '../api/client'
import { getKeepWarmStartupSequence, getMapSpinUp, setKeepWarmStartupSequence, setHaggaLifecycle, setMapPartySharing, setMapSpinUp, type HaggaLifecycle, type SpinUpMap, type SpinUpMissingSection, type SpinUpNotStartedSection } from '../api/mapSpinUp'
import { fixOnDemandPartitions, getMapState, restartMapPods, type MapState } from '../api/maps'
import { confirmRoutineAction } from '../hooks/useReducedRoutineUi'
import { RemoteMapQr } from './workspaces/RemoteMapQr'

// Map SpinUp section names → on-demand map keys that expose a live, schedulable
// pod state via GET /api/maps/{key}. These maps report whether a pod is
// actually coming up, so only they get the loading counter + failure diagnosis.
// Every other map can only reflect the director.ini MinServers floor.
const ON_DEMAND_KEY: Record<string, string> = {
  DeepDesert_1: 'deepdesert',
  PolarCap_1: 'polarsink',
  SH_Arrakeen: 'arakeen',
  SH_HarkoVillage: 'harkovillage',
}

// How often to poll the pod state, and how long to wait before declaring the
// spin-up stuck. Cold maps usually settle in ~1-3 min; 5 min is a safe ceiling.
const LOAD_POLL_MS = 5000
const LOAD_TIMEOUT_MS = 300000
const POLAR_SINK_MEMORY_WARNING = 'Keep Polar Sink warm?\n\n'
  + 'Polar Sink requests 14 GiB of VM memory. Hagga Basin, Overmap, one Deep Desert instance, '
  + 'and Polar Sink together request 48 GiB on the standard Blood and Ice configuration. '
  + 'The Facility adds 2 GiB, and each extra Deep Desert instance adds 16 GiB.\n\n'
  + 'Leave additional VM memory for the OS, Kubernetes, and other services. '
  + 'If there is insufficient allocatable memory, Polar Sink will stay Pending.'
const HAGGA_TRAVEL_WARNING = 'Travel will not start Hagga automatically for any player. '
  + 'Use Start Hagga and wait for Ready before anyone travels there or joins on a character in Hagga.'
const HAGGA_STATUS = {
  ready: 'Ready',
  starting: 'Starting…',
  stopping: 'Stopping…',
  stopped: 'Stopped',
  unavailable: 'Unavailable',
} satisfies Record<HaggaLifecycle['state'], string>

// Turn a not-yet-running MapState into a plain-English reason. Mirrors the same
// failure modes Get-DuneOnDemandMapState computes server-side.
function diagnoseStuck(s: MapState): string {
  if (s.hasDisabledPart) {
    return 'a partition is disabled in the battlegroup configuration.'
  }
  if (s.missingPartitionBinding || s.stuckDedicatedScaling) {
    return 'its on-demand partitions are still pinned/disabled in the battlegroup. Click “Fix partitions”, then try again.'
  }
  if (!s.present) {
    return 'this map set is not in the battlegroup CRD. Add it via the Battlegroup editor first.'
  }
  if ((s.activeInstances ?? 0) > 0 && (s.readyInstances ?? 0) < (s.targetInstances ?? 1)) {
    return `${s.readyInstances ?? 0} of ${s.targetInstances ?? 1} configured instances are ready.`
  }
  if (s.totalReplicas < 1) {
    return 'the Director has not reported an active instance. Check the Director and server operator logs for the allocation result.'
  }
  return 'the pod has not reported ready in time. It may still be loading, or the director is reconciling — give it a moment and Refresh.'
}

function fmtElapsed(sec: number): string {
  const m = Math.floor(sec / 60)
  const s = sec % 60
  return `${m}:${s.toString().padStart(2, '0')}`
}

// Most-used maps pinned to the front by default — these fill the first row.
// Everything else keeps the backend's order beneath them. Users can drag any
// card to reorder; the custom order is saved per-browser in localStorage.
const PRIORITY = ['DeepDesert_1', 'SH_Arrakeen', 'SH_HarkoVillage']
const ORDER_KEY = 'dst.mapspinup.order.v1'

function defaultOrder(maps: SpinUpMap[]): string[] {
  const keys = maps.map(m => m.map)
  const pinned = PRIORITY.filter(k => keys.includes(k))
  const rest = keys.filter(k => !PRIORITY.includes(k))
  return [...pinned, ...rest]
}

function loadSavedOrder(key: string): string[] | null {
  try {
    const raw = localStorage.getItem(key)
    if (!raw) return null
    const parsed = JSON.parse(raw)
    return Array.isArray(parsed) && parsed.every(x => typeof x === 'string') ? parsed : null
  } catch {
    return null
  }
}

// Merge a saved order with the live map list: keep saved keys still present (in
// their saved order), then append any new maps in default (priority) order.
function reconcileOrder(saved: string[] | null, maps: SpinUpMap[]): string[] {
  const def = defaultOrder(maps)
  if (!saved) return def
  const present = new Set(maps.map(m => m.map))
  const kept = saved.filter(k => present.has(k))
  const keptSet = new Set(kept)
  const added = def.filter(k => !keptSet.has(k))
  return [...kept, ...added]
}

export function MapSpinUp({ embedded = false }: { embedded?: boolean }) {
  const [nextGen, setNextGen] = useState(false)
  const [warmQueue, setWarmQueue] = useState('')
  const [sequenceEnabled, setSequenceEnabled] = useState<boolean | null>(null)
  const [sequenceSaving, setSequenceSaving] = useState(false)
  const [sequenceError, setSequenceError] = useState<string | null>(null)
  const [maps, setMaps] = useState<SpinUpMap[] | null>(null)
  const [missingSections, setMissingSections] = useState<SpinUpMissingSection[]>([])
  const [notStartedSections, setNotStartedSections] = useState<SpinUpNotStartedSection[]>([])
  const [hagga, setHagga] = useState<HaggaLifecycle | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [message, setMessage] = useState<string | null>(null)
  const [busy, setBusy] = useState<string | null>(null)
  const [fixBusy, setFixBusy] = useState(false)
  const [fixLog, setFixLog] = useState<string | null>(null)
  const [restartBusy, setRestartBusy] = useState<string | null>(null)
  const [order, setOrder] = useState<string[] | null>(null)
  // Live pod-readiness tracking for the on-demand maps. `tracking` holds the
  // spin-up start time per map; `loadElapsed` is the per-second tick the cards
  // render; `loadErrors` carries the diagnosed reason a map failed to come up.
  const [tracking, setTracking] = useState<Record<string, { startedAt: number }>>({})
  const [loadElapsed, setLoadElapsed] = useState<Record<string, number>>({})
  const [loadErrors, setLoadErrors] = useState<Record<string, string>>({})
  const pollMeta = useRef<Record<string, { lastPoll: number; inFlight: boolean }>>({})

  useEffect(() => {
    let cancelled = false
    void getKeepWarmStartupSequence()
      .then(result => { if (!cancelled) setSequenceEnabled(result.enabled) })
      .catch(() => { if (!cancelled) setSequenceError('Could not load startup sequencing. Reload this page to try again.') })
    return () => { cancelled = true }
  }, [])

  async function onSequenceChange(enabled: boolean) {
    setSequenceSaving(true)
    setSequenceError(null)
    try {
      const result = await setKeepWarmStartupSequence(enabled)
      setSequenceEnabled(result.enabled)
    } catch (err) {
      setSequenceError(err instanceof Error ? err.message : String(err))
    } finally {
      setSequenceSaving(false)
    }
  }

  const stopTracking = useCallback((mapName: string) => {
    delete pollMeta.current[mapName]
    setTracking(prev => { const n = { ...prev }; delete n[mapName]; return n })
    setLoadElapsed(prev => { const n = { ...prev }; delete n[mapName]; return n })
  }, [])

  const startTracking = useCallback((mapName: string) => {
    if (!ON_DEMAND_KEY[mapName]) return
    pollMeta.current[mapName] = { lastPoll: 0, inFlight: false }
    setLoadErrors(prev => { const n = { ...prev }; delete n[mapName]; return n })
    setTracking(prev => ({ ...prev, [mapName]: { startedAt: Date.now() } }))
  }, [])

  const dismissLoadError = useCallback((mapName: string) => {
    setLoadErrors(prev => { const n = { ...prev }; delete n[mapName]; return n })
  }, [])

  const refresh = useCallback(async () => {
    setLoading(true); setError(null)
    try {
      const r = await getMapSpinUp()
      setNextGen(r.backend === 'nextgen')
      setWarmQueue(r.warmQueue ?? '')
      setMaps(r.maps ?? [])
      setMissingSections(r.missingSections ?? [])
      setNotStartedSections(r.notStartedSections ?? [])
      setHagga(r.hagga ?? null)
      for (const map of r.backend === 'nextgen' ? [] : r.maps ?? []) {
        if (map.enabled && !map.startupQueued && map.gameReady === false && ON_DEMAND_KEY[map.map] && !pollMeta.current[map.map]) {
          startTracking(map.map)
        }
      }
    } catch (e) {
      setMaps(null)
      setMissingSections([])
      setNotStartedSections([])
      setHagga(null)
      setWarmQueue('')
      setError(e instanceof ApiError ? e.message : String(e))
    } finally {
      setLoading(false)
    }
  }, [startTracking])

  useEffect(() => { void refresh() }, [refresh])

  const nextGenMapsLoading = nextGen && maps?.some(map =>
    map.startupQueued || (map.runtimeState === 'running' && map.gameReady !== true))
  useEffect(() => {
    if (!nextGenMapsLoading) return
    let active = true
    let timer: number
    const poll = async () => {
      try {
        const result = await getMapSpinUp()
        if (active && result.backend === 'nextgen') {
          setMaps(result.maps ?? [])
          setHagga(result.hagga ?? null)
          setWarmQueue(result.warmQueue ?? '')
        }
      } catch {
        // Keep the last verified map state during a transient connection failure.
      }
      if (active) timer = window.setTimeout(poll, LOAD_POLL_MS)
    }
    timer = window.setTimeout(poll, LOAD_POLL_MS)
    return () => { active = false; window.clearTimeout(timer) }
  }, [nextGenMapsLoading])

  const haggaState = hagga?.state
  useEffect(() => {
    if (haggaState !== 'starting' && haggaState !== 'stopping') return
    let cancelled = false
    let timer: number
    const deadline = Date.now() + LOAD_TIMEOUT_MS
    const poll = async () => {
      try {
        const result = await getMapSpinUp()
        if (!cancelled) setHagga(result.hagga ?? null)
      } catch {
        // Keep the last observed state and let Refresh display connection errors.
      }
      if (!cancelled && Date.now() < deadline) timer = window.setTimeout(poll, LOAD_POLL_MS)
    }
    timer = window.setTimeout(poll, LOAD_POLL_MS)
    return () => { cancelled = true; window.clearTimeout(timer) }
  }, [haggaState])

  const onHaggaLifecycle = async (start: boolean) => {
    if (!start && !window.confirm(`Stop Hagga?\n\n${HAGGA_TRAVEL_WARNING}`)) return
    setBusy('hagga-lifecycle'); setError(null); setMessage(null); setFixLog(null)
    try {
      const result = await setHaggaLifecycle(start)
      await refresh()
      if (result.ok) setMessage(result.message)
      else setError(result.message)
    } catch (e) {
      const mutationError = e instanceof ApiError ? e.message : String(e)
      await refresh()
      setError(mutationError)
    } finally {
      setBusy(null)
    }
  }

  const onToggle = useCallback(async (m: SpinUpMap, next: boolean) => {
    if (next && m.map === 'PolarCap_1' && !window.confirm(POLAR_SINK_MEMORY_WARNING)) return
    setBusy(m.map); setMessage(null); setError(null)
    if (!next) { stopTracking(m.map); dismissLoadError(m.map) }
    // optimistic
    setMaps(prev => prev?.map(x => x.map === m.map
      ? { ...x, enabled: next, minServers: next ? (x.availablePartitions ?? 1) : 0 }
      : x) ?? prev)
    try {
      const r = await setMapSpinUp(m.map, next)
      await refresh()
      if (r.ok) {
        setMessage(r.message ?? (next ? `${m.label} spin-up enabled.` : `${m.label} spin-up disabled.`))
      } else {
        setError(r.message ?? 'The change may not have applied.')
      }
      // Once the floor is set, watch the pod actually come up (on-demand maps only).
      if (!nextGen && next && r.ok && ON_DEMAND_KEY[m.map] && !pollMeta.current[m.map]) startTracking(m.map)
    } catch (e) {
      const mutationError = e instanceof ApiError ? e.message : String(e)
      await refresh()
      setError(mutationError)
    } finally {
      setBusy(null)
    }
  }, [refresh, startTracking, stopTracking, dismissLoadError, nextGen])

  const onStartRetail = useCallback(async (s: SpinUpNotStartedSection) => {
    const ok = confirmRoutineAction(
      `Start ${s.label} for the first time?\n\n`
      + 'This creates its director.ini section and keeps one server instance warm '
      + '(MinServers = 1) from now on.\n\n'
      + "It spins up a brand-new server instance, which needs additional Hyper-V VM "
      + 'RAM on top of whatever is already running. Make sure the VM has room before '
      + 'starting several of these back-to-back.',
    )
    if (!ok) return
    setBusy(s.map); setMessage(null); setError(null)
    try {
      const r = await setMapSpinUp(s.map, true)
      await refresh()
      if (r.ok) {
        setMessage(r.message ?? `${s.label} is starting up.`)
      } else {
        setError(r.message ?? 'The change may not have applied.')
      }
    } catch (e) {
      const mutationError = e instanceof ApiError ? e.message : String(e)
      await refresh()
      setError(mutationError)
    } finally {
      setBusy(null)
    }
  }, [refresh])

  const onPartySharing = useCallback(async (m: SpinUpMap, shared: boolean) => {
    setBusy(m.map); setMessage(null); setError(null)
    setMaps(prev => prev?.map(x => x.map === m.map ? { ...x, sharedParties: shared } : x) ?? prev)
    try {
      const r = await setMapPartySharing(m.map, shared)
      await refresh()
      if (r.ok) {
        setMessage(r.message ?? (shared
          ? `${m.label} now allows separate parties to share its server.`
          : `${m.label} now keeps one party per server.`))
      } else {
        setError(r.message ?? 'The party-sharing change may not have applied.')
      }
    } catch (e) {
      const mutationError = e instanceof ApiError ? e.message : String(e)
      await refresh()
      setError(mutationError)
    } finally {
      setBusy(null)
    }
  }, [refresh])

  // Drive the loading counter + readiness polling for any tracked map. Ticks
  // once a second for the elapsed display and polls the live pod state every
  // LOAD_POLL_MS until it's running, times out, or the read fails.
  useEffect(() => {
    const names = Object.keys(tracking)
    if (names.length === 0) return
    const id = window.setInterval(() => {
      const now = Date.now()
      setLoadElapsed(() => {
        const next: Record<string, number> = {}
        for (const name of Object.keys(tracking)) {
          next[name] = Math.floor((now - tracking[name].startedAt) / 1000)
        }
        return next
      })
      for (const name of Object.keys(tracking)) {
        const key = ON_DEMAND_KEY[name]
        const meta = pollMeta.current[name]
        if (!key || !meta || meta.inFlight || now - meta.lastPoll < LOAD_POLL_MS) continue
        const elapsed = now - tracking[name].startedAt
        meta.lastPoll = now
        meta.inFlight = true
        getMapState(key).then(s => {
          if (pollMeta.current[name] !== meta) return
          meta.inFlight = false
          if (s.running) {
            stopTracking(name)
            setMessage(`${s.label ?? name} is ready for travel (took ${fmtElapsed(Math.floor(elapsed / 1000))}).`)
            void refresh()
          } else if (elapsed >= LOAD_TIMEOUT_MS) {
            stopTracking(name)
            setLoadErrors(prev => ({ ...prev, [name]: `${s.label ?? name} didn’t come up: ${diagnoseStuck(s)}` }))
          }
        }).catch(e => {
          if (pollMeta.current[name] !== meta) return
          stopTracking(name)
          const msg = e instanceof ApiError ? e.message : String(e)
          setLoadErrors(prev => ({ ...prev, [name]: `${name} couldn’t load: ${msg}` }))
        })
      }
    }, 1000)
    return () => window.clearInterval(id)
  }, [tracking, refresh, stopTracking])

  const onFixPartitions = useCallback(async () => {
    const ok = confirmRoutineAction(
      'Clear stuck partition pins on the on-demand maps (Deep Desert, Arrakeen, '
      + 'Harko Village) so the director can re-assign partitions and spin them up '
      + 'on demand?\n\n'
      + 'Safety:\n'
      + '• Only those 3 maps are touched. Overmap and Survival_1 are never affected.\n'
      + '• Any map with a running pod is skipped — no live session will be disturbed.\n'
      + '• Partitions are re-assigned by the director on next spawn.\n\n'
      + 'Use this when a map refuses to launch after a reboot or BG restart.',
    )
    if (!ok) return
    setFixBusy(true); setMessage(null); setError(null); setFixLog(null)
    try {
      const r = await fixOnDemandPartitions()
      setMessage(r.message ?? 'Partition cleanup ran.')
      const tail = (r.logTail && r.logTail.trim().length > 0) ? r.logTail : (r.output ?? '')
      setFixLog(tail || null)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : String(e))
    } finally {
      setFixBusy(false)
    }
  }, [])

  const onRestartPods = useCallback(async (key: 'survival' | 'deepdesert', label: string) => {
    const ok = window.confirm(
      `Restart ${label}?\n\n`
      + (nextGen ? '' : 'The operator recreates the running pods in about 60–120 seconds.\n\n')
      + 'Anyone currently on the map will be disconnected. '
      + (key === 'survival'
        ? 'Survival_1 hosts the persistent Hagga overworld, so this affects the main world.'
        : 'Use this when Deep Desert is stuck or misbehaving.'),
    )
    if (!ok) return
    setRestartBusy(key); setMessage(null); setError(null); setFixLog(null)
    try {
      const r = await restartMapPods(key)
      setMessage(r.message ?? `${label} restart requested.`)
      if (!r.ok) setError(r.message ?? 'The restart may not have applied.')
      if (r.raw) setFixLog(r.raw)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : String(e))
    } finally {
      setRestartBusy(null)
    }
  }, [nextGen])

  // Reconcile the saved drag-order against the live map list whenever maps load.
  const orderKey = nextGen ? ORDER_KEY + '.nextgen' : ORDER_KEY
  useEffect(() => {
    if (!maps) return
    setOrder(reconcileOrder(loadSavedOrder(orderKey), maps))
  }, [maps, nextGen, orderKey])

  const orderedMaps = useMemo<SpinUpMap[]>(() => {
    if (!maps) return []
    const byKey = new Map(maps.map(m => [m.map, m]))
    const seq = order ?? defaultOrder(maps)
    const out = seq.map(k => byKey.get(k)).filter((m): m is SpinUpMap => Boolean(m))
    // Defensive: append any map missing from the order sequence.
    for (const m of maps) if (!seq.includes(m.map)) out.push(m)
    return out
  }, [maps, order, nextGen])

  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  )

  const onDragEnd = useCallback((e: DragEndEvent) => {
    const { active, over } = e
    if (!over || active.id === over.id) return
    setOrder(prev => {
      const base = prev ?? (maps ? defaultOrder(maps) : [])
      const oldIdx = base.indexOf(String(active.id))
      const newIdx = base.indexOf(String(over.id))
      if (oldIdx < 0 || newIdx < 0) return prev
      const next = arrayMove(base, oldIdx, newIdx)
      try { localStorage.setItem(orderKey, JSON.stringify(next)) } catch { /* ignore */ }
      return next
    })
  }, [maps, nextGen, orderKey])

  const resetOrder = useCallback(() => {
    try { localStorage.removeItem(orderKey) } catch { /* ignore */ }
    setOrder(maps ? defaultOrder(maps) : null)
  }, [maps, nextGen, orderKey])

  const isCustomOrder = useMemo(() => {
    if (!maps || !order) return false
    const def = defaultOrder(maps)
    return order.length !== def.length || order.some((k, i) => k !== def[i])
  }, [maps, order, nextGen])

  const lifecycleActions = (
    <>
      {isCustomOrder && (
        <button
          className="btn-secondary min-h-11 flex-1 justify-center sm:flex-none"
          onClick={resetOrder}
          disabled={loading || busy !== null || fixBusy}
          title={nextGen ? 'Sort maps alphabetically' : 'Restore the default card order (Deep Desert, Arrakeen, Harko Village first).'}
        >
          <Icon name="RotateCcw" size={14} /> Reset order
        </button>
      )}
      {!nextGen && <button
        className="btn-secondary min-h-11 flex-1 justify-center sm:flex-none"
        onClick={() => { void onFixPartitions() }}
        disabled={loading || busy !== null || fixBusy}
        title="Clear stuck igwsss.spec.partitions pins on Deep Desert / Arrakeen / Harko Village. Safe — only touches those 3 maps, skips any with a running pod, and never touches Overmap or Survival_1."
      >
        <Icon name={fixBusy ? 'Loader2' : 'Wrench'} size={15} className={fixBusy ? 'animate-spin' : ''} />
        {fixBusy ? 'Fixing…' : 'Fix partitions'}
      </button>}
      <button className="btn-secondary min-h-11 flex-1 justify-center sm:flex-none" onClick={() => { void refresh() }} disabled={loading || busy !== null || fixBusy}>
        <Icon name="RefreshCw" size={15} className={loading ? 'animate-spin' : ''} /> Refresh
      </button>
    </>
  )

  return (
    <>
      {embedded ? (
        <div
          aria-label="Map lifecycle actions"
          className="mb-4 grid grid-cols-2 gap-2 min-[460px]:flex min-[460px]:flex-wrap min-[460px]:justify-end"
        >
          {lifecycleActions}
        </div>
      ) : (
        <PageHeader
          title="Map SpinUp"
          icon="Power"
          description={nextGen ? 'Keep optional maps running and choose which ones start with the battlegroup.' : 'Keep map servers warm. Deep Desert starts every configured partition; other maps keep one warm. Hot-swappable — no restart needed. Drag cards to reorder.'}
          actions={lifecycleActions}
        />
      )}

      <div className="mb-4 flex flex-wrap items-start gap-3">
        <RemoteMapQr />
        <div className="grid min-w-0 flex-1 grid-cols-1 min-[360px]:grid-cols-2 gap-2 sm:flex sm:flex-wrap sm:items-center sm:justify-center sm:gap-3">
        <button
          className="btn-secondary min-h-11 w-full justify-center sm:w-auto"
          onClick={() => { void onRestartPods('survival', 'Hagga (Survival_1)') }}
          disabled={loading || busy !== null || fixBusy || restartBusy !== null || (hagga != null && hagga.state !== 'ready')}
          title={nextGen ? 'Restart Hagga Basin and disconnect players on that map.' : 'Delete and recreate the Hagga pods. Disconnects players on the main world.'}
        >
          <Icon name={restartBusy === 'survival' ? 'Loader2' : 'RotateCcw'} size={15} className={restartBusy === 'survival' ? 'animate-spin' : ''} />
          {restartBusy === 'survival' ? 'Restarting…' : 'Restart Hagga'}
        </button>
        <button
          className="btn-secondary min-h-11 w-full justify-center sm:w-auto"
          onClick={() => { void onRestartPods('deepdesert', 'Deep Desert') }}
          disabled={loading || busy !== null || fixBusy || restartBusy !== null}
          title={nextGen ? 'Restart Deep Desert and disconnect players on that map.' : 'Delete and recreate the Deep Desert pods. Disconnects players on that map.'}
        >
          <Icon name={restartBusy === 'deepdesert' ? 'Loader2' : 'RotateCcw'} size={15} className={restartBusy === 'deepdesert' ? 'animate-spin' : ''} />
          {restartBusy === 'deepdesert' ? 'Restarting…' : 'Restart Deep Desert'}
        </button>
        </div>
      </div>

      {warmQueue && <p role="status" className="card p-3 mb-4 text-sm text-warning">{warmQueue}</p>}
      {nextGen && <NextGenMapMemory labels={{ Survival_1: 'Hagga Basin', Overmap: 'Overmap', ...Object.fromEntries((maps ?? []).map(map => [map.map, map.label])) }} />}

      {hagga && (
        <section aria-label="Hagga Basin lifecycle" className="card mb-4 p-4 flex flex-wrap items-start justify-between gap-3">
          <div className="min-w-0 flex-1 basis-60">
            <div className="flex items-center gap-2">
              <h2 className="text-sm font-semibold text-text">Hagga Basin</h2>
              <span role="status" className={hagga.state === 'ready' ? 'pill-success' : 'pill-muted'}>
                {HAGGA_STATUS[hagga.state]}
              </span>
            </div>
            <p className="mt-2 text-sm text-text-muted">{HAGGA_TRAVEL_WARNING}</p>
            {hagga.reason && <p className="mt-1 text-sm text-text-muted">{hagga.reason}</p>}
          </div>
          <button
            type="button"
            className={`${hagga.state === 'ready' ? 'btn-danger' : 'btn-primary'} min-h-11`}
            onClick={() => { void onHaggaLifecycle(hagga.state === 'stopped') }}
            disabled={loading || busy !== null || fixBusy || restartBusy !== null || !['ready', 'stopped'].includes(hagga.state)}
          >
            <Icon name={busy === 'hagga-lifecycle' ? 'Loader2' : 'Power'} size={15} className={busy === 'hagga-lifecycle' ? 'animate-spin' : ''} />
            {hagga.state === 'stopping' || hagga.state === 'ready' ? 'Stop Hagga' : 'Start Hagga'}
          </button>
        </section>
      )}

      {!nextGen && <div className="mb-4 rounded-lg border border-warning/60 bg-warning/15 px-3 py-3 sm:px-4 flex items-start gap-3">
        <Icon name="AlertTriangle" size={20} className="shrink-0 mt-0.5 text-warning" />
        <div className="text-sm text-warning">
          <div className="font-bold uppercase tracking-wide mb-1">RAM requirement</div>
          <span className="text-warning/90">
            Because the RAM allocated to each map can be customized, some maps may not spin up if the
            Hyper-V VM doesn't have enough memory to support all of them at once. OverMap, Hagga, and
            DeepDesert alone can consume <strong>31–35 GB</strong> at the default level — adjust
            accordingly. Optional maps can start on demand when a player tries to enter, which may mean
            a longer load while the map spins up. Keep Warm starts those maps ahead of time.
          </span>
        </div>
      </div>}

      <section className="card p-4 mb-4">
        <label className="flex items-start gap-3">
          <input
            type="checkbox"
            className="mt-1 accent-accent"
            checked={sequenceEnabled === true}
            disabled={sequenceEnabled === null || sequenceSaving}
            onChange={event => { void onSequenceChange(event.target.checked) }}
            aria-describedby="keep-warm-startup-description"
          />
          <span>
            <span className="block font-medium text-text">Sequence Keep Warm maps on startup</span>
            <span id="keep-warm-startup-description" className="block mt-1 text-sm text-text-muted">
              Starts optional maps one at a time after Overmap and Hagga are ready, with Deep Desert last.
              DST waits for each map to become game-ready and moves on if an optional map reports a startup error.
              With sequencing off, maps can start in parallel when capacity allows. Memory balancing is a separate setting.
            </span>
          </span>
        </label>
        {sequenceError && <p className="mt-2 text-sm text-danger" role="alert">{sequenceError}</p>}
      </section>

      {error && (
        <div className="card p-4 mb-4 border-danger/40">
          <p className="text-sm text-danger break-words">{error}</p>
        </div>
      )}
      {message && (
        <div className="card p-4 mb-4 border-accent/40">
          <p className="text-sm text-text">{message}</p>
          {fixLog && (
            <pre className="mt-3 text-[11px] leading-snug text-text-dim font-mono whitespace-pre-wrap break-words max-h-60 overflow-auto border-t border-border/40 pt-2">
              {fixLog}
            </pre>
          )}
        </div>
      )}

      {!maps ? (
        <div className="card p-6">
          <p className="text-sm text-text-dim italic">{loading ? 'Loading…' : 'No data yet.'}</p>
        </div>
      ) : (
        <>
          {missingSections.length > 0 && (
            <MissingSectionsGroup sections={missingSections} />
          )}
          {notStartedSections.length > 0 && (
            <NotStartedSectionsGroup sections={notStartedSections} busy={busy} onStart={onStartRetail} />
          )}
          <MapGroup
            title="Maps"
            hint={nextGen ? 'Keep Warm starts selected maps with the battlegroup. Use the sequencing option to start them one at a time.' : "Deep Desert keeps all configured partitions warm; other maps keep one server warm. Some maps don't ship MinServers natively — enabling those may be ignored or consume additional RAM."}
            maps={orderedMaps}
            busy={busy}
            onToggle={onToggle}
            onPartySharing={onPartySharing}
            loadElapsed={loadElapsed}
            loadErrors={loadErrors}
            onDismissError={dismissLoadError}
            sensors={sensors}
            onDragEnd={onDragEnd}
          />
        </>
      )}
    </>
  )
}

// Maps DST expects a director.ini section for, but whose [ Map_Name ] header
// is entirely absent — a config gap, not something the user can toggle here.
// Rendered separately from the normal cards since there's nothing to enable.
function MissingSectionsGroup({ sections }: { sections: SpinUpMissingSection[] }) {
  return (
    <section className="mb-6">
      <h2 className="text-sm font-semibold uppercase tracking-wider mb-1 flex items-center gap-2 text-danger">
        <Icon name="AlertTriangle" size={14} className="text-danger" />
        Missing from director.ini
      </h2>
      <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3">
        {sections.map(s => (
          <div key={s.map} className="card p-4 flex flex-col gap-1 border-danger/40">
            <div className="text-sm font-semibold truncate">{s.label}</div>
            <div className="text-xs text-text-dim font-mono truncate">{s.map}</div>
            <p className="text-xs text-danger mt-1 break-words">{s.message}</p>
          </div>
        ))}
      </div>
    </section>
  )
}

// Retail maps whose section is absent only because they haven't been
// started yet - the normal, low-severity case. Deliberately calmer than
// MissingSectionsGroup: an info tone, not danger, since this isn't
// game-breaking, just a one-time "hasn't run yet" state.
function NotStartedSectionsGroup({ sections, busy, onStart }: {
  sections: SpinUpNotStartedSection[]
  busy: string | null
  onStart: (s: SpinUpNotStartedSection) => void
}) {
  return (
    <section className="mb-6">
      <h2 className="text-sm font-semibold uppercase tracking-wider mb-1 flex items-center gap-2 text-info">
        <Icon name="Info" size={14} className="text-info" />
        Not started yet
      </h2>
      <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3">
        {sections.map(s => (
          <div key={s.map} className="card p-4 flex flex-col gap-1 border-info/40">
            <div className="text-sm font-semibold truncate">{s.label}</div>
            <div className="text-xs text-text-dim font-mono truncate">{s.map}</div>
            <p className="text-xs text-text-dim mt-1 break-words">{s.message}</p>
            <button
              type="button"
              className="btn-secondary min-h-9 mt-2 justify-center"
              disabled={busy !== null}
              onClick={() => onStart(s)}
            >
              <Icon name={busy === s.map ? 'Loader2' : 'Power'} size={14} className={busy === s.map ? 'animate-spin' : ''} />
              {busy === s.map ? 'Starting…' : 'Start it'}
            </button>
          </div>
        ))}
      </div>
    </section>
  )
}

function MapGroup({ title, hint, tone = 'text', maps, busy, onToggle, onPartySharing, loadElapsed, loadErrors, onDismissError, sensors, onDragEnd }: {
  title: string
  hint: string
  tone?: 'text' | 'warning'
  maps: SpinUpMap[]
  busy: string | null
  onToggle: (m: SpinUpMap, next: boolean) => void
  onPartySharing: (m: SpinUpMap, shared: boolean) => void
  loadElapsed: Record<string, number>
  loadErrors: Record<string, string>
  onDismissError: (mapName: string) => void
  sensors: ReturnType<typeof useSensors>
  onDragEnd: (e: DragEndEvent) => void
}) {
  if (maps.length === 0) return null
  const headColor = tone === 'warning' ? 'text-warning' : 'text-text-muted'
  return (
    <section className="mb-6">
      <h2 className={`text-sm font-semibold uppercase tracking-wider mb-1 flex items-center gap-2 ${headColor}`}>
        {tone === 'warning' && <Icon name="AlertTriangle" size={14} className="text-warning" />}
        {title}
      </h2>
      <p className="text-xs text-text-dim mb-3 max-w-3xl">{hint}</p>
      <DndContext sensors={sensors} collisionDetection={closestCenter} onDragEnd={onDragEnd}>
        <SortableContext items={maps.map(m => m.map)} strategy={rectSortingStrategy}>
          <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3">
            {maps.map(m => (
              <SortableMapCard
                key={m.map}
                map={m}
                busy={busy}
                onToggle={onToggle}
                onPartySharing={onPartySharing}
                elapsed={loadElapsed[m.map]}
                loadError={loadErrors[m.map]}
                onDismissError={onDismissError}
              />
            ))}
          </div>
        </SortableContext>
      </DndContext>
    </section>
  )
}

function SortableMapCard({ map: m, busy, onToggle, onPartySharing, elapsed, loadError, onDismissError }: {
  map: SpinUpMap
  busy: string | null
  onToggle: (m: SpinUpMap, next: boolean) => void
  onPartySharing: (m: SpinUpMap, shared: boolean) => void
  elapsed?: number
  loadError?: string
  onDismissError: (mapName: string) => void
}) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } =
    useSortable({ id: m.map })
  const style: React.CSSProperties = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.4 : busy === m.map ? 0.6 : undefined,
  }
  const loading = m.enabled && elapsed !== undefined
  return (
    <div
      ref={setNodeRef}
      style={style}
      className="card p-4 flex flex-col gap-2"
    >
      <div className="flex items-center gap-3">
        <button
          type="button"
          className="shrink-0 -ml-1 min-h-11 min-w-11 inline-flex items-center justify-center text-text-dim hover:text-text cursor-grab active:cursor-grabbing touch-none"
          title="Drag to reorder"
          {...attributes}
          {...listeners}
        >
          <Icon name="GripVertical" size={16} />
        </button>
        <label className="flex items-center justify-between gap-3 flex-1 min-w-0 cursor-pointer">
          <div className="min-w-0">
            <div className="text-sm font-semibold truncate">{m.label}</div>
            <div className="text-xs text-text-dim font-mono truncate">{m.map}</div>
            {m.map.startsWith('DeepDesert_1') && (m.availablePartitions ?? 1) > 1 && (
              <div className="text-[10px] text-warning mt-0.5">
                {m.availablePartitions} configured partitions
              </div>
            )}
          </div>
          <div className="flex items-center gap-2 shrink-0">
            {m.startupQueued ? (
              <span className="pill-warning">{m.demandPhase === 'Queued' ? 'Travel queued' : 'Queued at startup'}</span>
            ) : m.startupError && (m.enabled || m.demandPhase === 'Failed') ? (
              <span className="pill-warning" title={m.startupError}>Startup failed</span>
            ) : m.demandPhase === 'Stopping' ? (
              <span className="pill-warning">Stopping</span>
            ) : m.demandPhase === 'Starting' || (!m.enabled && m.runtimeState === 'running' && m.gameReady !== true) ? (
              <span className="pill-warning">Waiting for game readiness</span>
            ) : m.enabled && m.runtimeState && ['exited', 'stopped', 'not-created', 'configured', 'created'].includes(m.runtimeState) ? (
              <span className="pill-muted">Stopped</span>
            ) : loading ? (
              <span className="pill-warning" title="Waiting for the game server to report ready for travel">
                <Icon name="Loader2" size={10} className="animate-spin" /> Loading… {fmtElapsed(elapsed)}
              </span>
            ) : m.enabled && (m.gameReady === false || m.runtimeState === 'running' && m.gameReady !== true) ? (
              <span className="pill-warning">Waiting for game readiness</span>
            ) : m.map.startsWith('DeepDesert_1') && m.enabled ? (
              <span className={m.gameReady ? 'pill-success' : 'pill-warning'}>
                {m.gameReady ? 'Ready for travel' : 'Waiting for game readiness'}
              </span>
            ) : (
              <span className={m.enabled ? 'pill-success' : 'pill-muted'}>
                {m.enabled ? 'Warm' : m.gameReady ? 'Ready for travel' : 'Off'}
              </span>
            )}
            <input
              type="checkbox"
              className="h-4 w-4 accent-accent"
              checked={m.enabled}
              disabled={busy !== null}
              onChange={e => onToggle(m, e.target.checked)}
            />
          </div>
        </label>
      </div>
      {!!m.namedPartitions?.length && (
        <ul className="space-y-1 rounded border border-border px-2.5 py-2 text-xs text-text-muted" aria-label="Named partitions">
          {m.namedPartitions.map(({ partitionId, name }) => (
            <li key={partitionId}><span className="text-text">{name}</span> · partition {partitionId}</li>
          ))}
        </ul>
      )}
      {m.map.startsWith('DeepDesert_1') && !m.enabled && (
        <p className="text-xs text-text-dim">If travel stalls, enable keep-warm here and wait for Ready for travel before retrying.</p>
      )}
      {m.supportsPartySharing && (
        <label className="flex items-start justify-between gap-3 border-t border-border/40 pt-2 text-xs cursor-pointer">
          <span>
            <span className="block font-semibold text-text">Shared multiplayer</span>
            <span className="text-text-dim">
              Let separate parties use the same Zanovar server instead of limiting it to one party.
            </span>
          </span>
          <input
            type="checkbox"
            className="mt-0.5 h-4 w-4 shrink-0 accent-accent"
            checked={m.sharedParties === true}
            disabled={busy !== null}
            onChange={e => onPartySharing(m, e.target.checked)}
          />
        </label>
      )}
      {loadError && (
        <div className="flex items-start gap-2 rounded-md border border-danger/40 bg-danger/10 px-2.5 py-1.5 text-xs text-danger">
          <Icon name="AlertTriangle" size={13} className="shrink-0 mt-0.5" />
          <span className="flex-1 break-words">{loadError}</span>
          <button
            type="button"
            className="shrink-0 text-danger/70 hover:text-danger"
            title="Dismiss"
            onClick={() => onDismissError(m.map)}
          >
            <Icon name="X" size={13} />
          </button>
        </div>
      )}
    </div>
  )
}
