import { Icon } from './Icon'
import type { TrainerInfo, TrainerStatus } from '../api/gameplay'

type Trainer = Pick<TrainerInfo, 'job' | 'name'> & Partial<Pick<TrainerInfo, 'contract_count' | 'skill_count'>>

export function TrainerUnlockList({ trainers, status = {}, busy, disabled = false, onUnlock, onReset }: {
  trainers: readonly Trainer[]
  status?: Record<string, TrainerStatus>
  busy: boolean
  disabled?: boolean
  onUnlock: (job: string, name: string) => void
  onReset?: (job: string, name: string) => void
}) {
  return (
      <div className="space-y-2">
        {trainers.map(t => {
          const st = status[t.job]
          const owned = st?.blocks_owned ?? 0
          const total = st?.blocks_total ?? t.skill_count ?? 0
          const isUnlocked = st?.unlocked ?? false
          const isPartial = !isUnlocked && owned > 0
          return (
          <div key={t.job} className="rounded-lg border border-border bg-surface-2 px-3 py-2">
            <div className="flex items-center gap-2 mb-1.5">
              <Icon name="GraduationCap" size={14} className="shrink-0 text-text-dim" />
              <span className="flex-1 min-w-0 text-sm text-text font-medium">{t.name}</span>
              {st?.is_starter && (
                <span className="text-[10px] uppercase tracking-wide rounded px-1.5 py-0.5 bg-surface-3 text-text-dim border border-border">Starter</span>
              )}
              {st && (
                isUnlocked ? (
                  <span className="text-[10px] font-medium rounded px-1.5 py-0.5 bg-success/15 text-success border border-success/30">Unlocked</span>
                ) : isPartial ? (
                  <span className="text-[10px] font-medium rounded px-1.5 py-0.5 bg-warning/15 text-warning border border-warning/30">Partial</span>
                ) : (
                  <span className="text-[10px] font-medium rounded px-1.5 py-0.5 bg-surface-3 text-text-dim border border-border">Locked</span>
                )
              )}
            </div>
            {t.contract_count !== undefined && <div className="flex items-center gap-2 mb-1.5 text-[11px] text-text-dim">
              <span>{t.contract_count} quest{t.contract_count === 1 ? '' : 's'}</span>
              <span>·</span>
              <span>{owned}/{total} skill block{total === 1 ? '' : 's'}</span>
              {st && st.modules_total > 0 && (
                <>
                  <span>·</span>
                  <span>{st.modules_owned}/{st.modules_total} tree skills</span>
                </>
              )}
            </div>}
            <div className="flex gap-2">
              <button type="button" className="btn-primary flex-1 text-xs" disabled={disabled || busy}
                onClick={() => onUnlock(t.job, t.name)}>
                {busy ? <Icon name="Loader2" size={12} className="animate-spin" /> : <Icon name="Unlock" size={12} />} {isUnlocked ? 'Re-grant' : 'Unlock'}
              </button>
              {onReset && <button type="button" className="btn-secondary shrink-0 text-xs" disabled={disabled || busy}
                onClick={() => onReset(t.job, t.name)} title="Reset this job's skill tree">
                <Icon name="RotateCcw" size={12} /> Reset Skill Tree
              </button>}
            </div>
          </div>
          )
        })}
      </div>
  )
}
