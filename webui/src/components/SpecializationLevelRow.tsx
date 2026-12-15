import { useEffect, useState } from 'react'
import { Icon } from './Icon'

export function SpecializationLevelRow({ name, track, canWrite, busy, onGrantMax, onReset, onSetLevel, onApplyLevel, onResetRewards, maxTitle = 'Grant max level for this track', resetTitle = 'Reset this track' }: {
  name: string; track?: { xp?: number; level?: number; xp_max?: number; level_max?: number }; canWrite: boolean; busy: boolean
  onGrantMax: () => void; onReset: () => void
  onSetLevel: (level: number) => void; onApplyLevel?: (level: number) => void
  onResetRewards?: () => void; maxTitle?: string; resetTitle?: string
}) {
  const xp = track?.xp ?? 0
  const level = Math.round(track?.level ?? 0)
  const xpMax = track?.xp_max ?? 44182
  const levelMax = Math.round(track?.level_max ?? 100)
  const pct = Math.min(100, Math.max(0, (level / levelMax) * 100))

  const [draft, setDraft] = useState<string>(String(level))
  // Re-sync the field to the live value whenever the track reloads.
  useEffect(() => { setDraft(String(level)) }, [level])

  const parsed = Number(draft)
  const valid = draft.trim() !== '' && Number.isInteger(parsed) && parsed >= 0 && parsed <= levelMax
  const changed = valid && parsed !== level

  return (
    <div className="card p-3">
      <div className="flex flex-wrap items-center gap-3">
        <div className="min-w-[140px]">
          <div className="text-sm font-medium text-text">{name}</div>
          <div className="text-[11px] text-text-dim font-mono">Lv {level}/{levelMax} · {xp.toLocaleString()}/{xpMax.toLocaleString()} xp</div>
        </div>
        {canWrite ? (
          <>
            <div className="mx-2 flex min-w-[220px] flex-[1_1_280px] items-center gap-2">
              <input
                type="range" min={0} max={levelMax} step={1}
                className="flex-1 h-1.5 accent-accent cursor-pointer disabled:cursor-not-allowed"
                value={valid ? parsed : level} disabled={busy}
                aria-label={`${name} slider`} title={`Drag to set level (0–${levelMax})`}
                onChange={e => setDraft(e.target.value)}
              />
              <span className="text-[11px] text-text-dim font-mono w-14 text-right tabular-nums">
                Lv {valid ? parsed : level}/{levelMax}
              </span>
            </div>
            <div className="flex flex-[1_1_auto] flex-wrap items-center justify-end gap-1.5">
              <input
                type="number" inputMode="numeric" step={1} min={0} max={levelMax}
                className="w-16 font-mono text-sm bg-surface-2 border border-border rounded px-2 py-1" value={draft} disabled={busy}
                aria-label={`${name} level`} title={`Set exact level (0–${levelMax})`}
                onChange={e => setDraft(e.target.value)}
                onKeyDown={e => { if (e.key === 'Enter' && changed) onSetLevel(parsed) }}
              />
              <button className="btn-secondary" disabled={busy || !changed} title={`Set level to typed value (0–${levelMax})`} onClick={() => onSetLevel(parsed)}>
                <Icon name="Check" size={13} /> Set
              </button>
              {onApplyLevel && <button className="btn-secondary" disabled={busy || !valid} title={`Set level and apply ${name} rewards available through that level`} onClick={() => onApplyLevel(parsed)}>
                <Icon name="Sparkles" size={13} /> Apply level
              </button>}
              <button className="btn-secondary" disabled={busy} title={maxTitle} onClick={onGrantMax}>
                <Icon name="ChevronsUp" size={13} /> Max
              </button>
              <button className="btn-secondary text-warning" disabled={busy} title={resetTitle} aria-label={`${name}: ${resetTitle}`} onClick={onReset}>
                <Icon name="RotateCcw" size={13} />
              </button>
              {onResetRewards && <button type="button" className="btn-secondary" disabled={busy} onClick={onResetRewards}>
                Reset rewards
              </button>}
            </div>
          </>
        ) : (
          <div className="flex-1 mx-2">
            <div className="h-1.5 bg-surface-2 rounded-full overflow-hidden">
              <div className="h-full bg-accent" style={{ width: `${pct}%` }} />
            </div>
          </div>
        )}
      </div>
    </div>
  )
}
