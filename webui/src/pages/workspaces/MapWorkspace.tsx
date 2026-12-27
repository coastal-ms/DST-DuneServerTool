import { lazy, Suspense, useEffect, useState } from 'react'
import { usePortalAccess } from '../../auth/portalAccess'
import { DataState, FreshnessBadge } from '../../components/platform/DataState'
import { WorkspaceLayout, type WorkspaceTab } from '../../components/platform/WorkspaceLayout'
import { usePlatformCapabilities } from '../../hooks/usePlatformCapabilities'
import { getWorkspace } from '../../platform/workspaces'
import { Navigate, useSearch } from '../../router'
import { LiveMapPreviewDisclosure } from './LiveMapPreviewDisclosure'

const Atlas = lazy(() => import('../WickMaps').then(module => ({ default: module.WickMaps })))
const LiveState = lazy(() => import('./MapLiveState').then(module => ({ default: module.MapLiveState })))
const Lifecycle = lazy(() => import('../MapSpinUp').then(module => ({ default: module.MapSpinUp })))

type MapView = 'atlas' | 'live' | 'lifecycle'

const STATIC_TABS: readonly WorkspaceTab[] = [
  { id: 'atlas', label: 'DD Atlas', to: '/map?view=atlas', icon: 'Map' },
  { id: 'settings', label: 'Server Settings', to: '/server-settings', icon: 'ServerCog' },
  { id: 'instances', label: 'Map instances', to: '/sietches', icon: 'Network' },
  { id: 'lifecycle', label: 'Lifecycle', to: '/map?view=lifecycle', icon: 'Power' },
]

const LIVE_TAB: WorkspaceTab = {
  id: 'live',
  label: 'Live state',
  to: '/map?view=live',
  icon: 'Activity',
}

function currentView(search: string): MapView {
  const view = new URLSearchParams(search).get('view')
  return view === 'live' || view === 'lifecycle' ? view : 'atlas'
}

export default function MapWorkspace({ active = true }: { active?: boolean } = {}) {
  const search = useSearch()
  const requestedView = active ? currentView(search) : 'atlas'
  const { data, loading, error, refresh, hasCapability } = usePlatformCapabilities()
  const capabilityResponseReceived = data !== null
  const liveCacheAvailable = hasCapability('map.live-cache')
  const liveVisible = active && requestedView === 'live' && liveCacheAvailable
  const [liveVisited, setLiveVisited] = useState(liveVisible)
  useEffect(() => {
    if (liveVisible) setLiveVisited(true)
    if (capabilityResponseReceived && !liveCacheAvailable) setLiveVisited(false)
  }, [liveVisible, capabilityResponseReceived, liveCacheAvailable])
  const { canAccessOwnerSurfaces } = usePortalAccess()
  const atlasTabs = canAccessOwnerSurfaces ? STATIC_TABS : STATIC_TABS.slice(0, 1)
  const tabs = liveCacheAvailable
    ? [atlasTabs[0], LIVE_TAB, ...atlasTabs.slice(1)]
    : atlasTabs

  if (requestedView === 'lifecycle' && !canAccessOwnerSurfaces) {
    return <Navigate to="/map?view=atlas" replace preserveLocation />
  }

  if (requestedView === 'live' && !capabilityResponseReceived && loading) {
    return (
      <WorkspaceLayout
        workspace={getWorkspace('map')}
        tabs={atlasTabs}
        activeTab="atlas"
        compact
      >
        <div className="flex min-w-0 flex-col gap-4">
          <LiveMapPreviewDisclosure />
          <DataState state="loading" title="Checking live map availability…" />
        </div>
      </WorkspaceLayout>
    )
  }
  if (requestedView === 'live' && !capabilityResponseReceived && error) {
    return (
      <WorkspaceLayout
        workspace={getWorkspace('map')}
        tabs={atlasTabs}
        activeTab="atlas"
        compact
      >
        <div className="flex min-w-0 flex-col gap-4">
          <LiveMapPreviewDisclosure />
          <div className="flex flex-col items-start gap-3">
            <DataState
              state="error"
              title="Could not check live map availability"
              message={error}
            />
            <button className="btn-secondary min-h-11" onClick={() => { void refresh() }}>
              Retry capability check
            </button>
          </div>
        </div>
      </WorkspaceLayout>
    )
  }
  if (requestedView === 'live' && capabilityResponseReceived && !liveCacheAvailable) {
    return <Navigate to="/map?view=atlas" replace preserveLocation />
  }

  const view = requestedView
  return (
    <WorkspaceLayout
      workspace={getWorkspace('map')}
      tabs={tabs}
      activeTab={view}
      compact
      actions={
        view === 'atlas'
          ? <FreshnessBadge state="fresh" label="Shipped static atlas" />
          : undefined
      }
    >
      {(liveVisible || (liveVisited && liveCacheAvailable)) && <div hidden={!liveVisible}>
        <Suspense fallback={<div className="flex min-w-0 flex-col gap-4">
          <LiveMapPreviewDisclosure />
          <DataState state="loading" title="Loading live map state…" />
        </div>}>
          <LiveState visible={liveVisible} />
        </Suspense>
      </div>}
      {active && view !== 'live' && <Suspense fallback={<DataState state="loading" title={`Loading ${view === 'atlas' ? 'DD Atlas' : 'map lifecycle'}…`} />}>
        {view === 'atlas' ? <Atlas embedded /> : <Lifecycle embedded />}
      </Suspense>}
    </WorkspaceLayout>
  )
}
