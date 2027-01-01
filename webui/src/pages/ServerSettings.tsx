import { GameplaySettings } from './gameconfig/GameplaySettings'
import { SettingsSections } from './gameconfig/SettingsSections'
import { SettingsTools } from './gameconfig/SettingsTools'
import { useCallback, useEffect, useRef, useState } from 'react'
import { api, PlayerGuardCancelledError, withOnlinePlayerGuard } from '../api/client'
import { Icon } from '../components/Icon'
import { useStatus } from '../hooks/useStatus'
import { OfficialRetailServerSettingsCard } from './gameconfig/OfficialRetailServerSettingsCard'
import { WindowsPerMapSettings } from './gameconfig/WindowsPerMapSettings'
import { ServerIniBackups } from './gameconfig/ServerIniBackups'
import { RegisTankSetup } from './gameconfig/RegisTankSetup'
import { GameConfig } from './GameConfig'
import { StartupSettingsSync } from './gameconfig/StartupSettingsSync'
import { ConfirmationModal } from '../components/ConfirmationModal'
import { SettingsApplyContext, type SettingsDraft } from './gameconfig/settingsApplyContext'
import type { StatusSnapshot } from '../api/types'
import { clearSettingsApplyResult, runSettingsApply, useSettingsApplyOperation } from '../hooks/useSettingsApplyOperation'
import { useNavigate, useSearch } from '../router'

type LaunchResult = {
  ok: boolean
  name: string
  mode: string
  pid: number | null
  started: string
}

const readApplyStatus = () => api<StatusSnapshot>('/api/status/refresh', {
  method: 'POST', body: JSON.stringify({ lifecycleOnly: true }),
})

export function AdvancedServerSettings() { return <ServerSettings initialSection="advanced" /> }

