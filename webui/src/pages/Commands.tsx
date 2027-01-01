import { useEffect, useMemo, useRef, useState } from 'react'
import {
  DndContext,
  DragOverlay,
  PointerSensor,
  KeyboardSensor,
  useSensor,
  useSensors,
  closestCorners,
  useDroppable,
  type DragEndEvent,
  type DragStartEvent,
  type DragOverEvent,
} from '@dnd-kit/core'
import {
  SortableContext,
  arrayMove,
  sortableKeyboardCoordinates,
  useSortable,
  rectSortingStrategy,
} from '@dnd-kit/sortable'
import { CSS } from '@dnd-kit/utilities'
import { PageHeader } from '../components/PageHeader'
import { CollapsibleCard } from '../components/CollapsibleCard'
import { Icon } from '../components/Icon'
import { NextGenDirectorSettings, directorSettingsEndpoint, type DirectorSettings } from './commands/NextGenDirectorSettings'
import { NextGenSsh } from './commands/NextGenSsh'
import { CommandCategoryPages } from './commands/CommandCategoryPages'
import { COMMAND_CATEGORIES, getCommandCategory, type CommandCategory } from './commands/categories'
import { useCommandDeck } from '../hooks/useCommandDeck'
import { useStatus } from '../hooks/useStatus'
import { useApi } from '../hooks/useApi'
import { api, ApiError, PlayerGuardCancelledError, withOnlinePlayerGuard } from '../api/client'
import { getNextGenWebLink, type DuneLink } from '../api/links'
import { checkFuncomUpdate } from '../api/restartSchedule'
import { showRoutineSuccess } from '../hooks/useReducedRoutineUi'
import { isLocalViewer } from '../util/viewer'
import { isShellHost, openShellExternal } from '../util/shellBridge'
import type { Command, CommandsResponse } from '../api/types'
import { usePortalAuth } from '../auth/PortalAuthGate'
import { canAccessCommand } from '../auth/commandAccess'
import { Link, useNavigate, useSearch } from '../router'
import { getVisibleCommandPageLinks, type CommandPageLink } from '../util/commandPageLinks'

type LaunchResult = {
  message?: string
  nextGenBgState?: 'running' | 'starting' | 'stopped'
  reviewSettings?: boolean
  reviewRestore?: boolean
  nextGenDirectorSettings?: boolean
  nextGenEditor?: 'ssh' | 'service-shell'
  nextGenPage?: string
  nextGenTool?: NonNullable<DuneLink['nextGenTool']>
  ok: boolean
  name: string
  mode: string
  pid: number | null
  started: string
}

const UPDATE_PHASE_LABELS: Record<string, string> = {
  downloading: 'Downloading Funcom server files',
  validating: 'Verifying the downloaded files',
  'preparing-tanks': 'Preparing Regis Tank support for the updated build',
  stopping: 'Stopping the battlegroup',
  'backing-up': 'Backing up the world',
  migrating: 'Migrating and verifying the world database',
  switching: 'Applying the new server build',
  starting: 'Starting the battlegroup on the updated build',
  'keeping-stopped': 'Leaving the battlegroup stopped',
  'rolling-back': 'Update failed. Restoring the previous build and world…',
  done: 'Server update complete',
  error: 'Server update failed',
  'rolled-back': 'Update failed. The previous build was restored.',
}
const UPDATE_COMMANDS = ['update', 'update-with-tanks']
const DISMISSED_UPDATE_LOG_KEY = 'dune.nextgen.dismissed-update-log'

type SectionIndex = 0 | 1 | 2
type CommandTask = {
  id: string
  label: string
  group: CommandCategory
  rowNote: string
} & (
  | { kind: 'command'; command: Command }
  | { kind: 'page'; link: CommandPageLink }
)
const SECTION_INDICES: SectionIndex[] = [0, 1, 2]
const SECTION_ICONS = ['HardDrive', 'Activity', 'Wrench'] as const
const MAX_SECTION_NAME = 40

const COMMAND_BUTTON_CLASS =
  'group relative flex items-stretch gap-2 p-3 rounded-lg ' +
  'bg-gradient-to-b from-surface-2 to-surface ' +
  'border border-border-bright border-b-2 ' +
  'shadow-[0_2px_0_rgba(0,0,0,0.35),0_4px_10px_-4px_rgba(0,0,0,0.55),inset_0_1px_0_rgba(255,255,255,0.04)] ' +
  'transition-[transform,box-shadow,background-color,border-color] ' +
  'hover:from-surface-3 hover:to-surface-2 hover:border-accent/40 ' +
  'hover:shadow-[0_3px_0_rgba(0,0,0,0.4),0_8px_18px_-6px_rgba(0,0,0,0.6),inset_0_1px_0_rgba(255,255,255,0.05)] ' +
  'hover:-translate-y-px ' +
  'active:translate-y-0 active:border-b ' +
  'active:shadow-[0_1px_0_rgba(0,0,0,0.3),0_2px_6px_-2px_rgba(0,0,0,0.5),inset_0_1px_0_rgba(255,255,255,0.03)]'

// ---------- Atomic UI pieces -----------------------------------------------

