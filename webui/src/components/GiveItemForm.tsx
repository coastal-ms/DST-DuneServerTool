import { useState } from 'react'
import { isValidTemplateId, type AugmentSelection } from '../api/gameplay'
import { AugmentPicker } from './AugmentPicker'
import { Icon } from './Icon'
import { ItemPicker } from './ItemPicker'

// Self-contained give-item form (item picker + qty/quality). Owns its own
// state so it resets whenever the accordion row mounts. Renders without a card
// wrapper — ActionRow provides the container.
export function GiveItemForm({ busy, disabled = false, submitLabel, playerOnline, showOverflow = true, maxQuantity, onSubmit, onSubmitTierSet }: {
  busy: boolean; disabled?: boolean; submitLabel: string; showOverflow?: boolean; maxQuantity?: number
  playerOnline: boolean
  onSubmit: (tpl: string, qty: number, qual: number, allowOverflow: boolean, augments: AugmentSelection[], displayName: string) => Promise<boolean>
  onSubmitTierSet: (tpl: string, qty: number, allowOverflow: boolean) => Promise<boolean>
}) {
  const [giveTpl, setGiveTpl]   = useState('')
  const [giveName, setGiveName] = useState('')
  const [giveQty, setGiveQty]   = useState('1')
  const [giveQual, setGiveQual] = useState('0')
  const [gradeable, setGradeable] = useState(false)
  const [overflow, setOverflow] = useState(true)
  const [augments, setAugments] = useState<AugmentSelection[]>([])
  const locked = busy || disabled
  const quantity = Number(giveQty) || 1
  const valid = isValidTemplateId(giveTpl) && (maxQuantity == null || (Number.isInteger(quantity) && quantity >= 1 && quantity <= maxQuantity))
  const reset = () => {
    setGiveTpl('')
    setGiveName('')
    setGiveQty('1')
    setGiveQual('0')
    setGradeable(false)
    setOverflow(true)
    setAugments([])
  }
  return (
    <div className="space-y-3">
      <ItemPicker label="Item — type to search by name or template id"
        value={giveTpl} displayValue={giveName || giveTpl}
        onChange={(tpl, item) => {
          setGiveTpl(tpl)
          setGiveName(item ? item.name : '')
          setGradeable(!!item?.gradeable)
          setAugments([])
        }}
        autoFocus disabled={locked} />
      <div className="grid grid-cols-2 gap-3">
        <div>
          <label className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">Quantity</label>
          <input aria-label="Quantity" type="number" min={1} max={maxQuantity} value={giveQty} disabled={locked}
            onChange={e => setGiveQty(e.target.value)}
            className="w-full px-3 py-2 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50" />
        </div>
        <div>
          <label className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">Grade</label>
          <select aria-label="Grade" value={giveQual} disabled={locked}
            onChange={e => setGiveQual(e.target.value)}
            className="w-full px-3 py-2 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50">
            {[0, 1, 2, 3, 4, 5].map(g => (
              <option key={g} value={g}>{g === 0 ? 'Grade 0 (default)' : `Grade ${g}`}</option>
            ))}
          </select>
        </div>
      </div>
      <AugmentPicker
        templateId={giveTpl}
        displayName={giveName}
        selected={augments}
        disabled={locked || playerOnline}
        onSelectedChange={setAugments}
      />
      {showOverflow && <OverflowToggle checked={overflow} disabled={locked} onChange={setOverflow} />}
      <button
        className="btn-primary w-full"
        disabled={locked || !valid || (augments.length > 0 && (playerOnline || quantity !== 1))}
        onClick={() => void onSubmit(
          giveTpl.trim(),
          quantity,
          Number(giveQual) || 0,
          showOverflow && overflow,
          augments,
          giveName || giveTpl,
        ).then(success => { if (success) reset() })}
      >
        {busy ? <Icon name="Loader2" size={13} className="animate-spin" /> : <Icon name="Check" size={13} />} {submitLabel}
      </button>
      {gradeable && (
        <button className="btn-secondary w-full" disabled={locked || !valid || augments.length > 0}
          title={augments.length > 0 ? 'Clear selected augments before giving all item grades' : 'Gives one of this item at every grade, Grade 0 through Grade 5'}
          onClick={() => void onSubmitTierSet(
            giveTpl.trim(),
            quantity,
            showOverflow && overflow,
          ).then(success => { if (success) reset() })}>
          {busy ? <Icon name="Loader2" size={13} className="animate-spin" /> : <Icon name="Layers" size={13} />} Give all grades (0-5)
        </button>
      )}
    </div>
  )
}

// Shared "drop overflow to the ground" toggle. When checked, the give skips
// DST's inventory-capacity guard so the game's native AddItemToInventory command
// handles a full backpack by dropping the excess on the ground. Online players
// only — offline (SQL) gives can't drop to ground, so the flag is ignored there.
export function OverflowToggle({ checked, disabled, onChange }: {
  checked: boolean; disabled: boolean; onChange: (v: boolean) => void
}) {
  return (
    <label className="flex items-start gap-2 text-xs text-text-muted cursor-pointer select-none">
      <input type="checkbox" checked={checked} disabled={disabled}
        onChange={e => onChange(e.target.checked)}
        className="mt-0.5 accent-ibad" />
      <span>
        <span className="text-text">Allow overflow (drop to ground)</span>
        <span className="block text-[11px] text-text-dim">
          If the inventory is full, drop the items that don't fit on the ground next to the player. Online players only.
        </span>
      </span>
    </label>
  )
}
