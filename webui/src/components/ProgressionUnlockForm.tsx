import { useState } from 'react'
import { Icon } from './Icon'

export type JournalAction = 'clear-journal' | 'restore-journal'
export type WarProfiteerChoice = 'poison' | 'no-poison' | JournalAction
export type CompleteFaction = (faction: string, includeContracts: boolean, ending?: WarProfiteerChoice) => void

export function WarProfiteerJournal({ disabled, onChange }: {
  disabled: boolean
  onChange: (action: JournalAction) => void
}) {
  return (
    <div className="space-y-2 rounded-lg border border-border p-3 text-sm">
      <strong>Already spared Ambrose?</strong>
      <p>If Contractual Obligations still appears with every step checked, clear the stuck card here. You don’t need to complete it again.</p>
      <p className="text-xs text-text-muted">
        DST backs up your save and removes this chain’s six entries from contract history.
        This can affect earlier dialogue. Your no-poison choice, Journey progress and rank stay intact.
        Restore history brings the entries and card back.
      </p>
      <div className="flex flex-wrap gap-2">
        <button type="button" disabled={disabled} className="btn-primary" onClick={() => onChange('clear-journal')}>Clear stuck card</button>
        <button type="button" disabled={disabled} className="btn-ghost" onClick={() => onChange('restore-journal')}>Restore history</button>
      </div>
    </div>
  )
}

const PROGRESSION_PRESETS: { value: string; label: string }[] = [
  { value: 'ch3_start', label: 'Ch3 Start' },
  { value: 'rank19_eligible', label: 'Rank 19 Eligible' },
  { value: 'rank20', label: 'Rank 20' },
]
export function ProgressionUnlockForm({ busy, disabled = false, initialPreset = 'ch3_start', includeContractsByDefault = true, selectedFaction, onFactionChange, onUnlock, onReverse, onComplete }: {
  busy: boolean
  disabled?: boolean
  initialPreset?: string
  includeContractsByDefault?: boolean
  selectedFaction?: string
  onFactionChange?: (faction: string) => void
  onComplete: CompleteFaction
  onUnlock: (faction: string, preset: string, presetName: string) => void
  onReverse?: (faction: string, preset: string, presetName: string) => void
}) {
  const [localFaction, setLocalFaction] = useState('atreides')
  const faction = selectedFaction ?? localFaction
  const [preset, setPreset] = useState(initialPreset)
  const [includeContracts, setIncludeContracts] = useState(includeContractsByDefault)
  const [ending, setEnding] = useState<WarProfiteerChoice | ''>('')
  const showEnding = faction === 'atreides' && includeContracts
  const locked = busy || disabled
  const presetName = PROGRESSION_PRESETS.find(p => p.value === preset)?.label || preset
  const selectCls = 'w-full px-3 py-2 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50'
  return (
    <div className="space-y-3">
      <div className="grid grid-cols-2 gap-2">
        <div>
          <label className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">Faction</label>
          <select aria-label="Faction" value={faction} disabled={locked} className={selectCls} onChange={e => {
            setEnding('')
            ;(onFactionChange ?? setLocalFaction)(e.target.value)
          }}>
            <option value="atreides">Atreides</option>
            <option value="harkonnen">Harkonnen</option>
          </select>
        </div>
        <div>
          <label className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">Stage</label>
          <select aria-label="Stage" value={preset} disabled={locked} className={selectCls} onChange={e => setPreset(e.target.value)}>
            {PROGRESSION_PRESETS.map(p => <option key={p.value} value={p.value}>{p.label}</option>)}
          </select>
        </div>
      </div>
      <div className="text-[11px] text-text-muted">
        {preset === 'rank20'
          ? 'Sets Rank 20 and restores lower-rank vendor access. Reapplying it to an aligned character preserves quest progress.'
          : preset === 'rank19_eligible'
            ? 'Sets Rank 19 and completes Landsraad onboarding.'
            : 'Sets Rank 5 and completes the faction journey prerequisites for Chapter 3.'}
        {' '}Takes effect on next login.
      </div>
      <div className="flex gap-2">
        <button className="btn-primary flex-1" disabled={locked}
          onClick={() => onUnlock(faction, preset, presetName)}>
          {busy ? <Icon name="Loader2" size={13} className="animate-spin" /> : <Icon name="Milestone" size={13} />} Apply Unlock
        </button>
        {onReverse && <button className="btn-ghost flex-1" disabled={locked || preset === 'rank20'}
          onClick={() => onReverse(faction, preset, presetName)}>
          {busy ? <Icon name="Loader2" size={13} className="animate-spin" /> : <Icon name="Undo2" size={13} />} Reverse Unlock
        </button>}
      </div>
      <label className="flex items-center gap-2 text-sm">
        <input type="checkbox" checked={includeContracts} disabled={locked}
          onChange={event => { setEnding(''); setIncludeContracts(event.target.checked) }} />
        Include faction contracts
      </label>
      {showEnding && <label className="block text-sm">
        The War Profiteer
        <select aria-label="The War Profiteer" className={selectCls} disabled={locked} value={ending}
          onChange={event => setEnding(event.target.value as WarProfiteerChoice | '')}>
          <option value="">Keep the recorded choice or leave the ending open</option>
          <option value="no-poison">Finish without using poison</option>
          <option value="poison">Finish using poison</option>
        </select>
        <span className="block text-xs text-text-muted mt-1">An existing choice cannot be reversed here. Using poison hides Ambrose Lucifera.</span>
      </label>}
      {showEnding && ending === 'no-poison' &&
        <WarProfiteerJournal disabled={locked} onChange={action => onComplete('atreides', true, action)} />}
      <button className="btn-primary w-full" disabled={locked}
        onClick={() => {
          if (showEnding && ending) {
            onComplete(faction, true, ending)
            setEnding('')
          } else onComplete(faction, includeContracts)
        }}>
        {includeContracts ? 'Complete faction journeys and contracts' : 'Complete faction journeys'}
      </button>
      <p className="text-xs text-text-muted">Includes the selected faction’s Rank 20 mission. Keeps current reputation and allegiance.</p>
    </div>
  )
}
