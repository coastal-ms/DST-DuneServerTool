import { useEffect, useState } from 'react'
import { api } from '../../api/client'
import { desktopServerTarget } from '../../util/viewer'
import { LandsraadSimulationCard, type RegentSettings } from './LandsraadSimulationCard'

type Turn = { at: number; term: number; a: number; h: number; captures: string | null }
type Snapshot = {
  manage?: boolean
  hostLive: boolean
  scheduler: boolean
  data: RegentSettings & { revision: string; enabled: boolean; live: boolean; ready: boolean; history: Turn[] }
}

function Facts({ items }: { items: [string, string][] }) {
  return <dl className="grid grid-cols-2 lg:grid-cols-5 gap-3 mt-3">
    {items.map(([label, value]) => <div key={label}>
      <dt className="text-xs text-text-muted">{label}</dt>
      <dd className="font-semibold">{value}</dd>
    </div>)}
  </dl>
}

function Report({ snapshot, onResult, setChanging, saving }: {
  snapshot: Snapshot
  saving: boolean
  setChanging: (busy: boolean) => void
  onResult: (result: Snapshot | undefined, message: string) => void
}) {

  const { hostLive, scheduler, data: d } = snapshot
  const mismatch = hostLive !== d.live
  const live = hostLive && d.live && d.enabled
  const title = mismatch ? 'Scoring switches disagree' : !live ? 'Scoring paused'
    : !scheduler || !d.ready ? 'Scoring enabled, check server' : 'Live scoring enabled'
  const manage = snapshot.manage === true && !!d.revision
  async function change(action: 'save' | 'pause' | 'enable', next: RegentSettings) {
    if (!manage || saving) return
    const summary = [next.side, 'Atreides ' + next.atreides_pct + '%', 'Harkonnen ' + next.harkonnen_pct + '%',
      next.pause_empty ? 'Players only' : 'Persistent', next.minutes + ' min',
      next.allow_win ? 'Term victory allowed' : 'Term victory protected'].join(' · ')
    const prompt = action === 'pause' ? 'Pause scoring? A turn already running may finish.'
      : action === 'save' ? 'Save these settings and leave scoring paused?'
      : 'Enable live scoring with the saved settings? A turn may score immediately.'
    if (!window.confirm(action === 'pause' ? prompt : prompt + '\n\n' + summary +
      (next.allow_win ? '\nRegent may win the term.' : ''))) return
    setChanging(true)
    const operation = action === 'enable' && next.allow_win ? 'enable-victory' : action
    const request = [operation, d.revision, Number(hostLive), Number(d.live), next.side,
      next.atreides_pct, next.harkonnen_pct, next.pause_empty, next.minutes, next.allow_win].join(':')
    try {
      const result = await api<Snapshot>('/api/gameplay/landsraad/regent/manage', {
        method: 'POST', body: JSON.stringify({ request, confirm: operation }),
      })
      const expected = action === 'enable'
      const saved = result.data
      if (result.hostLive !== expected || saved.live !== expected ||
        (action !== 'pause' && (Object.keys(next) as (keyof RegentSettings)[]).some(k => next[k] !== saved[k]))) {
        throw new Error('Server returned unexpected settings.')
      }
      onResult(result, expected ? 'Live scoring enabled.' : action === 'save' ? 'Changes saved. Scoring is paused.' : 'Scoring paused.')
    } catch (e) {
      onResult(undefined, (e instanceof Error ? e.message : 'Action unverified.') + ' Refresh status before retrying.')
    } finally { setChanging(false) }
  }
  const last = d.history[0]
  return <>
    <section className="card p-4 mb-4">
      <h3 className={live && scheduler && d.ready ? 'text-success font-semibold' : 'text-accent font-semibold'}>{title}</h3>
      {manage && (hostLive || d.live) && <button type="button" className="btn-secondary mt-3"
        disabled={saving} onClick={() => void change('pause', d)}>Pause scoring</button>}
      {saving && <p role="status">Updating Regent…</p>}
      {!scheduler && <p role="alert">Unable to verify the scheduler.</p>}
      {!d.ready && <p role="alert">Game server or player count unavailable.</p>}
      <Facts items={[
        ['Atreides', d.side === 'Harkonnen' ? 'Off' : d.atreides_pct + '%'],
        ['Harkonnen', d.side === 'Atreides' ? 'Off' : d.harkonnen_pct + '%'],
        ['Activity', d.pause_empty ? 'Players only' : 'Persistent'],
        ['Interval', d.minutes + ' min'],
        ['Last score', last ? new Date(last.at).toLocaleString() : 'None'],
      ]} />
    </section>
    <LandsraadSimulationCard settings={d} saving={saving} paused={!hostLive && !d.live}
      blocked={mismatch || !d.ready || !d.enabled} scheduled={scheduler}
      onChangeSettings={manage ? change : undefined} />
    <section className="card p-4 mb-4">
      <h3 className="font-semibold">Scoring history</h3>
      <p className="text-xs text-text-muted">Last 12 applied turns · local time</p>
      {!last ? <p>No scored turns yet.</p> : <div className="overflow-x-auto">
        <table className="w-full text-left text-sm mt-2">
          <thead><tr>{['Scored', 'Term', 'Atreides', 'Harkonnen', 'Captured'].map(k =>
            <th className="p-2" key={k}>{k}</th>)}</tr></thead>
          <tbody>{d.history.map(t => <tr key={t.at} className="border-t border-border">
            <td className="p-2">{new Date(t.at).toLocaleString()}</td>
            <td className="p-2">{t.term}</td>
            <td className="p-2">+{t.a.toLocaleString()}</td>
            <td className="p-2">+{t.h.toLocaleString()}</td>
            <td className="p-2">{t.captures || '—'}</td>
          </tr>)}</tbody>
        </table>
      </div>}
    </section>
    <details className="card p-4">
      <summary className="cursor-pointer font-semibold">Diagnostics</summary>
      <Facts items={[
        ['Host scoring', hostLive ? 'On' : 'Off'], ['Database scoring', d.live ? 'On' : 'Off'],
        ['Scheduler', scheduler ? 'Running' : 'Unverified'], ['Game server', d.ready ? 'Ready' : 'Unverified'],
        ['Term victory', d.allow_win ? 'Allowed' : 'Protected'],
      ]} />
    </details>
  </>
}

