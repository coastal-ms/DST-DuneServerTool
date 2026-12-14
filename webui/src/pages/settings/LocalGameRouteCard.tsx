import { useEffect, useState } from 'react'
import { api } from '../../api/client'
import { CollapsibleCard } from '../../components/CollapsibleCard'

type TargetId = 'kubernetes' | 'nextgen'
type Target = { id: TargetId; label: string; vmIp: string; publicIp: string; available: boolean; active: boolean }

export function LocalGameRouteCard() {
  const [targets, setTargets] = useState<Target[]>([])
  const [selection, setSelection] = useState<TargetId>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [message, setMessage] = useState('')
  const target = targets.find(option => option.id === selection)

  async function reload() {
    setBusy(true)
    setError('')
    try { await refresh() }
    catch (failure) { setError(failure instanceof Error ? failure.message : String(failure)) }
    finally { setBusy(false) }
  }

  async function refresh(signal?: AbortSignal) {
    const result = await api<{ targets: Target[] }>('/api/public-ip/local-route', { signal })
    setTargets(result.targets)
    setSelection(current => current ?? (result.targets.find(option => option.active)
      ?? result.targets.find(option => option.available))?.id)
  }

  useEffect(() => {
    const controller = new AbortController()
    void refresh(controller.signal).catch((failure: unknown) => {
      if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : String(failure))
    })
    return () => controller.abort()
  }, [])

  async function save(useRouter: boolean) {
    if (!target?.available || busy) return
    setBusy(true)
    setError('')
    setMessage('')
    try {
      await api('/api/public-ip/local-route', {
        method: 'PUT', body: JSON.stringify({ target: target.id, useRouter }),
      })
      setMessage(useRouter ? 'This PC now uses the router for ' + target.publicIp + '.'
        : 'Windows route saved to ' + target.vmIp + '.')
      await refresh()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setBusy(false)
    }
  }

  return (
    <CollapsibleCard id="settings.localGameRoute" icon="ServerCog" title="Local game route">
      <div className="space-y-3 text-sm">
        <p className="text-text-muted">Choose where this Windows PC sends game traffic for the server’s public IP. This takes effect without restarting the server.</p>
        <label className="flex flex-col gap-1">
          Route this PC to
          <select className="rounded-lg border border-border bg-surface-2 px-3 py-2" disabled={busy}
            value={selection ?? ''} onChange={event => {
              setSelection(event.target.value as TargetId)
              setMessage('')
              setError('')
            }}>
            {!selection && <option value="" disabled>Choose a backend</option>}
            {targets.map(option => <option key={option.id} value={option.id} disabled={!option.available}>
              {option.label}{option.vmIp ? ' (' + option.vmIp + ')' : ''}{option.active ? ' · Active' : ''}
            </option>)}
          </select>
        </label>
        {target?.available && <p className="text-text-muted">Public IP {target.publicIp} · VM {target.vmIp}</p>}
        <div className="flex flex-wrap gap-2">
          <button className="btn-secondary" type="button" onClick={() => void save(false)}
            disabled={!target?.available || busy}>{busy ? 'Saving…' : 'Apply direct route'}</button>
          <button className="btn-secondary" type="button" onClick={() => void save(true)}
            disabled={!target?.available || busy}>Use router</button>
          <button className="btn-secondary" type="button" onClick={() => void reload()} disabled={busy}>Refresh targets</button>
        </div>
        {targets.length > 0 && !targets.some(option => option.available) &&
          <p className="text-text-muted">A backend needs a LAN address and a configured public IPv4 address.</p>}
        {message && <p role="status" className="text-success">{message}</p>}
        {error && <p role="alert" className="text-danger">{error}</p>}
      </div>
    </CollapsibleCard>
  )
}