function CommandButtonInner({
  cmd,
  busy,
  dragHandleAttributes,
  dragHandleListeners,
  onLaunch,
  contextual = false,
  blocked = false,
}: {
  cmd: Command
  busy: boolean
  dragHandleAttributes?: Record<string, unknown>
  dragHandleListeners?: Record<string, unknown>
  onLaunch?: () => void
  contextual?: boolean
  blocked?: boolean
}) {
  const disabled = !cmd.available || busy || blocked
  const presentation = (
    <>
      <div className="flex items-center justify-between gap-2">
        <div className="flex flex-1 items-center gap-2 min-w-0">
          <kbd className="shrink-0 inline-flex items-center justify-center w-5 h-5 rounded
                          bg-surface-3 border border-border text-[10px] font-mono text-text-dim
                          group-hover:text-text-muted group-hover:border-border-bright">
            {cmd.key}
          </kbd>
          {contextual
            ? <h4 className="min-w-0 font-medium text-base text-text break-words">{cmd.label || cmd.name}</h4>
            : <span className="min-w-0 break-words font-medium text-sm text-text">{cmd.label || cmd.name}</span>}
        </div>
        <span className={cmd.mode === 'Console' ? 'pill-info shrink-0' : 'pill-muted shrink-0'}>
          <Icon name={cmd.mode === 'Console' ? 'SquareTerminal' : 'Zap'} size={10} />
          {cmd.mode}
        </span>
      </div>
      <p className={contextual ? 'mt-3 text-sm text-text-muted leading-relaxed' : 'mt-1.5 text-xs text-text-muted line-clamp-2'}>{cmd.desc}</p>
      {!cmd.available && cmd.reason && (
        <p className="mt-1 text-[11px] text-warning/80 flex items-center gap-1">
          <Icon name="AlertTriangle" size={10} /> {cmd.reason}
        </p>
      )}
    </>
  )
  if (contextual) {
    return (
      <div className="space-y-4">
        <div>{presentation}</div>
        {cmd.requires !== 'none' && (
          <p className="text-xs text-text-muted">
            {cmd.requires === 'running' ? 'Requires a running VM.' : 'Requires an existing VM.'}
          </p>
        )}
        <button
          type="button"
          className="btn-primary max-w-full whitespace-normal text-left"
          disabled={disabled}
          onClick={onLaunch}
          title={cmd.available ? cmd.desc : (cmd.reason || cmd.desc)}
        >
          <Icon name={busy ? 'Loader2' : 'Play'} size={14} className={busy ? 'shrink-0 animate-spin' : 'shrink-0'} />
          {busy ? 'Launching…' : `Run ${cmd.label || cmd.name}`}
        </button>
      </div>
    )
  }
  return (
    <>
      <button
        type="button"
        aria-label={`Reorder ${cmd.name}`}
        title="Drag to move (across sections too)"
        {...dragHandleAttributes}
        {...dragHandleListeners}
        className="shrink-0 -ml-1 flex items-center justify-center w-6 text-text-dim
                   hover:text-accent cursor-grab active:cursor-grabbing
                   focus:outline-none focus:text-accent touch-none"
      >
        <Icon name="GripVertical" size={14} />
      </button>
      <button
        type="button"
        disabled={disabled}
        onClick={onLaunch}
        title={cmd.available ? cmd.desc : (cmd.reason || cmd.desc)}
        className="min-w-0 flex-1 text-left disabled:cursor-not-allowed"
      >
        {presentation}
      </button>
    </>
  )
}

function CommandPageLinkButton({
  link,
  onOpen,
  contextual = false,
  disabled = false,
}: {
  link: CommandPageLink
  onOpen: () => void
  contextual?: boolean
  disabled?: boolean
}) {
  if (contextual) {
    return (
      <div className="space-y-4">
        <h4 className="font-medium text-base text-text">{link.label}</h4>
        <p className="text-sm text-text-muted leading-relaxed">{link.description}</p>
        <button type="button" className="btn-primary max-w-full whitespace-normal text-left" onClick={onOpen} title={link.description} disabled={disabled}>
          <Icon name={link.icon} size={15} className="shrink-0" /> {link.label}
        </button>
      </div>
    )
  }
  return (
    <div className={COMMAND_BUTTON_CLASS}>
      <div className="shrink-0 -ml-1 flex items-center justify-center w-6 text-accent">
        <Icon name={link.icon} size={15} />
      </div>
      <button
        type="button"
        onClick={onOpen}
        title={link.description}
        className="min-w-0 flex-1 text-left"
      >
        <div className="flex items-center justify-between gap-2">
          <span className="min-w-0 break-words font-medium text-sm text-text">{link.label}</span>
          <span className="pill-info shrink-0">
            <Icon name="Monitor" size={10} />
            Local
          </span>
        </div>
        <p className="mt-1.5 text-xs text-text-muted">{link.description}</p>
      </button>
    </div>
  )
}

function SortableCommandButton({
  cmd, onRun, busy, sectionIdx,
}: {
  cmd: Command
  onRun: (c: Command) => void
  busy: boolean
  sectionIdx: SectionIndex
}) {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } =
    useSortable({ id: cmd.name, data: { containerId: sectionIdx, type: 'command' } })

  const style: React.CSSProperties = {
    transform: CSS.Transform.toString(transform),
    transition,
    opacity: isDragging ? 0.35 : undefined,
  }

  const disabled = !cmd.available || busy
  return (
    <div
      ref={setNodeRef}
      style={style}
      className={`${COMMAND_BUTTON_CLASS} ${disabled ? 'opacity-60' : ''}`}
    >
      <CommandButtonInner
        cmd={cmd}
        busy={busy}
        dragHandleAttributes={attributes as unknown as Record<string, unknown>}
        dragHandleListeners={listeners as unknown as Record<string, unknown>}
        onLaunch={() => onRun(cmd)}
      />
    </div>
  )
}

