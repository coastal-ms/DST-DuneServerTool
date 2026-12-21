import { useEffect, useRef, useState, type FormEvent } from 'react'
import { api } from '../../api/client'

export type DirectorSettings = {
  worldId: string
  fields: { key: string; label: string; kind: 'policy' | 'boolean' | 'seconds' }[]
  policies: { value: string; label: string }[]
  values: Record<string, string>
  revision: string
  restartRequired: boolean
}

export const directorSettingsEndpoint = '/api/setup/nextgen/director-settings'

export function NextGenDirectorSettings({ initial, onClose }: { initial: DirectorSettings; onClose: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null)
  const [settings, setSettings] = useState(initial)
  const [values, setValues] = useState(initial.values)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [saved, setSaved] = useState(false)

  useEffect(() => { dialog.current?.showModal() }, [])

  const changes = Object.fromEntries(Object.entries(values).filter(([key, value]) => settings.values[key] !== value))

  async function save(event: FormEvent) {
    event.preventDefault()
    setBusy(true)
    setError('')
    setSaved(false)
    try {
      const updated = await api<DirectorSettings>(directorSettingsEndpoint, {
        method: 'PUT',
        body: JSON.stringify({ worldId: settings.worldId, revision: settings.revision, changes }),
      })
      setSettings(updated)
      setValues(updated.values)
      setSaved(true)
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : String(cause))
    } finally {
      setBusy(false)
    }
  }

  function change(key: string, value: string) {
    setSaved(false)
    setValues(current => ({ ...current, [key]: value }))
  }

  return (
    <dialog ref={dialog} aria-labelledby="nextgen-director-title" onClose={onClose}
      onCancel={event => { if (busy) event.preventDefault() }}
      className="m-auto max-h-[85dvh] w-[calc(100%-2rem)] max-w-2xl overflow-y-auto rounded-xl border border-border bg-surface p-5 text-text shadow-xl backdrop:bg-black/70">
      <form onSubmit={save} className="space-y-4">
        <h2 id="nextgen-director-title" className="text-lg font-semibold">Edit Transfer Rules</h2>
        <p className="text-sm text-text-muted">Save character transfer rules for the next battlegroup start.</p>
        <fieldset disabled={busy} className="grid gap-3 sm:grid-cols-2">
          {settings.fields.map(({ key, label, kind }) => (
            <label key={key} className="block space-y-1 text-sm">
              {kind === 'boolean' ? (
                <span className="flex items-center gap-2">
                  <input type="checkbox" checked={values[key] === 'true'}
                    onChange={event => change(key, String(event.target.checked))} />
                  {label}
                </span>
              ) : <>
                <span>{label}</span>
                {kind === 'policy' ? (
                  <select className="input w-full" value={values[key]} onChange={event => change(key, event.target.value)}>
                    {settings.policies.map(({ value, label: name }) => <option key={value} value={value}>{name} ({value})</option>)}
                  </select>
                ) : (
                  <input type="number" className="input w-full" min={1} max={2147483647} step={1}
                    value={values[key]} required onChange={event => change(key, event.target.value)} />
                )}
              </>}
            </label>
          ))}
        </fieldset>
        {error && <p role="alert" className="text-sm text-danger">{error} Close and reopen the editor to reload settings.</p>}
        {settings.restartRequired && <p role="status" className="text-sm text-warning">Settings saved. Start or restart the battlegroup to apply them.</p>}
        {saved && !settings.restartRequired && <p role="status" className="text-sm text-success">Director settings saved.</p>}
        <div className="flex justify-end gap-2">
          <button type="button" className="btn-secondary" disabled={busy} onClick={() => dialog.current?.close()}>Close</button>
          <button type="submit" className="btn-primary" disabled={busy || !Object.keys(changes).length}>
            {busy ? 'Saving…' : 'Save settings'}
          </button>
        </div>
      </form>
    </dialog>
  )
}
