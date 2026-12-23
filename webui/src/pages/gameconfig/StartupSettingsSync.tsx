import { useEffect, useState, useSyncExternalStore } from 'react'
import { Loader2 } from 'lucide-react'
import { api } from '../../api/client'
import { ConfirmationModal } from '../../components/ConfirmationModal'
import { isLocalViewer } from '../../util/viewer'

type StartupPreference = {
  enabled: boolean
  injectionsApplied?: boolean
  cleanupPending?: boolean
  cleanupError?: string
  restartStarted?: boolean
}

type SaveState =
  | { pending: true; enabled: boolean; preference: StartupPreference }
  | { pending: false; preference: StartupPreference; error?: string; message?: string }

const preferencePath = '/api/gameconfig/retail-startup-sync'
// The API target is fixed for the lifetime of this portal window. Keep the
// request with that window so changing pages cannot discard it or submit it again.
let saveState: SaveState | null = null
const saveListeners = new Set<() => void>()
const readSaveState = () => saveState

function subscribeToSave(listener: () => void) {
  saveListeners.add(listener)
  return () => { saveListeners.delete(listener) }
}

function publishSave(state: SaveState) {
  saveState = state
  saveListeners.forEach(listener => listener())
}

export function StartupSettingsSync({ onBusyChange }: { onBusyChange?: (busy: boolean) => void }) {
  const [openingSave] = useState(readSaveState)
  const liveSave = useSyncExternalStore(subscribeToSave, readSaveState)
  const observedSave = liveSave?.pending || liveSave !== openingSave ? liveSave : null
  const [savedPreference, setSavedPreference] = useState<StartupPreference>({ enabled: true })
  const [loading, setLoading] = useState(true)
  const [readError, setReadError] = useState('')
  const [confirmDisable, setConfirmDisable] = useState(false)
  const [confirmEnable, setConfirmEnable] = useState(false)
  const preference = observedSave?.preference ?? savedPreference
  const { enabled, injectionsApplied: applied = enabled, cleanupPending } = preference
  const pendingEnabled = observedSave?.pending ? observedSave.enabled : null
  const error = observedSave && !observedSave.pending ? observedSave.error : readError
  const message = observedSave && !observedSave.pending ? observedSave.message : ''
  const busy = pendingEnabled !== null
  useEffect(() => {
    if (openingSave?.pending) return
    let cancelled = false
    void api<StartupPreference>(preferencePath)
      .then(result => { if (!cancelled) setSavedPreference(result) })
      .catch(e => { if (!cancelled) setReadError(e instanceof Error ? e.message : String(e)) })
      .finally(() => { if (!cancelled) setLoading(false) })
    return () => { cancelled = true }
  }, [openingSave])
  useEffect(() => {
    if (!busy) return
    onBusyChange?.(true)
    return () => onBusyChange?.(false)
  }, [busy, onBusyChange])
  const save = async (next: boolean) => {
    if (readSaveState()?.pending) return
    publishSave({ pending: true, enabled: next, preference })
    try {
      const result = await api<StartupPreference>(preferencePath, {
        method: 'PUT', body: JSON.stringify(next ? { enabled: true, restartConfirmed: true } : { enabled: false }),
      })
      const successMessage = next ? (result.restartStarted
        ? 'DST management enabled. The battlegroup is restarting.'
        : 'DST management enabled. Saved settings will load on the next start.') : undefined
      publishSave({ pending: false, preference: result, error: result.cleanupError, message: successMessage })
    } catch (e) {
      publishSave({ pending: false, preference, error: e instanceof Error ? e.message : String(e) })
    }
  }
  return <div className="rounded-lg border border-border bg-surface p-4">
    <label className="flex items-center gap-2 text-sm">
      <input type="checkbox" checked={pendingEnabled ?? (enabled && applied)} disabled={(loading && !observedSave) || busy || !isLocalViewer()} onChange={e => e.target.checked ? setConfirmEnable(true) : setConfirmDisable(true)} />
      Let DST manage server configuration
    </label>
    {busy && <p role="status" className="mt-2 flex items-center gap-2 text-sm text-warning">
      <Loader2 aria-hidden="true" className="h-4 w-4 motion-safe:animate-spin" />
      {pendingEnabled ? 'Applying saved settings. A running battlegroup will restart.' : 'Turning off DST configuration management.'}
    </p>}
    <p className="mt-2 text-xs text-text-muted">When off, DST keeps your INI values and saves file edits without managing server startup. Turning this on restarts a running battlegroup so maps can load your saved settings.</p>
    {!isLocalViewer() && <p className="mt-2 text-xs text-text-muted">Change management mode from DST on the host PC.</p>}
    {pendingEnabled === null && !enabled && <p role="note" className="mt-2 text-xs text-warning">You assume responsibility for manual configuration changes and their effects. DST cannot guarantee compatibility or accept responsibility for resulting problems. Configuration-related support may require reproducing the issue with DST management enabled.</p>}
    {pendingEnabled === null && cleanupPending && <p role="status" className="mt-2 text-xs text-warning">Server unavailable: YAML cleanup is pending and will run before its next DST start. INIs remain untouched.</p>}
    {pendingEnabled === null && enabled && !applied && <p role="status" className="mt-2 text-xs text-text-muted">Turn on management here to finish applying your saved settings.</p>}
    {message && <p role="status" className="mt-2 text-xs text-text-muted">{message}</p>}
    {error && <p role="alert" className="mt-2 text-sm text-danger">{error}</p>}
    {confirmDisable && <ConfirmationModal title="Disable DST configuration management?" description="Your saved INI values are kept. DST will stop applying them at startup until you turn management back on." confirmLabel="Disable management" onCancel={() => setConfirmDisable(false)} onConfirm={() => { setConfirmDisable(false); void save(false) }} />}
    {confirmEnable && <ConfirmationModal title="Enable DST management and restart the server?" description="Turning this on applies your saved settings and restarts a running battlegroup. Connected players will be disconnected. If the battlegroup is stopped, your settings will load on its next start." confirmLabel="Continue" onCancel={() => setConfirmEnable(false)} onConfirm={() => { setConfirmEnable(false); void save(true) }} />}
  </div>
}
