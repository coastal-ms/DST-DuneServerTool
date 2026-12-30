import { useState } from 'react'
import { Icon } from './Icon'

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
  onComplete: (faction: string, includeContracts: boolean) => void
  onUnlock: (faction: string, preset: string, presetName: string) => void
  onReverse?: (faction: string, preset: string, presetName: string) => void
}) {
  const [localFaction, setLocalFaction] = useState('atreides')
  const faction = selectedFaction ?? localFaction
  const [preset, setPreset] = useState(initialPreset)
  const [includeContracts, setIncludeContracts] = useState(includeContractsByDefault)
  const locked = busy || disabled
  const presetName = PROGRESSION_PRESETS.find(p => p.value === preset)?.label || preset
  const selectCls = 'w-full px-3 py-2 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50'
  return (
    <div className="space-y-3">
      <div className="grid grid-cols-2 gap-2">
        <div>
          <label className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">Faction</label>
          <select aria-label="Faction" value={faction} disabled={locked} className={selectCls} onChange={e => (onFactionChange ?? setLocalFaction)(e.target.value)}>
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
          ? 'Sets Rank 20 reputation. On an aligned character, quest progress is preserved.'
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
          onChange={event => setIncludeContracts(event.target.checked)} />
        Include faction contracts
      </label>
      <button className="btn-primary w-full" disabled={locked}
        onClick={() => onComplete(faction, includeContracts)}>
        {includeContracts ? 'Complete faction journeys and contracts' : 'Complete faction journeys'}
      </button>
      <p className="text-xs text-text-muted">Includes the selected faction’s Rank 20 mission. Keeps current reputation and allegiance.</p>
    </div>
  )
}
