import type { ReactNode } from 'react'
import { Icon } from './Icon'

export function CharacterActionRow({ label, icon, open, disabled = false, danger = false, onToggle,
  requirement, detail, title, buttonLabel, children }: {
  label: string
  icon: string
  open: boolean
  disabled?: boolean
  danger?: boolean
  onToggle: () => void
  requirement?: ReactNode
  detail?: ReactNode
  title?: string
  buttonLabel?: string
  children: ReactNode
}) {
  return (
    <div className="card overflow-hidden">
      <button type="button" aria-label={buttonLabel} aria-expanded={open}
        className={'w-full min-h-14 flex items-center gap-2.5 px-3 py-2 text-left text-sm transition-colors ' +
          (disabled ? 'opacity-50 cursor-not-allowed ' : 'hover:bg-surface-2 ') + (danger ? 'text-error' : 'text-text')}
        disabled={disabled} onClick={onToggle} title={title}>
        <Icon name={icon} size={14} className={danger ? 'shrink-0 text-error' : 'shrink-0 text-text-dim'} />
        <span className="flex-1 min-w-0">
          <span className="font-medium break-words">{label}</span>
          {detail && <span className="block text-xs text-text-muted">{detail}</span>}
        </span>
        {requirement && <span className="inline-flex shrink-0 items-center gap-2 text-[10px] font-medium text-text-muted">{requirement}</span>}
        <Icon name={open ? 'ChevronDown' : 'ChevronRight'} size={14} className="shrink-0 text-text-dim" />
      </button>
      {open && <div className="border-t border-border p-3">{children}</div>}
    </div>
  )
}
