import { useEffect, useState } from 'react'
import { api } from '../../api/client'
import { desktopServerTarget } from '../../util/viewer'
import { LandsraadSimulationCard, type RegentSettings } from './LandsraadSimulationCard'

type Turn = { at: number; term: number; a: number; h: number; captures: string | null }
type Installation = 'missing' | 'legacy' | 'current' | 'upgrade' | 'retained'
type SetupAction = 'install' | 'migrate' | 'repair' | 'restore' | 'uninstall' | 'upgrade'
type Snapshot = {
  canSetup?: boolean
  kind?: Installation
  target?: string
  revision?: string
  manage?: boolean
  hostLive: boolean
  scheduler: boolean
  data: RegentSettings & { revision: string; enabled: boolean; live: boolean; ready: boolean; board?: 'active' | 'between' | 'won' | 'invalid'; history: Turn[] }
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

  const { hostLive, scheduler, data } = snapshot
  if (!data) return null
  const d = data
  const mismatch = hostLive !== d.live
  const live = hostLive && d.live && d.enabled
  const activeBoard = d.board === 'active'
  const boardMessage = d.board === 'won' ? 'The current Landsraad term has a winner.'
    : d.board === 'between' ? 'There is no active Landsraad term.'
    : 'No valid Landsraad board is available.'
  const title = mismatch ? 'Scoring switches disagree' : !live ? 'Scoring paused'
    : !scheduler || !d.ready ? 'Scoring enabled, check server' : !activeBoard ? 'Scoring enabled, waiting for a valid board' : 'Live scoring enabled'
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
        method: 'POST', body: JSON.stringify({ request, confirm: operation, target: snapshot.target }),
      })
      const expected = action === 'enable'
      const saved = result.data
      if (!saved || result.hostLive !== expected || saved.live !== expected ||
        (action !== 'pause' && (Object.keys(next) as (keyof RegentSettings)[]).some(k => next[k] !== saved[k]))) {
        throw new Error('Server returned unexpected settings.')
      }
      onResult(result, expected ? 'Live scoring enabled.' : action === 'save' ? 'Changes saved. Scoring is paused.' : 'Scoring paused.')
    } catch (e) {
      onResult(undefined, e instanceof Error ? e.message : 'Action unverified.')
    } finally { setChanging(false) }
  }
  const last = d.history[0]
  return <>
    <section className="card p-4 mb-4">
      <h3 className={live && scheduler && d.ready && activeBoard ? 'text-success font-semibold' : 'text-accent font-semibold'}>{title}</h3>
      {manage && (hostLive || d.live) && <button type="button" className="btn-secondary mt-3"
        disabled={saving} onClick={() => void change('pause', d)}>Pause scoring</button>}
      {!scheduler && <p role="alert">Unable to verify the scheduler.</p>}
      {!d.ready && <p role="alert">Game server or player count unavailable.</p>}
      {!activeBoard && !mismatch && d.enabled && snapshot.kind === 'current' && <p className="mt-2" role="status">
        {boardMessage}{' '}
        {live ? 'Scoring will resume automatically when the server and board are ready. Saving changes pauses scoring.'
          : 'You can save settings now. Scoring stays paused until you refresh status and select Enable live scoring on a valid board.'}
      </p>}
      <Facts items={[
        ['Atreides', d.side === 'Harkonnen' ? 'Off' : d.atreides_pct + '%'],
        ['Harkonnen', d.side === 'Atreides' ? 'Off' : d.harkonnen_pct + '%'],
        ['Activity', d.pause_empty ? 'Players only' : 'Persistent'],
        ['Interval', d.minutes + ' min'],
        ['Last score', last ? new Date(last.at).toLocaleString() : 'None'],
      ]} />
    </section>
    <LandsraadSimulationCard settings={d} saving={saving} paused={!hostLive && !d.live}
      blocked={snapshot.kind === 'upgrade' || mismatch || !d.enabled || (live && !d.ready)}
      canActivate={scheduler && d.ready && activeBoard}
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

const actions: Record<SetupAction, [string, string]> = {
  install: ['Install Regent', 'Install Regent and its scheduled task? Scoring starts paused. Both factions use Normal (8%), Players only and 15-minute turns. Players keep the winning capture.'],
  migrate: ['Migrate to Regent', 'Replace the Edrilia v0.7 runner and scheduled task? Regent keeps the saved settings, victory permission and scoring history. Use Regent for future management.'],
  restore: ['Reinstall Regent', 'Restore the retained settings and history and reinstall the scheduled task? Check victory permission before resuming.'],
  upgrade: ['Upgrade Regent', 'Update the runner, database routines and scheduled task? Regent keeps the saved settings and history.'],
  repair: ['Repair installation', 'Reinstall the bundled runner, database routines and scheduled task using the saved settings and history?'],
  uninstall: ['Uninstall Regent', 'Remove the runner, scheduled task and scoring routines? Saved settings and scoring history stay in the database for reinstall. Existing game points remain unchanged.'],
}

