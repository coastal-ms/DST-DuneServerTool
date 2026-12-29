import { BACKUP_MAPS_KEY, BackupMaps } from './BackupMaps'
import { useEffect, useRef, useState } from 'react'
import { Link } from '../../router'
import { Icon } from '../../components/Icon'
import type { GameplayEditor } from '../GameConfig'
import type { CustomEditor } from './OfficialRetailServerSettingsCard'
import type { MapEditor, RuleFilter } from './PerMapSettings'
import { buildControls, related, sliderBounds, type Control } from './gameplayCatalog'
import { descriptions, menu } from './inGameRules'
import './worldRules.css'

const tools = [
  'Deep Desert PvP partitions', 'Landclaim timer', 'Base backup protection', 'Time of day lock',
]
const icons: Record<string,string> = { Combat:'Swords', Harvesting:'Pickaxe', Survival:'Flame', Landsraad:'Landmark', Persistence:'Castle', Building:'Hammer', Economy:'Coins', Inventory:'Package', Progression:'TrendingUp', Sandworms:'Waves', Vehicles:'Truck', World:'Globe' }
function additionalGroup(name: string) {
  if (/building|base backup|power|fuel/i.test(name)) return 'Building'
  if (/combat|pvp|shield|encounter/i.test(name)) return 'Combat'
  if (/craft|resource|harvest|spice|economy|tax/i.test(name)) return 'Economy'
  if (/inventory|loot/i.test(name)) return 'Inventory'
  if (/landsraad|experience|progression/i.test(name)) return 'Progression'
  if (/sandworm/i.test(name)) return 'Sandworms'
  if (/survival|hydration/i.test(name)) return 'Survival'
  if (/vehicle/i.test(name)) return 'Vehicles'
  return 'World'
}
const bool = (r: Control) => r.type.startsWith('bool')
const worldSeed = 'm_ForcedCoriolisWorldSeed'
function SeedPicker({ row }: { row: Control }) {
  const selected = row.value || row.base || '-1'
  return <div className="wr-seeds" role="group" aria-label="Configured world seed">
    {Array.from({ length: 13 }, (_, i) => String(i - 1)).map(seed =>
      <button key={seed} type="button" disabled={row.disabled} aria-pressed={selected === seed}
        onClick={() => row.change(seed)}>{seed === '-1' ? 'Auto (−1)' : seed}</button>)}
  </div>
}
function display(r: Control, v: string) {
  if (r.key === 'DifficultyLevel') return presetNames[v] ?? (v || 'Game default')
  if (r.key === worldSeed) return v === '-1' || !v ? 'Auto' : 'Seed ' + v
  if (!v) return 'Game decides'
  if (bool(r) && /^(true|false|0|1)$/i.test(v)) return (/^(true|1)$/i.test(v) !== !!r.inverted) ? 'On' : 'Off'
  return r.type === 'float' && Number.isFinite(Number(v)) ? formatDecimal(Number(v)) : v
}
function differsFromGlobal(r: Control) {
  if (r.field || r.source !== 'Map override' || r.globalValue === undefined) return false
  const parent = r.globalValue || r.base
  if (bool(r)) return display(r, r.value) !== display(r, parent)
  if ((r.type === 'float' || r.type === 'int') && parent && r.value &&
      Number.isFinite(Number(parent)) && Number.isFinite(Number(r.value))) {
    return Number(r.value) !== Number(parent)
  }
  return r.value !== parent
}
// Keep precise overrides visible. Formatting must never round a saved value.
function formatDecimal(n: number) {
  return Number(n.toFixed(2)) === n ? n.toFixed(2) : String(n)
}

