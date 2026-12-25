import { useEffect, useState } from 'react'
import { getMapClocks, saveMapClocks, type MapClocks } from '../../api/gameconfig'
import { useSettingsDraft } from './settingsApplyContext'
import { Icon } from '../../components/Icon'

const names = { global: 'Global', Survival: 'Hagga Basin', DeepDesert: 'Deep Desert' }
type Target = keyof typeof names
const targets = Object.keys(names) as Target[]
const presets = new Map([
  [-1, 'Natural cycle'], [1080, 'Sunset'], [1140, 'Twilight'], [1200, 'Dark night'],
  [1260, 'Full night'], [240, 'Dew Harvest'],
])
const statusText = { pending: 'Restart needed', loaded: 'Loaded', stopped: 'On next start', unknown: 'Status unavailable' }
const pad = (n: number) => String(n).padStart(2, '0')
const time = (n: number) => pad(Math.floor(n / 60)) + ':' + pad(n % 60)
const label = (n: number | null) => n === null ? 'Use Global' : n < 0 ? 'Natural cycle'
  : (presets.has(n) ? presets.get(n) + ' · ' : '') + time(n)

export function MapClockPanel({ active }: { active: boolean }) {
  const [saved, setSaved] = useState<MapClocks>()
  const [values, setValues] = useState<MapClocks['clocks']>()
  const [custom, setCustom] = useState<Partial<Record<Target, boolean>>>({})
  const [input, setInput] = useState<Partial<Record<Target, string>>>({})
  const invalid = (k: Target) => input[k] !== undefined
  const [error, setError] = useState('')
  const [reload, refresh] = useState(0)
  const [loading, setLoading] = useState(false)
  const changed = targets.filter(k => values?.[k] !== saved?.clocks[k] || invalid(k))
  const dirty = changed.length > 0
  const accept = (result: MapClocks) => {
    setSaved(result)
    setValues(result.clocks)
    setCustom({})
    setInput({})
    setError('')
  }
  useEffect(() => {
    if (!active) { setLoading(false); return }
    if (dirty) return
    let cancelled = false
    setLoading(true)
    getMapClocks().then(data => {
      if (!data?.clocks || !data.status) throw new Error('Map clock settings are unavailable. Refresh the selected server.')
      if (!cancelled) accept(data)
    }).catch(e => { if (!cancelled) setError(String(e.message)) })
      .finally(() => { if (!cancelled) setLoading(false) })
    return () => { cancelled = true }
  }, [active, reload])

  useSettingsDraft('time of day', {
    ready: !targets.some(invalid) && !loading,
    changes: saved && values ? changed.map(k => ({
      label: names[k], target: 'Time of day', before: label(saved.clocks[k]), after: label(values[k]),
    })) : [],
    apply: async () => {
      if (saved && values) accept(await saveMapClocks(values, saved.revision))
    },
  })
  if (!saved || !values || error) return error
    ? <p role="alert">{error} <button className="btn-secondary" onClick={() => refresh(n => n + 1)}>Retry</button></p>
    : <p role="status">Loading clocks…</p>
  const effective = (k: Target) => values[k] ?? values.global
  const update = (k: Target, n: number | null) => {
    setValues({ ...values, [k]: n })
    setInput({ ...input, [k]: undefined })
  }
  return <fieldset disabled={loading} className="wr-clocks">
    {targets.map(k => {
      const n = effective(k)
      const manual = custom[k] ?? (values[k] !== null && !presets.has(n))
      const edited = changed.includes(k) || (values[k] === null && changed.includes('global'))
      return <div className="wr-clock" key={k}>
        <strong>{names[k]}</strong>
        <select aria-label={names[k] + ' clock'} value={manual ? 'custom' : values[k] ?? 'inherit'}
          onChange={event => {
            const v = event.target.value
            setCustom({ ...custom, [k]: v === 'custom' })
            update(k, v === 'inherit' ? null : v === 'custom' ? (n < 0 ? 720 : n) : Number(v))
          }}>
          {k !== 'global' && <option value="inherit">Use Global</option>}
          {[...presets.keys()].map(min => <option key={min} value={min}>{label(min)}</option>)}
          <option value="custom">Custom time</option>
        </select>
        <span className="wr-clock-result">
          {n < 0 ? <><Icon name="Sun" size={16} /> Cycling</>
            : <><Icon name="Lock" size={16} /> Locked · {time(n)}</>}
          {edited ? <small>Edited</small> : k !== 'global' &&
            <small className={saved.status[k] === 'pending' ? 'text-warning' : ''}>{statusText[saved.status[k]]}</small>}
        </span>
        {manual && <div className="wr-clock-adjust">
          <input type="range" aria-label={names[k] + ' time slider'} aria-valuetext={time(n)}
            min={0} max={1439} step={1} value={n} onChange={e => update(k, Number(e.target.value))} />
          <input type="text" required placeholder="HH:MM" maxLength={5} aria-invalid={invalid(k)}
            aria-label={names[k] + ' time'} value={input[k] ?? time(n)} onFocus={e => e.target.select()}
            onChange={e => {
              if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(e.target.value)) {
                setInput({ ...input, [k]: e.target.value })
                return
              }
              const [hour, minute] = e.target.value.split(':').map(Number)
              update(k, hour * 60 + minute)
            }} />
          {invalid(k) && <span role="alert">Use 00:00–23:59.</span>}
        </div>}
      </div>
    })}
    <div className="wr-actions">
      <Icon name="Info" size={16} />
      <span>Funcom’s map settings control Polar Sink’s natural cycle. These clock settings only affect Hagga Basin and Deep Desert.</span>
    </div>
    <div className="wr-actions">
      <span>Saved clocks apply at map startup.</span>
      {dirty ? <button type="button" onClick={() => accept(saved)}>Undo clock edits</button>
        : <button type="button" onClick={() => refresh(n => n + 1)}>Refresh status</button>}
    </div>
  </fieldset>
}
