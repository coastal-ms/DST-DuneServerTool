import { useEffect, useRef, useState } from 'react'
import { Icon } from '../../components/Icon'
import { useCardCollapse } from '../../components/CollapsibleCard'
import { ApiError } from '../../api/client'
import {
  getFlsWorld,
  getFlsRotateStatus,
  rotateFlsToken,
  type FlsWorld,
  type FlsStep,
} from '../../api/flsToken'

const INPUT_CLASS =
  'flex-1 min-w-0 px-3 py-2 rounded-lg bg-surface-2 border border-border text-text font-mono text-sm placeholder:text-text-dim focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50'

function stepClass(status: FlsStep['status']): string {
  if (status === 'done') return 'text-success'
  if (status === 'failed') return 'text-danger'
  if (status === 'running') return 'text-warning'
  return 'text-text-dim'
}

function stepIcon(status: FlsStep['status']): string {
  if (status === 'done') return 'CircleCheck'
  if (status === 'failed') return 'CircleX'
  if (status === 'running') return 'LoaderCircle'
  return 'Circle'
}

export function FlsTokenCard() {
  const { open, setOpen } = useCardCollapse('settings.flsToken', false)
  const [world, setWorld] = useState<FlsWorld | null>(null)
  const [worldLoading, setWorldLoading] = useState(false)
  const [token, setToken] = useState('')
  const [ack, setAck] = useState(false)
  const [steps, setSteps] = useState<FlsStep[]>([])
  const [running, setRunning] = useState(false)
  const [phase, setPhase] = useState<string>('idle')
  const [error, setError] = useState<string | null>(null)
  const [message, setMessage] = useState<string | null>(null)
  const pollRef = useRef<number | null>(null)

  function stopPolling() {
    if (pollRef.current !== null) {
      window.clearInterval(pollRef.current)
      pollRef.current = null
    }
  }

  async function loadWorld() {
    setWorldLoading(true)
    try {
      setWorld(await getFlsWorld())
    } catch {
      setWorld({ ok: false, reachable: false, error: 'Could not reach the server.' })
    } finally {
      setWorldLoading(false)
    }
  }

  async function refreshStatus(): Promise<boolean> {
    try {
      const s = await getFlsRotateStatus()
      if (s.steps && s.steps.length) setSteps(s.steps)
      setPhase(s.phase ?? 'idle')
      if (s.phase === 'done') {
        setRunning(false)
        setError(null)
        setMessage(s.message || 'New token applied. Give the servers a few minutes to come back, then check the in-game server browser.')
        void loadWorld()
        return false
      }
      if (s.phase === 'error') {
        setRunning(false)
        setError(s.error || 'Token rotation failed. Your backup is on the server, so nothing was lost.')
        return false
      }
      setRunning(Boolean(s.running))
      return Boolean(s.running)
    } catch {
      // Server is likely mid-restart - keep polling.
      return true
    }
  }

  function startPolling() {
    stopPolling()
    pollRef.current = window.setInterval(() => {
      void (async () => {
        const more = await refreshStatus()
        if (!more) stopPolling()
      })()
    }, 2500)
  }

  // On first expand: load the world context and pick up any in-flight rotation.
  useEffect(() => {
    if (!open) return
    void loadWorld()
    void (async () => {
      const more = await refreshStatus()
      if (more) startPolling()
    })()
    return () => stopPolling()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open])

  useEffect(() => stopPolling, [])

  async function onRotate() {
    setError(null)
    setMessage(null)
    setSteps([])
    try {
      setRunning(true)
      const result = await rotateFlsToken(token.trim())
      setToken('')
      setAck(false)
      if (result.running) {
        setPhase('starting')
        startPolling()
      } else {
        setPhase('done')
        setMessage(result.message || 'Token applied.')
        setRunning(false)
        void loadWorld()
      }
    } catch (e) {
      setRunning(false)
      const msg = e instanceof ApiError ? e.message : 'Could not start the rotation.'
      setError(msg)
    }
  }

  const canRotate = ack && token.trim().length > 0 && !running

  return (
    <div className="card mb-4" data-section-nav-id="settings.flsToken" data-section-nav-label="Server authorization token">
      <button
        type="button"
        onClick={() => setOpen(o => !o)}
        aria-expanded={open}
        data-section-nav-toggle
        className="w-full flex items-center justify-between gap-3 p-6 text-left"
      >
        <div className="flex items-center gap-2 min-w-0">
          <Icon name="KeyRound" size={18} className="text-text-muted shrink-0" />
          <div className="min-w-0">
            <div className="font-medium">Server authorization token (403002 recovery)</div>
            <div className="text-sm text-text-muted truncate">
              Fix a server that vanished from the in-game browser with a Funcom authorization error.
            </div>
          </div>
        </div>
        <Icon name={open ? 'ChevronUp' : 'ChevronDown'} size={18} className="text-text-muted shrink-0" />
      </button>

      {open && (
        <div className="px-6 pb-6 space-y-4">
          <div className="rounded-lg border border-warning/40 bg-warning/10 p-3 text-sm text-text space-y-2">
            <div className="flex items-center gap-2 font-medium text-warning">
              <Icon name="TriangleAlert" size={16} />
              When to use this
            </div>
            <p className="text-text-muted">Use this when the server is missing from the game browser and its log reports 403002 / ACCESS_DENIED.</p>
            <p className="text-text-muted">Generate a new token on the <a
                href="https://account.duneawakening.com/"
                target="_blank"
                rel="noreferrer"
                className="text-ibad hover:underline"
              >
                Dune account page
              </a> using the account that created this server, then paste it below. Applying restarts the battlegroup.</p>
            <p className="text-text-dim text-xs">DST backs up the server configuration and checks that the token belongs to the same account before applying it.</p>
          </div>

          <div className="text-sm">
            {worldLoading ? (
              <span className="text-text-muted">Reading your battlegroup…</span>
            ) : world && world.ok ? (
              <div className="text-text-muted">
                Battlegroup <span className="font-mono text-text">{world.world}</span>
                {world.phase ? <> · phase <span className="font-mono">{world.phase}</span></> : null}
              </div>
            ) : world ? (
              <span className="text-danger">{world.error || 'No battlegroup found on the server.'}</span>
            ) : null}
          </div>

          <div className="space-y-2">
            <label className="block text-sm font-medium">New self-hosting token</label>
            <input
              type="password"
              autoComplete="off"
              value={token}
              placeholder="Paste your regenerated token (JWT)"
              onChange={e => setToken(e.target.value)}
              disabled={running}
              className={INPUT_CLASS}
            />
          </div>

          <label className="flex items-start gap-2 text-sm text-text-muted">
            <input
              type="checkbox"
              checked={ack}
              onChange={e => setAck(e.target.checked)}
              disabled={running}
              className="mt-0.5"
            />
            <span>
              I understand this restarts my battlegroup — any players currently online will be disconnected for
              a few minutes.
            </span>
          </label>

          <div>
            <button
              type="button"
              onClick={() => void onRotate()}
              disabled={!canRotate}
              className="btn-danger"
            >
              {running ? 'Rotating…' : 'Apply new token & restart'}
            </button>
          </div>

          {steps.length > 0 && (
            <div className="rounded-lg border border-border bg-surface-2 p-3 space-y-1.5">
              {steps.map(s => (
                <div key={s.id} className="flex items-start gap-2 text-sm">
                  <Icon
                    name={stepIcon(s.status)}
                    size={15}
                    className={`mt-0.5 shrink-0 ${stepClass(s.status)} ${s.status === 'running' ? 'animate-spin' : ''}`}
                  />
                  <div className="min-w-0">
                    <span className={stepClass(s.status)}>{s.label}</span>
                    {s.detail ? <span className="text-text-dim"> — {s.detail}</span> : null}
                  </div>
                </div>
              ))}
            </div>
          )}

          {message && (
            <div className="rounded-lg border border-success/40 bg-success/10 p-3 text-sm text-success flex items-start gap-2">
              <Icon name="CircleCheck" size={16} className="mt-0.5 shrink-0" />
              <span>{message}</span>
            </div>
          )}
          {error && (
            <div className="rounded-lg border border-danger/40 bg-danger/10 p-3 text-sm text-danger flex items-start gap-2">
              <Icon name="CircleX" size={16} className="mt-0.5 shrink-0" />
              <span>{error}</span>
            </div>
          )}
          {phase === 'starting' || (running && steps.length === 0) ? (
            <div className="text-sm text-text-muted">Starting…</div>
          ) : null}
        </div>
      )}
    </div>
  )
}
