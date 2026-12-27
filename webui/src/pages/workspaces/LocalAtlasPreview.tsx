import { useCallback, useEffect, useLayoutEffect, useRef, useState } from 'react'
import { TOKEN_KEYS } from '../../theme/tokens'
import { useScreenAwake } from '../../hooks/useScreenAwake'

/** Local development bridge while the verified collector is being packaged.
 * Release builds never connect to a research service or include its access key.
 */
export function getLocalAtlasPreviewUrl(development: boolean, value: unknown): string | null {
  return development ? getAtlasEmbedUrl(value) : null
}

export function getAtlasEmbedUrl(value: unknown): string | null {
  if (typeof value !== 'string' || !value) return null
  try {
    if (value.startsWith('/api/v1/maps/atlas/view')) {
      const url = new URL(value, window.location.origin)
      if (url.origin !== window.location.origin || url.pathname !== '/api/v1/maps/atlas/view' || url.hash) return null
      if ([...url.searchParams.keys()].some(key => !['t', 'embedded', 'view'].includes(key))) return null
      url.searchParams.delete('view')
      url.searchParams.set('embedded', '1')
      return url.pathname + url.search
    }
    const url = new URL(value)
    if (url.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(url.hostname)
      || url.username || url.password || url.pathname !== '/' || !url.searchParams.get('key')) return null
    url.searchParams.delete('view')
    url.searchParams.set('embedded', '1')
    url.hash = ''
    return url.href
  } catch { return null }
}

export const localAtlasPreviewUrl = import.meta.env.DEV && import.meta.env.MODE !== 'test'
  ? getLocalAtlasPreviewUrl(true, import.meta.env.VITE_LOCAL_ATLAS_URL)
  : null

