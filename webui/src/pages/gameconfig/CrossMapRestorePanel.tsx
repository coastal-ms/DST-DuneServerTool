import { useEffect, useState } from 'react'
import { getCrossMapRestore, saveCrossMapRestore } from '../../api/gameconfig'
import { api } from '../../api/client'
import type { CrossMapRestoreState } from '../../api/types'

export function CrossMapRestorePanel({ vmRunning, soloProfileToken }: { vmRunning: boolean; soloProfileToken?: string }) {
  const [state, setState] = useState<CrossMapRestoreState>()
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  useEffect(() => {
    if (!vmRunning) return
    const request = new AbortController()
    const load = soloProfileToken
      ? api<CrossMapRestoreState>('/api/solo/cross-map-restore?expectedProfileToken=' + encodeURIComponent(soloProfileToken), { signal: request.signal })
      : getCrossMapRestore(request.signal)
    void load
      .then(result => {
        if (!request.signal.aborted) setState(result)
      })
      .catch((reason: Error) => {
        if (!request.signal.aborted) setError(reason.message)
      })
    return () => request.abort()
  }, [vmRunning, soloProfileToken])

  async function toggle(enabled: boolean) {
    setSaving(true)
    setError('')
    try {
      setState(soloProfileToken
        ? await api<CrossMapRestoreState>('/api/solo/cross-map-restore', {
          method: 'PUT', body: JSON.stringify({ enabled, expectedProfileToken: soloProfileToken }),
        })
        : await saveCrossMapRestore(enabled))
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : String(reason))
    } finally {
      setSaving(false)
    }
  }

  const drifted = state?.enabled === true && state.applied !== true
  const enabled = vmRunning && state?.available ? state.enabled : undefined
  const disabled = !vmRunning || !state?.available || !state.supported || drifted || saving
  let status = ''
  if (!vmRunning || state?.available === false) {
    status = state?.message ?? (soloProfileToken ? 'Close Dune to change this setting.' : 'Start the battlegroup to change this setting.')
  } else if (drifted) {
    status = 'The game changed the backup lookups. Review the database before changing this setting.'
  } else if (state?.supported === false) {
    status = 'This world has unsupported or already modified backup lookups.'
  } else if (state?.updateAvailable) {
    status = 'Update cross-map restoration to support additional map partitions.'
  } else if (state) {
    status = state.applied ? 'Cross-map restoration enabled.' : 'Cross-map restoration disabled.'
  } else if (!error) {
    status = 'Checking cross-map restoration…'
  }

  return (
    <div className="mt-5 border-t border-border pt-4">
      <label className="flex items-center gap-2 text-sm">
        {typeof enabled === 'boolean' ? (
          <input
            type="checkbox"
            checked={enabled}
            disabled={disabled}
            onChange={event => void toggle(event.target.checked)}
            className="accent-ibad"
          />
        ) : <span aria-hidden="true" className="size-[13px] shrink-0" />}
        <span className="font-medium text-text">Allow cross-map base restoration</span>
      </label>
      <p className="mt-1 text-xs text-text-muted">
        {soloProfileToken ? 'Restore any stored base on your current allowed map. Close Dune to change this setting.'
          : 'Restore backups on your current allowed map in the same battlegroup. Log out all players before changing this setting.'}
        {' Already-placed bases stay where they are when you switch it off.'}
      </p>
      {enabled && state?.updateAvailable && (
        <button type="button" className="btn-secondary mt-2" disabled={disabled} onClick={() => void toggle(true)}>
          Update cross-map restoration
        </button>
      )}
      {(saving || status) && <p role="status" className="mt-1 text-xs text-text-muted">{saving ? 'Saving…' : status}</p>}
      {error && <p role="alert" className="mt-1 text-xs text-danger">{error}</p>}
    </div>
  )
}
