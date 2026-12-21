import { useState } from 'react'

export type SoloFactionAction = 'ch3_start' | 'rank19_eligible' | 'rank20' | 'add-reputation' | 'set-reputation'

export function SoloFactionProgression({ disabled, onRun, onComplete }: {
  disabled: boolean
  onComplete: (faction: string, includeContracts: boolean) => void
  onRun: (faction: string, action: SoloFactionAction, amount: number) => void
}) {
  const [faction, setFaction] = useState('atreides')
  const [stage, setStage] = useState<SoloFactionAction>('rank19_eligible')
  const [amount, setAmount] = useState('100')
  const [includeContracts, setIncludeContracts] = useState(false)
  const value = Number(amount)
  const invalid = amount.trim() === '' || !Number.isSafeInteger(value) || value < 0 || value > 12475
  const inputClass = 'input w-full'
  return <div className="card p-5">
    <h3 className="font-semibold mb-2">Faction Progression Unlocks</h3>
    <p className="text-sm text-text-muted mb-3">Close the game first. Each change keeps a backup; reopen the game to load the saved progression.</p>
    <div className="grid gap-3 sm:grid-cols-2">
      <label className="text-sm">Faction
        <select className={inputClass} value={faction} disabled={disabled} onChange={e => setFaction(e.target.value)}>
          <option value="atreides">Atreides</option><option value="harkonnen">Harkonnen</option>
        </select>
      </label>
      <label className="text-sm">Progression stage
        <select className={inputClass} value={stage} disabled={disabled} onChange={e => setStage(e.target.value as SoloFactionAction)}>
          <option value="ch3_start">Chapter 3 start · Rank 5</option><option value="rank19_eligible">Rank 19 Eligible</option><option value="rank20">Rank 20</option>
        </select>
      </label>
    </div>
    <p className="text-sm text-text-muted my-3">{stage === 'rank20' ? 'Sets Rank 20 reputation. Characters already in the selected faction keep their journey progress.' : 'Applies faction allegiance, recruitment progress, tier tags and reputation. Rank 19 also completes Landsraad onboarding. Existing higher reputation is preserved.'}</p>
    <button className="btn-primary" disabled={disabled} onClick={() => {
      const house = faction === 'atreides' ? 'Atreides' : 'Harkonnen'
      const message = stage === 'rank20'
        ? `Set Rank 20 for ${house}? If unaligned, this also joins the faction and completes the required onboarding.`
        : `Apply ${stage === 'rank19_eligible' ? 'Rank 19 eligibility' : 'Chapter 3 progression'} for ${house}? This changes your faction allegiance and completes the matching journey nodes.`
      if (window.confirm(message)) onRun(faction, stage, 0)
    }}>Apply Progression Unlock</button>
    <label className="mt-3 flex items-center gap-2 text-sm">
      <input type="checkbox" checked={includeContracts} disabled={disabled} onChange={event => setIncludeContracts(event.target.checked)} />
      Include faction contracts
    </label>
    <button className="btn-primary block mt-3" disabled={disabled} onClick={() => onComplete(faction, includeContracts)}>
      {includeContracts ? 'Complete faction journeys and contracts' : 'Complete faction journeys'}
    </button>
    <p className="text-xs text-text-muted mt-2">Includes the selected faction’s Rank 20 mission. Keeps current reputation and allegiance.</p>
    <div className="mt-5">
      <label className="text-sm">Faction reputation / XP amount (0–12,475)
        <input type="number" className={inputClass} min={0} max={12475} step={1} value={amount} disabled={disabled} onChange={e => setAmount(e.target.value)} />
      </label>
      <p className="text-sm text-text-muted my-3">Add to or set standing with the selected faction. Reputation edits preserve your current allegiance.</p>
      <div className="flex gap-2 flex-wrap">
        <button className="btn-primary" disabled={disabled || invalid} onClick={() => onRun(faction, 'add-reputation', value)}>Add reputation</button>
        <button className="btn btn-secondary" disabled={disabled || invalid} onClick={() => {
          if (window.confirm(`Set ${faction} reputation to ${value}? This replaces its current amount.`)) onRun(faction, 'set-reputation', value)
        }}>Set reputation</button>
      </div>
    </div>
  </div>
}
