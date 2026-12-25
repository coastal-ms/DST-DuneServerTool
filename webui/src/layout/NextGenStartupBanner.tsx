import { useStatus } from '../hooks/useStatus'
import { compareGameServers } from '../util/mapLabel'
import { Icon } from '../components/Icon'

export function NextGenStartupBanner() {
  const { status } = useStatus()
  const startup = status?.bg?.nextGenStartup
  if (status?.vm?.backend !== 'nextgen' || !startup) return null
  const updating = startup.maps.some(map => map.phase === 'Queued' || map.phase === 'Starting')
  const failed = startup.maps.some(map => map.phase === 'Failed') || !!startup.message
  if (!updating && !failed) return null

  return (
    <section role="status" aria-label="Map startup" className="shrink-0 border-b border-border bg-surface px-4 py-2 text-sm">
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1">
        <strong className="inline-flex items-center gap-2">
          <Icon name={updating ? 'Loader2' : 'AlertCircle'} size={15} className={updating ? 'animate-spin text-warning' : 'text-danger'} />
          {updating ? (startup.sequenced ? 'Starting maps in sequence' : 'Starting maps') : 'Map startup needs attention'}
        </strong>
        <ul className="flex flex-wrap gap-x-3 gap-y-1">
          {[...startup.maps].sort(compareGameServers).map(map => (
            <li key={map.partition} className={map.phase === 'Failed' ? 'text-danger' : map.phase === 'Ready' ? 'text-success' : 'text-text-muted'} title={map.error}>
              {map.label} · {map.phase}
            </li>
          ))}
        </ul>
      </div>
      {startup.message && <p className="mt-1 text-warning">{startup.message}</p>}
    </section>
  )
}