function NumberBox({ row }: { row: Control }) {
  const input = useRef<HTMLInputElement>(null)
  const [typing, setTyping] = useState(false)
  const { value, label, base, disabled, change, min, max } = row
  const decimal = row.type === 'float'
  useEffect(() => {
    const box = input.current
    if (!box || disabled) return
    const adjust = (event: WheelEvent) => {
      if (!event.deltaY || event.ctrlKey || box.matches(':disabled')) return
      event.preventDefault()
      box.focus({preventScroll: true})
      setTyping(false)
      const start = Number(value || base || min || 0)
      const delta = Math.sign(event.deltaY) * (decimal ? 0.1 : 1)
      const next = Math.max(min ?? sliderBounds(row).min, Math.min(max ?? Infinity, Number((start - delta).toFixed(10))))
      if (Number.isFinite(next)) change(next === Number(row.saved) && row.saved ? row.saved : String(next))
    }
    box.addEventListener('wheel', adjust, { passive: false })
    return () => box.removeEventListener('wheel', adjust)
  }, [row, decimal, disabled, value, base, min, max, change])
  return <input ref={input} type="number" data-settings-fine-wheel="true" aria-label={label}
    value={typing ? (row.inheriting ? '' : value) : value && Number.isFinite(Number(value)) ? decimal ? formatDecimal(Number(value)) : String(Number(value)) : value}
    placeholder={base ? display(row,base) : 'Auto'} min={min} max={max} step={decimal ? 'any' : 1}
    disabled={disabled} onBlur={() => setTyping(false)}
    onChange={e => { setTyping(true); change(e.target.value) }} />
}

function Input({ row: r }: { row: Control }) {
  const { value, change, disabled, label, base } = r
  if (bool(r)) {
    const pair = r.type === 'bool01' ? ['0','1'] : r.type === 'boolLower' ? ['false','true'] : ['False','True']
    if (r.inverted) pair.reverse()
    return <div className="wr-switch" role="group" aria-label={label}>{['Off','On'].map((name, i) =>
      <button key={name} type="button" disabled={disabled} aria-pressed={display(r,value) === name}
        onClick={() => change(pair[i])}>{display(r,value) === name && <Icon name="Check" size={15} />}{name}</button>)}</div>
  }
  if (r.type === 'int' || r.type === 'float') {
    const { min, max, step } = sliderBounds(r)
    const n = Number(value || base || min)

    const invalid = value && (!Number.isFinite(n) || (r.type === 'int' && !/^-?\d+$/.test(value)) ||
      (r.min !== undefined && n < r.min) || (r.max !== undefined && n > r.max))
    return <div className="wr-input">
      <div className="wr-number"><input type="range" min={min} max={max} step={step} aria-label={label + ' slider'}
        value={Math.min(max, Math.max(min, n || 0))} disabled={disabled}
        onChange={e => change(e.target.value)} />
        <NumberBox row={r} />
      </div>
      {invalid ? <small role="alert" className="text-danger">Enter a valid {r.type === 'int' ? 'whole number' : 'number'}{r.min != null ? ' ≥ ' + r.min : ''}{r.max != null ? ' ≤ ' + r.max : ''}.</small>
        : null}
    </div>
  }
  return <select className="map-management-input w-full" aria-label={label} disabled={disabled} value={value} onChange={e => change(e.target.value)}>
    <option value="">{base ? 'Default · ' + base : 'Game decides'}</option>
    {r.options?.map(o => typeof o === 'string' ? <option key={o} value={o}>{o === 'All' ? 'Everything' : o === 'None' ? 'Nothing' : o === 'Backpack' ? 'Backpack only' : o}</option> : <option key={o.value} value={o.value}>{o.label ?? o.value}</option>)}
  </select>
}

const presetNames: Record<string,string> = { Custom: 'Custom', Easy: 'Relaxed', Medium: 'Survival', Hard: 'Challenging' }
type ProfileData = {
  profiles?: Record<string, Record<string,string>>
  customValues?: Record<string,string>
  profileError?: string
}
function profileData(editor: CustomEditor | MapEditor) {
  const difficulty = editor.fields.find(f => f.key === 'DifficultyLevel')
  return (difficulty ?? {}) as ProfileData
}
function title(r: Control) { return menu.get(r.key)?.name ?? r.label }
function isComplex(r: Control) { return !!r.field && (r.type === 'string' || r.key === 'm_CycleStartHour') }