export function RegentTab() {
  const supported = desktopServerTarget() === 'windows'
  const [revision, refresh] = useState(0)
  const [snapshot, setSnapshot] = useState<Snapshot>()
  const [changing, setChanging] = useState(false)
  const [notice, setNotice] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    if (!supported) return
    let active = true
    void api<Snapshot>('/api/gameplay/landsraad/regent/status', { cache: 'no-store' })
      .then(value => { if (active) setSnapshot(value) })
      .catch(e => { if (active) setError(e instanceof Error ? e.message : 'Regent status unavailable.') })
    return () => { active = false }
  }, [revision, supported])

  const loading = supported && !snapshot && !error
  return <div>
    <section className="card p-4 mb-4">
      <div className="flex flex-wrap items-center gap-3">
        <h2 className="text-lg font-semibold">Regent <span className="text-xs text-accent">Landsraad Bot</span></h2>
        {supported && <button type="button" className="btn-secondary ml-auto" disabled={loading || changing}
          onClick={() => { setSnapshot(undefined); setNotice(''); setError(''); refresh(n => n + 1) }}>
          {loading ? 'Reading server…' : 'Refresh status'}
        </button>}
      </div>
      <p className="text-sm text-text-muted mt-2">Regent scores for Atreides, Harkonnen, or both.
        Each turn it targets houses to build a line of five or block a rival.</p>
      <p className="text-xs text-text-muted mt-1">Created by MDC54 · {snapshot?.manage ? 'Management' : 'Read-only'} · Refresh discards unsaved changes.</p>
    </section>
    {notice && <p className="mb-3 text-success" role="status">{notice}</p>}
    {!supported ? <p>Regent requires a local standard Windows VM connection in DST.</p>
      : snapshot ? <Report key={snapshot.data.revision} snapshot={snapshot} saving={changing} setChanging={setChanging}
        onResult={(result, message) => {
          setSnapshot(result)
          setNotice(result ? message : '')
          setError(result ? '' : message)
        }} />
      : error && <>
        <p role="alert" className="text-accent mb-4">{error} Live status is unverified.</p>
        <LandsraadSimulationCard />
      </>}
  </div>
}
