import { useState } from 'react'
import { api } from '../../api/client'
import { desktopServerTarget } from '../../util/viewer'

type Move = {
  faction: string
  term_id: string
  turn_utc: string
  players: string
  pick: string
  mode: string
  reason: string
  house: string
  current_points: string
  proposed_add: string
  projected: string
  goal: string
}

const presets = { Casual: 2, Easy: 4, Normal: 8, Hard: 12, Extreme: 20 }
const number = (value: string) => Number(value).toLocaleString()

export type RegentSettings = {
  side: string
  atreides_pct: number
  harkonnen_pct: number
  pause_empty: boolean
  minutes: number
  allow_win: boolean
}

function preset(rate?: number) {
  return Object.entries(presets).find(([, value]) => rate === value)?.[0] ?? 'Normal'
}

const defaults: RegentSettings = {
  side: 'Both', atreides_pct: 8, harkonnen_pct: 8, minutes: 15, pause_empty: true, allow_win: false,
}

export function LandsraadSimulationCard({ settings, saving, paused, blocked, canActivate, onChangeSettings }: {
  settings?: RegentSettings
  saving?: boolean
  paused?: boolean
  blocked?: boolean
  canActivate?: boolean
  onChangeSettings?: ((action: 'save' | 'enable', next: RegentSettings) => Promise<void>) | undefined
}) {
  const [side, setSide] = useState(settings?.side ?? 'Both')
  const [levels, setLevels] = useState({
    Atreides: preset(settings?.atreides_pct), Harkonnen: preset(settings?.harkonnen_pct),
  })
  const [mode, setMode] = useState(settings && !settings.pause_empty ? 'persistent' : 'players')
  const [minutes, setMinutes] = useState(String(settings?.minutes ?? 15))
  const [victory, setVictory] = useState(settings?.allow_win ?? false)
  const valid = /^[1-9][0-9]{0,3}$/.test(minutes) && Number(minutes) <= 1440

  const [moves, setMoves] = useState<Move[]>([])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  if (desktopServerTarget() !== 'windows') return null

  function clear() {
    setMoves([])
    setError('')
  }

  async function preview() {
    clear()
    setBusy(true)
    try {
      const query = new URLSearchParams({ side, mode, minutes, victory: String(victory), atreides: levels.Atreides, harkonnen: levels.Harkonnen })
      const data = await api<{ candidates: Move[] }>(
        `/api/gameplay/landsraad/simulation/preview?${query}`, { cache: 'no-store' }
      )
      if (!data.candidates?.length) throw new Error('No preview returned.')
      setMoves(data.candidates)
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Unable to preview this turn.')
    } finally {
      setBusy(false)
    }
  }

  function restore(value: RegentSettings) {
    setSide(value.side)
    setLevels({ Atreides: preset(value.atreides_pct), Harkonnen: preset(value.harkonnen_pct) })
    setMode(value.pause_empty ? 'players' : 'persistent')
    setMinutes(String(value.minutes))
    setVictory(value.allow_win)
    clear()
  }
  const draft: RegentSettings = {
    side, minutes: Number(minutes), pause_empty: mode === 'players', allow_win: victory,
    atreides_pct: presets[levels.Atreides as keyof typeof presets],
    harkonnen_pct: presets[levels.Harkonnen as keyof typeof presets],
  }
  const dirty = !valid || !settings || (Object.keys(draft) as (keyof RegentSettings)[]).some(k => draft[k] !== settings[k])
  const locked = !!(busy || saving)
  const first = moves[0]
  return (
    <section className="card p-4 mb-4">
      <h3 className="text-text font-semibold">
        {onChangeSettings ? 'Scoring settings' : 'Faction simulation · Read-only preview'}
      </h3>
      <p className="mt-2 text-sm text-text-muted">
        {onChangeSettings ? 'You can save between terms. Saving leaves scoring paused. Enabling requires a ready server and a valid board.' : 'Changes apply only to this preview.'}
        {' '}Previewing never adds points. The bot may already have scored this turn.
      </p>
      {settings && onChangeSettings && <div className="mt-3 flex flex-wrap gap-2">
        <button type="button" className="btn-secondary" disabled={locked} onClick={() => restore(defaults)}>Load Defaults</button>
        <button type="button" className="btn-secondary" disabled={locked || !dirty} onClick={() => restore(settings)}>Revert</button>
      </div>}
      <fieldset disabled={locked} onChange={clear} className="mt-3 flex flex-wrap items-end gap-3 text-sm">
        <label>Faction
          <select className="block mt-1 bg-surface-2 text-text rounded border border-border px-3 py-2" value={side} onChange={e => setSide(e.target.value)}>
            <option>Both</option><option>Atreides</option><option>Harkonnen</option>
          </select>
        </label>
        {(['Atreides', 'Harkonnen'] as const).map(faction =>
          (side === 'Both' || side === faction) && (
            <label key={faction}>{faction} difficulty
              <select className="block mt-1 bg-surface-2 text-text rounded border border-border px-3 py-2"
                value={levels[faction]} onChange={e => setLevels({ ...levels, [faction]: e.target.value })}>
                {Object.entries(presets).map(([name, rate]) =>
                  <option key={name} value={name}>{name} ({rate}%)</option>)}
              </select>
            </label>
          ))}
        <label>Activity
          <select className="block mt-1 bg-surface-2 text-text rounded border border-border px-3 py-2" value={mode} onChange={e => setMode(e.target.value)}>
            <option value="players">Players only</option>
            <option value="persistent">Persistent</option>
          </select>
        </label>
        <label>Minutes
          <input className="block mt-1 w-24 bg-surface-2 text-text rounded border border-border px-3 py-2"
            type="number" min={1} max={1440} value={minutes} onChange={e => setMinutes(e.target.value)} />
        </label>
        <button className="btn-secondary" type="button" disabled={!valid} onClick={preview}>
          {busy ? 'Reading board…' : 'Preview turn'}
        </button>
      </fieldset>
      {!valid && <p role="alert">Enter 1 to 1440 whole minutes.</p>}
      <label className="mt-3 flex items-center gap-2 text-sm">
        <input type="checkbox" checked={victory} disabled={locked}
          onChange={e => { setVictory(e.target.checked); clear() }} />
        Allow term victory{!onChangeSettings && ' in preview'}
      </label>
      <p className="text-xs text-text-muted mt-1">
        When enabled, Regent can target the fifth house in a row, column or diagonal.
        Otherwise it leaves that winning capture to players.
      </p>
      <details className="mt-2 text-sm text-text-muted">
        <summary className="text-accent cursor-pointer">How does this affect players?</summary>
        <p className="mt-2">Off · Regent still captures houses and blocks rivals. It skips any house that would complete its own winning line, even if that house needs more points.</p>
        <p className="mt-2">On · Regent can finish the line. In Persistent mode this can happen while everyone is offline. Players only requires someone online, even if they never contribute.</p>
        <p className="mt-2">For example, if Atreides holds four houses in the top row, enabling this lets Regent pursue the fifth and win the term.</p>
      </details>
      {onChangeSettings && <div className="flex flex-wrap items-center gap-3 mt-4">
        <button className="btn-primary" type="button" disabled={locked || blocked || !valid || !dirty}
          onClick={() => void onChangeSettings('save', draft)}>Save changes</button>
        {paused && <button className="btn-secondary" type="button" disabled={locked || blocked || dirty || !canActivate}
          onClick={() => void onChangeSettings('enable', draft)}>Enable live scoring</button>}
        <span role="status" className="text-sm text-text-muted">{blocked ? 'Check server status before saving.'
          : dirty ? 'Unsaved changes' : 'No unsaved changes'}</span>
      </div>}
      {error && <p role="alert" className="text-danger mt-3">{error}</p>}
      {first && <div className="mt-4 overflow-x-auto text-sm" aria-live="polite">
        <p className="text-text-muted">
          Term {first.term_id || 'unavailable'} · {first.turn_utc} UTC · Players {first.players || 'unknown'}
        </p>
        {Array.from(new Set(moves.map(m => m.faction))).map(faction => {
          const picks = moves.filter(m => m.faction === faction)
          const status = picks[0]?.mode
          return <div key={faction} className="mt-3">
            <strong>{faction} · +{picks.reduce((total, m) => total + Number(m.proposed_add), 0).toLocaleString()} points · {status === 'Paused' ? 'Paused (no players)' : status}</strong>
            {!picks[0]?.pick ? <p>No eligible target</p> :
              <table className="w-full text-left mt-1">
                <thead><tr>{['House', 'Current', 'Add', 'Projected / goal', 'Reason'].map(h =>
                  <th className="p-2" key={h}>{h}</th>)}</tr></thead>
                <tbody>{picks.map(m => <tr className="border-t border-border" key={m.pick}>
                  <td className="p-2">{m.house}</td>
                  <td className="p-2">{number(m.current_points)}</td>
                  <td className="p-2 text-accent">+{number(m.proposed_add)}</td>
                  <td className="p-2">{number(m.projected)} / {number(m.goal)}</td>
                  <td className="p-2">{m.reason}</td>
                </tr>)}</tbody>
              </table>}
          </div>
        })}
        <p className="mt-2 text-xs text-text-muted">Each side plans independently. Both can target the same house.</p>
      </div>}
    </section>
  )
}