export function ServerSettings({ initialSection = 'official' }: { initialSection?: 'official' | 'advanced' } = {}) {
  const { status, forceRefresh } = useStatus()
  const search = useSearch()
  const navigate = useNavigate()
  const [launchingStop, setLaunchingStop] = useState(false)
  const [launchingStart, setLaunchingStart] = useState(false)
  const [startRequested, setStartRequested] = useState(false)
  const [settingsBusy, setSettingsBusy] = useState(true)
  const [tankSetupBusy, setTankSetupBusy] = useState(false)
  const [stopRequested, setStopRequested] = useState(false)
  const [localStopError, setStopError] = useState<string | null>(null)
  const [localStopMessage, setStopMessage] = useState<string | null>(null)
  const [playerFile, setPlayerFile] = useState<'Game.ini' | 'Engine.ini'>()
  const [section, setSection] = useState<'official' | 'advanced' | 'client' | 'tools' | 'maintenance' | 'files'>(initialSection)
  useEffect(() => {
    const target = new URLSearchParams(search).get('section')
    if (target === 'tools' || target === 'client' || target === 'maintenance' || target === 'files') setSection(target)
  }, [search])
  const [mapTarget, setMapTarget] = useState('global')
  const [mapActions, setMapActions] = useState<HTMLDivElement | null>(null)
  const mapOnly = mapTarget !== 'global' && (section === 'official' || section === 'advanced')
  const drafts = useRef(new Map<string, SettingsDraft>())
  const [summary, setSummary] = useState<{ changes: SettingsDraft['changes']; ready: boolean }>({ changes: [], ready: false })
  const [reviewOpen, setReviewOpen] = useState(false)
  const [checkingReview, setCheckingReview] = useState(false)
  const applyOperation = useSettingsApplyOperation()
  const applying = applyOperation.running
  const settingsLocked = applying || checkingReview || reviewOpen
  const stopError = applyOperation.error ?? localStopError
  const stopMessage = applyOperation.message ?? localStopMessage
  const reviewingRef = useRef(false)
  const [managed, setManaged] = useState<boolean | null>(null)
  const [startAfterApply, setStartAfterApply] = useState(false)
  const register = useCallback((id: string, draft: SettingsDraft | null) => {
    if (draft) drafts.current.set(id, draft)
    else drafts.current.delete(id)
    const entries = [...drafts.current.values()]
    const changed = entries.filter(entry => entry.changes.length > 0)
    const next = { changes: entries.flatMap(entry => entry.changes), ready: drafts.current.has('official') && drafts.current.has('advanced') && (changed.length ? changed : entries).every(entry => entry.ready) }
    setSummary(previous => JSON.stringify(previous) === JSON.stringify(next) ? previous : next)
  }, [])

  const review = useCallback(async () => {
    if (applying || reviewingRef.current) return
    reviewingRef.current = true
    setCheckingReview(true)
    clearSettingsApplyResult()
    setStopError(null)
    setStopMessage(null)
    try {
      for (const draft of drafts.current.values()) {
        if (draft.changes.length > 0) await draft.validateLocal?.()
      }
      const preference = await api<{ enabled: boolean }>('/api/gameconfig/retail-startup-sync')
      if (typeof preference.enabled !== 'boolean') throw new Error('Configuration management status is unavailable. Try again before applying.')
      setManaged(preference.enabled)
      setStartAfterApply(preference.enabled)
      setReviewOpen(true)
    } catch (e) { setStopError(e instanceof Error ? e.message : String(e)) }
    finally { setCheckingReview(false); reviewingRef.current = false }
  }, [applying])

  const applyReviewed = async () => {
    if (applying || !summary.ready || managed === null) return
    setReviewOpen(false); setStopError(null); setStopMessage(null)
    const selected = [...drafts.current.entries()]
      .filter(([, draft]) => draft.changes.length > 0)
      .map(([id, draft]) => [id, draft.snapshot?.() ?? draft] as const)
    await runSettingsApply(async update => {
      const saved: string[] = []
      let landsraadGoalAfterStart: string | undefined
      let stoppedForApply = false
      let writesAttempted = false
      try {
        const preference = await api<{ enabled: boolean }>('/api/gameconfig/retail-startup-sync')
        if (preference.enabled !== managed) throw new Error('Configuration management changed. Review the apply plan again.')
        for (const [, draft] of selected) await draft.validate?.()
        update({ message: 'Checking the server before applying settings…' })
        let current = await readApplyStatus()
        if (stageNextGen) {
          if (!current.vm?.running || current.vm.backend !== 'nextgen') throw new Error('The selected NextGen VM is unavailable.')
          for (const [id, draft] of selected) {
            update({ stage: 'saving', message: 'Staging reviewed ' + id + ' settings…' })
            writesAttempted = true
            await draft.apply()
            saved.push(id)
          }
          const stagedMessage = managed
            ? 'Settings staged. They will deploy the next time the maps start.'
            : 'Settings staged. Enable DST configuration management to deploy them at startup.'
          update({ message: saved.length ? stagedMessage : 'No new settings to stage.' })
          return
        }
        if (!current.vm?.running || !['running', 'stopped'].includes(current.bg?.state ?? '')) throw new Error('Wait until the battlegroup is running or fully stopped, then review again.')
        if (current.bg?.state !== 'stopped' || current.bg.gameServers?.length !== 0) {
          update({ stage: 'stopping', message: 'Requesting battlegroup shutdown…' })
          try {
            await withOnlinePlayerGuard(force => api(`/api/commands/run/stop${force ? '?force=true' : ''}`, { method: 'POST' }))
          } catch (failure) {
            if (nextGen && failure instanceof Error && failure.message.includes('Maps did not stop cleanly')) {
              const retry = selected.length ? ' Review your edits and choose Save for next restart to save without another stop.' : ''
              throw new Error(`No settings were saved. ${failure.message} Check Server Overview. If the gateway is stopped and no maps are running, use Management & Recovery → Battlegroup → Start Battlegroup.${retry}`, { cause: failure })
            }
            throw failure
          }
          stoppedForApply = true
          update({ stage: 'stopping', message: 'Confirming battlegroup shutdown with the server…' })
          const deadline = Date.now() + 180_000
          while (current.bg?.state !== 'stopped' || current.bg.gameServers?.length !== 0) {
            if (Date.now() > deadline) throw new Error('Timed out waiting for every map server to stop. No settings were saved. Check Server Overview before retrying.')
            await new Promise<void>(resolve => window.setTimeout(resolve, 1000))
            current = await readApplyStatus()
            if (!current.vm?.running) throw new Error('The server became unavailable. No further settings were saved.')
          }
        }
        update({ stage: 'checking', message: 'Battlegroup stopped. Checking the reviewed settings before saving…' })
        // Recheck the files after stopping, before the first write. Never replace a
        // manual edit with an older form snapshot.
        for (const [, draft] of selected) await draft.validate?.()
        for (const [id, draft] of selected) {
          update({ stage: 'saving', message: `Battlegroup stopped. Saving reviewed ${id} settings…` })
          writesAttempted = true
          const result = await draft.apply()
          if (result) landsraadGoalAfterStart = result.landsraadGoalAfterStart
          saved.push(id)
        }
        if (managed && startAfterApply) {
          update({ stage: 'starting', message: 'Settings saved. Applying configuration and starting the battlegroup…' })
          const result = await withOnlinePlayerGuard(force => api<{ message: string }>(`/api/gameconfig/reload-pods${force ? '?force=true' : ''}`, {
            method: 'POST', body: JSON.stringify({ startStopped: true, landsraadGoalAfterStart }),
          }))
        update({ message: `${saved.length ? 'Reviewed settings saved. ' : ''}${result.message} Check Server Overview for readiness.` })
      } else {
        const stoppedMessage = managed
          ? 'Reviewed settings saved. The battlegroup remains stopped; use Save settings with Start afterward when ready.'
          : 'Settings saved to files only. DST management is off; deployment remains under your manual control. The battlegroup remains stopped.'
        update({ message: saved.length ? stoppedMessage : 'The existing settings files are ready. The battlegroup remains stopped.' })
      }
      try { await forceRefresh() } catch { update({ error: 'The apply sequence finished, but status refresh failed. Check Server Overview for readiness.' }) }
    } catch (e) {
      if (e instanceof PlayerGuardCancelledError) update({ message: saved.length ? 'Reviewed changes saved; server start was cancelled. The battlegroup remains stopped.' : 'Apply cancelled. No settings were saved.' })
      else { update({ message: null, error: `${e instanceof Error ? e.message : String(e)}${saved.length ? ` Already saved: ${saved.join(', ')}.` : ''}${writesAttempted ? ' Some file writes may have completed. The battlegroup was not started. Refresh affected files and review the remaining changes before retrying.' : stoppedForApply ? ' The stop command was sent; no settings were saved. Check Server Overview.' : ''}` }) }
    }
    })
  }
  const stopRefreshInFlight = useRef(false)
  const vmRunning = status?.vm?.running === true
  const nextGen = status?.vm?.backend === 'nextgen'
  const stageNextGen = nextGen && (!managed || !startAfterApply)
  const bgState = status?.bg?.state ?? 'unknown'
  const serverPodCount = status?.bg?.gameServers?.length ?? null
  const fullyStopped = bgState === 'stopped' && serverPodCount === 0
  const canStop = !settingsLocked && !launchingStop && !launchingStart && !stopRequested && !startRequested
  const settingsRefreshKey = `${bgState}:${serverPodCount ?? 'unknown'}`
  const canStart = !settingsLocked
    && !settingsBusy
    && !tankSetupBusy
    && !launchingStop
    && !launchingStart
    && !startRequested
  const handleSettingsActionStateChange = useCallback((busy: boolean) => {
    setSettingsBusy(busy)
  }, [])

  useEffect(() => {
    if (!nextGen || new URLSearchParams(search).get('review') !== 'apply' || !vmRunning || !summary.ready || applying || tankSetupBusy) return
    navigate('/server-settings', { replace: true })
    void review()
  }, [applying, navigate, nextGen, review, search, summary.ready, tankSetupBusy, vmRunning])

  useEffect(() => {
    if (fullyStopped && stopRequested) {
      setStopRequested(false)
      setStopError(null)
      setStopMessage('Battlegroup stopped. Reviewed server settings can now be saved.')
    }
  }, [fullyStopped, stopRequested])

  useEffect(() => {
    if (!stopRequested || fullyStopped) return
    if (!vmRunning || !['running', 'stopping', 'stopped'].includes(bgState)) {
      setStopRequested(false)
      setStopError(`Stop launched, but status polling ended because the battlegroup is ${vmRunning ? bgState : 'unavailable'}. Check the console for authoritative progress.`)
      return
    }
    let cancelled = false
    let timer: number
    const refreshUntilFullyStopped = async () => {
      if (stopRefreshInFlight.current) {
        if (!cancelled) timer = window.setTimeout(() => void refreshUntilFullyStopped(), 1000)
        return
      }
      stopRefreshInFlight.current = true
      try {
        await forceRefresh()
      } catch (e) {
        setStopError(`Stop launched, but status refresh failed: ${e instanceof Error ? e.message : String(e)}`)
      } finally {
        stopRefreshInFlight.current = false
        if (!cancelled) timer = window.setTimeout(() => void refreshUntilFullyStopped(), 1000)
      }
    }
    timer = window.setTimeout(() => void refreshUntilFullyStopped(), 1000)
    return () => {
      cancelled = true
      window.clearTimeout(timer)
    }
  }, [bgState, forceRefresh, fullyStopped, stopRequested, vmRunning])

  useEffect(() => {
    if (bgState === 'running' && startRequested) {
      setStartRequested(false)
      setStopMessage('Battlegroup reports running. Check Server Overview for map readiness.')
    }
  }, [bgState, startRequested])

  useEffect(() => {
    if (!startRequested || bgState === 'running') return
    let cancelled = false
    let timer: number
    const refreshUntilRunning = async () => {
      try {
        await forceRefresh()
      } catch (e) {
        setStopError(`Start launched, but status refresh failed: ${e instanceof Error ? e.message : String(e)}`)
      } finally {
        if (!cancelled) timer = window.setTimeout(() => void refreshUntilRunning(), 1000)
      }
    }
    timer = window.setTimeout(() => void refreshUntilRunning(), 1000)
    return () => {
      cancelled = true
      window.clearTimeout(timer)
    }
  }, [bgState, forceRefresh, startRequested])

  const stopBattlegroup = async () => {
    if (!canStop) return
    clearSettingsApplyResult()
    setLaunchingStop(true)
    setStopError(null)
    setStopMessage(null)
    try {
      await withOnlinePlayerGuard(force =>
        api<LaunchResult>(`/api/commands/run/stop${force ? '?force=true' : ''}`, { method: 'POST' }),
      )
      setStopRequested(true)
      setStopMessage('Stop launched. Settings can be saved after the battlegroup is fully stopped and all server pods exit.')
      stopRefreshInFlight.current = true
      try {
        await forceRefresh()
      } catch (e) {
        setStopError(`Stop launched, but status refresh failed: ${e instanceof Error ? e.message : String(e)}`)
      } finally {
        stopRefreshInFlight.current = false
      }
    } catch (e) {
      if (e instanceof PlayerGuardCancelledError) return
      setStopError(`Stop failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setLaunchingStop(false)
    }
  }

  const startBattlegroup = async () => {
    if (!canStart) return
    clearSettingsApplyResult()
    setLaunchingStart(true)
    setStopError(null)
    setStopMessage(null)
    try {
      await api<LaunchResult>('/api/commands/run/start', { method: 'POST' })
      setStartRequested(true)
      setStopMessage('Start launched. Waiting for the battlegroup to report running.')
      try {
        await forceRefresh()
      } catch (e) {
        setStopError(`Start launched, but status refresh failed: ${e instanceof Error ? e.message : String(e)}`)
      }
    } catch (e) {
      setStopError(`Start failed: ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setLaunchingStart(false)
    }
  }

  const stopLabel = launchingStop
    ? 'Launching stop…'
    : stopRequested || bgState === 'stopping'
      ? 'Stopping battlegroup…'
      : bgState === 'starting'
        ? 'Battlegroup starting…'
        : bgState === 'updating'
          ? 'Battlegroup updating…'
          : 'Stop Battlegroup'

  const reviewDescription = stageNextGen
    ? managed
      ? 'Save the reviewed files without starting or stopping the battlegroup.'
      : 'Save the files without restarting. Enable DST configuration management to deploy them at startup.'
    : managed
      ? nextGen && fullyStopped
        ? 'Save the reviewed settings and start the stopped battlegroup.'
        : 'DST will stop every map, save the reviewed settings and start the battlegroup. Connected players will disconnect.'
      : 'DST will stop the battlegroup and save the files. Configuration management stays off.'
  const confirmLabel = managed && startAfterApply
    ? summary.changes.length ? 'Save & start battlegroup' : 'Apply saved settings & start battlegroup'
    : stageNextGen ? 'Save for next restart' : 'Save files; leave stopped'

  return (
    <div className={stopMessage || stopError ? 'wr-shell [&_[data-section-nav-id]]:scroll-mt-80' : 'wr-shell [&_[data-section-nav-id]]:scroll-mt-48'} onWheelCapture={event => {
      const input = event.target instanceof Element ? event.target.closest('input[type="number"], input[type="range"]') : null
      if (input instanceof HTMLInputElement && input === document.activeElement
        && input.dataset.settingsFineWheel !== 'true') input.blur()
    }}>
      <div className="wr-heading flex-wrap" role={mapOnly ? undefined : 'region'} aria-label={mapOnly ? undefined : 'Settings actions'}>
        <h2>Server Settings</h2>
        <div ref={setMapActions} hidden={!mapOnly} />
        {!mapOnly && (
          <button className="btn-primary" type="button" disabled={!vmRunning || !summary.ready || settingsLocked || launchingStart || launchingStop || stopRequested || startRequested || tankSetupBusy} onClick={() => void review()}>{applying ? 'Applying settings…' : checkingReview ? 'Checking settings…' : summary.changes.length ? 'Save settings' : 'Apply saved settings'}{summary.changes.length > 0 ? ` (${summary.changes.length})` : ''}</button>
        )}
          {stopError && (
            <div className="flex w-full min-w-0 items-start gap-2 rounded-lg border border-danger/40 bg-danger/10 p-3 text-sm text-danger" role="alert">
              <Icon name="AlertCircle" size={14} className="mt-0.5 shrink-0" /><span className="min-w-0 break-words">{stopError}</span>
            </div>
          )}
          {stopMessage && (
            <div className="flex w-full min-w-0 items-start gap-2 rounded-lg border border-success/40 bg-success/10 p-3 text-sm text-success" role="status">
              <Icon name={applying ? 'Loader2' : 'CheckCircle2'} size={14} className={applying ? 'mt-0.5 shrink-0 animate-spin' : 'mt-0.5 shrink-0'} /><span className="min-w-0 break-words">{stopMessage}</span>
            </div>
          )}
      </div>
      <SettingsSections sections={['official','advanced','client','tools','maintenance','files']} active={section}
        disabled={settingsLocked} onChange={value => { setPlayerFile(undefined); setSection(value) }} />
      <div>
      <SettingsApplyContext.Provider value={{ register, review: () => void review(), locked: settingsLocked }}>
      <fieldset disabled={settingsLocked} className="min-w-0">
      <div hidden={section !== 'maintenance'}>
        <SettingsTools label="Management & Recovery" items={[
          { name: 'Battlegroup', hint: 'Start or stop all maps and check their current state.', icon: 'Power', panel: <>
      <div className="card mb-4 flex flex-wrap items-center justify-between gap-3 border-warning/30 p-4">
        <div className="min-w-0">
          <div className="text-sm font-semibold text-text">Manual battlegroup stop</div>
          <div className="mt-1 text-xs text-text-muted">
            Current state: <span className="font-mono">{bgState}</span>
            {serverPodCount !== null ? ` · ${serverPodCount} server pod${serverPodCount === 1 ? '' : 's'}` : ''}
          </div>
        </div>
        <div className="flex items-center gap-2">
          <span className="pill-info"><Icon name="SquareTerminal" size={10} /> Console</span>
          <button
            type="button"
            className="btn-danger"
            disabled={!canStop}
            onClick={() => void stopBattlegroup()}
            title={canStop
              ? 'Stop the battlegroup using DST’s guarded stop command'
              : `Stop is unavailable while the battlegroup is ${bgState}`}
          >
            <Icon
              name={launchingStop || stopRequested || bgState === 'stopping' ? 'Loader2' : 'Square'}
              size={14}
              className={launchingStop || stopRequested || bgState === 'stopping' ? 'animate-spin' : ''}
            />
            {stopLabel}
          </button>
        </div>
      </div>
      <div className="card mb-4 flex flex-wrap items-center justify-between gap-3 border-success/30 p-4">
        <div className="min-w-0">
          <div className="text-sm font-semibold text-text">Start battlegroup</div>
          <div className="mt-1 text-xs text-text-muted">
            Start uses DST’s existing command and reports its authoritative availability response.
          </div>
        </div>
        <div className="flex items-center gap-2">
          <span className="pill-info"><Icon name="SquareTerminal" size={10} /> Console</span>
          <button
            type="button"
            className="btn-primary"
            disabled={!canStart}
            onClick={() => void startBattlegroup()}
            title={settingsBusy
              ? 'Wait for the current settings action to finish'
              : 'Start the battlegroup using DST’s existing start command'}
          >
            <Icon
              name={launchingStart || startRequested ? 'Loader2' : 'Play'}
              size={14}
              className={launchingStart || startRequested ? 'animate-spin' : ''}
            />
            {launchingStart
              ? 'Launching start…'
              : startRequested
                ? 'Starting battlegroup…'
                : 'Start Battlegroup'}
          </button>
        </div>
      </div>
          </> },
          { name: 'INI backups', hint: 'Review saved server files and recovery options.', icon: 'Archive', panel: <ServerIniBackups vmRunning={vmRunning} /> },
          { name: 'Startup sync', hint: 'Choose which settings DST applies at startup.', icon: 'RefreshCw', panel: <StartupSettingsSync onBusyChange={setTankSetupBusy} /> },
          { name: 'Regis tank', hint: 'Manage tank setup and recovery.', icon: 'Settings', panel: <RegisTankSetup vmRunning={vmRunning} stopped={fullyStopped} onBusyChange={setTankSetupBusy} /> },
        ]} />
      </div>
      <OfficialRetailServerSettingsCard showFile={false} vmRunning={vmRunning}
        statusRefreshKey={settingsRefreshKey} onActionStateChange={handleSettingsActionStateChange}>
        {custom => <GameConfig embedded playerFile={playerFile} section={section === 'client' ? 'client' : section === 'tools' ? 'tools' : 'advanced'} showFile={section === 'client'}>
          {game => <>
            <div hidden={section !== 'official' && section !== 'advanced'}>
              <WindowsPerMapSettings actions={mapOnly ? mapActions : null} target={mapTarget} onTargetChange={setMapTarget} disabled={settingsLocked}>
                {map => <GameplaySettings onPlayerFile={file => { setPlayerFile(file); setSection('client') }} custom={custom} game={game} map={map} world={section === 'official'} onWorld={world => setSection(world ? 'official' : 'advanced')} />}
              </WindowsPerMapSettings>
            </div>
            <div hidden={section !== 'files'}>
              <SettingsTools label="File Tools" items={[
                { name: 'Server INI files', hint: 'Initialize, refresh or back up UserGame.ini and UserEngine.ini. View backups and discard unsaved file edits.', icon: 'FileText', panel: game.panels?.files },
                { name: 'Network and server identity', hint: 'Manage ports and the server login password.', icon: 'Server', panel: <div className="grid gap-3">
                  {game.schema?.flatMap(group => group.fields.filter(field => ['Network','Server Identity'].includes(group.category) || field.group === 'Server & Session').map(field => game.complex(field)))}
                </div> },
                { name: 'Advanced settings', hint: 'Search individual console variables and inspect game defaults.', icon: 'FlaskConical', panel: <button type="button" className="btn-secondary" onClick={() => navigate('/experimental')}>Open Experimental Lab</button> },
              ]} />
            </div>
            <div hidden={section !== 'tools'}>
              <SettingsTools label="Specialized Controls" items={[
                { name: 'Base protection', hint: 'Manage base backup protection.', icon: 'Shield', panel: game.panels?.protection },
                { name: 'Deep Desert PvP', hint: 'Choose which running Deep Desert partitions allow player combat.', icon: 'Swords', panel: game.panels?.pvp },
                { name: 'Landclaim timer', hint: 'Set the landclaim duration and review the local file change.', icon: 'Timer', panel: game.panels?.timer },
                { name: 'Server name and password', hint: 'Rename the world or set the login password for all sietches.', icon: 'Server', panel: <><button type="button" className="btn-secondary mb-3" onClick={() => navigate('/sietches')}>Map instances and sietch names</button>{game.panels?.name}
                  {game.schema?.flatMap(group => group.fields.filter(field => field.key === 'Bgd.ServerLoginPassword').map(field =>
                    <div className="card mt-3 p-4" key={field.key}>
                      {game.complex(field)}
                      <p className="mt-2 text-sm text-text-muted">Use Save settings above to apply the password at the next battlegroup start. Renaming alone leaves the password unchanged.</p>
                    </div>))}
                </> },
                { name: 'Time of day', hint: 'Choose a natural cycle, Dew Harvest or a custom time for each supported map.', icon: 'Sun', panel: game.panels?.time },
              ]} />
            </div>
          </>}
        </GameConfig>}
      </OfficialRetailServerSettingsCard>
      </fieldset>
      </SettingsApplyContext.Provider>
      </div>
      {reviewOpen && <ConfirmationModal title={summary.changes.length ? 'Review server settings' : 'Apply saved server settings'}
        description={reviewDescription} confirmLabel={confirmLabel} onCancel={() => setReviewOpen(false)} onConfirm={() => void applyReviewed()}>
        <div className="space-y-3 text-sm">
          {summary.changes.length === 0 && <p>{managed ? 'The server files are already saved. This applies that saved configuration, including changes saved by specialized controls such as the land-claim timer.' : 'There are no new field edits to save. Existing server files remain in place; deployment is under your manual control.'}</p>}
          {summary.changes.map((change, index) => <div key={index} className="border-b border-border pb-2"><strong>{change.label}</strong><div className="text-xs text-text-muted">{change.target}</div><div className="break-all font-mono text-xs">{change.before || '(unset)'} → {change.after || '(unset)'}</div></div>)}
          {managed && nextGen && summary.changes.length > 0 && <fieldset className="space-y-2">
            <legend className="font-semibold">When should these settings take effect?</legend>
            <label className="flex gap-2"><input type="radio" name="applyTiming" checked={startAfterApply}
              onChange={() => setStartAfterApply(true)} />{fullyStopped ? 'Save and start the battlegroup now' : 'Save and restart the battlegroup now'}</label>
            <label className="flex gap-2"><input type="radio" name="applyTiming" checked={!startAfterApply}
              onChange={() => setStartAfterApply(false)} />Save for next restart</label>
          </fieldset>}
          {managed && !nextGen && <label className="flex gap-2"><input type="checkbox" checked={startAfterApply} onChange={e => setStartAfterApply(e.target.checked)} />Start afterward and deploy saved server settings</label>}
          <p className="text-xs text-text-muted">Unchanged values and other players’ files are preserved.</p>
        </div>
      </ConfirmationModal>}
    </div>
  )
}
