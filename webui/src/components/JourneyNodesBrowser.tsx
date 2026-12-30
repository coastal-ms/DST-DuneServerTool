import { useEffect, useMemo, useState, type ReactNode } from 'react'
import type { JourneyNode } from '../api/gameplay'
import { fmtNum } from '../pages/gameplay/shared'
import { Icon } from './Icon'

const JOURNEY_PAGE_SIZE = 50
type JourneyFilter = 'all' | 'done' | 'incomplete' | 'revealed' | 'reward'

export function JourneyNodesBrowser({ nodes, loading, err, emptyMessage, actions, renderActions }: {
  nodes: JourneyNode[]
  loading: boolean
  err?: string | null
  emptyMessage: string
  actions?: ReactNode
  renderActions?: (node: JourneyNode) => ReactNode
}) {
  const [filter, setFilter] = useState<JourneyFilter>('all')
  const [search, setSearch] = useState('')
  const [page, setPage] = useState(0)
  const counts = useMemo(() => ({
    all: nodes.length,
    done: nodes.filter(n => n.is_complete).length,
    incomplete: nodes.filter(n => !n.is_complete).length,
    revealed: nodes.filter(n => n.is_revealed).length,
    reward: nodes.filter(n => n.has_pending_reward).length,
  }), [nodes])

  const filtered = useMemo(() => {
    const q = search.trim().toLowerCase()
    return nodes.filter(n => {
      if (filter === 'done' && !n.is_complete) return false
      if (filter === 'incomplete' && n.is_complete) return false
      if (filter === 'revealed' && !n.is_revealed) return false
      if (filter === 'reward' && !n.has_pending_reward) return false
      if (q && !n.node_id.toLowerCase().includes(q)) return false
      return true
    })
  }, [nodes, filter, search])

  useEffect(() => { setPage(0) }, [filter, search])

  const pageCount = Math.max(1, Math.ceil(filtered.length / JOURNEY_PAGE_SIZE))
  const pageClamped = Math.min(page, pageCount - 1)
  const pageRows = filtered.slice(pageClamped * JOURNEY_PAGE_SIZE, (pageClamped + 1) * JOURNEY_PAGE_SIZE)

  if (loading) return <p role="status" className="text-sm text-text-muted">Loading journey…</p>

  const tabs: Array<{ id: JourneyFilter; label: string; n: number }> = [
    { id: 'all', label: 'All', n: counts.all },
    { id: 'done', label: 'Done', n: counts.done },
    { id: 'incomplete', label: 'Incomplete', n: counts.incomplete },
    { id: 'revealed', label: 'Revealed', n: counts.revealed },
    { id: 'reward', label: 'Reward', n: counts.reward },
  ]

  return (
    <div className="space-y-3">
      {err && <p role="alert" className="text-sm text-danger">{err}</p>}

      <div className="flex flex-wrap items-center gap-2">
        <div className="flex flex-wrap gap-1">
          {tabs.map(t => (
            <button key={t.id} type="button" onClick={() => setFilter(t.id)}
              className={`px-2.5 py-1 rounded-md text-xs border transition-colors ${filter === t.id ? 'bg-ibad/20 border-ibad/50 text-text' : 'bg-surface-2 border-border text-text-muted hover:text-text'}`}>
              {t.label} <span className="text-text-dim">({fmtNum(t.n)})</span>
            </button>
          ))}
        </div>
        <div className="flex-1 min-w-[160px]">
          <input type="text" value={search} onChange={e => setSearch(e.target.value)}
            placeholder="Search node id…"
            className="w-full px-3 py-1.5 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50" />
        </div>
        {actions}
      </div>

      {nodes.length === 0 ? (
        <p className="text-sm text-text-muted">{emptyMessage}</p>
      ) : filtered.length === 0 ? (
        <p className="text-sm text-text-muted">No nodes match the current filter.</p>
      ) : (
        <>
          <div className="space-y-1">
            {pageRows.map(n => (
              <div key={n.node_id} className="card px-3 py-2 flex items-center gap-2">
                <span className="flex-1 min-w-0 font-mono text-xs text-text truncate" title={n.node_id}>{n.node_id}</span>
                <div className="flex items-center gap-1 shrink-0">
                  {n.is_complete && <span className="text-[10px] font-bold uppercase px-1.5 py-0.5 rounded bg-success/20 text-success border border-success/40">Done</span>}
                  {n.is_revealed && <span className="text-[10px] font-bold uppercase px-1.5 py-0.5 rounded bg-info/20 text-info border border-info/40">Rev</span>}
                  {n.has_pending_reward && <span className="text-[10px] font-bold uppercase px-1.5 py-0.5 rounded bg-warning/20 text-warning border border-warning/40">Reward</span>}
                </div>
                {renderActions?.(n)}
              </div>
            ))}
          </div>

          {pageCount > 1 && (
            <div className="flex items-center justify-between text-xs text-text-dim">
              <span>{fmtNum(filtered.length)} node(s) · page {pageClamped + 1} of {pageCount}</span>
              <div className="flex gap-1">
                <button type="button" className="btn-secondary px-2 py-1" disabled={pageClamped <= 0}
                  onClick={() => setPage(p => Math.max(0, p - 1))}>
                  <Icon name="ChevronLeft" size={13} />
                </button>
                <button type="button" className="btn-secondary px-2 py-1" disabled={pageClamped >= pageCount - 1}
                  onClick={() => setPage(p => Math.min(pageCount - 1, p + 1))}>
                  <Icon name="ChevronRight" size={13} />
                </button>
              </div>
            </div>
          )}
        </>
      )}
    </div>
  )
}