type PlayerFileLink = { onPlayerFile?: (file: 'Game.ini' | 'Engine.ini') => void }

function Details({ r, onPlayerFile, rows, game, map, custom, jump, conflictingDraft, solo }: PlayerFileLink & {
  conflictingDraft: boolean; solo: boolean; r: Control; rows: Control[]; game: GameplayEditor; map?: MapEditor; custom: CustomEditor; jump: (r: Control) => void
}) {
  const file = r.field?.file === 'engine' ? 'Engine.ini' : 'Game.ini'
  const pairs = related.filter(g => g.keys.includes(r.key))
  const preset = r.key === 'DifficultyLevel'
  const backupMaps = r.key === BACKUP_MAPS_KEY
  const source = r.value || (map && !r.field) ? r.source : r.field ? 'No override' : 'No custom override'
  const otherSet = pairs.some(g => g.keys.some(k => k !== r.key && rows.some(x => x.key === k && x.value)))
  const manual = r.type === 'float' || r.type === 'int'
  const seed = r.key === worldSeed
  const bounds = manual && !seed ? sliderBounds(r) : null
  return <aside className="wr-info" aria-label="Setting details">
    <h3>{title(r)}</h3>
    {seed ? <>
      <p>Auto lets the game choose each cycle. Pick a number to keep that layout across all maps.</p>
      <SeedPicker row={r} />
      <p className="wr-fine">Each map uses this setting when it next regenerates. The current seed may differ.</p>
    </> : <p>{preset ? 'Pick a starting point, then open any category to preview it.' : descriptions[r.key] ?? r.help}</p>}
    {preset && <>
      <p>Relaxed makes combat and survival easier. Survival is balanced. Challenging increases exposure and drops all equipment on death.</p>
      <p>These DST presets use Solo values for {Object.keys(profileData(map ?? custom).profiles?.Easy ?? {}).length || 39} matching rules. Save keeps a copy of your Custom values for this target. Select Custom to restore them.</p>
      <p className="wr-fine">PvP damage, backup window, sub-fief count and multiplayer cycle length stay unchanged. DST writes individual values in Custom mode.</p>
      {profileData(map ?? custom).profileError && <p role="alert">{profileData(map ?? custom).profileError}</p>}
      {conflictingDraft && <p>Save or undo edits to rules this preset would replace before switching.</p>}
    </>}
    {backupMaps ? <BackupMaps solo={solo} row={r} undo={() => game.change(r.key, r.saved)}/> : isComplex(r) && r.field && <fieldset disabled={r.disabled}>{game.complex(r.field, true)}</fieldset>}
    {backupMaps && !map && game.panels?.crossMapRestore}
    <div className="wr-meta">
      <span>{source}{!r.value && !isComplex(r) && r.base && !otherSet && !r.experimental && !preset && ' · Default ' + display(r,r.base)}{r.dirty ? ' · Edited' : ''}</span>
      {r.field?.unit && <span>{r.field.unit}</span>}
      {r.experimental && <span>Experimental</span>}
      {r.field?.clientApply && !onPlayerFile && <span>Player files too</span>}
    </div>
    {map && r.field && <p>Choose Global to change this rule for all maps.</p>}
    {map && (map.overridden || r.source === 'Map override' || r.inheriting) && !r.field && r.globalValue !== undefined && <p>Global rule · {display(r,r.globalValue)}</p>}
    {bounds && <p className="wr-fine">Slider {bounds.min}–{bounds.max}. Type an exact value in the box{r.max !== undefined ? ' (maximum ' + r.max + ')' : ''}.</p>}
    {r.dirty && !preset && !backupMaps && <p>Before · {r.saved ? display(r,r.saved) : 'No entry'} → {r.inheriting ? 'Global · ' + display(r,r.value || r.base) : r.value ? display(r,r.value) : 'Remove entry'}</p>}
    {!r.disabled && !preset && <div className="wr-actions">
      {r.dirty && <button type="button" onClick={() => r.field ? game.change(r.key,r.saved) : r.change(r.saved)}>Undo</button>}
      {r.base && <button type="button" onClick={() => r.change(r.base)}>{r.base.length > 18 ? 'Restore default' : 'Default · ' + display(r,r.base)}</button>}
      {r.value && (!map || r.field || r.source === 'Map override') && <button type="button" onClick={() => r.change('')}>{map && !r.field ? 'Use Global' : 'Clear override'}</button>}
    </div>}
    {pairs.map(g => <div className="wr-related" key={g.title}>
      <p>{g.hint}</p>
      {g.keys.filter(key => key !== r.key).map(key => {
        const other = rows.find(item => item.key === key)
        return other && <button key={key} type="button" onClick={e => { e.stopPropagation(); jump(other) }}>
          {menu.has(key) ? 'In-game' : 'Additional'} · {title(other)} · {other.value ? display(other,other.value) : 'No override'} ↗
        </button>
      })}
    </div>)}
    {onPlayerFile && (r.field?.clientApply ? <>
      <div className="wr-actions">
        <button type="button" onClick={() => onPlayerFile(file)}>Player Compatibility → {file}</button>
      </div>
      <p className="wr-fine">Only saved changes that differ from the default appear in player instructions.</p>
    </> : <p className="wr-fine">Server only. No player INI entry needed.</p>)}
    {r.field?.consoleVar && <p className="wr-fine">Also applied at startup.</p>}
    {r.inverted && <p className="wr-fine">The saved key reverses On and Off.</p>}
    {backupMaps && r.field && <details>
      <summary>Advanced backup settings</summary>
      <fieldset disabled={r.disabled}>{game.complex(r.field, true)}</fieldset>
    </details>}
  </aside>
}