// Drop zone for the section's grid. Always droppable (including when empty)
// so the user can move a single remaining command back into an empty section.
function SectionDropZone({
  sectionIdx, children, count, isOver,
}: {
  sectionIdx: SectionIndex
  children: React.ReactNode
  count: number
  isOver: boolean
}) {
  const { setNodeRef } = useDroppable({
    id: `section:${sectionIdx}`,
    data: { containerId: sectionIdx, type: 'section' },
  })
  return (
    <div
      ref={setNodeRef}
      className={`grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3 rounded-lg transition-colors
                  ${isOver ? 'ring-2 ring-accent/40 bg-accent/5 p-2 -m-2' : ''}
                  ${count === 0 ? 'min-h-[6rem] border-2 border-dashed border-border rounded-lg items-center justify-center' : ''}`}
    >
      {count === 0 ? (
        <div className="col-span-full flex items-center justify-center text-xs text-text-dim py-6">
          Drop commands here to move them into this section.
        </div>
      ) : children}
    </div>
  )
}

// Inline-editable section name. Click the pencil (or the label) to edit;
// Enter / blur saves, Escape cancels. Empty input snaps back to the server-side
// default ('Section N') after save.
function SectionTitle({
  name, sectionIdx, onRename, disabled,
}: {
  name: string
  sectionIdx: SectionIndex
  onRename: (next: string) => void
  disabled: boolean
}) {
  const [editing, setEditing] = useState(false)
  const [draft, setDraft] = useState(name)
  const inputRef = useRef<HTMLInputElement | null>(null)

  useEffect(() => { if (!editing) setDraft(name) }, [name, editing])
  useEffect(() => {
    if (editing && inputRef.current) {
      inputRef.current.focus()
      inputRef.current.select()
    }
  }, [editing])

  function commit() {
    setEditing(false)
    const trimmed = draft.trim().slice(0, MAX_SECTION_NAME)
    if (trimmed !== name) onRename(trimmed)
  }

  function cancel() {
    setDraft(name)
    setEditing(false)
  }

  if (editing) {
    return (
      <div className="flex items-center gap-2 min-w-0 flex-1">
        <Icon name={SECTION_ICONS[sectionIdx]} size={14} className="text-accent shrink-0" />
        <input
          ref={inputRef}
          value={draft}
          maxLength={MAX_SECTION_NAME}
          onChange={(e) => setDraft(e.target.value)}
          onBlur={commit}
          onKeyDown={(e) => {
            if (e.key === 'Enter') { e.preventDefault(); commit() }
            else if (e.key === 'Escape') { e.preventDefault(); cancel() }
          }}
          className="flex-1 min-w-0 bg-surface-2 border border-border-bright rounded px-2 py-1
                     text-sm font-semibold uppercase tracking-wider text-text
                     focus:outline-none focus:border-accent"
        />
      </div>
    )
  }

  return (
    <button
      type="button"
      disabled={disabled}
      onClick={() => setEditing(true)}
      title="Click to rename this section"
      className="flex items-center gap-2 min-w-0 text-sm font-semibold uppercase tracking-wider
                 text-text-muted hover:text-text disabled:cursor-not-allowed disabled:opacity-60
                 group/title"
    >
      <Icon name={SECTION_ICONS[sectionIdx]} size={14} className="text-accent shrink-0" />
      <span className="truncate">{name}</span>
      <Icon
        name="Pencil"
        size={11}
        className="text-text-dim opacity-0 group-hover/title:opacity-100 transition-opacity shrink-0"
      />
    </button>
  )
}

// ---------- Page -----------------------------------------------------------

