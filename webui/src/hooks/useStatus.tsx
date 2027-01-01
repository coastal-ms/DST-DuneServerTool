import { createContext, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import { useApi } from './useApi'
import type { StatusSnapshot } from '../api/types'
import { api, ApiError } from '../api/client'
import { useHealthRefreshPreset } from './useHealthRefresh'
import { useSoloInstallation } from './useInstallationMode'

type StatusCtx = {
  status: StatusSnapshot | null
  loading: boolean
  error: string | null
  refresh: () => Promise<void>
  forceRefresh: (skipPortRecheck?: boolean) => Promise<void>
  vmManagementUpdate: { phase: 'checking' | 'current' } | { phase: 'failed'; message: string } | null
  retryVmManagementUpdate: () => void
}

const Ctx = createContext<StatusCtx | null>(null)

export const STATUS_CACHE_KEY = 'dst.status.last.v1'
export const STATUS_CACHE_MAX_AGE_MS = 30 * 60 * 1000

type StatusStorage = Pick<Storage, 'getItem' | 'setItem'>

export function readCachedStatus(
  storage: StatusStorage = localStorage,
  now = Date.now(),
): StatusSnapshot | null {
  try {
    const raw = storage.getItem(STATUS_CACHE_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw) as {
      savedAt?: unknown
      status?: Partial<StatusSnapshot>
    }
    if (
      typeof parsed.savedAt !== 'number'
      || !Number.isFinite(parsed.savedAt)
      || parsed.savedAt > now
      || now - parsed.savedAt > STATUS_CACHE_MAX_AGE_MS
      || !parsed.status
      || typeof parsed.status.ts !== 'string'
      || !parsed.status.vm
      || typeof parsed.status.vm !== 'object'
    ) return null
    const cached = { ...parsed.status }
    delete cached.nextGenUpdate
    return cached as StatusSnapshot
  } catch {
    return null
  }
}

export function writeCachedStatus(
  status: StatusSnapshot,
  storage: StatusStorage = localStorage,
  now = Date.now(),
): void {
  try {
    const cached = { ...status }
    delete cached.nextGenUpdate
    storage.setItem(STATUS_CACHE_KEY, JSON.stringify({ savedAt: now, status: cached }))
  } catch {
    // Storage may be disabled or full; live status remains authoritative.
  }
}

export function StatusProvider({ children }: { children: ReactNode }) {
  const refreshPreset = useHealthRefreshPreset()
  const soloOnly = useSoloInstallation()
  const [mapViewerPaused, setMapViewerPaused] = useState(false)
  useEffect(() => {
    const receive = (event: Event) => { setMapViewerPaused((event as CustomEvent).detail === true) }
    window.addEventListener('dst-map-viewer-paused', receive)
    return () => window.removeEventListener('dst-map-viewer-paused', receive)
  }, [])
  const s = useApi<StatusSnapshot>('/api/status', {
    intervalMs: refreshPreset.statusIntervalMs,
    enabled: !soloOnly && !mapViewerPaused,
    wakePath: '/api/status?fresh=1',
  })
  const connectedVm = !soloOnly && s.data?.vm.running ? s.data.vm : undefined
  const backend = connectedVm && (connectedVm.backend ?? 'kubernetes')
  const [vmManagementUpdate, setVmManagementUpdate] = useState<StatusCtx['vmManagementUpdate']>(null)
  const vmManagementRetry = useRef<(() => void) | undefined>(undefined)
  useEffect(() => {
    setVmManagementUpdate(null)
    if (!backend || !['127.0.0.1', 'localhost', '[::1]'].includes(window.location.hostname)) return
    const nextGen = backend === 'nextgen'
    let disposed = false
    let inFlight = false
    let retry: number | undefined
    const update = async () => {
      if (disposed || inFlight) return
      window.clearTimeout(retry)
      inFlight = true
      if (nextGen) setVmManagementUpdate({ phase: 'checking' })
      try {
        const result = await api<{ok?: boolean; pending?: boolean}>(nextGen
          ? '/api/commands/run/update-runtime' : '/api/v1/maps/vm-helper/resume', {
          method: 'POST',
          body: JSON.stringify({ automatic: true }),
        })
        if (!disposed) {
          if (nextGen && !result?.pending) {
            if (result?.ok !== true) throw new Error('DST could not confirm the VM management software is up to date.')
            setVmManagementUpdate({ phase: 'current' })
          }
          if (result?.pending) retry = window.setTimeout(update, 30_000)
        }
      } catch (error) {
        if (!disposed && nextGen) {
          setVmManagementUpdate({
            phase: 'failed',
            message: error instanceof Error ? error.message : 'DST could not reach the paired VM.',
          })
        }
        if (!disposed && (!(error instanceof ApiError) || error.status === 409 || error.status >= 500)) {
          retry = window.setTimeout(() => { void update() }, 60_000)
        }
      } finally {
        inFlight = false
      }
    }
    if (nextGen) vmManagementRetry.current = () => { void update() }
    void update()
    return () => {
      disposed = true
      vmManagementRetry.current = undefined
      window.clearTimeout(retry)
    }
  }, [backend, connectedVm?.name, connectedVm?.ip])

  const [forcing, setForcing] = useState(false)
  const [forceError, setForceError] = useState<string | null>(null)
  const forcedRequest = useRef<Promise<void> | null>(null)
  const [cachedStatus] = useState<StatusSnapshot | null>(() => readCachedStatus())

  useEffect(() => {
    if (s.data) writeCachedStatus(s.data)
  }, [s.data])

  const value: StatusCtx = {
    status:   soloOnly ? null : s.data ?? cachedStatus,
    loading:  !soloOnly && (s.loading || forcing),
    error:    soloOnly ? null : forceError ?? s.error,
    vmManagementUpdate: backend === 'nextgen' ? vmManagementUpdate : null,
    retryVmManagementUpdate: () => vmManagementRetry.current?.(),
    refresh:  s.refresh,
    forceRefresh: async (skipPortRecheck) => {
      if (soloOnly) return
      if (forcedRequest.current) return forcedRequest.current
      setForcing(true); setForceError(null)
      const pending = (async () => {
        try {
          const fresh = skipPortRecheck
            ? await api<StatusSnapshot>('/api/status?fresh=1')
            : await api<StatusSnapshot>('/api/status/refresh', { method: 'POST' })
          s.replaceData(fresh)
        } catch (e) {
          setForceError(`Status refresh failed: ${e instanceof Error ? e.message : String(e)}`)
        } finally {
          setForcing(false); forcedRequest.current = null
        }
      })()
      forcedRequest.current = pending
      return pending
    },
  }
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}

export function useStatus(): StatusCtx {
  const v = useContext(Ctx)
  if (!v) throw new Error('useStatus must be used within <StatusProvider>')
  return v
}

// Progress also appears in the widget, outside the full server-status provider.
export function useStatusSnapshot(): StatusSnapshot | null {
  return useContext(Ctx)?.status ?? null
}