function InstallationPanel({ snapshot, busy, onSetup }: {
  snapshot: Snapshot
  busy: boolean
  onSetup: (action: SetupAction) => void
}) {
  const { kind, target, hostLive, data } = snapshot
  if (!kind || !target) return null
  const live = hostLive || data?.live
  const button = (action: SetupAction) => <button type="button" className="btn-secondary"
    disabled={snapshot.canSetup === false || busy || live} onClick={() => onSetup(action)}>{actions[action][0]}</button>
  const title = {
    legacy: 'Edrilia v0.7 detected', current: 'Regent v0.8.2 installed', missing: 'Regent is not installed',
    retained: 'Saved Regent settings and history found', upgrade: 'Regent update available',
  }[kind]
  const controls = <>
    <p className="text-sm text-text-muted mt-2">Battlegroup · {target}</p>
    {kind === 'missing' && <p className="text-sm mt-2">Both factions · Normal (8%) · Players only · 15 min · Victory protected</p>}
    {kind === 'legacy' && <p className="text-sm mt-2">Migration keeps saved settings and scoring history. Close older bot dashboards before migrating.</p>}
    {kind === 'retained' && <p className="text-sm mt-2">Reinstall to use the saved settings and history again.</p>}
    <p className="text-sm text-text-muted mt-2">{live ? 'Pause scoring before changing the installation.' :
      'Setup leaves scoring paused. Only saved settings carry over.'}</p>
    <div className="flex flex-wrap gap-2 mt-3">
      {kind === 'missing' && button('install')}
      {kind === 'retained' && button('restore')}
      {kind === 'legacy' && button('migrate')}
      {kind === 'current' && button('repair')}
      {kind === 'upgrade' && button('upgrade')}
      {(kind === 'current' || kind === 'upgrade') && button('uninstall')}
    </div>
  </>
  return kind === 'current'
    ? <details className="card p-4 mt-4"><summary className="cursor-pointer font-semibold">Installation · {title}</summary>{controls}</details>
    : <section className="card p-4 mb-4"><h3 className="font-semibold">{title}</h3>{controls}</section>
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

  async function setup(action: SetupAction) {
    if (!snapshot?.kind || !snapshot.target || !snapshot.revision || changing) return
    const prompt = actions[action][1] + '\n\nBattlegroup · ' + snapshot.target + '\nScoring will stay off.'
    if (!window.confirm(prompt)) return
    setChanging(true)
    setNotice('')
    try {
      const result = await api<Snapshot>('/api/gameplay/landsraad/regent/manage', {
        method: 'POST',
        body: JSON.stringify({ confirm: action, target: snapshot.target,
          request: [action, snapshot.kind, snapshot.revision].join(':') }),
      })
      const removed = action === 'uninstall'
      if (result.target !== snapshot.target || result.kind !== (removed ? 'retained' : 'current') ||
          result.hostLive || result.data?.live || (!removed && (!result.data || !result.scheduler))) {
        throw new Error('Setup could not be verified.')
      }
      setSnapshot(result)
      setNotice(removed ? 'Regent removed. Settings and history retained.' : 'Regent v0.8.2 is ready. Scoring is paused.')
    } catch (e) {
      setSnapshot(undefined)
      setError(e instanceof Error ? e.message : 'Setup could not be verified.')
    } finally { setChanging(false) }
  }
  const panel = snapshot && <InstallationPanel snapshot={snapshot} busy={changing} onSetup={setup} />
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
      <p className="text-xs text-text-muted mt-1">
        Created by <a className="text-accent-bright underline underline-offset-2" href="https://github.com/MDC54"
          target="_blank" rel="noopener noreferrer" aria-label="MDC54 on GitHub (opens in a new tab)">MDC54</a>
        {' · '}{snapshot?.manage ? 'Management' : snapshot?.kind && snapshot.canSetup !== false ? 'Setup' : 'Read-only'} · Refresh discards unsaved changes.
      </p>
    </section>
    {changing && <p role="status" className="mb-3">Updating Regent…</p>}
    {notice && <p className="mb-3 text-success" role="status">{notice}</p>}
    {!supported ? <p>Regent requires a local standard Windows VM connection in DST.</p>
      : snapshot ? <>
        {snapshot.kind !== 'current' && panel}
        {snapshot.data ? <Report key={snapshot.kind + ':' + snapshot.data.revision} snapshot={snapshot} saving={changing} setChanging={setChanging}
        onResult={(result, message) => {
          setSnapshot(result)
          setNotice(result ? message : '')
          setError(result ? '' : message)
        }} /> : <LandsraadSimulationCard saving={changing} />}
        {snapshot.kind === 'current' && panel}
      </>
      : error && <>
        <p role="alert" className="text-accent mb-4">{error.replace(/\s*Refresh(?: status)? before retrying\.?$/i, '')} Live status is unverified.</p>
        <p>Use Refresh status to reload your saved settings.</p>
      </>}
  </div>
}
