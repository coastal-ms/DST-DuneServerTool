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

// This preference belongs to the viewer. It never authorizes a server action.
const preferenceKey = 'dst.landsraad.preview.v1'
const defaults = { side: 'Both', Atreides: 'Normal', Harkonnen: 'Normal', mode: 'players' }

function loadPreview() {
  try {
    const raw = window.localStorage.getItem(preferenceKey)
    if (!raw) return null
    const { side, Atreides, Harkonnen, mode } = JSON.parse(raw) as typeof defaults
    const valid = (value: string) => typeof value === 'string' && Object.keys(presets).includes(value)
    if (['Both', 'Atreides', 'Harkonnen'].includes(side) && valid(Atreides) &&
        valid(Harkonnen) && ['players', 'persistent'].includes(mode)) {
      return { side, Atreides, Harkonnen, mode }
    }
  } catch { /* Blocked storage and malformed preferences must leave preview usable. */ }
  return null
}

export function LandsraadSimulationCard() {
  const [saved, setSaved] = useState(loadPreview)
  const initial = saved ?? defaults
  const [side, setSide] = useState(initial.side)
  const [levels, setLevels] = useState({ Atreides: initial.Atreides, Harkonnen: initial.Harkonnen })
  const [mode, setMode] = useState(initial.mode)
  const [storageError, setStorageError] = useState('')
  const changed = saved && (saved.side !== side || saved.Atreides !== levels.Atreides ||
    saved.Harkonnen !== levels.Harkonnen || saved.mode !== mode)

  function savePreview(remember: boolean) {
    const next = remember ? { side, ...levels, mode } : null
    try {
      if (next) window.localStorage.setItem(preferenceKey, JSON.stringify(next))
      else window.localStorage.removeItem(preferenceKey)
      setSaved(next)
      setStorageError('')
    } catch {
      setStorageError('Could not change browser storage. You can still preview this turn.')
    }
  }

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
      const query = new URLSearchParams({ side, mode, atreides: levels.Atreides, harkonnen: levels.Harkonnen })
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

  const first = moves[0]
  return (
    <details className="card p-4 mb-4">
      <summary className="cursor-pointer text-text font-semibold">
        Faction simulation <span className="text-xs text-accent">Read-only preview</span>
      </summary>
      <p className="mt-2 text-sm text-text-muted">
        Model one 15-minute turn on the current board. Settings apply only to this preview.
        The live bot and game scores stay unchanged. A running bot may already have scored this turn.
      </p>
      <fieldset disabled={busy} onChange={clear} className="mt-3 flex flex-wrap items-end gap-3 text-sm">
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
        <button className="btn-secondary" type="button" onClick={preview}>
          {busy ? 'Reading board…' : 'Preview turn'}
        </button>
      </fieldset>
      <div className="mt-3 flex flex-wrap items-center gap-3 text-sm">
        <label className="flex items-center gap-2">
          <input type="checkbox" checked={!!saved} disabled={busy}
            onChange={e => savePreview(e.target.checked)} />
          Remember preview settings in this browser
        </label>
        {changed && <button type="button" className="btn-secondary" disabled={busy}
          onClick={() => savePreview(true)}>Save changes</button>}
        {changed && saved && <button type="button" className="btn-secondary" disabled={busy}
          onClick={() => {
            setSide(saved.side)
            setLevels({ Atreides: saved.Atreides, Harkonnen: saved.Harkonnen })
            setMode(saved.mode)
            setStorageError('')
            clear()
          }}>Restore saved</button>}
        <span className="text-text-muted" role="status">
          {changed ? 'Unsaved changes' : saved ? 'Saved locally' : 'Defaults on next visit'}
        </span>
      </div>
      {storageError && <p className="text-danger mt-2" role="alert">{storageError}</p>}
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
    </details>
  )
}
