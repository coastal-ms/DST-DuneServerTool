import { inactiveBackupTimer } from './backupTimer'
import { BackupDateCell, BackupTable, BackupTimestamp } from '../components/BackupTable'
import { useState, useEffect, useMemo, useCallback, useId, useRef } from 'react'
import { PageHeader } from '../components/PageHeader'
import { Icon } from '../components/Icon'
import { CollapsibleCard } from '../components/CollapsibleCard'
import { ConfirmationModal } from '../components/ConfirmationModal'
import { useStatus } from '../hooks/useStatus'
import { usePortalAuth } from '../auth/PortalAuthGate'
import { VmInfoCard } from './database/VmInfoCard'
import { api } from '../api/client'
import { showRoutineSuccess } from '../hooks/useReducedRoutineUi'
import { isLocalViewer } from '../util/viewer'
import { useNavigate, useSearch } from '../router'
import {
  getDbInfo,
  runSql,
  getBackupSchedule,
  putBackupSchedule,
  getBackupHistory,
  downloadBackup,
  downloadBackupBundle,
  uploadBackup,
  uploadBackupBundle,
  restoreBackupNames,
  deleteBackups,
  getBackupDumpPods,
  pruneBackupDumpPods,
  getBackupMirror,
  setBackupMirror,
  openBackupMirrorFolder,
  syncBackupMirror,
  getWorldRestartStatus,
  startWorldRestart,
  rollbackWorldRestart,
  getWorldRestartResearchAudit,
  recoverWorldRestartResearch,
  rollbackWorldRestartResearch,
  type BackupMirrorState,
  type WorldRestartResearchAudit,
  type WorldRestartStatus,
} from '../api/database'
import type {
  DbInfo,
  SqlResult,
  SqlOkResult,
  BackupSchedule,
  BackupHistory,
  BackupDumpPodList,
} from '../api/types'
import Editor, { loader, type OnMount } from '@monaco-editor/react'

loader.config({ paths: { vs: '/vendor/monaco/vs' } })

type CmdLaunch = { ok: boolean; name: string; pid?: number; mode: string; message?: string; restartFailed?: boolean }
type FixMapsResult = { ok: boolean; output?: string; logTail?: string; message?: string }
type WebView2Host = {
  addEventListener: (type: 'message', listener: (event: MessageEvent) => void) => void
  removeEventListener: (type: 'message', listener: (event: MessageEvent) => void) => void
  postMessage: (data: unknown) => void
}

function getWebView2(): WebView2Host | null {
  const host = window as unknown as { chrome?: { webview?: WebView2Host } }
  return host.chrome?.webview ?? null
}

// WebView2 shell bridge: request a native file dialog and get the chosen path back.
// Posts a message to the shell (MainForm.cs) which shows the dialog and responds
// via window.chrome.webview.addEventListener('message', ...).
function pickFileFromShell(action: 'pick-save-file' | 'pick-open-file', opts: { id: string; defaultName?: string; filter?: string }): Promise<string | null> {
  return new Promise(resolve => {
    const wv = getWebView2()
    if (!wv) {
      // Not running in WebView2 (e.g. browser portal) — fall through gracefully
      resolve(null)
      return
    }
    const webview = wv
    function handler(e: MessageEvent) {
      const data = typeof e.data === 'string' ? JSON.parse(e.data) : e.data
      if (data?.action === 'file-picked' && data?.id === opts.id) {
        webview.removeEventListener('message', handler)
        resolve(data.path ?? null)
      }
    }
    webview.addEventListener('message', handler)
    webview.postMessage({ action, ...opts })
    // Timeout: if the dialog is cancelled or shell doesn't respond within 5 min
    setTimeout(() => { webview.removeEventListener('message', handler); resolve(null) }, 300_000)
  })
}

// Sibling of pickFileFromShell for the native folder-browser dialog. The shell
// posts back with the same "file-picked" action so the id-scoped listener can
// stay in sync with the file variants.
function pickFolderFromShell(opts: { id: string; initialPath?: string; description?: string }): Promise<string | null> {
  return new Promise(resolve => {
    const wv = getWebView2()
    if (!wv) { resolve(null); return }
    const webview = wv
    function handler(e: MessageEvent) {
      const data = typeof e.data === 'string' ? JSON.parse(e.data) : e.data
      if (data?.action === 'file-picked' && data?.id === opts.id) {
        webview.removeEventListener('message', handler)
        resolve(data.path ?? null)
      }
    }
    webview.addEventListener('message', handler)
    webview.postMessage({ action: 'pick-folder', ...opts })
    setTimeout(() => { webview.removeEventListener('message', handler); resolve(null) }, 300_000)
  })
}

const DEFAULT_SQL = `-- Read-only by default. Toggle the switch to allow writes.
SELECT current_database(), current_user, version();`

