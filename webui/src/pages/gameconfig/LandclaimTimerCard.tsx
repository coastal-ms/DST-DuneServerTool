// LandclaimTimerCard — collapse the game's staking-unit (land claim) extension
// schedule down to a single custom duration.
//
// The game ships a doubling schedule (60..30720s) for how long a land-claim
// staking-unit extension takes. Enabling this writes one admin-chosen "seconds"
// value into [/Script/DuneSandbox.BuildingSettings] as the two *DefaultTimes
// scalars, and strips every built-in schedule entry via array-remove (-) lines —
// into BOTH the server UserGame.ini and the local client Game.ini. Disabling
// removes DST's lines so the game defaults return.
import { useCallback, useEffect, useState } from 'react'
import { Icon } from '../../components/Icon'
import { CollapsibleCard } from '../../components/CollapsibleCard'
import { IniShareModal } from '../../components/IniShareModal'
import { ApiError } from '../../api/client'
import { ConfirmationModal } from '../../components/ConfirmationModal'
import { getLandclaimTimer, saveLandclaimTimer } from '../../api/gameconfig'
import type { LandclaimTimerState } from '../../api/types'

type Props = {
  vmRunning: boolean
}

export function LandclaimTimerCard({ vmRunning }: Props) {
  const [state, setState] = useState<LandclaimTimerState | null>(null)
  const [enabled, setEnabled] = useState(false)
  const [seconds, setSeconds] = useState('')
  const [loading, setLoading] = useState(false)
  const [saving, setSaving] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const [warning, setWarning] = useState<string | null>(null)
  const [ok, setOk] = useState<string | null>(null)
  const [showBlock, setShowBlock] = useState(false)
  const [reviewOpen, setReviewOpen] = useState(false)

  const seed = useCallback((s: LandclaimTimerState) => {
    // Prefer the server's live view; fall back to the local client file when the
    // VM is down so the form still reflects what's on disk.
    const src = s.server.available ? s.server : s.client
    setEnabled(src.enabled)
    setSeconds(src.enabled ? src.seconds : '')
  }, [])

  const load = useCallback(async () => {
    setLoading(true); setErr(null); setWarning(null)
    try {
      const s = await getLandclaimTimer()
      setState(s)
      seed(s)
    } catch (e) {
      setErr(e instanceof ApiError ? e.message : String(e))
    } finally {
      setLoading(false)
    }
  }, [seed])

  useEffect(() => { void load() }, [load])

  const trimmed = seconds.trim()
  const num = Number(trimmed)
  const validSeconds = trimmed !== '' && Number.isFinite(num) && num > 0
  const server = state?.server

  // Include client mismatches so a skipped local write can be retried.
  const curEnabled = server?.available ? server.enabled : false
  const curSeconds = server?.available ? server.seconds : ''
  const client = state?.client
  const clientNeedsApply = !!client?.dirExists && (enabled !== client.enabled ||
    (enabled && (trimmed !== client.seconds.trim() || !client.formattedOk)) ||
    (!enabled && client.hasOverrides === true))
  const dirty = enabled !== curEnabled || (enabled && (trimmed !== curSeconds.trim() || !server?.formattedOk)) ||
    (!enabled && server?.hasOverrides === true) || clientNeedsApply
  const canApply = vmRunning && !saving && dirty && (!enabled || validSeconds)

  async function apply() {
    if (!canApply) return
    setSaving(true); setErr(null); setWarning(null); setOk(null)
    try {
      const r = await saveLandclaimTimer(enabled, enabled ? trimmed : '')
      if (!r.server.available || r.server.enabled !== enabled ||
          (enabled && (!r.server.formattedOk || Number(r.server.seconds) !== num)) ||
          (!enabled && r.server.hasOverrides)) {
        setErr('DST could not confirm the requested timer in server UserGame.ini. Your edit is still in the form.')
        return
      }
      setState({ server: r.server, client: r.client, clientBlock: r.clientBlock })
      seed({ server: r.server, client: r.client, clientBlock: r.clientBlock })
      const clientNote = r.result.client.applied
        ? ', client Game.ini updated'
        : ''
      if (!r.result.client.applied) setWarning(`Client Game.ini was not updated: ${r.result.client.reason ?? 'client config folder unavailable'}`)
      setOk(enabled
        ? `Land-claim timer set to ${trimmed}s — server UserGame.ini updated${clientNote}.`
        : `Land-claim timer cleared — server game defaults restored${clientNote}.`)
      // Client-side setting: surface the exact block so the admin can hand it to
      // connecting players (it only takes effect on their end if THEIR Game.ini
      // carries the same block).
      if (enabled && r.clientBlock) setShowBlock(true)
    } catch (e) {
      setErr(e instanceof ApiError ? e.message : String(e))
    } finally {
      setSaving(false)
    }
  }

  return (
    <CollapsibleCard
      id="gameconfig.landclaimTimer"
      icon="Timer"
      iconClassName="shrink-0 text-accent"
      title="Land Claim Timer"
      titleClassName="text-sm font-semibold text-text"
      subtitle={
        <span className="text-xs text-text-muted">
          Override how long a land-claim staking-unit extension takes (seconds).
        </span>
      }
      className="mb-4 border-border"
      headerClassName="px-4 pt-4 pb-2"
      bodyClassName="px-4 pb-4"
      headerRight={
        <button
          type="button"
          className="btn-secondary shrink-0"
          onClick={() => void load()}
          disabled={loading || saving || dirty}
          title="Reload current values"
        >
          <Icon name={loading ? 'Loader2' : 'RotateCcw'} size={14} className={loading ? 'animate-spin' : ''} /> Refresh
        </button>
      }
    >

      <label className="mt-3 flex items-center gap-2 cursor-pointer select-none">
        <input
          type="checkbox"
          checked={enabled}
          onChange={e => { setEnabled(e.target.checked); setOk(null); setErr(null); setWarning(null) }}
          disabled={!vmRunning || saving}
          className="h-4 w-4 accent-accent"
        />
        <span className="text-sm text-text">Use a custom land-claim timer</span>
      </label>

      {enabled && (
        <div className="mt-3">
          <label className="block text-xs uppercase tracking-wider text-text-dim mb-1">Timer (seconds)</label>
          <input
            type="number"
            min={1}
            step={1}
            value={seconds}
            onChange={e => { setSeconds(e.target.value); setOk(null); setErr(null); setWarning(null) }}
            disabled={!vmRunning || saving}
            className="w-40 px-3 py-2 rounded-lg bg-surface-2 border border-border text-text focus:outline-none focus:ring-2 focus:ring-accent focus:border-accent/50"
          />
          {trimmed !== '' && !validSeconds && (
            <div className="mt-1 text-xs text-danger">Enter a positive number of seconds.</div>
          )}
        </div>
      )}

      <div className="card p-3 mt-3 border-border bg-surface-2/40 text-xs text-text-muted flex items-start gap-2">
        <Icon name="Info" size={14} className="mt-0.5 shrink-0 text-accent-bright" />
        <div className="leading-relaxed">
          Applies to both the server <span className="font-mono">UserGame.ini</span> and the DST host PC&apos;s client
          <span className="font-mono"> Game.ini</span> (when the client config folder is set). Connecting players
          need the same client value for the change to take effect on their end — share your DST-managed
          <span className="font-mono"> Game.ini</span> block. Disabling restores the game&apos;s default schedule.
        </div>
      </div>

      {state && (
        <div className="mt-3 text-xs text-text-muted space-y-1">
          <div>
            Server:{' '}
            {!server?.available
              ? <span className="text-text-dim italic">unavailable{server?.reason ? ` (${server.reason})` : ''}</span>
              : server.enabled
                ? <span className="text-success">custom {server.seconds}s{server.formattedOk ? '' : ' (needs re-apply)'}</span>
                : <span className="text-text-dim">game default</span>}
          </div>
          <div>
            Client Game.ini:{' '}
            {!state.client.exists
              ? <span className="text-text-dim italic">not found{state.client.dir ? ` at ${state.client.dir}` : ''}</span>
              : state.client.enabled
                ? <span className="text-success">custom {state.client.seconds}s</span>
                : <span className="text-text-dim">game default</span>}
          </div>
        </div>
      )}

      <div className="mt-3 flex items-center gap-2">
        <button type="button" className="btn-primary" onClick={() => setReviewOpen(true)} disabled={!canApply}>
          <Icon name={saving ? 'Loader2' : 'Check'} size={14} className={saving ? 'animate-spin' : ''} />
          {saving ? 'Applying…' : enabled ? 'Review timer changes' : 'Review restore defaults'}
        </button>
        {state?.clientBlock && (
          <button type="button" className="btn-secondary" onClick={() => setShowBlock(true)}>
            <Icon name="Share2" size={14} /> Players&apos; Game.ini snippet
          </button>
        )}
      </div>

      {!vmRunning && (
        <div className="mt-2 text-xs text-text-dim">Start the VM to change the server value.</div>
      )}
      {err && (
        <div className="mt-3 text-sm text-danger flex items-center gap-2">
          <Icon name="AlertCircle" size={14} /> {err}
        </div>
      )}
      {warning && (
        <div role="status" className="mt-3 text-sm text-warning flex items-start gap-2">
          <Icon name="AlertTriangle" size={14} className="mt-0.5 shrink-0" /> <span>{warning}</span>
        </div>
      )}
      {ok && (
        <div className="mt-3 text-sm text-success flex items-start gap-2">
          <Icon name="ShieldCheck" size={14} className="mt-0.5 shrink-0" /> <span>{ok}</span>
        </div>
      )}

      {showBlock && state?.clientBlock && (
        <IniShareModal
          block={state.clientBlock}
          subtitle={<>The land-claim timer is client-side too. For it to work on a player&apos;s end, they must add this exact block to their own <span className="font-mono">Game.ini</span>.</>}
          onClose={() => setShowBlock(false)}
        />
      )}
      {reviewOpen && <ConfirmationModal title="Review land-claim timer" description={`This ${enabled ? `sets a ${trimmed}-second timer` : 'restores the default schedule'} in the server UserGame.ini and the DST host PC’s player Game.ini when its folder is available. Other players need their own matching value. This action is separate from the server-settings field review; deploy the server file with Review & Apply afterward.`} confirmLabel="Save server & host PC" onCancel={() => setReviewOpen(false)} onConfirm={() => { setReviewOpen(false); void apply() }} />}
    </CollapsibleCard>
  )
}
