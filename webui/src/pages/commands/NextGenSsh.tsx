import { useEffect, useRef, useState, type FormEvent } from 'react'
import { api } from '../../api/client'

type Service = { name: string; displayName: string | null; map: string | null; phase: string }

export function NextGenSsh({ kind, onClose }: { kind: 'ssh' | 'service-shell'; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null)
  const [user, setUser] = useState('dstoperator')
  const [identity, setIdentity] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [services, setServices] = useState<Service[]>([])
  const [container, setContainer] = useState('')
  useEffect(() => { dialog.current?.showModal() }, [])
  useEffect(() => {
    if (kind !== 'service-shell') return
    const abort = new AbortController()
    api<{ pods: Service[] }>('/api/pods', { signal: abort.signal }).then(({ pods }) => {
      const running = pods.filter(service => service.phase === 'Running')
      setServices(running)
      setContainer(running[0]?.name ?? '')
      if (!running.length) setError('There are no running services.')
    }).catch(cause => {
      if (!abort.signal.aborted) setError(cause instanceof Error ? cause.message : String(cause))
    })
    return () => abort.abort()
  }, [kind])

  async function open(event: FormEvent) {
    event.preventDefault()
    setBusy(true)
    setError('')
    try {
      await api(kind === 'service-shell' ? '/api/commands/run/shell-pod' : '/api/commands/run/ssh', {
        method: 'POST', body: JSON.stringify({ user: user.trim(), identity: identity.trim(), container }),
      })
      dialog.current?.close()
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : String(cause))
    } finally { setBusy(false) }
  }

  return <dialog ref={dialog} onClose={onClose} onCancel={event => { if (busy) event.preventDefault() }}
    aria-labelledby="nextgen-ssh-title"
    className="m-auto w-[calc(100%-2rem)] max-w-xl rounded-xl border border-border bg-surface p-5 text-text shadow-xl backdrop:bg-black/70">
    <form onSubmit={open} className="space-y-4">
      <h2 id="nextgen-ssh-title" className="text-lg font-semibold">
        {kind === 'service-shell' ? 'Shell to service' : 'SSH to NextGen'}
      </h2>
      {kind === 'service-shell' && <label className="block space-y-1 text-sm">
        <span>Running service</span>
        <select className="input w-full" value={container} onChange={event => setContainer(event.target.value)} required>
          {services.map(service => <option key={service.name} value={service.name}>{service.displayName ?? service.map ?? service.name}</option>)}
        </select>
      </label>}
      <label className="block space-y-1 text-sm">
        <span>Guest username</span>
        <input className="input w-full" value={user} onChange={event => setUser(event.target.value)} autoComplete="off" required />
      </label>
      <label className="block space-y-1 text-sm">
        <span>SSH private key path</span>
        <input className="input w-full" value={identity} onChange={event => setIdentity(event.target.value)} autoComplete="off"
          placeholder={user === 'dstoperator' ? 'Use the key DST created at setup' : 'Enter the full path to your private key'} />
      </label>
      {error && <p role="alert" className="text-sm text-danger">{error}</p>}
      <div className="flex justify-end gap-2">
        <button type="button" className="btn-secondary" disabled={busy} onClick={() => dialog.current?.close()}>Cancel</button>
        <button className="btn-primary" disabled={busy || !user.trim() || (user.trim() !== 'dstoperator' && !identity.trim()) || (kind === 'service-shell' && !container)}>
          {busy ? 'Opening…' : 'Open terminal'}
        </button>
      </div>
    </form>
  </dialog>
}