export function Commands() {
  const navigate = useNavigate()
  const commandDeck = useCommandDeck()
  const search = useSearch()
  const requestedTask = new URLSearchParams(search).get('task')
  const updatesOnly = requestedTask === 'updates'
  const categoryParam = new URLSearchParams(search).get('category')
  const requestedCategory = categoryParam === 'all' || COMMAND_CATEGORIES.some(category => category.id === categoryParam) ? categoryParam : null
  const [editingLayout, setEditingLayout] = useState(false)
  const [commandCategory, setCommandCategory] = useState('battlegroup')
  useEffect(() => {
    if (requestedCategory) setCommandCategory(requestedCategory)
  }, [requestedCategory])
  const portalAuth = usePortalAuth()
  const portalRole = portalAuth?.status.account?.role ?? null
  const { status, refresh: refreshStatus, forceRefresh } = useStatus()
  const catalogue = useApi<CommandsResponse>('/api/commands?catalogue=1')
  const liveCommands = useApi<CommandsResponse>('/api/commands', {
    intervalMs: 30_000,
    enabled: catalogue.data !== null || catalogue.error !== null,
  })
  const cmdsState = { ...liveCommands, data: liveCommands.data ?? catalogue.data }
  const isNextGen = (liveCommands.data?.state.vm.backend ?? status?.vm.backend) === 'nextgen'
  const bgReady = status?.bg?.state === 'running'
  const guestUpdate = isNextGen ? status?.nextGenUpdate : null
  const updateStartedAt = guestUpdate?.steps?.[0]?.time
  const launchPreviousUpdate = useRef<string | undefined>(undefined)
  const [updateResult, setUpdateResult] = useState<{ ok: boolean; message: string } | null>(null)
  const [dismissedUpdateLog, setDismissedUpdateLog] = useState<string | null>(() => {
    try { return localStorage.getItem(DISMISSED_UPDATE_LOG_KEY) } catch { return null }
  })

  const [running, setRunning] = useState<Set<string>>(new Set())
  const [checkingFuncom, setCheckingFuncom] = useState(false)
  const [funcomCheckResult, setFuncomCheckResult] = useState<{ ok: boolean; message: string } | null>(null)
  const pendingCommand = useRef(false)
  const [lifecycleFeedback, setLifecycleFeedback] = useState<{ kind: 'pending' | 'ok' | 'err'; message: string } | null>(null)
  const [toast, setToast] = useState<{ kind: 'ok' | 'err'; msg: string } | null>(null)

  // Log exports — run-command wrappers
  const [exportBusy, setExportBusy] = useState<string | null>(null)
  const [exportMsg,  setExportMsg]  = useState<string | null>(null)
  const [exportErr,  setExportErr]  = useState<string | null>(null)

  async function runExport(name: string, label: string) {
    setExportBusy(name); setExportErr(null); setExportMsg(null)
    try {
      const result = await api<{ message?: string }>(`/api/commands/run/${encodeURIComponent(name)}`, { method: 'POST' })
      setExportMsg(result.message ?? `${label} launched in a console window.`)
    } catch (e) {
      setExportErr(e instanceof ApiError ? e.message : String(e))
    } finally {
      setExportBusy(null)
    }
  }

  // Local optimistic copy of the layout. When non-null, this overrides the
  // server data — that way drags and renames are reflected instantly and don't
  // snap back during the brief window between PUT and the next GET refresh.
  const [localNames, setLocalNames]       = useState<[string, string, string] | null>(null)
  const [localSections, setLocalSections] = useState<[string[], string[], string[]] | null>(null)
  // Bumped after every successful PUT — used to invalidate localNames /
  // localSections only once we've seen the server reflect our save back.
  const lastSavedRef = useRef<number>(0)
  const [serverSeenAt, setServerSeenAt] = useState<number>(0)
  const [savingLayout, setSavingLayout] = useState(false)
  const saveTimer = useRef<number | null>(null)

  const [activeDrag, setActiveDrag] = useState<{ id: string; cmd: Command } | null>(null)
  const [overSection, setOverSection] = useState<SectionIndex | null>(null)
  const launchingUpdate = isNextGen && UPDATE_COMMANDS.some(name => running.has(name))
  const watchingUpdate = launchingUpdate || guestUpdate?.running === true
  const checkingUpdate = launchingUpdate && !guestUpdate?.running && updateStartedAt === launchPreviousUpdate.current
  const updateProgress = checkingUpdate ? null : guestUpdate
  const launchFeedback = !guestUpdate?.running && updateStartedAt === launchPreviousUpdate.current ? updateResult : null
  const updateMessage = launchFeedback?.message ?? updateProgress?.message
  const completedUpdateLog = !watchingUpdate && !launchFeedback && updateProgress?.phase === 'done'
    && !updateProgress.recoveryRequired && updateStartedAt ? updateStartedAt : null
  const updateLogHidden = completedUpdateLog !== null && completedUpdateLog === dismissedUpdateLog

  async function runFuncomCheck() {
    setCheckingFuncom(true)
    setFuncomCheckResult(null)
    try {
      const result = await checkFuncomUpdate()
      setFuncomCheckResult(result)
      if (result.ok) void forceRefresh()
    } catch (error) {
      setFuncomCheckResult({ ok: false, message: error instanceof ApiError ? error.message : 'Update check failed.' })
    } finally {
      setCheckingFuncom(false)
    }
  }

  function toggleCompletedUpdateLog() {
    const dismissed = updateLogHidden ? null : completedUpdateLog
    setDismissedUpdateLog(dismissed)
    try {
      if (dismissed) localStorage.setItem(DISMISSED_UPDATE_LOG_KEY, dismissed)
      else localStorage.removeItem(DISMISSED_UPDATE_LOG_KEY)
    } catch { /* The toggle still works while this page is open. */ }
  }

  useEffect(() => {
    if (!watchingUpdate) return
    void refreshStatus()
    const timer = window.setInterval(() => { void refreshStatus() }, 3000)
    return () => window.clearInterval(timer)
  }, [watchingUpdate, refreshStatus])

  // Track when the server payload changes — clear locals only if the most
  // recent save has already been observed (otherwise we'd flicker back to old
  // server state for a single refresh tick).
  useEffect(() => {
    if (liveCommands.data) setServerSeenAt(Date.now())
  }, [liveCommands.data])

  useEffect(() => {
    if (serverSeenAt >= lastSavedRef.current) {
      setLocalNames(null)
      setLocalSections(null)
    }
  }, [serverSeenAt])

  function showToast(kind: 'ok' | 'err', msg: string) {
    setToast({ kind, msg })
    window.setTimeout(() => setToast(t => (t?.msg === msg ? null : t)), 4000)
  }

  const [directorSettings, setDirectorSettings] = useState<DirectorSettings | null>(null)
  const [sshEditor, setSshEditor] = useState<'ssh' | 'service-shell' | null>(null)

  async function runCommand(c: Command) {
    if (!c.available || pendingCommand.current) return
    const nextGenRestart = isNextGen && c.name === 'restart'
    const nextGenStopAll = isNextGen && c.name === 'shutdown'
    const serverUpdate = UPDATE_COMMANDS.includes(c.name)
    const nextGenUpdate = isNextGen && serverUpdate
    if (serverUpdate) setFuncomCheckResult(null)
    const opensGuestTool = isNextGen && ['open-file-browser', 'open-director'].includes(c.name)
    const desktopTool = opensGuestTool && isShellHost()
    const guestWindow = opensGuestTool && !desktopTool ? window.open('about:blank', '_blank') : null
    if (guestWindow) guestWindow.opener = null
    if (nextGenUpdate) {
      launchPreviousUpdate.current = updateStartedAt
      setUpdateResult(null)
    }
    pendingCommand.current = true
    if (nextGenRestart) setLifecycleFeedback({ kind: 'pending', message: 'Restart BG requested. Waiting for the server to respond…' })
    if (nextGenStopAll) setLifecycleFeedback({ kind: 'pending', message: 'Stop All requested. Waiting for the battlegroup to stop and Hyper-V to confirm the VM is off…' })
    setRunning(s => new Set(s).add(c.name))
    try {
      if (opensGuestTool && !desktopTool && !guestWindow) throw new Error('Allow pop-ups for DST, then try again.')
      const r = await withOnlinePlayerGuard(force =>
        api<LaunchResult>(`/api/commands/run/${encodeURIComponent(c.name)}${force ? '?force=true' : ''}`, { method: 'POST' }),
      )
      if (r.nextGenDirectorSettings) {
        setDirectorSettings(await api<DirectorSettings>(directorSettingsEndpoint))
        return
      }
      if (r.nextGenEditor) {
        setSshEditor(r.nextGenEditor)
        return
      }
      if (r.nextGenTool) {
        const { url } = await getNextGenWebLink(r.nextGenTool)
        if (guestWindow) guestWindow.location.replace(url)
        else if (!desktopTool || !openShellExternal(url)) throw new Error('The desktop browser launcher is unavailable.')
        return
      }
      guestWindow?.close()
      if (r.nextGenPage) {
        navigate(r.nextGenPage)
        return
      }
      if (r.reviewSettings) {
        navigate('/server-settings?review=apply')
        return
      }
      if (r.reviewRestore) {
        navigate('/database?review=restore')
        return
      }
      if (nextGenRestart) {
        setLifecycleFeedback({ kind: 'ok', message: r.message ?? 'Battlegroup restart accepted. Check Server Overview for map readiness.' })
      } else if (nextGenStopAll) {
        setLifecycleFeedback({ kind: 'ok', message: r.message ?? 'The battlegroup stopped and the VM shut down.' })
      } else if (nextGenUpdate) {
        setUpdateResult({ ok: true, message: r.message ?? 'Server update complete.' })
        void refreshStatus()
      } else {
        showToast('ok', r.message || `Launched '${r.name}'${r.pid ? ` (PID ${r.pid})` : ''} in a new console window.`)
      }
      if (r.nextGenBgState && cmdsState.data) {
        const bgState = r.nextGenBgState
        cmdsState.replaceData({
          ...cmdsState.data,
          state: { ...cmdsState.data.state, bgState },
          commands: cmdsState.data.commands.map(command => {
            if (command.name === 'start') return {
              ...command, available: bgState !== 'running', reason: bgState === 'running' ? 'Battlegroup already running' : '',
            }
            if (command.name === 'stop') return {
              ...command, available: bgState !== 'stopped', reason: bgState === 'stopped' ? 'Battlegroup is stopped' : '',
            }
            return command
          }),
        })
        void forceRefresh()
      } else {
        window.setTimeout(() => { void forceRefresh(); void cmdsState.refresh() }, 1500)
      }
    } catch (e) {
      guestWindow?.close()
      if (e instanceof PlayerGuardCancelledError) {
        if (nextGenRestart || nextGenStopAll) setLifecycleFeedback(null)
        return
      }
      const msg = e instanceof Error ? e.message : String(e)
      if (nextGenRestart || nextGenStopAll) {
        setLifecycleFeedback({ kind: 'err', message: `${nextGenStopAll ? 'Stop All' : 'Restart BG'} failed: ${msg}` })
        void cmdsState.refresh()
      } else if (nextGenUpdate) {
        setUpdateResult({ ok: false, message: msg })
        void refreshStatus()
      } else {
        showToast('err', `Launch failed: ${msg}`)
      }
    } finally {
      pendingCommand.current = false
      setRunning(s => { const n = new Set(s); n.delete(c.name); return n })
    }
  }

  // Effective layout = local optimistic overlay if present, otherwise server.
  const effective = useMemo<{ names: [string, string, string]; sections: [string[], string[], string[]] }>(() => {
    const fallbackNames: [string, string, string] = ['VM', 'Battlegroup', 'Tools']
    const fallbackSections: [string[], string[], string[]] = [[], [], []]
    const serverNames    = (cmdsState.data?.sectionNames ?? fallbackNames) as [string, string, string]
    const serverSections = (cmdsState.data?.sections     ?? fallbackSections) as [string[], string[], string[]]
    return {
      names:    localNames    ?? serverNames,
      sections: localSections ?? serverSections,
    }
  }, [cmdsState.data, localNames, localSections])

  const commandsByName = useMemo(() => {
    const m = new Map<string, Command>()
    for (const c of cmdsState.data?.commands ?? []) m.set(c.name, c)
    return m
  }, [cmdsState.data?.commands])

  // Resolve each section's command-name array into Command objects, dropping
  // any unknown names defensively. Remote viewers only see the allow-listed
  // commands (REMOTE_ALLOWED); the server enforces the same list on run.
  const grouped = useMemo(() => {
    const local = isLocalViewer()
    const sections = effective.sections.map(arr =>
      arr.map(n => commandsByName.get(n))
        .filter((c): c is Command => Boolean(c))
        .filter(c => canAccessCommand(c.name, local, portalRole, isNextGen))
    ) as [Command[], Command[], Command[]]
    const serverUpdate = commandsByName.get('update')
    const updatePlaced = sections.some(section => section.some(command => command.name === 'update'))
    if (!local && canAccessCommand('update', false, portalRole) && serverUpdate && !updatePlaced) {
      sections[1] = [...sections[1], serverUpdate]
    }
    return sections
  }, [effective.sections, commandsByName, portalRole, isNextGen])

  // ---- Persistence -------------------------------------------------------

  function persistLayout(names: [string, string, string], sections: [string[], string[], string[]]) {
    if (saveTimer.current) window.clearTimeout(saveTimer.current)
    saveTimer.current = window.setTimeout(async () => {
      setSavingLayout(true)
      try {
        await api('/api/commands/layout', {
          method: 'PUT',
          body: JSON.stringify({ sectionNames: names, sections }),
        })
        lastSavedRef.current = Date.now()
        void cmdsState.refresh()
      } catch (e) {
        const msg = e instanceof Error ? e.message : String(e)
        showToast('err', `Failed to save layout: ${msg}`)
      } finally {
        setSavingLayout(false)
      }
    }, 400)
  }

  function updateLayout(
    next: { names?: [string, string, string]; sections?: [string[], string[], string[]] }
  ) {
    const nextNames    = (next.names    ?? effective.names)    as [string, string, string]
    const nextSections = (next.sections ?? effective.sections) as [string[], string[], string[]]
    setLocalNames(nextNames)
    setLocalSections(nextSections)
    persistLayout(nextNames, nextSections)
  }

  function renameSection(idx: SectionIndex, name: string) {
    const cleaned = name.trim().slice(0, MAX_SECTION_NAME)
    const fallback = ['VM', 'Battlegroup', 'Tools'][idx]
    const finalName = cleaned.length === 0 ? fallback : cleaned
    const nextNames: [string, string, string] = [...effective.names] as [string, string, string]
    nextNames[idx] = finalName
    updateLayout({ names: nextNames })
  }

  // ---- DnD ---------------------------------------------------------------

  function containerOf(id: string | null): SectionIndex | null {
    if (!id) return null
    if (id.startsWith('section:')) {
      const i = Number(id.slice('section:'.length))
      return (i === 0 || i === 1 || i === 2) ? (i as SectionIndex) : null
    }
    // Command id — find which section currently holds it.
    for (const i of SECTION_INDICES) {
      if (grouped[i].some(c => c.name === id)) return i
    }
    return null
  }

  function handleDragStart(e: DragStartEvent) {
    const cmd = commandsByName.get(String(e.active.id))
    if (cmd) setActiveDrag({ id: cmd.name, cmd })
  }

  function handleDragOver(e: DragOverEvent) {
    setOverSection(containerOf(e.over?.id?.toString() ?? null))
  }

  function handleDragEnd(e: DragEndEvent) {
    setActiveDrag(null)
    setOverSection(null)
    const { active, over } = e
    if (!over) return

    const source = containerOf(active.id.toString())
    const dest   = containerOf(over.id.toString())
    if (source === null || dest === null) return

    const activeName = active.id.toString()
    const overName   = over.id.toString()

    const next: [string[], string[], string[]] = [
      [...effective.sections[0]],
      [...effective.sections[1]],
      [...effective.sections[2]],
    ]

    if (source === dest) {
      if (activeName === overName) return
      const arr = next[source]
      const oldIdx = arr.indexOf(activeName)
      const newIdx = overName.startsWith('section:')
        ? arr.length - 1
        : arr.indexOf(overName)
      if (oldIdx < 0 || newIdx < 0) return
      next[source] = arrayMove(arr, oldIdx, newIdx)
    } else {
      const srcArr = next[source]
      const dstArr = next[dest]
      const srcIdx = srcArr.indexOf(activeName)
      if (srcIdx < 0) return
      const [moved] = srcArr.splice(srcIdx, 1)
      const dstIdx = overName.startsWith('section:')
        ? dstArr.length
        : dstArr.indexOf(overName)
      if (dstIdx < 0) dstArr.push(moved)
      else            dstArr.splice(dstIdx, 0, moved)
    }

    updateLayout({ sections: next })
  }

  async function resetLayout() {
    if (!window.confirm('Reset the Commands page to its default layout (section names, order, and assignments)?')) return
    if (saveTimer.current) window.clearTimeout(saveTimer.current)
    setSavingLayout(true)
    try {
      await api('/api/commands/layout/reset', { method: 'POST' })
      lastSavedRef.current = Date.now()
      setLocalNames(null)
      setLocalSections(null)
      await cmdsState.refresh()
      showRoutineSuccess(showToast, 'Layout reset to default.')
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e)
      showToast('err', `Reset failed: ${msg}`)
    } finally {
      setSavingLayout(false)
    }
  }

  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  )

  // Remote (tunnel) viewers get a read-only, curated page: only the allow-listed
  // commands render (see `grouped`), and layout editing — drag/reorder, rename,
  // reset — is disabled so a remote user can't rearrange the host's layout.
  const readOnly = !isLocalViewer()
  const canCheckFuncom = updatesOnly && canAccessCommand('update', !readOnly, portalRole, isNextGen)
  const pageLinks = getVisibleCommandPageLinks(!readOnly)
  const showWorkbench = updatesOnly || Boolean(requestedCategory) || (commandDeck && (readOnly || !editingLayout))
  const tasks = SECTION_INDICES.flatMap<CommandTask>(idx => [
    ...grouped[idx].map((command): CommandTask => ({
      kind: 'command',
      id: `command:${command.name}`,
      label: command.label || command.name,
      group: getCommandCategory(command),
      rowNote: `${command.name} ${command.desc} ${command.reason} ${effective.names[idx]}`,
      command,
    })),
    ...(idx === 2 ? pageLinks : []).map((link): CommandTask => ({
      kind: 'page',
      id: `page:${link.to}`,
      label: link.label,
      group: 'tools',
      rowNote: link.description,
      link,
    })),
  ])

  return (
    <>
      {directorSettings && <NextGenDirectorSettings initial={directorSettings} onClose={() => setDirectorSettings(null)} />}
      {sshEditor && <NextGenSsh kind={sshEditor} onClose={() => setSshEditor(null)} />}
      <PageHeader
        title={updatesOnly ? 'Server updates' : 'Commands'}
        icon="Zap"
        description={updatesOnly ? 'Update the Funcom game server.' : showWorkbench
          ? 'Choose a category to see related controls.'
          : 'VM and battlegroup actions.'}
        actions={
          <div className={updatesOnly || commandDeck ? 'flex flex-wrap items-center gap-2' : 'flex items-center gap-2'}>
            {(updatesOnly || requestedCategory) && <Link to="/commands" className="btn-secondary">All commands</Link>}
            {canCheckFuncom && (
              <button
                type="button"
                className="btn-secondary"
                onClick={() => { void runFuncomCheck() }}
                disabled={checkingFuncom || watchingUpdate || UPDATE_COMMANDS.some(name => running.has(name))}
              >
                <Icon name="RefreshCw" size={15} className={checkingFuncom ? 'animate-spin' : ''} />
                {checkingFuncom ? 'Checking for server update…' : 'Check for server update'}
              </button>
            )}
            {savingLayout && (
              <span className="text-xs text-text-dim flex items-center gap-1">
                <Icon name="Loader2" size={12} className="animate-spin" /> Saving layout…
              </span>
            )}
            {commandDeck && !readOnly && (
              <button
                type="button"
                className="btn-secondary"
                onClick={() => setEditingLayout(value => !value)}
                aria-pressed={editingLayout}
                disabled={savingLayout || running.size > 0}
                title="Switch between purpose-based categories and your saved, editable three-section layout"
              >
                <Icon name={editingLayout ? 'Check' : 'Pencil'} size={14} />
                {editingLayout ? 'Back to categories' : 'Custom layout'}
              </button>
            )}
            {!readOnly && !showWorkbench && (
              <button
                className="btn-secondary"
                onClick={resetLayout}
                disabled={savingLayout}
                title="Reset section names + assignments to default"
              >
                <Icon name="RotateCcw" size={14} /> Reset layout
              </button>
            )}
            <button
              className="btn-secondary"
              onClick={() => {
                if (!watchingUpdate) setUpdateResult(null)
                void cmdsState.refresh()
                void forceRefresh()
              }}
              disabled={cmdsState.loading}
            >
              <Icon name="RefreshCw" size={15} className={cmdsState.loading ? 'animate-spin' : ''} /> Refresh
            </button>
          </div>
        }
      />

      {canCheckFuncom && funcomCheckResult && (
        <p role={funcomCheckResult.ok ? 'status' : 'alert'} className={`card p-3 mb-4 text-sm ${funcomCheckResult.ok ? 'text-text' : 'text-danger'}`}>
          {funcomCheckResult.message}
        </p>
      )}

      {lifecycleFeedback && (
        <div role={lifecycleFeedback.kind === 'err' ? 'alert' : 'status'} className="card p-3 mb-4 text-sm flex items-center gap-2">
          {lifecycleFeedback.kind === 'pending' && <Icon name="RefreshCw" size={14} className="animate-spin" />}
          {lifecycleFeedback.message}
        </div>
      )}

      {toast && (
        <div className={`card p-3 mb-4 text-sm flex items-center gap-2 ${
          toast.kind === 'ok'
            ? 'border-success/40 bg-success/10 text-success'
            : 'border-danger/40 bg-danger/10 text-danger'
        }`}>
          <Icon name={toast.kind === 'ok' ? 'CheckCircle2' : 'AlertCircle'} size={14} />
          {toast.msg}
        </div>
      )}

      {catalogue.data && !liveCommands.data && !liveCommands.error && (
        <p role="status" className="mb-4 text-sm text-text-muted">Checking command availability…</p>
      )}

      {(cmdsState.error || (!cmdsState.data && catalogue.error)) && (
        <div className="card p-3 mb-4 border-danger/40 bg-danger/10 text-danger text-sm flex items-center gap-2">
          <Icon name="AlertCircle" size={14} /> {cmdsState.error ?? catalogue.error}
        </div>
      )}

      {updatesOnly && isNextGen && (watchingUpdate || updateProgress?.phase || launchFeedback) && (
        <section className="card p-4 mb-4" aria-label="Server update console">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h2 className="text-sm font-semibold text-text">Server update console</h2>
            {completedUpdateLog && (
              <button type="button" className="btn-secondary" aria-expanded={!updateLogHidden} aria-controls="server-update-log" onClick={toggleCompletedUpdateLog}>
                {updateLogHidden ? 'Show last update log' : 'Dismiss'}
              </button>
            )}
          </div>
          <div id="server-update-log" className="mt-2" hidden={updateLogHidden}>
            {(updateProgress?.previous && updateProgress.current) && (
              <p className="text-xs text-text-muted mb-2">Installed before update: {updateProgress.previous} · Target build: {updateProgress.current}</p>
            )}
            <div className="rounded bg-surface p-3 font-mono text-xs leading-relaxed" role="log">
              {checkingUpdate ? (
                <p>Connecting to the server and checking for an update…</p>
              ) : (
                (updateProgress?.steps ?? []).map(step => (
                  <p key={`${step.time}-${step.phase}`}>
                    <time dateTime={step.time}>{new Date(step.time).toLocaleTimeString()}</time>{' '}
                    {UPDATE_PHASE_LABELS[step.phase] ?? step.phase}
                  </p>
                ))
              )}
              {updateProgress?.steam && (
                <p className="text-text-muted">Steam · {updateProgress.steam.action} {updateProgress.steam.percent.toFixed(1)}%</p>
              )}
              {!checkingUpdate && updateMessage && (
                <p className={launchFeedback?.ok === false || ['error', 'rolled-back'].includes(updateProgress?.phase ?? '') ? 'text-danger' : undefined}>
                  {updateMessage}
                </p>
              )}
            </div>
          </div>
        </section>
      )}
      {updatesOnly && guestUpdate?.recoveryRequired && (
        <p role="alert" className="card p-3 mb-4 text-sm text-danger">Recovery is required before another update.</p>
      )}

      {showWorkbench ? (
        <>
          <CommandCategoryPages
            tasks={updatesOnly ? tasks.filter(task => task.kind === 'command' && UPDATE_COMMANDS.includes(task.command.name)) : tasks}
            category={updatesOnly ? 'battlegroup' : commandCategory}
            onCategory={setCommandCategory}
            busy={running.size > 0}
            renderTask={task => task.kind === 'command' ? (
              <CommandButtonInner
                contextual
                cmd={task.command}
                busy={running.has(task.command.name)}
                blocked={running.size > 0 || ((checkingFuncom || watchingUpdate) && UPDATE_COMMANDS.includes(task.command.name))}
                onLaunch={() => { void runCommand(task.command) }}
              />
            ) : (
              <CommandPageLinkButton contextual link={task.link} disabled={running.size > 0} onOpen={() => navigate(task.link.to)} />
            )}
          />
          {updatesOnly && !readOnly && <section className="mt-4 mb-4">
            <CollapsibleCard
              id="dashboard.logExports"
              icon="FileText"
              iconClassName="text-accent shrink-0"
              title="Log exports"
              titleClassName="text-sm font-semibold uppercase tracking-wider text-text-muted"
              className=""
              headerClassName="px-5 pt-5 pb-2"
              bodyClassName="px-5 pb-5"
            >
              <p className="text-xs text-text-dim mb-3">
                {isNextGen ? 'Collects recent battlegroup logs and writes them to your desktop.' : 'Collects logs from every pod and writes them to your desktop. Each export opens a console window.'}
              </p>
              <div className="flex flex-wrap gap-2">
                <button
                  className="btn-primary"
                  disabled={!bgReady || exportBusy !== null}
                  onClick={() => { void runExport('logs-export', 'Battlegroup log export') }}
                  title={!bgReady ? 'Battlegroup must be running' : 'Export battlegroup pod logs'}
                >
                  <Icon name={exportBusy === 'logs-export' ? 'Loader2' : 'Download'} size={14} className={exportBusy === 'logs-export' ? 'animate-spin' : ''} />
                  Battlegroup logs
                </button>
                <button
                  className="btn-primary"
                  disabled={!bgReady || exportBusy !== null}
                  onClick={() => { void runExport('operator-logs-export', isNextGen ? 'Management service log export' : 'Operator log export') }}
                  title={!bgReady ? 'Battlegroup must be running' : isNextGen ? 'Export Director, gateway, and chat service logs' : 'Export operator pod logs'}
                >
                  <Icon name={exportBusy === 'operator-logs-export' ? 'Loader2' : 'Download'} size={14} className={exportBusy === 'operator-logs-export' ? 'animate-spin' : ''} />
                  {isNextGen ? 'Management service logs' : 'Operator logs'}
                </button>
              </div>
              {exportMsg && <p className="mt-3 text-xs text-text-muted border-l-2 border-accent pl-2">{exportMsg}</p>}
              {exportErr && <p className="mt-3 text-xs text-danger break-words">{exportErr}</p>}
            </CollapsibleCard>
          </section>}

          {cmdsState.loading && !cmdsState.data && (
            <div className="card p-8 text-center text-text-muted">Loading commands…</div>
          )}
        </>
      ) : (
      <DndContext
        sensors={readOnly ? [] : sensors}
        collisionDetection={closestCorners}
        onDragStart={handleDragStart}
        onDragOver={handleDragOver}
        onDragEnd={handleDragEnd}
        onDragCancel={() => { setActiveDrag(null); setOverSection(null) }}
      >
        <section className="space-y-5">
          {SECTION_INDICES.map(idx => {
            const items = grouped[idx]
            const links = idx === 2 ? pageLinks : []
            const actionCount = items.length + links.length
            return (
              <div key={idx} className="card p-5">
                <div className="flex items-center justify-between gap-3 mb-4">
                  <SectionTitle
                    name={effective.names[idx]}
                    sectionIdx={idx}
                    onRename={(n) => renameSection(idx, n)}
                    disabled={savingLayout || readOnly}
                  />
                  <span className="text-xs text-text-dim shrink-0">
                    {actionCount} {actionCount === 1 ? 'action' : 'actions'}
                  </span>
                </div>
                <SortableContext
                  items={items.map(c => c.name)}
                  strategy={rectSortingStrategy}
                >
                  <SectionDropZone sectionIdx={idx} count={actionCount} isOver={overSection === idx}>
                    {items.map(c => (
                      <SortableCommandButton
                        key={c.name}
                        cmd={c}
                        sectionIdx={idx}
                        onRun={runCommand}
                        busy={running.has(c.name)}
                      />
                    ))}
                    {links.map(link => (
                      <CommandPageLinkButton
                        key={link.to}
                        link={link}
                        onOpen={() => navigate(link.to)}
                      />
                    ))}
                  </SectionDropZone>
                </SortableContext>
              </div>
            )
          })}

          {cmdsState.loading && !cmdsState.data && (
            <div className="card p-8 text-center text-text-muted">Loading commands…</div>
          )}
        </section>

        <DragOverlay>
          {activeDrag ? (
            <div className={`${COMMAND_BUTTON_CLASS} shadow-[0_8px_24px_-4px_rgba(0,0,0,0.7),0_0_0_2px_rgba(217,119,6,0.4)]`}>
              <CommandButtonInner cmd={activeDrag.cmd} busy={false} />
            </div>
          ) : null}
        </DragOverlay>
      </DndContext>
      )}
    </>
  )
}
