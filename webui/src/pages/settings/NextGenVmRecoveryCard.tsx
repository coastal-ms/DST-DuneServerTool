import { useEffect, useState } from 'react'
import { api } from '../../api/client'
import { CollapsibleCard } from '../../components/CollapsibleCard'

type VmRecovery = { available: boolean; enabled?: boolean; message?: string }
const path = '/api/setup/nextgen/recovery'

export function NextGenVmRecoveryCard() {
  return <CollapsibleCard id="settings.hyperVLifecycle" title="Hyper-V VM lifecycle" icon="Power"
    defaultOpen={false} bodyClassName="space-y-3 px-6 pb-6">
    <VmRecoveryControls />
  </CollapsibleCard>
}

function VmRecoveryControls() {
  const [state, setState] = useState<VmRecovery | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  useEffect(() => {
    const controller = new AbortController()
    setError('')
    void api<VmRecovery>(path, { signal: controller.signal }).then(setState).catch(failure => {
      if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : String(failure))
    })
    return () => controller.abort()
  }, [])

  async function save(enabled: boolean) {
    setBusy(true)
    setError('')
    try {
      setState(await api<VmRecovery>(path, { method: 'PUT', body: JSON.stringify({ enabled }) }))
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setBusy(false)
    }
  }

  return <>
    <p className="text-sm text-text-muted">
      With recovery enabled, Hyper-V shuts down the VM with its host and starts it again if it was running. A running battlegroup resumes when the VM boots.
    </p>
    {error && <p className="text-sm text-danger" role="alert">{error}</p>}
    {!state && !error && <p className="text-sm text-text-muted" role="status">Reading the paired VM recovery settings…</p>}
    {state && !state.available && <p className="text-sm text-warning">{state.message}</p>}
    {state?.available && <>
      <p className="text-sm" role="status">VM recovery is {state.enabled ? 'enabled' : 'disabled'}.</p>
      <button type="button" className="btn-secondary" disabled={busy} onClick={() => { void save(!state.enabled) }}>
        {busy ? 'Saving…' : state.enabled ? 'Disable VM recovery' : 'Enable VM recovery'}
      </button>
    </>}
  </>
}
