import { ProgressionUnlockForm, type CompleteFaction } from '../ProgressionUnlockForm'
import { useState } from 'react'

export type SoloFactionAction = 'ch3_start' | 'rank19_eligible' | 'rank20' | 'add-reputation' | 'set-reputation'

export function SoloFactionProgression({ disabled, onRun, onComplete }: {
  disabled: boolean
  onComplete: CompleteFaction
  onRun: (faction: string, action: SoloFactionAction, amount: number) => void
}) {
  const [faction, setFaction] = useState('atreides')
  const [amount, setAmount] = useState('100')
  const value = Number(amount)
  const invalid = amount.trim() === '' || !Number.isSafeInteger(value) || value < 0 || value > 12475
  const inputClass = 'input w-full'
  return <div className="space-y-3">
    <ProgressionUnlockForm busy={false} disabled={disabled} initialPreset="rank19_eligible" includeContractsByDefault={false}
      selectedFaction={faction} onFactionChange={setFaction} onComplete={onComplete} onUnlock={(house, stage) => {
        if (stage !== 'rank20' && stage !== 'rank19_eligible' && stage !== 'ch3_start') return
        const label = house === 'atreides' ? 'Atreides' : 'Harkonnen'
        if (window.confirm('Apply the selected progression stage for ' + label + '? This may change allegiance and journey progress.')) {
          onRun(house, stage, 0)
        }
      }} />
    <div className="mt-5">
      <label className="text-sm">Faction reputation / XP amount (0–12,475)
        <input type="number" className={inputClass} min={0} max={12475} step={1} value={amount} disabled={disabled} onChange={e => setAmount(e.target.value)} />
      </label>
      <p className="text-sm text-text-muted my-3">Add to or set standing with the selected faction. Your current House’s vendor access follows its rank. Reputation edits preserve your allegiance.</p>
      <div className="flex gap-2 flex-wrap">
        <button className="btn-primary" disabled={disabled || invalid} onClick={() => onRun(faction, 'add-reputation', value)}>Add reputation</button>
        <button className="btn btn-secondary" disabled={disabled || invalid} onClick={() => {
          if (window.confirm(`Set ${faction} reputation to ${value}? This replaces its current amount.`)) onRun(faction, 'set-reputation', value)
        }}>Set reputation</button>
      </div>
    </div>
  </div>
}
