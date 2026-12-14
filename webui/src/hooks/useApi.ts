import { useEffect, useState, useCallback, useRef } from 'react'
import { api } from '../api/client'
import { onShellWindowActivated } from '../util/shellBridge'

type Options = {
  intervalMs?: number
  wakePath?: string
  enabled?: boolean
}

export type AsyncState<T> = {
  data: T | null
  loading: boolean
  error: string | null
  refresh: () => Promise<void>
  replaceData: (value: T) => void
}

export function useApi<T>(path: string, opts: Options = {}): AsyncState<T> {
  const { intervalMs = 0, enabled = true, wakePath } = opts
  const [data, setData] = useState<T | null>(null)
  const [loading, setLoading] = useState<boolean>(true)
  const [error, setError] = useState<string | null>(null)
  const mountedRef = useRef(true)
  const pathRef = useRef(path)
  const enabledRef = useRef(enabled)
  const inFlightRef = useRef<{ key: string; requestPath: string; promise: Promise<void> } | null>(null)
  const requestVersionRef = useRef(0)

  const lastFetchRef = useRef(0)
  const lastWakeRef = useRef(-Infinity)
  pathRef.current = path
  enabledRef.current = enabled

  const fetchOnce = useCallback(async (requestPath = path) => {
    if (!enabled) return
    const key = path
    const current = inFlightRef.current
    // A foreground request may supersede a regular poll. Subsequent polls
    // and duplicate foreground events share the fresh request.
    if (current?.key === key && (requestPath === path || current.requestPath === requestPath)) {
      return current.promise
    }
    const requestVersion = ++requestVersionRef.current
    const request = (async () => {
      lastFetchRef.current = Date.now()
      setLoading(true)
      try {
        const out = await api<T>(requestPath)
        if (mountedRef.current && enabledRef.current && pathRef.current === key &&
            requestVersionRef.current === requestVersion) {
          setData(out)
          setError(null)
        }
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e)
        if (mountedRef.current && enabledRef.current && pathRef.current === key &&
            requestVersionRef.current === requestVersion) setError(msg)
      } finally {
        if (mountedRef.current && enabledRef.current && pathRef.current === key &&
            requestVersionRef.current === requestVersion) setLoading(false)
      }
    })()
    inFlightRef.current = { key, requestPath, promise: request }
    try {
      await request
    } finally {
      if (inFlightRef.current?.promise === request) inFlightRef.current = null
    }
  }, [path, enabled])

  useEffect(() => {
    mountedRef.current = true
    void fetchOnce()
    let id: number | undefined
    if (intervalMs > 0 && enabled) {
      id = window.setInterval(() => { void fetchOnce() }, intervalMs)
    }

    // This app is designed to stay open indefinitely. Browsers throttle
    // setInterval in backgrounded tabs and freeze it entirely while the
    // machine sleeps, so when the operator returns to an always-open Server
    // Health window the polled data can be badly stale and won't refresh
    // until the next (possibly long-delayed) tick. Re-fetch the moment the
    // page regains visibility or window focus so what they see is current.
    // Coalesce the two events (and avoid hammering right after a tick) with a
    // short staleness guard.
    let onWake: (() => void) | undefined
    let unsubscribeShell: (() => void) | undefined
    if (intervalMs > 0 && enabled) {
      const staleAfter = Math.min(intervalMs, 5_000)
      const refreshOnWake = () => {
        const now = Date.now()
        if (wakePath) {
          if (now - lastWakeRef.current < 500) return
          lastWakeRef.current = now
          void fetchOnce(wakePath)
        } else if (now - lastFetchRef.current >= staleAfter) {
          void fetchOnce()
        }
      }
      onWake = () => {
        if (document.visibilityState === 'visible') refreshOnWake()
      }
      if (wakePath) unsubscribeShell = onShellWindowActivated(refreshOnWake)
      document.addEventListener('visibilitychange', onWake)
      window.addEventListener('focus', onWake)
    }

    return () => {
      mountedRef.current = false
      if (id) window.clearInterval(id)
      unsubscribeShell?.()
      if (onWake) {
        document.removeEventListener('visibilitychange', onWake)
        window.removeEventListener('focus', onWake)
      }
    }
  }, [fetchOnce, intervalMs, enabled, wakePath])

  const replaceData = useCallback((value: T) => {
    if (!mountedRef.current || !enabledRef.current) return
    // A forced result supersedes any older poll still in flight.
    ++requestVersionRef.current
    setData(value)
    setError(null)
    setLoading(false)
  }, [])

  const refresh = useCallback(() => fetchOnce(), [fetchOnce])
  return { data, loading, error, refresh, replaceData }
}
