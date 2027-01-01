import { useId } from 'react'
import { mapInstanceLabel, type MapInstanceName } from '../util/mapLabel'
export interface PlayerServerStatus {
 available: boolean
 state: string
 serverName?: string
 ready?: boolean
 maps?: (MapInstanceName & {state: string; ready: boolean; players: number})[]
 ts?: string
}
export function PlayerGameServerCard({ status }: { status: PlayerServerStatus | null }) {
  const titleId = useId()
  const maps = status?.maps ?? []
  const label = !status ? 'Checking' : !status.available ? 'Unavailable' : status.ready ? 'Ready' : status.state === 'running' ? 'Starting' : status.state
  return <details open className="card group px-3 py-2">
    <summary className="cursor-pointer list-none [&::-webkit-details-marker]:hidden">
      <h2 aria-labelledby={titleId} className="flex flex-wrap items-center gap-2 text-sm">
        <span aria-hidden="true" className="text-text-muted group-open:rotate-90">▸</span>
        <span id={titleId} className="flex-1 font-semibold">Game Server{status?.serverName ? ` — ${status.serverName}` : ''}</span>
        <span className={status?.ready ? 'text-success' : 'text-text-muted'}>{label}</span>
      </h2>
    </summary>
    {maps.length ? <ul className="mt-2 grid grid-cols-1 gap-1.5 sm:grid-cols-2 xl:grid-cols-4" aria-label="Running maps">
      {maps.map((map, index) => <li key={`${map.map}:${map.partitionId || index}`} className="flex flex-wrap items-baseline gap-x-2 rounded-md border border-border px-2 py-1">
        <strong className="flex-1 text-sm">{mapInstanceLabel(map, maps.filter(other => other.map === map.map).length > 1)}</strong>
        <span className="text-xs text-text-dim">{map.players} player{map.players === 1 ? '' : 's'}</span>
        <span className={map.ready ? 'text-xs text-success' : 'text-xs text-text-muted'}>{map.state}</span>
      </li>)}
    </ul> : <p className="mt-2 text-sm text-text-muted">{status?.available ? 'No active maps.' : 'Map status is unavailable.'}</p>}
  </details>
}