export function Database() {
  const { status, forceRefresh } = useStatus()
  const search = useSearch()
  const navigate = useNavigate()
  const vmRunning = status?.vm?.running === true
  const bgState = status?.bg?.state ?? 'unknown'
  const nextGen = status?.vm?.backend === 'nextgen'
  const localViewer = isLocalViewer()
  const portalAuth = usePortalAuth()
  const canRestoreNextGen = localViewer || portalAuth?.status.account?.role === 'owner'

  // ---------- Backup / Restore (delegates to /api/commands/run) ------------
  // Availability is derived from the LIVE status poll (vmRunning + bgState),
  // mirroring the server gate in Commands.ps1. We deliberately do NOT read a
  // one-shot /api/commands snapshot here: that fetch only re-ran when bgState
  // changed, so a single transient/empty reading could latch the buttons
  // disabled with no recovery while the dashboard still showed the BG running.
  // The server re-checks availability on POST /api/commands/run, so deriving
  // client-side here is safe.
  const backupAvailable  = vmRunning                             // PostgreSQL stays available while the BG is stopped.
  const restoreAvailable = vmRunning
  const [launching, setLaunching] = useState<string | null>(null)
  const [restoreChoices, setRestoreChoices] = useState<string[]>([])
  const [restorePath, setRestorePath] = useState('')
  const [restoreConfirmation, setRestoreConfirmation] = useState('')
  const [toast, setToast] = useState<{ kind: 'ok' | 'err'; msg: string } | null>(null)

  const showToast = useCallback((kind: 'ok' | 'err', msg: string) => {
    setToast({ kind, msg })
    // Success messages self-dismiss; errors stay pinned until the user closes
    // them (or the next action replaces them). A delete/prune failure that
    // vanished after 4s while the list re-rendered was exactly the "errors
    // don't bubble to the final state" complaint (slowdesolation, 2026-07-09).
    if (kind === 'ok') {
      window.setTimeout(() => setToast(t => (t?.msg === msg ? null : t)), 4000)
    }
  }, [])

  const runMaint = useCallback(async (name: 'backup' | 'import', nextGenBackup?: string) => {
    if (nextGen && name === 'import' && !nextGenBackup) {
      setLaunching('import')
      try {
        const history = await getBackupHistory({ recent: 20 })
        if (history.recent.length === 0) throw new Error('Create a database backup before restoring.')
        setRestorePath('')
        setRestoreConfirmation('')
        setRestoreChoices(history.recent.map(file => file.path))
      } catch (failure) {
        showToast('err', failure instanceof Error ? failure.message : String(failure))
      } finally {
        setLaunching(null)
      }
      return
    }
    // Restore (import) is a full, destructive replace of the entire BG database —
    // every player, base, inventory, storage, blueprint, and the market rolls back
    // to the chosen snapshot and everything since is permanently lost. Gate it
    // behind a typed confirmation so it can't be triggered by a stray click.
    if (name === 'import' && !nextGen) {
      const typed = window.prompt(
        'FULL DATABASE RESTORE — SEVERE, IRREVERSIBLE.\n\n' +
        'This REPLACES the entire battlegroup database with the backup you pick in the console window. ' +
        'ALL players, bases, inventories, storage, blueprints, and the market will be rolled back to that snapshot. ' +
        'Everything created since the backup is permanently lost. This cannot be undone.\n\n' +
        'DEEP DESERT SAFETY: before taking a backup intended for restore, have every character return from Deep Desert and log out. ' +
        'A restored snapshot captured while a character was in Deep Desert may leave that character without carried items.\n\n' +
        'Take a fresh backup first if you have not. Funcom handles the battlegroup shutdown during import.\n\n' +
        'CROSS-VM / CROSS-BATTLEGROUP MIGRATION: keep the old VM and original backup until every character can log in with their inventory and progression.\n\n' +
        'Type RESTORE to continue:',
      )
      if (typed == null) return
      if (typed.trim().toUpperCase() !== 'RESTORE') {
        showToast('err', 'Restore cancelled — confirmation text did not match.')
        return
      }
    }
    setLaunching(name)
    try {
      const r = await api<CmdLaunch>(`/api/commands/run/${name}`, {
        method: 'POST', body: nextGenBackup ? JSON.stringify({ path: nextGenBackup, confirm: 'RESTORE' }) : undefined,
      })
      showToast(r.restartFailed ? 'err' : 'ok', r.message || `Launched '${r.name}'${r.pid ? ` (PID ${r.pid})` : ''} in a new console window.`)
      window.setTimeout(() => { void forceRefresh() }, 1500)
    } catch (e) {
      showToast('err', `Launch failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setLaunching(null)
    }
  }, [forceRefresh, nextGen, showToast])

  useEffect(() => {
    if (!canRestoreNextGen || !nextGen || !restoreAvailable || launching || new URLSearchParams(search).get('review') !== 'restore') return
    navigate('/database', { replace: true })
    void runMaint('import')
  }, [launching, canRestoreNextGen, navigate, nextGen, restoreAvailable, runMaint, search])

  // ---------- Fix on-demand maps (captured output) -------------------------
  // Re-runs the remote partition-cleanup script and tails its log into the
  // pane below. Unlike backup/restore this runs server-side and returns the
  // captured output instead of opening a console window.
  const fixMapsAvailable = vmRunning && bgState === 'running'
  const [fixingMaps, setFixingMaps] = useState(false)
  const [fixMapsOut, setFixMapsOut] = useState<FixMapsResult | null>(null)

  async function runFixMaps() {
    setFixingMaps(true)
    setFixMapsOut(null)
    try {
      const r = await api<FixMapsResult>('/api/maps/fix-partitions', { method: 'POST' })
      setFixMapsOut(r)
      showRoutineSuccess(showToast, 'Partition cleanup ran — see the output below.')
      window.setTimeout(() => { void forceRefresh() }, 1500)
    } catch (e) {
      showToast('err', `Fix failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setFixingMaps(false)
    }
  }

  // ---------- DB info (version, table list) --------------------------------
  const [dbInfo, setDbInfo] = useState<DbInfo | null>(null)
  const [dbInfoErr, setDbInfoErr] = useState<string | null>(null)
  const [dbInfoLoading, setDbInfoLoading] = useState(false)

  const loadDbInfo = useCallback(async () => {
    if (!vmRunning) {
      setDbInfo(null)
      setDbInfoErr('VM is not running.')
      return
    }
    setDbInfoLoading(true)
    setDbInfoErr(null)
    try {
      const info = await getDbInfo()
      setDbInfo(info)
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e)
      setDbInfoErr(msg)
      setDbInfo(null)
    } finally {
      setDbInfoLoading(false)
    }
  }, [vmRunning])

  useEffect(() => { void loadDbInfo() }, [loadDbInfo])

  // ---------- Reversible same-battlegroup World Restart -------------------
  const [worldRestart, setWorldRestart] = useState<WorldRestartStatus | null>(null)
  const [worldRestartStarting, setWorldRestartStarting] = useState(false)
  const [researchAudit, setResearchAudit] = useState<WorldRestartResearchAudit | null>(null)
  const [researchAuditLoading, setResearchAuditLoading] = useState(false)
  const [researchRecovering, setResearchRecovering] = useState<string | null>(null)

  const loadWorldRestart = useCallback(async () => {
    if (!localViewer) {
      setWorldRestart(null)
      return
    }
    try {
      setWorldRestart(await getWorldRestartStatus())
    } catch (error) {
      console.warn('Failed to load World Restart status:', error)
    }
  }, [localViewer, nextGen])

  useEffect(() => { void loadWorldRestart() }, [loadWorldRestart])
  useEffect(() => {
    if (!(nextGen && worldRestartStarting) && !worldRestart?.running
      && !worldRestart?.researchRecoveryRunning
      && worldRestart?.phase !== 'starting') return
    const timer = window.setInterval(() => { void loadWorldRestart() }, 2000)
    return () => window.clearInterval(timer)
  }, [nextGen, worldRestartStarting, worldRestart?.running, worldRestart?.researchRecoveryRunning, worldRestart?.phase, loadWorldRestart])

  const loadResearchAudit = useCallback(async () => {
    if (!localViewer) {
      setResearchAudit(null)
      return
    }
    setResearchAuditLoading(true)
    try {
      setResearchAudit(await getWorldRestartResearchAudit())
    } catch (e) {
      showToast('err', `Research integrity audit failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setResearchAuditLoading(false)
    }
  }, [localViewer, showToast])

  useEffect(() => {
    if (worldRestart?.phase === 'done') void loadResearchAudit()
  }, [worldRestart?.phase, loadResearchAudit])

  async function runWorldRestart() {
    const typed = window.prompt(
      'WORLD RESTART\n\n' +
      'This creates and verifies a full rollback backup, stops the battlegroup, replaces only its gameplay database storage, ' +
      'then starts the SAME battlegroup with its existing name, token, packages, INIs, ports, and DST settings.\n\n' +
      'BEFORE CONTINUING: every player must return from Deep Desert and log out. Keep everyone offline until DST reports ' +
      'completion. Do not begin near a scheduled server restart or update.\n\n' +
      'All world-side character records, bases, inventories, storage, progression, and market state will start fresh. ' +
      'Funcom may recreate the same account-linked character identity when that player reconnects; use normal in-game ' +
      'character deletion only after deciding to keep the fresh world. Account-linked creator choices may persist until ' +
      'that deletion. Non-Funcom-granted cosmetics are wiped and must be reacquired with Grant Cosmetic. Account-linked ' +
      'research can reappear as purchased without rebuilding its runtime crafting recipe; after players reconnect, use ' +
      'the Rehydrated research integrity audit in the World Restart card. ' +
      'If any post-reset step fails, DST automatically imports the pre-reset backup.\n\n' +
      'Type RESTART WORLD to continue:',
    )
    if (typed == null) return
    if (typed !== 'RESTART WORLD') {
      showToast('err', 'World Restart cancelled - confirmation text did not match.')
      return
    }
    setWorldRestartStarting(true)
    try {
      await startWorldRestart(typed)
      await loadWorldRestart()
      window.setTimeout(() => { void loadWorldRestart() }, 1000)
      showToast('ok', nextGen ? 'World Restart finished. The battlegroup is starting.' : 'World Restart started. Keep DST open while progress is shown below.')
    } catch (e) {
      showToast('err', `World Restart failed to start: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setWorldRestartStarting(false)
    }
  }

  async function runWorldRollback() {
    const typed = window.prompt(
      'ROLL BACK WORLD\n\nThis restores the exact verified backup created immediately before the last World Restart.\n\n' +
      'Every player must log out before rollback. Keep everyone offline until DST reports completion.\n\n' +
      'Type ROLL BACK WORLD to continue:',
    )
    if (typed == null) return
    if (typed !== 'ROLL BACK WORLD') {
      showToast('err', 'Rollback cancelled - confirmation text did not match.')
      return
    }

    setWorldRestartStarting(true)
    try {
      await rollbackWorldRestart(typed)
      await loadWorldRestart()
      window.setTimeout(() => { void loadWorldRestart() }, 1000)
      showToast('ok', nextGen ? 'World rollback finished. The battlegroup is starting.' : 'World rollback started.')
    } catch (e) {
      showToast('err', `Rollback failed to start: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setWorldRestartStarting(false)
    }
  }

  async function recoverResearch(identityKey: string) {
    const [selectedFuncomId, selectedCharacterName] = identityKey.split('\u0000', 2)
    const mismatches = researchAudit?.mismatches.filter(
      m => m.funcomId === selectedFuncomId && m.characterName === selectedCharacterName,
    ) ?? []
    if (mismatches.length === 0) return
    const characterName = mismatches[0].characterName
    const typed = window.prompt(
      `REPAIR REHYDRATED RESEARCH\n\n` +
      `${characterName} has ${mismatches.length} purchased research item(s) whose pre-restart runtime recipe is missing:\n` +
      `${mismatches.map(m => `- ${m.baseRecipeId}`).join('\n')}\n\n` +
      `The player must be offline. DST will create and verify a fresh full-world backup, then reset only these exact ` +
      `research entries and their captured parent bundles to Not Purchased. The player must repurchase the bundle(s) ` +
      `normally in game so Funcom rebuilds the ` +
      `runtime recipes. DST does not restore old progression or insert runtime recipes directly.\n\n` +
      `Type RESET RESEARCH to continue:`,
    )
    if (typed == null) return
    if (typed !== 'RESET RESEARCH') {
      showToast('err', 'Research recovery cancelled - confirmation text did not match.')
      return
    }
    setResearchRecovering(characterName)
    try {
      const result = await recoverWorldRestartResearch({
        characterName,
        funcomId: mismatches[0].funcomId,
        itemKeys: mismatches.map(m => m.itemKey),
        confirm: typed,
      })
      showToast('ok', result.message)
      await Promise.all([loadResearchAudit(), loadWorldRestart()])
    } catch (e) {
      showToast('err', `Research recovery failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setResearchRecovering(null)
      void loadWorldRestart()
    }
  }

  async function rollbackResearchRecovery() {
    const typed = window.prompt(
      'ROLL BACK RESEARCH RECOVERY\n\n' +
      'This restores the fresh full-world backup created immediately before the failed research recovery. ' +
      'It does NOT restore the old pre-World-Restart backup.\n\n' +
      'Every player must be offline. Type ROLL BACK RESEARCH RECOVERY to continue:',
    )
    if (typed == null) return
    if (typed !== 'ROLL BACK RESEARCH RECOVERY') {
      showToast('err', 'Research recovery rollback cancelled - confirmation text did not match.')
      return
    }
    setWorldRestartStarting(true)
    try {
      const result = await rollbackWorldRestartResearch(typed)
      showToast('ok', result.message)
      await Promise.all([loadWorldRestart(), loadResearchAudit()])
    } catch (e) {
      showToast('err', `Research recovery rollback failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setWorldRestartStarting(false)
    }
  }

  // ---------- SQL editor ----------------------------------------------------
  const [sql, setSql] = useState<string>(DEFAULT_SQL)
  const [readOnly, setReadOnly] = useState<boolean>(true)
  const [maxRows, setMaxRows] = useState<number>(1000)
  const [running, setRunning] = useState(false)
  const [result, setResult] = useState<SqlResult | null>(null)
  const [confirmWrite, setConfirmWrite] = useState<boolean>(false)
  const editorRef = useRef<{ getValue?: () => string } | null>(null)
  const executeQueryRef = useRef<() => Promise<void>>(async () => {})

  const onEditorMount: OnMount = (editor) => {
    editorRef.current = editor
    // Ctrl+Enter to run
    editor.addCommand(
      // monaco.KeyMod.CtrlCmd | monaco.KeyCode.Enter
      // We can't import monaco at top level without bundling — use the magic numbers.
      // Ctrl = 2048, Enter = 3
      2048 | 3,
      () => { void executeQueryRef.current() }
    )
  }

  async function executeQuery() {
    if (running || !vmRunning) return
    const current = editorRef.current?.getValue?.() ?? sql
    if (!current.trim()) return
    if (!readOnly && !confirmWrite) {
      const ok = window.confirm(
        'Read-only mode is OFF. This SQL will execute against the live database and changes are PERMANENT.\n\nProceed?'
      )
      if (!ok) return
      setConfirmWrite(true)
    }
    setRunning(true)
    setResult(null)
    try {
      const r = await runSql({ sql: current, readOnly, maxRows })
      setResult(r)
    } catch (e) {
      setResult({
        ok: false,
        error: e instanceof Error ? e.message : String(e),
        durationMs: 0,
        readOnly,
      })
    } finally {
      setRunning(false)
    }
  }
  useEffect(() => { executeQueryRef.current = executeQuery })

  function downloadCsv() {
    if (!result || !result.ok || result.rows.length === 0) return
    const esc = (v: string | null | undefined) => {
      if (v == null) return ''
      const s = String(v)
      if (/[",\n]/.test(s)) return `"${s.replace(/"/g, '""')}"`
      return s
    }
    const lines = [
      result.columns.map(esc).join(','),
      ...result.rows.map(r => r.map(esc).join(',')),
    ]
    const blob = new Blob([lines.join('\n')], { type: 'text/csv;charset=utf-8' })
    const url = URL.createObjectURL(blob)
    const a = document.createElement('a')
    a.href = url
    a.download = `query-${new Date().toISOString().replace(/[:.]/g, '-')}.csv`
    a.click()
    URL.revokeObjectURL(url)
  }

  // ---------- Render -------------------------------------------------------
  const showStopBanner = false

  return (
    <>
      <PageHeader
        title="Database"
        icon="Database"
        description="Backup / restore the BG database and run ad-hoc SQL queries."
        actions={
          <button
            type="button"
            onClick={() => { void loadDbInfo(); void forceRefresh() }}
            disabled={!vmRunning || dbInfoLoading}
            className="btn-secondary"
          >
            <Icon name={dbInfoLoading ? 'Loader2' : 'RefreshCw'} size={14} className={dbInfoLoading ? 'animate-spin' : ''} />
            Refresh
          </button>
        }
      />

      {toast && (
        <div role="alert" className={`card p-3 mb-4 text-sm flex items-start gap-2 ${toast.kind === 'ok'
          ? 'border-success/40 bg-success/10 text-success'
          : 'border-danger/40 bg-danger/10 text-danger'}`}>
          <Icon name={toast.kind === 'ok' ? 'CheckCircle2' : 'AlertCircle'} size={14} className="mt-0.5 shrink-0" />
          <span className="flex-1 whitespace-pre-wrap break-words">{toast.msg}</span>
          <button
            type="button"
            onClick={() => setToast(null)}
            title="Dismiss"
            className="shrink-0 opacity-70 hover:opacity-100"
          >
            <Icon name="X" size={14} />
          </button>
        </div>
      )}

      {showStopBanner && (
        <div className="card p-3 mb-4 border-warning/40 bg-warning/10 text-warning text-sm flex items-start gap-2">
          <Icon name="AlertTriangle" size={16} className="mt-0.5 shrink-0" />
          <div>
            <span className="font-medium">Stop the battlegroup first</span> — backups taken while running may be inconsistent, and restores require the BG stopped.
          </div>
        </div>
      )}

      <div className="card border-l-2 border-warning p-3 mb-4 flex gap-2 text-sm text-text-muted">
        <Icon name="AlertTriangle" size={16} className="mt-0.5 shrink-0 text-warning" />
        <div>
          <span className="font-medium text-text">Deep Desert restore safety</span> — before taking a backup intended for restore,
          have every character return from Deep Desert and log out. Restoring a snapshot captured while a character was in
          Deep Desert may leave that character without carried items.
        </div>
      </div>

      {/* Read-only VM facts. Collapsed by default — nothing here interrupts. */}
      <VmInfoCard />

      {/* Maintenance cards: Backup + Restore */}
      <div className="grid grid-cols-1 md:grid-cols-2 gap-4 mb-6">
        <MaintCard
          title="Take Backup"
          icon="Download"
          tone="success"
          description="Snapshot the BG's PostgreSQL database to a timestamped file on the VM. Recommended before any character or game-config change."
          hint={
            !vmRunning ? 'VM must be running to take a backup.'
            : nextGen ? 'DST saves and verifies the backup on the selected server.'
            : bgState === 'stopped' ? 'Battlegroup is stopped — the database remains available for a consistent backup.'
            : 'Battlegroup is running — backup will open in a new console window.'
          }
          buttonLabel="Take Backup"
          available={backupAvailable && launching !== 'import'}
          busy={launching === 'backup'}
          onClick={() => void runMaint('backup')}
        />
        <MaintCard
          title="Restore Backup"
          icon="Upload"
          tone="ibad"
          description="Restore the battlegroup database from a backup. Players, bases, inventories, storage, blueprints, and the market roll back to that snapshot. Keep the original backup until players can log in with their inventory and progression."
          hint={
            !vmRunning ? 'VM must be running to restore a backup.'
            : nextGen ? 'Choose a backup to restore. Have all players log out first.'
            : 'Choose the backup file in the console window. Funcom will print a "should be stopped" advisory; type `yes` to proceed — the import stops the BG on its own, swaps the DB, and the game recovers automatically.'
          }
          buttonLabel="Restore Backup"
          available={restoreAvailable && launching !== 'backup'}
          busy={launching === 'import'}
          onClick={() => void runMaint('import')}
        />
      </div>
      {nextGen && restoreChoices.length > 0 && (
        <ConfirmationModal
          title="Restore Backup"
          description="This rolls players, bases, inventories, blueprints, and the market back to the selected snapshot. Have all players log out first. DST saves a safety backup and handles stopping and restarting a running battlegroup."
          confirmLabel="Restore selected backup"
          confirmDisabled={!restoreChoices.includes(restorePath) || restoreConfirmation.trim().toUpperCase() !== 'RESTORE'}
          onCancel={() => setRestoreChoices([])}
          onConfirm={() => {
            if (!restoreChoices.includes(restorePath) || restoreConfirmation.trim().toUpperCase() !== 'RESTORE') return
            setRestoreChoices([])
            void runMaint('import', restorePath)
          }}
        >
          <label className="block text-sm">
            Backup to restore
            <select className="input w-full mt-1" value={restorePath} onChange={event => setRestorePath(event.target.value)}>
              <option value="">Choose a backup</option>
              {restoreChoices.map(path => <option key={path} value={path}>{path}</option>)}
            </select>
          </label>
          <label className="block text-sm mt-3">
            Type RESTORE to confirm
            <input className="input w-full mt-1" value={restoreConfirmation} onChange={event => setRestoreConfirmation(event.target.value)} autoComplete="off" />
          </label>
        </ConfirmationModal>
      )}

      <CollapsibleCard
        id="database.worldRestart"
        icon="RotateCcw"
        iconClassName="text-danger shrink-0"
        title="World Restart"
        titleClassName="text-base font-semibold tracking-tight text-danger"
        className="mb-6 border border-danger/40"
        headerClassName="px-5 pt-5 pb-2"
        bodyClassName="px-5 pb-5"
      >
        <p className="text-sm text-text-muted mb-3">
          Start this same battlegroup as a fresh world. Preserves its battlegroup identity, VM, token, packages,
          ports, INIs, and DST settings. Removes all world-side gameplay data: character records, bases, inventories,
          storage, progression, and market data. Funcom may recreate an account-linked character identity on first login.
          Account-linked creator choices may persist until normal in-game character deletion. Non-Funcom-granted cosmetics
          are wiped and must be reacquired with Gameplay Admin&apos;s Grant Cosmetic action. Account-linked research may
          reappear as purchased without rebuilding its runtime crafting recipe; DST captures the working pre-restart pairs
          and audits returning characters below.
        </p>
        <div className="rounded border border-warning/30 bg-warning/5 px-3 py-2 text-xs text-text-muted mb-4">
          Before starting, have every player return from Deep Desert and log out. Keep everyone offline until completion,
          and do not run this near scheduled server maintenance.{' '}
          DST first creates and verifies a dedicated rollback backup. Database resources are regenerated only
          after that check passes. Any failure after storage replacement triggers automatic import of that exact backup.
          If a player wants a new name or appearance, use normal in-game character deletion only after accepting the
          fresh world; account-linked deletion may not be reversible through the database backup.
        </div>
        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            onClick={() => void runWorldRestart()}
            disabled={!localViewer || !vmRunning || worldRestartStarting || worldRestart?.running === true || worldRestart?.recoveryRequired === true}
            className="btn-primary"
            title={!localViewer ? 'World Restart is available only from the host machine.' : undefined}
          >
            <Icon name={worldRestartStarting || worldRestart?.running ? 'Loader2' : 'RotateCcw'} size={14}
              className={worldRestartStarting || worldRestart?.running ? 'animate-spin' : ''} />
            {worldRestart?.running ? 'World Restart running...' : 'Restart World'}
          </button>
          {worldRestart?.researchRecoveryRequired && !worldRestart.running && (
            <button
              type="button"
              onClick={() => void rollbackResearchRecovery()}
              disabled={!localViewer || worldRestartStarting}
              className="btn-secondary"
            >
              <Icon name="History" size={14} />
              Roll back research recovery
            </button>
          )}
          {worldRestart?.rollbackAvailable && !worldRestart.running && !worldRestart.researchRecoveryRequired && (
            <button
              type="button"
              onClick={() => void runWorldRollback()}
              disabled={!localViewer || worldRestartStarting}
              className="btn-secondary"
              title={!localViewer ? 'World rollback is available only from the host machine.' : undefined}
            >
              <Icon name="History" size={14} />
              Roll back last restart
            </button>
          )}
        </div>
        {!localViewer && (
          <div className="mt-3 text-xs text-warning">
            World Restart and rollback are disabled remotely. Open DST on the server host to use them.
          </div>
        )}
        {worldRestart?.researchRecoveryRequired && (
          <div className="mt-3 rounded border border-danger/40 bg-danger/5 px-3 py-2 text-xs text-danger">
            Research recovery is unresolved. Other writes remain blocked. Restore the dedicated research-recovery backup;
            do not use the older pre-World-Restart rollback.
          </div>
        )}
        {worldRestart && worldRestart.phase !== 'idle' && (
          <div className="mt-4 space-y-2">
            {worldRestart.steps?.map(step => (
              <div key={step.id} className="flex items-start gap-2 text-xs">
                <Icon
                  name={step.status === 'done' ? 'CheckCircle2' : step.status === 'failed' ? 'AlertCircle' : step.status === 'running' ? 'Loader2' : 'Circle'}
                  size={13}
                  className={`mt-0.5 shrink-0 ${step.status === 'running' ? 'animate-spin text-accent' : step.status === 'done' ? 'text-success' : step.status === 'failed' ? 'text-danger' : 'text-text-dim'}`}
                />
                <div>
                  <span className="font-medium text-text">{step.label}</span>
                  {step.detail && <span className="text-text-dim"> - {step.detail}</span>}
                </div>
              </div>
            ))}
            {worldRestart.error && <div className="text-xs text-danger whitespace-pre-wrap">{worldRestart.error}</div>}
            {worldRestart.backupPath && (
              <div className="text-xs text-text-dim break-all">Rollback backup: <code>{worldRestart.backupPath}</code></div>
            )}
          </div>
        )}
        {worldRestart?.phase === 'done' && (
          <div className="mt-4 rounded border border-border bg-surface-2/50 p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div>
                <div className="text-sm font-medium text-text">Rehydrated research integrity</div>
                <div className="text-xs text-text-muted">
                  Compares purchased research against runtime recipes that existed before this World Restart.
                </div>
              </div>
              <button
                type="button"
                className="btn-secondary"
                onClick={() => void loadResearchAudit()}
                disabled={researchAuditLoading || researchRecovering !== null}
              >
                <Icon name={researchAuditLoading ? 'Loader2' : 'RefreshCw'} size={13}
                  className={researchAuditLoading ? 'animate-spin' : ''} />
                Audit research
              </button>
            </div>
            {researchAudit && (
              <div className="mt-3 space-y-2 text-xs">
                <div className={researchAudit.mismatches.length > 0 ? 'text-warning' : 'text-text-muted'}>
                  {researchAudit.message}
                </div>
                {researchAudit.pendingCharacters.length > 0 && (
                  <div className="text-text-dim">
                    Not yet rehydrated: {researchAudit.pendingCharacters.join(', ')}
                  </div>
                )}
                {Array.from(new Set(
                  researchAudit.mismatches.map(m => `${m.funcomId}\u0000${m.characterName}`),
                )).map(identityKey => {
                  const [funcomId, identityCharacterName] = identityKey.split('\u0000', 2)
                  const rows = researchAudit.mismatches.filter(
                    m => m.funcomId === funcomId && m.characterName === identityCharacterName,
                  )
                  const characterName = rows[0].characterName
                  return (
                    <div key={identityKey} className="rounded border border-warning/30 bg-warning/5 p-2">
                      <div className="font-medium text-text">{characterName}</div>
                      <div className="mt-1 text-text-muted">
                        Missing runtime recipes: {rows.map(row => row.baseRecipeId).join(', ')}
                      </div>
                      {Array.from(new Set(rows.map(row => row.groupKey).filter(Boolean))).length > 0 && (
                        <div className="mt-1 text-text-dim">
                          Parent bundles reset with recovery:{' '}
                          {Array.from(new Set(rows.map(row => row.groupKey).filter(Boolean))).join(', ')}
                        </div>
                      )}
                      <button
                        type="button"
                        className="btn-secondary mt-2"
                        onClick={() => void recoverResearch(identityKey)}
                        disabled={researchRecovering !== null}
                      >
                        <Icon name={researchRecovering === characterName ? 'Loader2' : 'Wrench'} size={13}
                          className={researchRecovering === characterName ? 'animate-spin' : ''} />
                        {researchRecovering === characterName ? 'Creating backup...' : 'Reset missing research'}
                      </button>
                    </div>
                  )
                })}
              </div>
            )}
          </div>
        )}
      </CollapsibleCard>

      {localViewer && <CollapsibleCard
        id="database.migration"
        icon="ServerCog"
        iconClassName="text-accent shrink-0"
        title="Cross-VM / Cross-Battlegroup Migration"
        titleClassName="text-sm font-semibold text-text"
        className="mb-6 border border-accent/40"
        headerClassName="px-5 pt-5 pb-2"
        bodyClassName="px-5 pb-5"
      >
        <p className="text-xs text-text-dim mb-4">
          Keep the old VM and original backup until every character can log in with their inventory and progression.
        </p>

        <ol className="list-decimal pl-5 space-y-2 text-xs text-text-muted">
          <li>Copy the old <code className="font-mono text-text">.backup</code> file from the old VM to your PC. Keep the old VM and original backup intact.</li>
          <li>Set up and start the new server VM and battlegroup.</li>
          <li>Stop the target battlegroup.</li>
          <li>On this page, open <strong className="text-text">Backups</strong>, click <strong className="text-text">Import backup</strong>, and select the old <code className="font-mono text-text">.backup</code> file to upload it to the new VM.</li>
          <li>Click <strong className="text-text">Restore Backup</strong>, select the uploaded file
            {nextGen ? ' and confirm the restore in DST.' : ' in the console window, and complete the restore.'}
          </li>
          {!nextGen && <li>Run <strong className="text-text">Commands → Reboot All</strong>.</li>}
          <li>If the address changed, update player access in
            {' '}<strong className="text-text">{nextGen ? 'Settings → Player access' : 'Settings → Public IP / DDNS'}</strong>.
          </li>
          <li>{nextGen ? 'Start the battlegroup.' : 'Run Commands → Reboot All again.'}
            {' '}Log in and verify characters, inventories, progression, and bases.
          </li>
        </ol>

        {isLocalViewer() && !!getWebView2() && (
          <p className="mt-3 text-xs text-text-muted">
            To move the saved battlegroup settings with the database, use <strong>Download bundle</strong> on the old VM
            and <strong>Import backup</strong> on the new VM. With the new battlegroup stopped, use
            {' '}<strong>Restore saved names</strong> on the uploaded backup and then <strong>Restore Backup</strong> for the database.
            The settings action restores the server and Hagga sietch display names when the Hagga partition IDs match.
          </p>
        )}

        {!nextGen && <div className="mt-4 rounded border border-warning/30 bg-warning/5 px-3 py-2 text-xs text-text-muted">
          <strong className="text-warning">Do not skip the two full restarts.</strong> The first clears stale pods after the database replacement. The second forces a clean operator reconciliation after the IP change settles. Do not delete the old VM or backup until every character has been verified.
        </div>}
      </CollapsibleCard>}

      {/* Configurable backup schedule (writes the VM's root crontab) */}
      <BackupScheduleCard vmRunning={vmRunning} battlegroupStopped={bgState === 'stopped'} nextGen={nextGen} showToast={showToast} />

      {/* Local backup mirror — copies each new VM backup into a user-chosen folder. */}
      {localViewer && <BackupMirrorCard vmRunning={vmRunning} showToast={showToast} />}

      {/* Fix on-demand maps — captured output */}
      {!nextGen && <CollapsibleCard
        id="database.fixOnDemandMaps"
        icon="Wrench"
        iconClassName="text-warning shrink-0"
        title="Fix on-demand maps"
        titleClassName="text-base font-semibold tracking-tight text-warning"
        className="mb-6"
        headerClassName="px-5 pt-5 pb-2"
        bodyClassName="px-5 pb-5 flex flex-col"
      >
        <p className="text-sm text-text-muted mb-3">
          Clears the drifted partition pin that stops DeepDesert, Arrakeen and Harko Village from launching on demand.
          Runs on the VM, then shows the last 10 lines of the cleanup log below. Idempotent — it skips any map that already
          has a running pod, so it's safe to run again whenever a map refuses to start.
        </p>
        <p className="text-xs text-text-dim mb-4">
          {!vmRunning ? 'VM must be running to run the cleanup.'
            : bgState !== 'running' ? 'Start the battlegroup first; the cleanup targets the live deployment.'
            : 'Battlegroup is running — click to clear the pinned partitions.'}
        </p>
        <div>
          <button
            type="button"
            onClick={() => void runFixMaps()}
            disabled={!fixMapsAvailable || fixingMaps}
            className="btn-primary"
          >
            <Icon name={fixingMaps ? 'Loader2' : 'Wrench'} size={14} className={fixingMaps ? 'animate-spin' : ''} />
            {fixingMaps ? 'Running…' : 'Fix on-demand maps'}
          </button>
        </div>
        {fixMapsOut && (
          <div className="mt-4 space-y-3">
            {fixMapsOut.output && (
              <div>
                <div className="text-xs font-semibold text-text-muted mb-1">Script output</div>
                <pre className="text-xs font-mono bg-surface-2 border border-border rounded p-3 overflow-x-auto whitespace-pre-wrap">{fixMapsOut.output}</pre>
              </div>
            )}
            {fixMapsOut.logTail && (
              <div>
                <div className="text-xs font-semibold text-text-muted mb-1">/var/log/dune-clear-partitions.log (last 10 lines)</div>
                <pre className="text-xs font-mono bg-surface-2 border border-border rounded p-3 overflow-x-auto whitespace-pre-wrap">{fixMapsOut.logTail}</pre>
              </div>
            )}
            {!fixMapsOut.output && !fixMapsOut.logTail && (
              <p className="text-xs text-text-dim">{fixMapsOut.message ?? 'Cleanup ran (no output captured).'}</p>
            )}
          </div>
        )}
      </CollapsibleCard>}

      {localViewer && (
      <>
        {/* SQL editor card */}
        <div className="card overflow-hidden mb-4">
        <div className="px-4 py-3 border-b border-border flex items-center justify-between gap-3">
          <div className="flex items-center gap-2 text-sm">
            <Icon name="Terminal" size={14} className="text-accent-bright" />
            <span className="font-semibold">SQL Editor</span>
            {dbInfo && (
              <span className="text-xs text-text-muted font-mono ml-2 truncate" title={dbInfo.version}>
                {dbInfo.database} · {dbInfo.user}
              </span>
            )}
          </div>
          <div className="flex items-center gap-3">
            <label className="flex items-center gap-2 text-xs cursor-pointer select-none">
              <input
                type="checkbox"
                checked={readOnly}
                onChange={e => { setReadOnly(e.target.checked); if (e.target.checked) setConfirmWrite(false) }}
                className="accent-ibad"
              />
              <span className={readOnly ? 'text-success' : 'text-warning'}>
                {readOnly ? 'Read-only' : 'Writes ALLOWED'}
              </span>
            </label>
            <label className="flex items-center gap-1.5 text-xs text-text-muted">
              max rows
              <input
                type="number"
                value={maxRows}
                min={1}
                max={50000}
                step={100}
                onChange={e => setMaxRows(Math.max(1, parseInt(e.target.value || '1000', 10)))}
                className="w-20 px-2 py-1 rounded bg-surface-2 border border-border text-text text-xs font-mono"
              />
            </label>
            <button
              type="button"
              onClick={() => void executeQuery()}
              disabled={running || !vmRunning}
              className="btn-primary"
              title={nextGen ? 'Run one SQL statement (Ctrl+Enter)' : 'Run (Ctrl+Enter)'}
            >
              <Icon name={running ? 'Loader2' : 'Play'} size={14} className={running ? 'animate-spin' : ''} />
              {running ? 'Running…' : 'Run'}
            </button>
          </div>
        </div>

        <div className="grid grid-cols-1 lg:grid-cols-[1fr_220px]">
          <div className="border-r border-border" style={{ minHeight: 280 }}>
            <Editor
              height="280px"
              defaultLanguage="sql"
              defaultValue={DEFAULT_SQL}
              theme="vs-dark"
              onMount={onEditorMount}
              onChange={(v) => setSql(v ?? '')}
              options={{
                minimap: { enabled: false },
                fontSize: 13,
                fontFamily: 'ui-monospace, Menlo, Consolas, monospace',
                scrollBeyondLastLine: false,
                lineNumbers: 'on',
                wordWrap: 'on',
                tabSize: 2,
                automaticLayout: true,
              }}
            />
          </div>
          <TableList tables={dbInfo?.tables ?? []} loading={dbInfoLoading} err={dbInfoErr} onInsertName={(s, n) => {
            const v = editorRef.current?.getValue?.() ?? sql
            const insertion = s === 'public' ? n : `${s}.${n}`
            setSql(v + (v.endsWith('\n') || v === '' ? '' : '\n') + `SELECT * FROM ${insertion} LIMIT 100;`)
          }} />
        </div>
        </div>

        {/* Results panel */}
        <ResultsPanel result={result} onExportCsv={downloadCsv} />
      </>
      )}
    </>
  )
}

// -----------------------------------------------------------------------------
// Maintenance card
// -----------------------------------------------------------------------------
type MaintCardProps = {
  title: string
  icon: string
  tone: 'success' | 'ibad'
  description: string
  hint: string
  buttonLabel: string
  available: boolean
  busy: boolean
  onClick: () => void
}
function MaintCard(p: MaintCardProps) {
  const accent = p.tone === 'success' ? 'text-success' : 'text-accent-bright'
  return (
    <CollapsibleCard
      id={`database.maint.${p.title}`}
      icon={p.icon}
      iconClassName={`${accent} shrink-0`}
      title={p.title}
      /* Heading is always text-success so both maintenance cards read the
         same and stay legible on the dark card; the destructive signal for
         Restore lives on its icon and its primary button, not the title. */
      titleClassName="text-base font-semibold tracking-tight text-success"
      className=""
      headerClassName="px-5 pt-5 pb-2"
      bodyClassName="px-5 pb-5 flex flex-col"
    >
      <p className="text-sm text-text-muted mb-3 flex-1">{p.description}</p>
      <p className="text-xs text-text-dim mb-4">{p.hint}</p>
      <div>
        <button
          type="button"
          onClick={p.onClick}
          disabled={!p.available || p.busy}
          className={p.tone === 'success' ? 'btn-secondary' : 'btn-primary'}
        >
          <Icon name={p.busy ? 'Loader2' : p.icon} size={14} className={p.busy ? 'animate-spin' : ''} />
          {p.busy ? 'Launching…' : p.buttonLabel}
        </button>
      </div>
    </CollapsibleCard>
  )
}

// -----------------------------------------------------------------------------
// Table list sidebar
// -----------------------------------------------------------------------------
function TableList({
  tables, loading, err, onInsertName,
}: {
  tables: { schema: string; name: string; kind: string }[]
  loading: boolean
  err: string | null
  onInsertName: (schema: string, name: string) => void
}) {
  const [filter, setFilter] = useState('')
  const filtered = useMemo(() => {
    if (!filter) return tables
    const lc = filter.toLowerCase()
    return tables.filter(t => t.name.toLowerCase().includes(lc) || t.schema.toLowerCase().includes(lc))
  }, [tables, filter])

  return (
    <div className="bg-surface flex flex-col" style={{ maxHeight: 280 }}>
      <div className="p-2 border-b border-border">
        <input
          type="text"
          value={filter}
          onChange={e => setFilter(e.target.value)}
          placeholder="Filter tables…"
          className="w-full px-2 py-1 text-xs rounded bg-surface-2 border border-border text-text placeholder:text-text-dim"
        />
      </div>
      <div className="overflow-auto flex-1 text-xs font-mono">
        {loading && <div className="p-3 text-text-muted flex items-center gap-2"><Icon name="Loader2" size={12} className="animate-spin" /> Loading…</div>}
        {err && !loading && <div className="p-3 text-warning">{err}</div>}
        {!loading && !err && filtered.length === 0 && <div className="p-3 text-text-dim italic">No tables.</div>}
        {filtered.map(t => (
          <button
            key={`${t.schema}.${t.name}`}
            type="button"
            onClick={() => onInsertName(t.schema, t.name)}
            className="w-full px-3 py-1 text-left hover:bg-surface-2 flex items-center gap-2 border-b border-border/30 last:border-0"
            title={`${t.schema}.${t.name} (${kindLabel(t.kind)}) — click to insert SELECT`}
          >
            <span className={kindColor(t.kind)}>●</span>
            {t.schema !== 'public' && <span className="text-text-dim">{t.schema}.</span>}
            <span className="text-text truncate">{t.name}</span>
          </button>
        ))}
      </div>
    </div>
  )
}

function kindLabel(k: string): string {
  switch (k) {
    case 'r': return 'table'
    case 'v': return 'view'
    case 'm': return 'mat-view'
    case 'f': return 'foreign'
    case 'p': return 'partitioned'
    default:  return k
  }
}
function kindColor(k: string): string {
  switch (k) {
    case 'r': return 'text-ibad'
    case 'v': return 'text-info'
    case 'm': return 'text-success'
    case 'p': return 'text-warning'
    default:  return 'text-text-dim'
  }
}

// -----------------------------------------------------------------------------
// Results panel
// -----------------------------------------------------------------------------
function ResultsPanel({ result, onExportCsv }: { result: SqlResult | null; onExportCsv: () => void }) {
  if (!result) {
    return (
      <div className="card p-6 text-center text-text-muted text-sm">
        Press <kbd className="px-1.5 py-0.5 text-xs font-mono bg-surface-2 border border-border rounded">Ctrl+Enter</kbd> or click <strong>Run</strong> to execute the SQL above.
      </div>
    )
  }
  if (!result.ok) {
    return (
      <div className="card p-4 border-danger/40">
        <div className="flex items-center gap-2 text-danger text-sm font-semibold mb-2">
          <Icon name="AlertCircle" size={14} /> Query failed
          <span className="text-xs text-text-muted font-normal ml-auto">{result.durationMs} ms</span>
        </div>
        <pre className="text-xs font-mono whitespace-pre-wrap text-danger/90 bg-surface-2 p-3 rounded border border-border">
          {result.error}
        </pre>
      </div>
    )
  }
  const ok = result as SqlOkResult
  const hasRows = ok.rows.length > 0
  return (
    <div className="card overflow-hidden">
      <div className="px-4 py-2 border-b border-border flex items-center justify-between text-xs">
        <div className="flex items-center gap-3 text-text-muted">
          <span className="flex items-center gap-1.5 text-success">
            <Icon name="CircleCheck" size={12} /> OK
          </span>
          {ok.message && <span className="font-mono text-text">{ok.message}</span>}
          {hasRows && <span><strong className="text-text">{ok.rowCount}</strong> rows</span>}
          {ok.truncated && <span className="pill-warning"><Icon name="AlertTriangle" size={10} /> truncated at {ok.maxRows}</span>}
          <span>{ok.durationMs} ms</span>
          {ok.readOnly && <span className="pill-info"><Icon name="Lock" size={10} /> RO</span>}
        </div>
        {hasRows && (
          <button type="button" onClick={onExportCsv} className="btn-secondary text-xs">
            <Icon name="Download" size={12} /> CSV
          </button>
        )}
      </div>
      {hasRows ? (
        <div className="overflow-auto" style={{ maxHeight: 500 }}>
          <table className="w-full text-xs font-mono">
            <thead className="bg-surface-2 sticky top-0">
              <tr>
                {ok.columns.map(c => (
                  <th key={c} className="px-3 py-2 text-left border-b border-border font-semibold text-accent-bright whitespace-nowrap">
                    {c}
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {ok.rows.map((row, i) => (
                <tr key={i} className="hover:bg-surface-2/50 border-b border-border/30">
                  {row.map((v, j) => (
                    <td key={j} className="px-3 py-1.5 text-text align-top whitespace-pre-wrap break-words max-w-md">
                      {v == null ? <span className="text-text-dim italic">NULL</span> : String(v)}
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        <div className="p-4 text-sm text-text-muted">
          {ok.message ? <span className="font-mono">{ok.message}</span> : 'No rows returned.'}
        </div>
      )}
    </div>
  )
}

// -----------------------------------------------------------------------------
// Backup schedule card — read/edit the managed crontab block on the VM.
// -----------------------------------------------------------------------------
function BackupBundleActions({ download, restore, disabled, battlegroupStopped }: {
  download: () => void
  restore?: () => void
  disabled: boolean
  battlegroupStopped: boolean
}) {
  const id = useId()
  const popover = useRef<HTMLDivElement>(null)

  return (
    <>
      <button
        type="button"
        popoverTarget={id}
        aria-label="More actions"
        title="More actions"
        className="text-text-muted hover:text-text shrink-0"
      >
        <Icon name="Ellipsis" size={14} />
      </button>
      <div
        ref={popover}
        id={id}
        popover="auto"
        role="group"
        aria-label="Backup actions"
        className="inset-auto m-0 w-max rounded border border-border bg-surface p-1 text-left font-sans text-xs text-text shadow-lg [position-area:bottom_span-left] [position-try-fallbacks:flip-block]"
      >
        <button
          type="button"
          disabled={disabled}
          onClick={() => { popover.current?.hidePopover(); download() }}
          className="block w-full rounded px-3 py-2 text-left hover:bg-surface-2 disabled:opacity-40"
        >
          Download bundle
        </button>
        {restore && <button
          type="button"
          disabled={disabled || !battlegroupStopped}
          title={battlegroupStopped ? undefined : 'Stop the battlegroup before restoring names'}
          onClick={() => { popover.current?.hidePopover(); restore() }}
          className="block w-full rounded px-3 py-2 text-left hover:bg-surface-2 disabled:opacity-40"
        >
          Restore saved names
        </button>}
      </div>
    </>
  )
}

type BackupScheduleCardProps = {
  nextGen: boolean
  vmRunning: boolean
  battlegroupStopped: boolean
  showToast: (kind: 'ok' | 'err', msg: string) => void
}

function BackupScheduleCard({ vmRunning, battlegroupStopped, nextGen, showToast }: BackupScheduleCardProps) {
  const canTransferBackups = isLocalViewer()
  const canUseBackupBundles = canTransferBackups && !!getWebView2()
  const [schedule, setSchedule] = useState<BackupSchedule | null>(null)
  const [history, setHistory]   = useState<BackupHistory  | null>(null)
  const [dumpPods, setDumpPods] = useState<BackupDumpPodList | null>(null)
  const [loading, setLoading]   = useState(false)
  const [saving, setSaving]     = useState(false)
  const [pruning, setPruning]   = useState(false)
  const [err, setErr]           = useState<string | null>(null)
  const [showLog, setShowLog]   = useState(false)
  const [transferring, setTransferring] = useState<string | null>(null)  // vmPath or 'upload'

  // Backup manager: search / sort / multi-select / delete.
  const [search, setSearch]     = useState('')
  const [sortBy, setSortBy]     = useState<'date-desc' | 'date-asc' | 'size-desc' | 'size-asc' | 'name'>('date-desc')
  const [selected, setSelected] = useState<Set<string>>(new Set())
  const [deleting, setDeleting] = useState(false)
  // Paths currently being deleted — drives the per-row spinner so a single-file
  // delete shows visible progress on its own row (not just the header button).
  const [deletingPaths, setDeletingPaths] = useState<Set<string>>(new Set())

  // Draft state — initialised from `schedule` when it loads, then locally
  // editable so the user can preview their choice before clicking Save.
  const [draftPreset, setDraftPreset]       = useState<string>('Off')
  const [draftKeepLast, setDraftKeepLast]   = useState<number>(8)
  const [draftKeepDumpPods, setDraftKeepDumpPods] = useState<number>(5)
  const [draftKeepDumpDays, setDraftKeepDumpDays] = useState<number>(0)

  const loadAll = useCallback(async () => {
    if (!vmRunning) {
      setSchedule(null); setHistory(null); setDumpPods(null); setErr('VM is not running.')
      return
    }
    setLoading(true); setErr(null)
    try {
      const [sched, hist, pods] = await Promise.all([
        getBackupSchedule(),
        getBackupHistory({ recent: 200, logLines: 50 }),
        nextGen ? Promise.resolve(null) : getBackupDumpPods().catch(() => null),
      ])
      setSchedule(sched)
      setHistory(hist)
      setDumpPods(pods)
      setDraftPreset(sched.preset === 'Custom' ? 'Off' : sched.preset)
      setDraftKeepLast(sched.keepLast > 0 ? sched.keepLast : (sched.preset === 'Off' ? 8 : 0))
      setDraftKeepDumpPods(sched.keepLastPods ?? 10)
      setDraftKeepDumpDays(sched.keepDaysPods ?? 0)
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e))
      setSchedule(null); setHistory(null); setDumpPods(null)
    } finally {
      setLoading(false)
    }
  }, [nextGen, vmRunning])

  useEffect(() => { void loadAll() }, [loadAll])

  const dirty = useMemo(() => {
    if (!schedule) return false
    // If the schedule was inferred from an unmanaged line (i.e. no managed
    // block exists yet), the user MUST be able to save even though the draft
    // matches the inferred preset — saving is how the line gets migrated.
    if (schedule.inferredFromUnmanaged) return true
    // Likewise, if there are still unmanaged lines outside our block, allow
    // saving so the user can clean them up by re-installing.
    if (schedule.hasUnmanagedBackupLines) return true
    return (
      draftPreset !== schedule.preset ||
      draftKeepLast !== schedule.keepLast ||
      draftKeepDumpPods !== (schedule.keepLastPods ?? 10) ||
      draftKeepDumpDays !== (schedule.keepDaysPods ?? 0)
    )
  }, [schedule, draftPreset, draftKeepLast, draftKeepDumpPods, draftKeepDumpDays])

  async function save() {
    if (!schedule) return
    setSaving(true)
    try {
      const updated = await putBackupSchedule({
        preset: draftPreset,
        keepLast: draftKeepLast,
        keepLastPods: draftKeepDumpPods,
        keepDaysPods: draftKeepDumpDays,
      })
      if (nextGen && (updated.preset !== draftPreset || inactiveBackupTimer(updated))) {
        throw new Error('The requested schedule could not be verified. Create a manual backup now.')
      }
      setErr(null)
      setSchedule(updated)
      setDraftPreset(updated.preset === 'Custom' ? 'Off' : updated.preset)
      setDraftKeepLast(updated.keepLast > 0 ? updated.keepLast : (updated.preset === 'Off' ? 8 : 0))
      setDraftKeepDumpPods(updated.keepLastPods ?? 10)
      setDraftKeepDumpDays(updated.keepDaysPods ?? 0)
      showRoutineSuccess(showToast, draftPreset === 'Off' ? 'Schedule disabled.' : 'Schedule saved.')
      // Refresh history + pod list in the background so the user sees the new
      // schedule reflected immediately when the next cron run lands.
      void getBackupHistory({ recent: 200, logLines: 50 }).then(setHistory).catch(() => {})
      void getBackupDumpPods().then(setDumpPods).catch(() => {})
    } catch (e) {
      if (nextGen) {
        setSchedule(null)
        setErr('Backup schedule unverified. Refresh to check the timer and create a manual backup now.')
      }
      showToast('err', `Save failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setSaving(false)
    }
  }

  async function handleDownload(vmPath: string) {
    const baseName = vmPath.split('/').pop() ?? 'backup.backup'
    // DST's scheduled backups now use Funcom's native `sh-<bg>-<ts>.backup`
    // name, so they already carry an extension. LEGACY scheduled files from
    // older builds land without one (`dst-scheduled-<ts>`); append `.backup`
    // for those so the downloaded copy is named like every other backup.
    const fileName = baseName.includes('.') ? baseName : `${baseName}.backup`
    const localPath = await pickFileFromShell('pick-save-file', { id: 'backup-download', defaultName: fileName })
    if (!localPath) return  // cancelled
    setTransferring(vmPath)
    try {
      const r = await downloadBackup({ vmPath, localPath })
      showToast('ok', r.message ?? 'Download complete.')
    } catch (e) {
      showToast('err', `Download failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setTransferring(null)
    }
  }

  async function handleUpload() {
    const localPath = await pickFileFromShell('pick-open-file', {
      id: 'backup-upload',
      filter: nextGen
        ? 'World backups (*.backup;*.dump;*.zip)|*.backup;*.dump;*.zip'
        : 'Funcom backups and DST bundles (*.backup;*.zip)|*.backup;*.zip',
    })
    if (!localPath) return  // cancelled
    setTransferring('upload')
    try {
      const r = /\.zip$/i.test(localPath)
        ? await uploadBackupBundle({ localPath })
        : await uploadBackup({ localPath })
      showToast('ok', r.message ?? 'Upload complete.')
      // Refresh history so the new file appears
      void getBackupHistory({ recent: 200, logLines: 50 }).then(setHistory).catch(() => {})
    } catch (e) {
      showToast('err', `Upload failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setTransferring(null)
    }
  }

  async function handleBackupBundle(vmPath: string) {
    const name = vmPath.split('/').pop()?.replace(/\.backup$/, '')
    const localPath = await pickFileFromShell('pick-save-file', {
      id: 'backup-bundle-download',
      defaultName: name ? name + '-with-settings.zip' : undefined,
      filter: 'DST backup bundle (*.zip)|*.zip',
    })
    if (!localPath) return
    setTransferring(vmPath)
    try {
      const result = await downloadBackupBundle({ vmPath, localPath })
      showToast('ok', result.message ?? 'Backup bundle downloaded.')
    } catch (error) {
      showToast('err', error instanceof Error ? error.message : String(error))
    } finally {
      setTransferring(null)
    }
  }

  async function handleRestoreBackupNames(vmPath: string) {
    if (!window.confirm([
      'Restore the saved server and Hagga sietch names from this backup?',
      backupRelName(vmPath),
      'This replaces the current names. Restore the database separately with Restore Backup.',
      ...(nextGen && !battlegroupStopped ? ['DST will restart the battlegroup. Connected players will disconnect.'] : []),
    ].join('\n\n'))) return
    setTransferring(vmPath)
    try {
      const result = await restoreBackupNames(vmPath)
      showToast('ok', result.message ?? 'Saved names restored.')
    } catch (error) {
      showToast('err', error instanceof Error ? error.message : String(error))
    } finally {
      setTransferring(null)
    }
  }

  // Filename relative to the dump dir, for display + search.
  function backupRelName(path: string): string {
    return path.replace(/^\/funcom\/artifacts\/database-dumps\//, '')
  }

  // Filtered + sorted view of the full backup list.
  const visibleBackups = useMemo(() => {
    const all = history?.recent ?? []
    const q = search.trim().toLowerCase()
    const filtered = q
      ? all.filter(f => backupRelName(f.path).toLowerCase().includes(q))
      : all.slice()
    filtered.sort((a, b) => {
      switch (sortBy) {
        case 'date-asc':  return a.mtimeEpoch - b.mtimeEpoch
        case 'size-desc': return b.sizeBytes - a.sizeBytes
        case 'size-asc':  return a.sizeBytes - b.sizeBytes
        case 'name':      return backupRelName(a.path).localeCompare(backupRelName(b.path))
        case 'date-desc':
        default:          return b.mtimeEpoch - a.mtimeEpoch
      }
    })
    return filtered
  }, [history, search, sortBy])

  // Drop selections that no longer exist after a refresh/delete.
  useEffect(() => {
    const present = new Set((history?.recent ?? []).map(f => f.path))
    setSelected(prev => {
      const next = new Set([...prev].filter(p => present.has(p)))
      return next.size === prev.size ? prev : next
    })
  }, [history])

  function toggleSelect(path: string) {
    setSelected(prev => {
      const next = new Set(prev)
      if (next.has(path)) next.delete(path); else next.add(path)
      return next
    })
  }

  function toggleSelectAllVisible() {
    setSelected(prev => {
      const allVisibleSelected = visibleBackups.length > 0 && visibleBackups.every(f => prev.has(f.path))
      if (allVisibleSelected) {
        const next = new Set(prev)
        for (const f of visibleBackups) next.delete(f.path)
        return next
      }
      const next = new Set(prev)
      for (const f of visibleBackups) next.add(f.path)
      return next
    })
  }

  async function runDelete(paths: string[]) {
    if (paths.length === 0) return
    setDeleting(true)
    setDeletingPaths(new Set(paths))
    try {
      const r = await deleteBackups({ paths })
      const del = r.deleted?.length ?? 0
      const fail = r.failed?.length ?? 0
      if (fail > 0) {
        const detail = (r.failed ?? []).map(f => `${backupRelName(f.path)} (${f.reason})`).join('; ')
        showToast('err', del > 0 ? `Deleted ${del}; ${fail} failed: ${detail}` : `Delete failed: ${detail}`)
      } else {
        showToast('ok', r.message ?? `Deleted ${del} backup${del === 1 ? '' : 's'}.`)
      }
      setSelected(new Set())
    } catch (e) {
      showToast('err', `Delete failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setDeleting(false)
      setDeletingPaths(new Set())
    }
    // Reload OUTSIDE the try/finally — awaiting a state-reload inside the handler
    // chain doesn't flush the render in the DST WebView2 host; a top-level
    // fire-and-forget does (mirrors handlePruneDumpPods + the Refresh button).
    void loadAll()
  }

  function handleDeleteOne(path: string) {
    const ok = window.confirm(
      `Permanently delete this backup from the server?\n\n${backupRelName(path)}\n\n` +
      'This removes the .backup file (and its .yaml sidecar) from the VM. It cannot be undone.'
    )
    if (!ok) return
    void runDelete([path])
  }

  function handleDeleteSelected() {
    const paths = [...selected]
    if (paths.length === 0) return
    const ok = window.confirm(
      `Permanently delete ${paths.length} selected backup${paths.length === 1 ? '' : 's'} from the server?\n\n` +
      'This removes the .backup files (and their .yaml sidecars) from the VM. It cannot be undone.'
    )
    if (!ok) return
    void runDelete(paths)
  }

  async function handlePruneDumpPods() {
    setPruning(true)
    try {
      const r = await pruneBackupDumpPods({ keepLast: draftKeepDumpPods, keepDays: draftKeepDumpDays })
      const delCount = r.deleted?.length ?? 0
      const survCount = r.survivors?.length ?? 0
      if (survCount > 0) {
        const detail = (r.survivors ?? []).map(p => {
          if (p.ownerKind && p.ownerName && p.ownerIsController) {
            return `${p.name} (owned by ${p.ownerKind}/${p.ownerName})`
          }
          return p.name
        }).join('; ')
        showToast('err',
          delCount > 0
            ? `Deleted ${delCount}; ${survCount} survived both passes: ${detail}`
            : `0 deleted; ${survCount} survived both passes: ${detail}`)
      } else {
        showToast('ok', r.message ?? (delCount > 0 ? `Deleted ${delCount} backup/restore pod(s).` : 'Nothing to prune.'))
      }
    } catch (e) {
      showToast('err', `Prune failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setPruning(false)
    }
    // Fire loadAll AFTER the try/finally has fully unwound — matches the
    // Refresh button's exact pattern (`onClick={() => void loadAll()}`,
    // no await, no chain, top-level microtask). Awaiting it inside the
    // handler chain evidently prevented the state updates from reaching
    // the DOM in the DST WebView2 host.
    void loadAll()
  }

  // Dump-pod retention inputs differ from what's saved on the VM. Mirrors
  // the schedule-wide `dirty` memo but scoped to just this row so we can
  // show a focused "Save" affordance right next to the inputs the user is
  // actually editing.
  const dumpPodsDirty = useMemo(() => {
    if (!schedule) return false
    return (
      draftKeepDumpPods !== (schedule.keepLastPods ?? 10) ||
      draftKeepDumpDays !== (schedule.keepDaysPods ?? 0)
    )
  }, [schedule, draftKeepDumpPods, draftKeepDumpDays])

  // Pods eligible for prune: name-rank > keepLast (when keepLast>0) OR age > keepDays (when keepDays>0).
  // Pod age is read from the YYYYMMDD-HHMMSS embedded in the pod name (more
  // reliable than k8s status.startTime, which can clear on terminal pods).
  const dumpPodPruneCandidateCount = useMemo(() => {
    if (!dumpPods || !dumpPods.pods?.length) return 0
    if (draftKeepDumpPods === 0 && draftKeepDumpDays === 0) return 0
    const ageCutoffMs = draftKeepDumpDays > 0 ? Date.now() - draftKeepDumpDays * 86400 * 1000 : null
    let count = 0
    dumpPods.pods.forEach((p, idx) => {
      const exceededCount = draftKeepDumpPods > 0 && idx >= draftKeepDumpPods
      let exceededAge = false
      if (ageCutoffMs !== null) {
        const m = p.name.match(/-(?:dump|import)-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})-pod$/)
        if (m) {
          const ts = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6])
          if (ts < ageCutoffMs) exceededAge = true
        }
      }
      if (exceededCount || exceededAge) count++
    })
    return count
  }, [dumpPods, draftKeepDumpPods, draftKeepDumpDays])

  const presetChoices = schedule?.presets ?? [
    { id: 'Off',            label: 'Disabled' },
    { id: 'Hourly',         label: 'Every hour' },
    { id: 'Every6Hours',    label: 'Every 6 hours' },
    { id: 'DailyUtc04',     label: 'Daily at 04:00' },
    { id: 'TwiceDailyUtc',  label: 'Twice daily (04:00 and 16:00)' },
    { id: 'WeeklyMonUtc04', label: 'Weekly, Monday 04:00' },
  ]

  const inactive = nextGen && schedule && inactiveBackupTimer(schedule)
  const tzLabel = schedule?.vmTimezone || 'UTC'
  const lastBackup = history?.recent?.[0]

  return (
    <CollapsibleCard
      id="database.backupSchedule"
      icon="Clock"
      iconClassName="text-info shrink-0"
      title="Backup Schedule"
      titleClassName="text-base font-semibold tracking-tight text-info"
      className="mb-6"
      headerClassName="px-5 pt-5 pb-2"
      bodyClassName="px-5 pb-5 flex flex-col"
      headerRight={
        nextGen ? (inactive || err) && <strong className="text-danger">Check scheduled backups</strong> :
        <span className="text-xs text-text-muted hidden md:block">
          Runs on the VM via root crontab. Edits write to <span className="font-mono">/etc/crontabs/root</span>.
        </span>
      }
    >
      {nextGen ? <p className="text-sm text-text-muted mb-3">
        Schedule verified database backups in UTC. Retention applies to scheduled backups for this world.
      </p> : <p className="text-sm text-text-muted mb-3">
        Run <span className="font-mono">battlegroup backup</span> on a recurring schedule. Times are in the VM's
        timezone (<span className="font-mono">{tzLabel}</span>). Backups land in{' '}
        <span className="font-mono">{history?.dumpDirPath ?? '/funcom/artifacts/database-dumps'}</span> alongside
        Funcom's own ~3-hourly auto-backups.
      </p>}

      {!vmRunning && (
        <p className="text-xs text-warning mb-3 flex items-center gap-1.5">
          <Icon name="AlertTriangle" size={12} /> VM must be running to read or edit the schedule.
        </p>
      )}

      {err && (
        <p className="text-xs text-danger mb-3 flex items-center gap-1.5">
          <Icon name="AlertCircle" size={12} /> {err}
        </p>
      )}

      {schedule && (nextGen ? inactive : !schedule.crondRunning) && (
        <p className="text-xs text-warning mb-3 flex items-start gap-1.5">
          <Icon name="AlertTriangle" size={12} className="mt-0.5 shrink-0" />
          <span>
            {nextGen ? <strong role="alert" className="text-danger">
              Scheduled backups are inactive. The saved {schedule.preset} schedule is not running.
              Create a manual backup now, then save the schedule and check for a new scheduled backup.
            </strong> : <>
              crond does not appear to be running on the VM — schedule entries will not fire.
              Start it with <span className="font-mono">sudo rc-service crond start</span> (and{' '}
              <span className="font-mono">sudo rc-update add crond default</span> to enable at boot).
            </>}
          </span>
        </p>
      )}

      {schedule?.inferredFromUnmanaged && (
        <p className="text-xs text-info mb-3 flex items-start gap-1.5">
          <Icon name="Info" size={12} className="mt-0.5 shrink-0" />
          <span>
            Found a hand-installed <span className="font-mono">battlegroup backup</span> cron on the VM that
            matches the <strong>{schedule.preset}</strong> preset. Click <strong>Save schedule</strong> to take
            it over into a managed block (the old line will be replaced cleanly — no duplicate runs).
          </span>
        </p>
      )}

      {schedule?.hasUnmanagedBackupLines && !schedule.inferredFromUnmanaged && (
        <p className="text-xs text-warning mb-3 flex items-start gap-1.5">
          <Icon name="AlertTriangle" size={12} className="mt-0.5 shrink-0" />
          <span>
            The crontab also contains one or more <span className="font-mono">battlegroup backup</span> lines
            outside the managed block. Saving here will <strong>remove</strong> them and replace with the preset
            above (so you never end up with two schedules running at once).
          </span>
        </p>
      )}

      {schedule?.managedBlockLooksTampered && (
        <p className="text-xs text-warning mb-3 flex items-start gap-1.5">
          <Icon name="AlertTriangle" size={12} className="mt-0.5 shrink-0" />
          <span>
            The managed block was edited outside this app. Clicking Save will overwrite those edits with the preset above.
          </span>
        </p>
      )}

      <div className="grid grid-cols-1 md:grid-cols-[1fr_180px_auto] gap-3 items-end mb-4">
        <label className="flex flex-col gap-1 text-xs">
          <span className="text-text-muted font-medium">Schedule</span>
          <select
            value={draftPreset}
            onChange={e => setDraftPreset(e.target.value)}
            disabled={!vmRunning || loading || saving}
            className="px-2 py-1.5 rounded bg-surface-2 border border-border text-text text-sm"
          >
            {presetChoices.map(p => (
              <option key={p.id} value={p.id}>{p.label}</option>
            ))}
          </select>
        </label>
        <label className="flex flex-col gap-1 text-xs">
          <span className="text-text-muted font-medium">
            Keep last (count){draftKeepLast === 0 ? ' — keep forever' : ''}
          </span>
          <input
            type="number"
            min={0}
            max={1000}
            step={1}
            value={draftKeepLast}
            onChange={e => {
              const n = parseInt(e.target.value || '0', 10)
              setDraftKeepLast(Number.isFinite(n) ? Math.max(0, Math.min(1000, n)) : 0)
            }}
            disabled={!vmRunning || loading || saving || draftPreset === 'Off'}
            className="px-2 py-1.5 rounded bg-surface-2 border border-border text-text text-sm font-mono w-full"
          />
        </label>
        <div className="flex gap-2">
          <button
            type="button"
            onClick={() => void loadAll()}
            disabled={!vmRunning || loading || saving}
            className="btn-secondary"
          >
            <Icon name={loading ? 'Loader2' : 'RefreshCw'} size={14} className={loading ? 'animate-spin' : ''} />
            Refresh
          </button>
          <button
            type="button"
            onClick={() => void save()}
            disabled={!vmRunning || loading || saving || !schedule}
            className="btn-primary"
            title={dirty ? 'Install the new schedule on the VM' : 'Re-write the schedule on the VM (no unsaved changes)'}
          >
            <Icon name={saving ? 'Loader2' : 'Save'} size={14} className={saving ? 'animate-spin' : ''} />
            {saving ? 'Saving…' : 'Save schedule'}
          </button>
        </div>
      </div>

      {schedule && (
        <p className="text-xs text-text-dim mb-3">
          Currently installed:{' '}
          {inactive ? <strong className="text-danger">Inactive</strong> : schedule.enabled
            ? <>
                <strong className="text-text">{schedule.preset}</strong>
                {schedule.keepLast > 0
                  ? <> · keep last <strong className="text-text">{schedule.keepLast}</strong> backups</>
                  : <> · keep forever</>}
              </>
            : <strong className="text-text">Off</strong>}
          {' · '}VM time <span className="font-mono">{schedule.vmNowUtc} ({tzLabel})</span>
        </p>
      )}

      <div className="border-t border-border pt-3 mt-1">
        <div className="flex items-center justify-between gap-3 mb-2">
          <div className="text-xs font-semibold text-text-muted">
            All backups
            {history ? (
              <span className="text-text-dim font-normal ml-1">
                (showing {visibleBackups.length} of {history.total ?? history.recent.length})
              </span>
            ) : null}
          </div>
          <div className="flex items-center gap-3">
            {canTransferBackups && <button
              type="button"
              onClick={() => void handleUpload()}
              disabled={!vmRunning || !!transferring}
              className="btn-secondary text-xs py-1 px-2"
              title={nextGen ? 'Import a Windows .backup, Docker .dump, or NextGen .zip bundle' : 'Import a Funcom .backup or a DST .zip bundle'}
            >
              <Icon name={transferring === 'upload' ? 'Loader2' : 'Upload'} size={12} className={transferring === 'upload' ? 'animate-spin' : ''} />
              {transferring === 'upload' ? 'Uploading…' : 'Import backup'}
            </button>}
            <span className="text-xs text-text-dim">
              {history?.dumpDirSize ? <>Dump dir: <span className="font-mono">{history.dumpDirSize}</span></> : null}
            </span>
          </div>
        </div>

        {history && history.recent.length > 0 && (
          <div className="flex items-center gap-2 mb-2">
            <div className="relative flex-1 min-w-0">
              <Icon name="Search" size={12} className="absolute left-2 top-1/2 -translate-y-1/2 text-text-dim pointer-events-none" />
              <input
                type="text"
                value={search}
                onChange={e => setSearch(e.target.value)}
                placeholder="Search by filename…"
                className="w-full pl-7 pr-2 py-1 text-xs rounded bg-surface-2 border border-border text-text placeholder:text-text-dim"
              />
            </div>
            <select
              value={sortBy}
              onChange={e => setSortBy(e.target.value as typeof sortBy)}
              className="px-2 py-1 text-xs rounded bg-surface-2 border border-border text-text shrink-0"
              title="Sort backups"
            >
              <option value="date-desc">Newest first</option>
              <option value="date-asc">Oldest first</option>
              <option value="size-desc">Largest first</option>
              <option value="size-asc">Smallest first</option>
              <option value="name">Name (A→Z)</option>
            </select>
            <button
              type="button"
              onClick={handleDeleteSelected}
              disabled={selected.size === 0 || deleting || !!transferring}
              className="btn-danger text-xs py-1 px-2 shrink-0"
              title="Delete selected backups"
            >
              <Icon name={deleting ? 'Loader2' : 'Trash2'} size={12} className={deleting ? 'animate-spin' : ''} />
              {deleting ? 'Deleting…' : `Delete${selected.size > 0 ? ` (${selected.size})` : ''}`}
            </button>
          </div>
        )}

        {!history || history.recent.length === 0 ? (
          <p className="text-xs text-text-dim italic">
            {vmRunning ? 'No backup files found yet.' : 'VM not running.'}
          </p>
        ) : visibleBackups.length === 0 ? (
          <p className="text-xs text-text-dim italic">No backups match “{search}”.</p>
        ) : (
          <BackupTable selectAll={<input
            type="checkbox"
            checked={visibleBackups.length > 0 && visibleBackups.every(f => selected.has(f.path))}
            onChange={toggleSelectAllVisible}
            title="Select all shown"
          />}>
                {visibleBackups.map(f => (
                  <tr key={f.path} className="border-t border-border hover:bg-surface-2/50">
                    <td className="py-1 px-2">
                      <input
                        type="checkbox"
                        checked={selected.has(f.path)}
                        onChange={() => toggleSelect(f.path)}
                      />
                    </td>
                    <BackupDateCell value={f.mtimeIso} />
                    <td className="py-1 px-2 text-text-muted text-right whitespace-nowrap">{(f.sizeBytes / (1024 * 1024)).toFixed(1)} MB</td>
                    <td className="py-1 px-2 text-text-dim truncate" title={f.path}>{backupRelName(f.path)}</td>
                    <td className="py-1 px-2">
                      <div className="flex items-center gap-2 justify-end">
                        {canTransferBackups && <button
                          type="button"
                          onClick={() => void handleDownload(f.path)}
                          disabled={!!transferring || deleting}
                          className="text-info hover:text-info-bright disabled:opacity-40 shrink-0"
                          title="Download to your PC"
                        >
                          <Icon name={transferring === f.path ? 'Loader2' : 'Download'} size={12} className={transferring === f.path ? 'animate-spin' : ''} />
                        </button>}
                        {canUseBackupBundles && (!nextGen || f.hasSettings) && (
                          <BackupBundleActions
                            download={() => void handleBackupBundle(f.path)}
                            restore={!nextGen || f.hasNames ? () => void handleRestoreBackupNames(f.path) : undefined}
                            disabled={!vmRunning || !!transferring || deleting}
                            battlegroupStopped={nextGen || battlegroupStopped}
                          />
                        )}
                        <button
                          type="button"
                          onClick={() => handleDeleteOne(f.path)}
                          disabled={!!transferring || deleting}
                          className="text-danger hover:text-danger-bright disabled:opacity-40 shrink-0"
                          title={deletingPaths.has(f.path) ? 'Deleting…' : 'Delete from server'}
                        >
                          <Icon name={deletingPaths.has(f.path) ? 'Loader2' : 'Trash2'} size={12} className={deletingPaths.has(f.path) ? 'animate-spin' : ''} />
                        </button>
                      </div>
                    </td>
                  </tr>
                ))}
          </BackupTable>
        )}
        {lastBackup && (
          <p className="text-xs text-text-dim mt-2">
            Last backup at <span className="font-mono"><BackupTimestamp value={lastBackup.mtimeIso} /></span> ({relativeFromNow(lastBackup.mtimeEpoch)}).
          </p>
        )}
      </div>

      {/* Completed backup & restore pods — Funcom's database-backup and
          restore jobs each leave a `*-dump-…-pod` / `*-import-…-pod` behind on
          every run. They terminate Succeeded (or Failed after an OOM/eviction)
          and are never garbage-collected, so they pile up on the Pods page and
          in the VM's shell-pod picker. Retention is persisted as part of the
          schedule (Save schedule above writes both); the cron tick honors
          keepLast, the manual button honors both. The .backup files on the PVC
          are handled by Keep last (count) above (separate retention). */}
      {!nextGen && <div className="border-t border-border pt-3 mt-3">
        <div className="flex items-center justify-between gap-3 mb-2">
          <div className="text-xs font-semibold text-text-muted">Completed backup &amp; restore pods</div>
          <div className="text-xs text-text-dim">
            {dumpPods
              ? <>Found <strong className="text-text">{dumpPods.count}</strong> terminal backup/restore pod{dumpPods.count === 1 ? '' : 's'} on the cluster.</>
              : <span className="italic">{vmRunning ? 'Loading…' : 'VM not running.'}</span>}
          </div>
        </div>
        <p className="text-xs text-text-dim mb-2">Remove finished backup and restore jobs. Running jobs and database backup files are kept.</p>
        <div className="flex flex-wrap items-end gap-3">
          <label className="flex flex-col gap-1 text-xs">
            <span className="text-text-muted font-medium">
              Keep last (count){draftKeepDumpPods === 0 ? ' — no cap' : ''}
            </span>
            <input
              type="number"
              min={0}
              max={100}
              step={1}
              value={draftKeepDumpPods}
              onChange={e => {
                const n = parseInt(e.target.value || '0', 10)
                setDraftKeepDumpPods(Number.isFinite(n) ? Math.max(0, Math.min(100, n)) : 0)
              }}
              disabled={!vmRunning || pruning || saving}
              className="px-2 py-1.5 rounded bg-surface-2 border border-border text-text text-sm font-mono w-24"
            />
          </label>
          <label className="flex flex-col gap-1 text-xs">
            <span className="text-text-muted font-medium">
              Keep last (days){draftKeepDumpDays === 0 ? ' — no age cap' : ''}
            </span>
            <input
              type="number"
              min={0}
              max={365}
              step={1}
              value={draftKeepDumpDays}
              onChange={e => {
                const n = parseInt(e.target.value || '0', 10)
                setDraftKeepDumpDays(Number.isFinite(n) ? Math.max(0, Math.min(365, n)) : 0)
              }}
              disabled={!vmRunning || pruning || saving}
              className="px-2 py-1.5 rounded bg-surface-2 border border-border text-text text-sm font-mono w-24"
            />
          </label>
          <button
            type="button"
            onClick={() => void save()}
            disabled={!vmRunning || saving || pruning}
            className="btn-primary"
            title={dumpPodsDirty
              ? 'Persist these retention values into the schedule so they survive reload and drive the auto-prune.'
              : 'Re-write the schedule on the VM (no unsaved changes).'}
          >
            <Icon name={saving ? 'Loader2' : 'Save'} size={14} className={saving ? 'animate-spin' : ''} />
            {saving ? 'Saving…' : 'Save retention'}
          </button>
          <button
            type="button"
            onClick={() => void handlePruneDumpPods()}
            disabled={!vmRunning || pruning || saving || dumpPodPruneCandidateCount === 0}
            className="btn-secondary"
            title={dumpPodPruneCandidateCount > 0
              ? `Delete ${dumpPodPruneCandidateCount} pod(s) now; keep ${(dumpPods?.count ?? 0) - dumpPodPruneCandidateCount}.`
              : 'Nothing to prune at these thresholds.'}
          >
            <Icon name={pruning ? 'Loader2' : 'Trash2'} size={14} className={pruning ? 'animate-spin' : ''} />
            {pruning ? 'Pruning…' : `Prune now${dumpPodPruneCandidateCount > 0 ? ` (${dumpPodPruneCandidateCount})` : ''}`}
          </button>
        </div>
        <p className="text-xs text-text-dim mt-2 italic">
          A pod is kept only if it's both within the count cap and younger than the age cap. Set either to <span className="font-mono">0</span> to disable that axis. <strong>Save retention</strong> persists the values; <strong>Prune now</strong> applies them this instant.
          {dumpPodsDirty && <span className="text-warning ml-1">• Unsaved changes.</span>}
        </p>

        {/* Enumerated pod list — shows what the server actually saw, with the
            timestamp parsed from each pod's name and an age in days. This is
            the diagnostic surface for "why didn't this pod get pruned?":
            either it's within keepLast (still in the kept set), or its name
            didn't match the regex (won't appear at all). */}
        {dumpPods && dumpPods.count > 0 && (
          <details className="mt-3">
            <summary className="text-xs text-info hover:underline cursor-pointer">
              Show enumerated pods ({dumpPods.count})
            </summary>
            <div className="mt-2 max-h-64 overflow-y-auto border border-border rounded bg-surface-2/50">
              <table className="w-full text-xs font-mono">
                <thead className="text-text-muted sticky top-0 bg-surface-2">
                  <tr>
                    <th className="text-left px-2 py-1 font-medium">#</th>
                    <th className="text-left px-2 py-1 font-medium">Namespace</th>
                    <th className="text-left px-2 py-1 font-medium">Name</th>
                    <th className="text-left px-2 py-1 font-medium">Age</th>
                    <th className="text-left px-2 py-1 font-medium">Owner</th>
                    <th className="text-left px-2 py-1 font-medium">Disposition</th>
                  </tr>
                </thead>
                <tbody>
                  {dumpPods.pods.map((p, idx) => {
                    const exceededCount = draftKeepDumpPods > 0 && idx >= draftKeepDumpPods
                    const ageDays = p.ageMinutes != null ? Math.floor(p.ageMinutes / (60 * 24)) : null
                    const exceededAge = draftKeepDumpDays > 0 && ageDays != null && ageDays > draftKeepDumpDays
                    const wouldDelete = exceededCount || exceededAge
                    const ownerText = (p.ownerKind && p.ownerName)
                      ? `${p.ownerKind}/${p.ownerName}${p.ownerIsController ? ' *' : ''}`
                      : '—'
                    return (
                      <tr key={`${p.namespace}/${p.name}`} className={wouldDelete ? 'text-danger' : 'text-text'}>
                        <td className="px-2 py-1">{idx + 1}</td>
                        <td className="px-2 py-1 truncate max-w-[10rem]" title={p.namespace}>{p.namespace}</td>
                        <td className="px-2 py-1 truncate" title={p.name}>{p.name}</td>
                        <td className="px-2 py-1 whitespace-nowrap">
                          {ageDays != null ? `${ageDays}d` : '—'}
                        </td>
                        <td className="px-2 py-1 truncate max-w-[12rem]" title={p.ownerIsController ? `Controller: ${ownerText}` : ownerText}>
                          {ownerText}
                        </td>
                        <td className="px-2 py-1 whitespace-nowrap">
                          {wouldDelete
                            ? <span className="text-danger">prune {exceededCount ? '(count)' : ''}{exceededCount && exceededAge ? ' + ' : ''}{exceededAge ? '(age)' : ''}</span>
                            : <span className="text-text-muted">keep</span>}
                        </td>
                      </tr>
                    )
                  })}
                </tbody>
              </table>
            </div>
          </details>
        )}
      </div>}

      {history?.logTail && (
        <div className="mt-3">
          <button
            type="button"
            onClick={() => setShowLog(v => !v)}
            className="text-xs text-info hover:underline flex items-center gap-1"
          >
            <Icon name={showLog ? 'ChevronDown' : 'ChevronRight'} size={12} />
            {showLog ? 'Hide' : 'Show'} log tail (<span className="font-mono">{history.logPath}</span>, last 50 lines)
          </button>
          {showLog && (
            <pre className="mt-2 text-xs font-mono bg-surface-2 border border-border rounded p-3 overflow-x-auto whitespace-pre-wrap max-h-64">
              {history.logTail || '(empty)'}
            </pre>
          )}
        </div>
      )}

      {!nextGen && <p className="text-xs text-text-dim mt-3 italic">
        Note: this schedule lives in the VM's root crontab. If the VM is reprovisioned the schedule is lost
        and must be re-installed from here.
      </p>}
    </CollapsibleCard>
  )
}

function relativeFromNow(epochSeconds: number): string {
  const deltaSec = Math.floor(Date.now() / 1000) - epochSeconds
  if (deltaSec < 60)        return `${deltaSec}s ago`
  if (deltaSec < 3600)      return `${Math.floor(deltaSec / 60)}m ago`
  if (deltaSec < 86400)     return `${Math.floor(deltaSec / 3600)}h ago`
  if (deltaSec < 86400 * 7) return `${Math.floor(deltaSec / 86400)}d ago`
  return `${Math.floor(deltaSec / 86400)}d ago`
}

// ---------- Local Backup Mirror card ----------------------------------------
// Copy-only mirror of the VM's DST-recognized backup files into a folder the
// user picks. Every history refresh also fires a mirror /sync so any new
// backup gets copied down within a poll cycle. Never deletes local files.

type BackupMirrorCardProps = {
  vmRunning: boolean
  showToast: (kind: 'ok' | 'err', msg: string) => void
}

function BackupMirrorCard({ vmRunning, showToast }: BackupMirrorCardProps) {
  const [state, setState] = useState<BackupMirrorState | null>(null)
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [folderDraft, setFolderDraft] = useState('')
  const [err, setErr] = useState<string | null>(null)

  const load = useCallback(async () => {
    setLoading(true)
    try {
      const s = await getBackupMirror()
      setState(s)
      setFolderDraft(s.folder ?? '')
      setErr(null)
    } catch (e) {
      setErr(e instanceof Error ? e.message : String(e))
    } finally {
      setLoading(false)
    }
  }, [])

  useEffect(() => { void load() }, [load])

  // Poll a mirror sync on the same cadence as backup history (~30s) when
  // enabled and the VM is running. This is how new backups get pulled down
  // without any user action.
  const enabled = state?.enabled === true
  const includeSettings = state?.includeSettings === true
  useEffect(() => {
    if (!enabled || !vmRunning) return
    let cancelled = false
    const tick = async () => {
      try {
        const r = await syncBackupMirror()
        if (!cancelled) {
          setState(prev => prev ? {
            ...prev,
            lastMirroredAt: r.lastMirroredAt,
            lastError: r.lastError,
            lastCopiedCount: r.lastCopiedCount,
          } : prev)
        }
      } catch { /* silent — status line in card shows any surfaced error */ }
    }
    void tick()
    const h = window.setInterval(() => { void tick() }, 30_000)
    return () => { cancelled = true; window.clearInterval(h) }
  }, [enabled, includeSettings, vmRunning])

  const toggleEnabled = useCallback(async (next: boolean) => {
    setSaving(true)
    try {
      const r = await setBackupMirror({ enabled: next })
      setState(r)
      if (next && !r.folder) {
        showRoutineSuccess(showToast, 'Mirror enabled — pick a folder to start copying backups.')
      } else {
        showRoutineSuccess(showToast, next ? 'Local backup mirror enabled.' : 'Local backup mirror disabled.')
      }
    } catch (e) {
      showToast('err', e instanceof Error ? e.message : String(e))
    } finally {
      setSaving(false)
    }
  }, [showToast])

  const toggleIncludeSettings = useCallback(async (next: boolean) => {
    setSaving(true)
    try {
      setState(await setBackupMirror({ includeSettings: next }))
    } catch (error) {
      showToast('err', error instanceof Error ? error.message : String(error))
    } finally {
      setSaving(false)
    }
  }, [showToast])

  const saveFolder = useCallback(async (folder: string) => {
    setSaving(true)
    try {
      const r = await setBackupMirror({ folder })
      setState(r)
      showRoutineSuccess(showToast, 'Mirror folder saved.')
    } catch (e) {
      showToast('err', e instanceof Error ? e.message : String(e))
    } finally {
      setSaving(false)
    }
  }, [showToast])

  const browse = useCallback(async () => {
    const chosen = await pickFolderFromShell({
      id: 'backup-mirror-folder',
      initialPath: folderDraft || undefined,
      description: 'Select a folder for local backup copies',
    })
    if (!chosen) return
    setFolderDraft(chosen)
  }, [folderDraft])

  const openFolder = useCallback(async () => {
    if (!folderDraft.trim()) {
      showToast('err', 'No folder set.')
      return
    }
    try {
      await openBackupMirrorFolder({ folder: folderDraft.trim() })
    } catch (e) {
      showToast('err', e instanceof Error ? e.message : String(e))
    }
  }, [folderDraft, showToast])

  const folderDirty = (folderDraft.trim() !== (state?.folder ?? ''))

  const lastError = state?.lastError ?? ''
  const lastMirroredAt = state?.lastMirroredAt ?? ''

  return (
    <CollapsibleCard
      id="database.backupMirror"
      icon="FolderSync"
      iconClassName="text-info shrink-0"
      title="Local backup mirror"
      titleClassName="text-base font-semibold tracking-tight text-info"
      className="mb-6"
      headerClassName="px-5 pt-5 pb-2"
      bodyClassName="px-5 pb-5 flex flex-col"
    >
      <label className="flex items-center gap-3 mb-3 select-none cursor-pointer">
        <input
          type="checkbox"
          checked={enabled}
          disabled={loading || saving}
          onChange={e => void toggleEnabled(e.target.checked)}
        />
        <span className="text-sm">Mirror backups to a local folder</span>
      </label>

      {enabled && (
        <div className="flex flex-col gap-3">
          <label className="flex items-start gap-3 select-none cursor-pointer">
            <input
              type="checkbox"
              className="mt-1"
              checked={includeSettings}
              disabled={loading || saving}
              onChange={event => void toggleIncludeSettings(event.target.checked)}
            />
            <span>
              <span className="block text-sm">Include battlegroup settings</span>
              <span className="block text-xs text-text-muted">Save a DST ZIP with the database and matching settings.</span>
            </span>
          </label>

          <div className="flex items-center gap-2">
            <input
              type="text"
              className="input flex-1 font-mono text-xs"
              placeholder="C:\Path\To\Backup\Folder"
              value={folderDraft}
              onChange={e => setFolderDraft(e.target.value)}
              disabled={saving}
            />
            <button
              type="button"
              className="btn btn-secondary"
              onClick={() => void browse()}
              disabled={saving}
            >
              Browse…
            </button>
            <button
              type="button"
              className="btn btn-primary"
              onClick={() => void saveFolder(folderDraft.trim())}
              disabled={saving || !folderDirty}
            >
              {saving ? 'Saving…' : 'Save'}
            </button>
            <button
              type="button"
              className="btn btn-secondary"
              onClick={() => void openFolder()}
              disabled={!folderDraft.trim()}
              title="Open folder in Explorer"
            >
              Open Folder
            </button>
          </div>

          <div className="text-xs text-text-dim">
            {lastError ? (
              <span className="text-danger">Last error: {lastError}</span>
            ) : lastMirroredAt ? (
              <span>Last sync: {lastMirroredAt} · copied {state?.lastCopiedCount ?? 0} file(s).</span>
            ) : (
              <span>Not yet synced.</span>
            )}
          </div>
        </div>
      )}

      {err && <div className="text-xs text-danger mt-2">{err}</div>}
    </CollapsibleCard>
  )
}