export function LocalAtlasPreview({ url, visible = true }: { url: string; visible?: boolean }) {
  const frame = useRef<HTMLIFrameElement>(null)
  const toolbar = useRef<HTMLDivElement>(null)
  const [height, setHeight] = useState<number | null>(null)
  const [expanded, setExpanded] = useState(false)
  const [viewerPaused, setViewerPaused] = useState(false)
  const [keepAwake, setKeepAwake] = useState(() => {
    try { return sessionStorage.getItem('dst-atlas-screen-awake') !== 'off' } catch { return true }
  })
  const awake = useScreenAwake(visible && !viewerPaused && keepAwake)
  const changeAwake = () => {
    if (awake === 'unavailable') {
      window.dispatchEvent(new Event('dst-screen-awake-retry'))
      return
    }
    setKeepAwake(!keepAwake)
    try { sessionStorage.setItem('dst-atlas-screen-awake', keepAwake ? 'off' : 'on') } catch { /* Storage is optional. */ }
  }
  useEffect(() => {
    if (!visible) return
    window.dispatchEvent(new CustomEvent('dst-map-viewer-paused', {detail:viewerPaused}))
    return () => { window.dispatchEvent(new CustomEvent('dst-map-viewer-paused', {detail:false})) }
  }, [viewerPaused, visible])
  useEffect(() => {
    const origin = new URL(url, window.location.href).origin
    const receive = (event: MessageEvent) => {
      if (event.origin !== origin || event.source !== frame.current?.contentWindow) return
      if (event.data?.type === 'dst-atlas-toggle-expand') setExpanded(value => !value)
      if (event.data?.type === 'dst-atlas-collapse') setExpanded(false)
      if (event.data?.type === 'dst-atlas-viewer-paused' && typeof event.data.paused === 'boolean') setViewerPaused(event.data.paused)
      if (event.data?.type === 'dst-atlas-viewer-activity') window.dispatchEvent(new Event('dst-screen-awake-activity'))
    }
    window.addEventListener('message', receive)
    return () => window.removeEventListener('message', receive)
  }, [url])
  useEffect(() => {
    frame.current?.contentWindow?.postMessage({type:'dst-atlas-expanded', expanded}, new URL(url, window.location.href).origin)
    if (!expanded || !visible) return
    const previous = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    const escape = (event: KeyboardEvent) => { if (event.key === 'Escape') setExpanded(false) }
    window.addEventListener('keydown', escape)
    return () => { document.body.style.overflow = previous; window.removeEventListener('keydown', escape) }
  }, [expanded, url, visible])
  const syncVisibility = useCallback(() => {
    frame.current?.contentWindow?.postMessage({type:'dst-atlas-visibility', visible}, new URL(url, window.location.href).origin)
  }, [url, visible])
  useEffect(syncVisibility, [syncVisibility])
  const syncTheme = useCallback(() => {
    const style = getComputedStyle(document.documentElement)
    const tokens = Object.fromEntries(TOKEN_KEYS.map(key => [key, style.getPropertyValue(key).trim()]))
    frame.current?.contentWindow?.postMessage({ type: 'dst-atlas-theme', tokens }, new URL(url, window.location.href).origin)
  }, [url])
  useEffect(() => {
    const observer = new MutationObserver(syncTheme)
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['style', 'class'] })
    syncTheme()
    return () => observer.disconnect()
  }, [syncTheme])
  useLayoutEffect(() => {
    const iframe = frame.current
    if (!visible || expanded || !iframe) return
    const start = iframe.closest('[data-atlas-viewport-start]')
    const scroll = iframe.closest('[data-app-scroll-container], [data-app-scroll-host]')
    const docks = iframe.closest('.spatial-workspace')?.querySelectorAll('.spatial-bottom, .spatial-dock')
    let scheduled = 0
    const measure = () => {
      const bounds = iframe.getBoundingClientRect()
      const scrollBounds = scroll?.getBoundingClientRect()
      const top = Math.max(0, scrollBounds?.top ?? 0)
      let bottom = Math.min(window.innerHeight, scrollBounds?.bottom ?? window.innerHeight)
      docks?.forEach(element => {
        const dock = element.getBoundingClientRect()
        if (dock.height > 0 && dock.top > top && dock.left < bounds.right && dock.right > bounds.left) bottom = Math.min(bottom, dock.top)
      })
      // The player portal scrolls to its map section. The workspace keeps its tabs visible.
      const controlsHeight = start
        ? bounds.top - start.getBoundingClientRect().top
        : bounds.top - top + (scroll?.scrollTop ?? window.scrollY)
      setHeight(Math.max(160, Math.floor(bottom - top - controlsHeight - 20)))
    }
    const schedule = () => {
      cancelAnimationFrame(scheduled)
      scheduled = requestAnimationFrame(measure)
    }
    const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(schedule) : null
    if (scroll) observer?.observe(scroll)
    if (toolbar.current) observer?.observe(toolbar.current)
    docks?.forEach(element => observer?.observe(element))
    measure()
    window.addEventListener('resize', schedule)
    window.addEventListener('focus', schedule)
    window.addEventListener('pageshow', schedule)
    return () => {
      cancelAnimationFrame(scheduled)
      observer?.disconnect()
      window.removeEventListener('resize', schedule)
      window.removeEventListener('focus', schedule)
      window.removeEventListener('pageshow', schedule)
    }
  }, [expanded, url, visible])
  return (
    <div data-map-expanded={expanded} className={expanded ? 'fixed inset-0 z-[65000] flex flex-col bg-base' : ''}>
      <div ref={toolbar} className={expanded ? 'absolute right-2 top-2 z-10 flex flex-col items-end gap-1' : 'mb-1 flex flex-wrap items-center justify-end gap-2'}>
        <div className="flex flex-wrap items-center justify-end gap-2">
        <span role="status" className="text-xs text-text-muted">{viewerPaused ? 'Live map paused' : !keepAwake ? 'Screen sleep allowed' : awake === 'active' ? 'Screen keep-awake active' : awake === 'unavailable' ? 'Screen keep-awake unavailable' : 'Keeping screen awake…'}</span>
        {!viewerPaused && <button type="button" data-screen-awake aria-pressed={awake === 'active'} className="btn-secondary text-sm" onClick={changeAwake}>
          {!keepAwake ? 'Keep screen awake' : awake === 'unavailable' ? 'Retry keep-awake' : 'Allow screen sleep'}
        </button>}
        </div>
        {expanded && <button type="button" className="btn-secondary text-sm" onClick={() => setExpanded(false)}>Restore map</button>}
      </div>
      <iframe
      ref={frame}
      onLoad={() => { syncTheme(); syncVisibility() }}
      title="Own-server live atlas"
      src={url}
      allow="fullscreen"
      referrerPolicy="no-referrer"
      className={expanded ? 'block min-h-0 w-full flex-1 border-0' : 'block w-full min-h-0 rounded-lg border border-border'}
      style={expanded ? {height:'100dvh', minHeight:0} : { height: height === null ? 'calc(100dvh - 280px)' : `${height}px` }}
    />
    </div>
  )
}
