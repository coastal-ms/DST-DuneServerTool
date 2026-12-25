import { useEffect, useState, type FormEvent } from 'react'
import { api } from '../../api/client'
import { CollapsibleCard } from '../../components/CollapsibleCard'

type MapMemory = { map: string; stockMiB: number; activeMiB: number | null; limitMiB: number | null; running: boolean; usageBytes: number | null }
type Policy = { shared: boolean; swap: boolean }
type Snapshot = { policy?: Policy; swapTotalBytes?: number; swapFreeBytes?: number; totalBytes: number; availableBytes: number; reserveBytes: number; maximumLimitMiB?: number; maps: MapMemory[] }
const path = '/api/map-spinup/memory'
const mibPerGib = 1024
const gib = (amount: number) => `${(amount / 2 ** 30).toFixed(1)} GiB`

export function NextGenMapMemory({ labels }: { labels: Record<string, string> }) {
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null)
  const [map, setMap] = useState('')
  const [draft, setDraft] = useState('')
  const [busy, setBusy] = useState(false)
  const [status, setStatus] = useState('')
  const [policyDraft, setPolicyDraft] = useState<Policy>({ shared: false, swap: false })
  const sortedMaps = [...(snapshot?.maps ?? [])].sort((a, b) => (labels[a.map] ?? a.map).localeCompare(labels[b.map] ?? b.map, undefined, { numeric: true }))
  const row = sortedMaps.find(entry => entry.map === map) ?? sortedMaps[0]
  const selectedMap = row?.map ?? ''
  const maximumLimitMiB = snapshot?.maximumLimitMiB ?? 128 * mibPerGib
  const limitMiB = draft === '' ? null : Math.round(Number(draft) * mibPerGib)
  const valid = !!row && (limitMiB === null || Number.isSafeInteger(limitMiB) && limitMiB >= 512 && limitMiB <= maximumLimitMiB)

  useEffect(() => {
    const controller = new AbortController()
    api<Snapshot>(path, { signal: controller.signal }).then(setSnapshot).catch(e => {
      if (!controller.signal.aborted) setStatus(e instanceof Error ? e.message : String(e))
    })
    return () => controller.abort()
  }, [])

  useEffect(() => {
    setDraft(row?.limitMiB == null ? '' : String(row.limitMiB / mibPerGib))
  }, [selectedMap, row?.limitMiB])

  useEffect(() => {
    if (snapshot?.policy) setPolicyDraft(snapshot.policy)
  }, [snapshot?.policy])

  async function savePolicy(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    setBusy(true)
    try {
      setSnapshot(await api<Snapshot>(path, { method: 'PUT', body: JSON.stringify({ policy: policyDraft }) }))
      setStatus('Memory policy saved. It applies when maps next start.')
    } catch (e) {
      setStatus(e instanceof Error ? e.message : String(e))
    } finally { setBusy(false) }
  }

  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    if (!valid) return
    setBusy(true)
    try {
      const next = await api<Snapshot>(path, { method: 'PUT', body: JSON.stringify({ map: selectedMap, limitMiB }) })
      setSnapshot(next)
      setStatus(`Saved for ${labels[selectedMap] ?? selectedMap}. The limit applies the next time the map starts.`)
    } catch (e) {
      setStatus(e instanceof Error ? e.message : String(e))
    } finally { setBusy(false) }
  }

  return <CollapsibleCard id="mapSpinUp.nextGenMemory" title="Map memory" icon="Cpu" className="mb-4">
    {snapshot && <div className="space-y-3 p-4">
      <p className="text-sm text-text-muted">{gib(snapshot.availableBytes)} available of {gib(snapshot.totalBytes)} guest RAM. Map startup leaves a {gib(snapshot.reserveBytes)} reserve.</p>
      <form onSubmit={event => void save(event)} className="grid grid-cols-1 items-end gap-3 md:grid-cols-[minmax(0,1fr)_minmax(9rem,0.6fr)_auto]">
        <label className="flex flex-col gap-1 text-sm">Map
          <select value={selectedMap} className="min-w-0 w-full rounded border border-border bg-surface-2 p-2" onChange={event => setMap(event.target.value)}>
            {sortedMaps.map(entry => <option key={entry.map} value={entry.map}>{labels[entry.map] ?? entry.map}</option>)}
          </select>
        </label>
        <label className="flex flex-col gap-1 text-sm">RAM limit (GiB)
          <input className="min-w-0 w-full rounded border border-border bg-surface-2 p-2" type="number" min={0.5} max={maximumLimitMiB / mibPerGib}
            step="any" placeholder={row ? 'Default ' + row.stockMiB / mibPerGib + ' GiB' : 'Default'} value={draft} onChange={event => setDraft(event.target.value)} />
        </label>
        <button type="submit" className="btn-primary" disabled={!valid || busy}>{busy ? 'Saving…' : 'Save memory limit'}</button>
      </form>
      {row?.running && <p className="text-sm text-text-muted">Current map limit {row.activeMiB == null ? 'unknown' : gib(row.activeMiB * 1024 ** 2)}{row.usageBytes == null ? '' : `, ${gib(row.usageBytes)} in use`}.</p>}
      {snapshot.policy && <form onSubmit={event => void savePolicy(event)} className="space-y-2 border-t border-border pt-3">
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={policyDraft.shared}
          onChange={event => setPolicyDraft({ ...policyDraft, shared: event.target.checked })} disabled={busy} />Share available guest RAM between maps</label>
        <p className="text-sm text-text-muted">Allows more maps to start by using a smaller startup estimate. Each map keeps its RAM limit. Concurrent memory spikes can still exhaust guest RAM.</p>
        <label className="flex items-center gap-2 text-sm"><input type="checkbox" checked={policyDraft.swap}
          onChange={event => setPolicyDraft({ ...policyDraft, swap: event.target.checked })} disabled={busy} />Allow maps to use swap (experimental)</label>
        <p className="text-sm text-text-muted">Applies when a map starts. Each map can use up to 2 GiB of swap, which may slow it under load. Linux can keep the guest swap file active after you turn this setting off.</p>
        <p className="text-sm text-text-muted">Linux guest swap: {gib(snapshot.swapTotalBytes ?? 0)} active, {gib(snapshot.swapFreeBytes ?? 0)} free.</p>
        <button type="submit" className="btn-secondary" disabled={busy ||
          policyDraft.shared === snapshot.policy.shared && policyDraft.swap === snapshot.policy.swap}>Save memory policy</button>
      </form>}
      <p className="text-sm text-text-muted">Limits can be higher than the game default. Clear the limit to restore the default. A map can stop if its RAM use exceeds the limit.</p>
    </div>}
    {status && <p role="status" className="px-4 pb-4 text-sm">{status}</p>}
  </CollapsibleCard>
}