export type RuleView = { inGame: boolean; category: string; query: string; selected: string }
export function GameplaySettings({ solo = false, custom, game, map, view, world, onWorld, onPlayerFile }: PlayerFileLink & { solo?: boolean; world?: boolean; onWorld?: (world: boolean) => void; view?: React.RefObject<RuleView | null>; custom: CustomEditor; game: GameplayEditor; map?: MapEditor }) {
  const rows = buildControls(custom,game,map).filter(row => !solo || !row.experimental)
  if (solo) for (const row of rows) {
    row.source = 'Solo settings'
    row.file = row.field ? (row.field.file === 'engine' ? 'Engine.ini' : 'Game.ini') : 'ServerCustomSettings.ini'
  }
  const preset = rows.find(r => r.key === 'DifficultyLevel')
  const editor = map ?? custom
  const { profiles, customValues, profileError } = profileData(editor)
  const named = preset?.value ? profiles?.[preset.value] : undefined
  const external = named && !customValues && preset?.value === preset?.saved
  const original = customValues ?? Object.fromEntries(rows.filter(r => !r.field).map(r => [r.key, r.saved]))
  const covered = (key: string) => !!profiles?.Easy && Object.hasOwn(profiles.Easy, key)
  // Preview changes and independent edits (such as the dedicated cycle)
  // survive a switch. Only protect Custom edits a preset would overwrite.
  const conflictingDraft = !named && rows.some(r => !r.field && r.dirty && covered(r.key)
    && r.value !== original[r.key])
  function selectPreset(name: string) {
    if (!profiles || !preset) return
    const values = profiles[name] ?? original
    for (const key of Object.keys(profiles.Easy)) editor.change(key, values[key] ?? '')
    preset.change(name === 'Custom' && !preset.saved ? '' : name)
  }
  for (const row of rows) {
    if (row.field || row === preset || (solo && !covered(row.key))) continue
    if (named && covered(row.key)) row.disabled = true
    const change = row.change
    row.change = value => {
      if (preset && !preset.value) preset.change('Custom')
      change(value)
    }
  }
  const [localWorld, setInGame] = useState(() => view?.current?.inGame ?? true)
  const inGame = world ?? localWorld
  const [category, choose] = useState(() => view?.current?.category ?? 'Preset')
  const [queries, setQueries] = useState(() => ({ world: inGame ? view?.current?.query ?? '' : '', additional: inGame ? '' : view?.current?.query ?? '' }))
  const scope = inGame ? 'world' : 'additional'
  const query = queries[scope]
  const search = (value: string, target = inGame) => setQueries(previous => ({ ...previous, [target ? 'world' : 'additional']: value }))
  const [selected, select] = useState(() => view?.current?.selected ?? '')
  const [localFilter, setLocalFilter] = useState<RuleFilter>('all')
  const filter = map?.ruleFilter ?? localFilter
  const setFilter = map?.setRuleFilter ?? setLocalFilter
  const edited = filter === 'edited'
  const different = filter === 'different' && !!map && inGame
  // Keep a numeric editor mounted while typing through an empty or matching value.
  const [editingKey, setEditingKey] = useState('')
  useEffect(() => {
    if (view) view.current = { inGame, category, query, selected }
  }, [inGame, category, query, selected, view])
  const previousSection = useRef(inGame)
  useEffect(() => {
    if (previousSection.current !== inGame || (!map && filter === 'different')) setFilter('all')
    previousSection.current = inGame
  }, [inGame, map, filter, setFilter])
  const list = useRef<HTMLDivElement>(null)
  const group = (r: Control) => menu.get(r.key)?.group ?? additionalGroup(r.category)
  const pool = rows.filter(r => menu.has(r.key) === inGame)
    .sort((a,b) => Number(group(b) === 'Preset') - Number(group(a) === 'Preset') || group(a).localeCompare(group(b)) || (menu.get(a.key)?.index ?? 0) - (menu.get(b.key)?.index ?? 0))
  const categories = [...new Set(pool.map(group))]
  const current = categories.includes(category) ? category : categories[0]
  const q = query.toLowerCase().trim()
  const differences = map && inGame ? pool.filter(differsFromGlobal) : []
  const shown = pool.filter(r => (!edited || r.dirty) &&
    (!different || differences.includes(r) || r.key === editingKey) && (q ? q.split(/\s+/).every(t =>
    [title(r), r.key, r.label, r.category, group(r), r.help, r.file, r.field?.section].join(' ').toLowerCase().includes(t))
    : edited || different || group(r) === current))
  const active = shown.find(r => r.key === selected) ?? shown[0]
  const toggleFilter = (next: 'edited' | 'different') => {
    search('')
    select('')
    setEditingKey('')
    setFilter(filter === next ? 'all' : next)
    if (list.current) list.current.scrollTop = 0
  }
  const jump = (next: boolean, name = '', key = '') => {
    search('', next); setFilter('all'); setInGame(next); if (next !== inGame) onWorld?.(next); choose(name || (next ? 'Preset' : '')); select(key)
    if (list.current) list.current.scrollTop = 0
    if (key) requestAnimationFrame(() => list.current?.querySelector('[data-active=true]')?.scrollIntoView({block:'nearest'}))
  }
  const changes = pool.filter(r => r.dirty).length
  const [worm, engine] = ['bAllowSandworms','sandworm.dune.Enabled'].map(key => rows.find(r => r.key === key))
  // Map-specific rules may intentionally differ from the global engine switch.
  const conflict = !map && worm?.value && engine?.value && display(worm,worm.value) !== display(engine,engine.value)
  const toolsFound = !solo && !inGame && q && tools.filter(name => name.toLowerCase().includes(q))
  return <div className="wr">
    <div className="wr-top">
      {!solo && world === undefined && [true,false].map(kind => <button type="button" key={String(kind)} aria-pressed={kind === inGame}
        onClick={() => jump(kind)}>{kind ? 'In-game settings' : 'Additional settings'}
        {rows.some(r => r.dirty && menu.has(r.key) === kind) && ' •'}</button>)}
      {world !== undefined && <span className="wr-context">{inGame ? 'World Rules' : 'Additional Rules'} · {pool.length} · {solo ? 'Applies when you relaunch Dune' : 'Applies at next map start'}</span>}
      <label><Icon name="Search" size={16} /><input type="search" aria-label={inGame ? 'Search world rules' : 'Search additional rules'}
        placeholder={inGame ? 'Search World Rules' : 'Search Additional Rules'} value={query}
        onChange={e => { search(e.target.value); select(''); setFilter('all'); if (list.current) list.current.scrollTop = 0 }} /></label>
      <button type="button" className="wr-edited" disabled={!changes && !edited} aria-pressed={edited} onClick={() => toggleFilter('edited')}>{changes} edited</button>
      {map && inGame && <button type="button" className="wr-edited" disabled={!differences.length && !different}
        aria-pressed={different} onClick={() => toggleFilter('different')}>Different from Global ({differences.length})</button>}
      {!map && <button type="button" aria-label="Refresh settings" title="Refresh settings" disabled={!!game.dirty.length || !!custom.dirty.length}
        onClick={() => { custom.refresh(); game.refresh() }}><Icon name="RefreshCw" size={15} /></button>}
    </div>
    {(custom.error || game.error) && <p role="alert">{custom.error || game.error}</p>}
    {conflict && <button type="button" className="wr-warn" onClick={() => jump(inGame, inGame ? 'Survival' : group(engine),inGame ? worm.key : engine.key)}>Sandworm switches disagree · World Rule {display(worm,worm.value)} · Engine {display(engine,engine.value)} · Review</button>}
    {external && <p className="wr-warn">External difficulty detected. These file values may differ from the running game. Choose Custom before tuning.</p>}
    {named && !external && inGame && current !== 'Preset' && <p className="wr-fine">{presetNames[preset!.value]} · <button type="button" onClick={() => jump(true,'Preset')}>Select Custom to restore and edit individual rules</button></p>}
    <nav aria-label="Categories">
      {categories.map(name => <button type="button" key={name} aria-pressed={!q && !edited && !different && name === current} onClick={() => jump(inGame,name)}>
        <span><Icon name={icons[name] ?? 'SlidersHorizontal'} size={15} /></span>{name}</button>)}
    </nav>
    {toolsFound && toolsFound.map(t => <p key={t}><Link to="/server-settings?section=tools">{t} · Specialized controls ↗</Link></p>)}
    {!shown.length && <p role="status">{q ? 'No results in this section.' : different ? 'All rules on this map match Global.' : edited ? 'All edits saved or undone.' : 'Waiting for settings…'}</p>}
    <div className="wr-body">
      <div ref={list} key={current + String(inGame)} className="wr-list">
        {shown.map(r => {
          const focused = r.key === active?.key
          const key = r.key
          const input = { ...r, label: title(r), disabled: r.disabled || (r === preset && (conflictingDraft || !!profileError || !profiles)) }
          return <div className="wr-item" key={key} data-active={focused}
            onFocus={event => {
              select(key)
              if (different && event.target instanceof HTMLInputElement) setEditingKey(key)
            }}
            onBlur={() => { if (editingKey === key) setEditingKey('') }} onClick={() => select(key)}>
            <button type="button" className="wr-title" aria-pressed={focused}>{title(r)}{r.dirty && ' •'}{map && (r.field ? ' · Global' : r.source === 'Map override' && ' · Map override')}</button>
            {r === preset ? <select aria-label="Difficulty preset" value={r.value || 'Custom'} disabled={input.disabled}
              onChange={e => selectPreset(e.target.value)}>
              {Object.entries(presetNames).map(([value,name]) => <option key={value} value={value}>{name}</option>)}
            </select> : r.key === worldSeed ? <button type="button">{display(r,r.value || r.base)} ›</button> : isComplex(r) ? <button type="button">Details ›</button> : <Input row={input} />}
            {focused && <Details solo={solo} onPlayerFile={onPlayerFile} conflictingDraft={conflictingDraft} r={{...r, disabled: input.disabled}} game={game} custom={custom} map={map} rows={rows} jump={other => jump(menu.has(other.key),group(other),other.key)} />}
          </div>
        })}
      </div>
    </div>
  </div>
}
