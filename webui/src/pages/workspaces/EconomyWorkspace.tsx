import { lazy, Suspense } from 'react'
import { usePortalAccess } from '../../auth/portalAccess'
import { DataState } from '../../components/platform/DataState'
import { WorkspaceLayout, type WorkspaceTab } from '../../components/platform/WorkspaceLayout'
import { getWorkspace } from '../../platform/workspaces'
import { Navigate, useSearch } from '../../router'

const Market = lazy(() => import('../gameplay/MarketTab').then(module => ({ default: module.MarketTab })))
const MarketBot = lazy(() => import('../gameplay/MarketBotTab').then(module => ({ default: module.MarketBotTab })))
const Regent = lazy(() => import('../gameplay/RegentTab').then(module => ({ default: module.RegentTab })))
const Governance = lazy(() => import('../gameplay/LandsraadTab').then(module => ({ default: module.LandsraadTab })))

type EconomyView = 'market' | 'market-bot' | 'regent' | 'governance' | 'inventory'

const TABS: readonly WorkspaceTab[] = [
  { id: 'market', label: 'Market', to: '/economy?view=market', icon: 'Store' },
  { id: 'market-bot', label: 'Market Bot', to: '/economy?view=market-bot', icon: 'Bot' },
  { id: 'regent', label: 'Landsraad Bot', to: '/economy?view=regent', icon: 'Bot' },
  { id: 'governance', label: 'Governance', to: '/economy?view=governance', icon: 'Landmark' },
]

function currentView(search: string): EconomyView {
  const view = new URLSearchParams(search).get('view')
  if (view === 'market-bot' || view === 'regent' || view === 'governance' || view === 'inventory') return view
  return 'market'
}

export default function EconomyWorkspace() {
  const search = useSearch()
  const view = currentView(search)
  const { canAccessOwnerSurfaces } = usePortalAccess()
  if (!canAccessOwnerSurfaces && (view === 'market-bot' || view === 'regent' || view === 'governance')) {
    return <Navigate to="/economy?view=market" replace />
  }
  if (view === 'inventory') return <Navigate to={`/players?${search.replace(/^\?/, '')}&section=inventory`} replace />
  return (
    <WorkspaceLayout workspace={getWorkspace('economy')} tabs={canAccessOwnerSurfaces ? TABS : TABS.slice(0, 1)} activeTab={view}>
      <Suspense fallback={<DataState state="loading" title="Loading economy view…" />}>
        {view === 'market' && <Market />}
        {view === 'market-bot' && <MarketBot />}
        {view === 'regent' && <Regent />}
        {view === 'governance' && <Governance />}
      </Suspense>
    </WorkspaceLayout>
  )
}
