import { useCallback, useEffect, useRef, useState } from 'react'
import { api, authenticatedApiNavigation } from '../../api/client'
import { CollapsibleCard } from '../../components/CollapsibleCard'
import { desktopServerTarget, desktopTargetCookieName } from '../../util/viewer'
import { pickLocalFile } from '../../util/pathPicker'

type Target = { configured: false } | {
  configured: true
  name: string
  endpoint: string
  worldId: string
  control: boolean
  reachable?: boolean
  reconnectAvailable?: boolean
  issue?: string
  hostKey?: string
  keyPath?: string
  lanHost?: string
  vmMac?: string
  switchName?: string
  playerAccess?: { publicAddress: string; mapUdpPorts: string }
}

type Provision = {
  phase: string
  local?: boolean
  lanHost?: string
  error?: string
  guestStage?: string
  guestPercent?: number | null
  moveWorldId?: string
  pairing?: { endpoint: string; worldId: string; hostKey: string }
}

const installPhase: Record<string, string> = {
  starting: 'Starting installation',
  preparing: 'Preparing Ubuntu and the SSH identity',
  downloading: 'Downloading Ubuntu from Canonical',
  converting: 'Preparing the Hyper-V disk',
  copying: 'Copying Ubuntu to the Hyper-V server',
  'creating-vm': 'Creating the NextGen VM',
  'starting-ubuntu': 'Starting Ubuntu',
  'setting-up-guest': 'Connecting to the new NextGen VM',
}

const guestInstallStage: Record<string, string> = {
  packages: 'Installing Ubuntu packages and SteamCMD',
  network: 'Checking the Ubuntu network address',
  configuration: 'Preparing the world configuration',
  preallocating: 'Reserving disk space for the Funcom server files',
  downloading: 'Downloading the Funcom server files',
  verifying: 'Verifying the Funcom server files',
  committing: 'Writing the Funcom server files to disk',
  images: 'Installing the server images',
  database: 'Creating the world database',
  'receiving-backup': 'Transferring the world backup',
  'restoring-world': 'Restoring the world and verifying player data',
  pairing: 'Preparing to connect DST to the new world',
}

type LocalGuest = {
  found: boolean
  addresses: string[]
  name?: string
  state?: string
  switchName?: string
  switches?: string[]
  drives?: { drive: string; freeGB: number }[]
  issue?: string
  prerequisites?: { missing: string[] }
}

type ConnectionCheck = {
  configuredAddress: string
  detectedAddress: string
  repairAddress: string
  summary: string
  maps: { map: string; gameReady: boolean | null }[]
}

const input = 'rounded-lg border border-border bg-surface-2 px-3 py-2 text-sm text-text'

function SwitchHint({ name }: { name: string }) {
  return <p className="text-sm text-text-muted">
    {name === 'Default Switch'
      ? 'Default Switch shares this PC’s network through NAT. For a physical LAN or VLAN, choose an external switch connected to that network.'
      : 'For a physical LAN or VLAN, use an external switch connected to that network. Check the VM adapter’s VLAN in Hyper-V Manager.'}
  </p>
}

export function NextGenStatusCard({ setup = false }: { setup?: boolean } = {}) {
  const [target, setTarget] = useState<Target | null>(null)
  const [connectionAttempt, setConnectionAttempt] = useState(0)
  const [requestedInstall, setRequestedInstall] = useState(false)
  const [mode, setMode] = useState(setup || desktopServerTarget()?.startsWith('sh-') ||
    new URLSearchParams(window.location.search).get('backend') === 'nextgen' ? 'nextgen' : 'hyperv')
  const [endpoint, setEndpoint] = useState('')
  const [worldId, setWorldId] = useState('')
  const [hostKey, setHostKey] = useState('')
  const [keyPath, setKeyPath] = useState('')
  const [managedKey, setManagedKey] = useState(false)
  const [showHostKey, setShowHostKey] = useState(false)
  const [preparingKey, setPreparingKey] = useState(false)
  const [manual, setManual] = useState(false)
  const [editing, setEditing] = useState(false)
  const [location, setLocation] = useState<'local' | 'lan'>('local')
  const [lanHost, setLanHost] = useState('')
  const [lanUser, setLanUser] = useState('')
  const [lanPassword, setLanPassword] = useState('')
  const [destinationDrive, setDestinationDrive] = useState('')
  const [localGuest, setLocalGuest] = useState<LocalGuest | null>(null)
  const [discovering, setDiscovering] = useState(false)
  const [preparingWindows, setPreparingWindows] = useState(false)
  const [windowsRestartRequired, setWindowsRestartRequired] = useState(false)
  const [configurationPath, setConfigurationPath] = useState('')
  const [startAfterImport, setStartAfterImport] = useState(false)
  const [importSwitch, setImportSwitch] = useState('Default Switch')
  const [importing, setImporting] = useState(false)
  const [useExport, setUseExport] = useState(false)
  const [serverToken, setServerToken] = useState('')
  const [moveWorld, setMoveWorld] = useState(false)
  const [move, setMove] = useState({
    backupPath: '', worldId: '', tokenIndex: '', name: '', region: 'North America', sourceOffline: false,
  })
  const [choosingBackup, setChoosingBackup] = useState(false)
  const [provision, setProvision] = useState<Provision | null>(null)
  const [startingInstall, setStartingInstall] = useState(false)
  const [finishingInstall, setFinishingInstall] = useState(false)
  const automaticPairing = useRef<string | undefined>(undefined)
  const installRunning = startingInstall || finishingInstall || !!(provision && installPhase[provision.phase])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [findingSaved, setFindingSaved] = useState(false)
  const [accessMode, setAccessMode] = useState<'private' | 'public'>('private')
  const [publicAddress, setPublicAddress] = useState('')
  const [ddnsHostname, setDdnsHostname] = useState('')
  const [resolvingHostname, setResolvingHostname] = useState(false)
  const [savingAccess, setSavingAccess] = useState(false)
  const [accessError, setAccessError] = useState('')
  const [accessNotice, setAccessNotice] = useState('')
  const [checkingConnection, setCheckingConnection] = useState(false)
  const [checkResult, setCheckResult] = useState<{ worldId: string; result: ConnectionCheck } | null>(null)
  const [checkError, setCheckError] = useState('')
  const [detection, setDetection] = useState<'idle' | 'detecting' | 'failed'>('idle')
  const editedPublicAddress = useRef(false)

  const savedPublicAddress = target?.configured ? target.playerAccess?.publicAddress : undefined
  const pairedWorld = target?.configured ? target.worldId : undefined
  const ddnsKey = pairedWorld ? `dst.nextgen.ddns.${pairedWorld}` : ''
  useEffect(() => {
    setDdnsHostname(ddnsKey ? localStorage.getItem(ddnsKey) ?? '' : '')
  }, [ddnsKey])
  const connectionCheck = checkResult?.worldId === pairedWorld ? checkResult?.result : undefined
  const canDetectPublicAddress = target?.configured && !!target.playerAccess && target.reachable !== false
  useEffect(() => {
    editedPublicAddress.current = false
    setAccessMode(savedPublicAddress ? 'public' : 'private')
    setPublicAddress(savedPublicAddress ?? '')
    setDetection('idle')
    setAccessError('')
    setCheckResult(null)
    setCheckError('')
  }, [pairedWorld, savedPublicAddress])

  // A completed installation can outlive the page. Wait for the saved connection
  // before treating this as a new setup, even if provisioning would respond first.
  const showPairing = mode === 'nextgen' && (editing || (target !== null && (!target.configured || !target.control)))
  const provisionMatchesLocation = provision && (location === 'local'
    ? provision.local === true
    : provision.local !== true && provision.lanHost === lanHost.trim())
  const canCreateGuest = localGuest && (!localGuest.found || provision?.phase === 'error'
    || (setup && location === 'local' && localGuest.name === 'DST-NextGen-Lab' && localGuest.state === 'Off'))

  useEffect(() => {
    if (!showPairing || location !== 'local') return
    const controller = new AbortController()
    setDiscovering(true)
    void api<LocalGuest>('/api/setup/nextgen/local-vm', { signal: controller.signal })
      .then(result => {
        if (controller.signal.aborted) return
        setLocalGuest(result)
        setImportSwitch(current => result.switches?.includes(current) ? current : result.switches?.[0] ?? '')
        if (result.addresses.length === 1) setEndpoint(result.addresses[0])
      })
      .catch(failure => {
        if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : String(failure))
      })
      .finally(() => { if (!controller.signal.aborted) setDiscovering(false) })
    return () => controller.abort()
  }, [showPairing, location])

  useEffect(() => {
    if (mode !== 'nextgen' || !pairedWorld || !canDetectPublicAddress || showPairing || accessMode !== 'public' ||
        savedPublicAddress || publicAddress || editedPublicAddress.current) return
    const controller = new AbortController()
    setDetection('detecting')
    api<{ publicAddress: string }>('/api/setup/nextgen/public-address?world=' + encodeURIComponent(pairedWorld), {
      signal: controller.signal,
    }).then(result => {
      if (controller.signal.aborted || editedPublicAddress.current) return
      setPublicAddress(result.publicAddress)
      setDetection('idle')
    }).catch(() => {
      if (!controller.signal.aborted && !editedPublicAddress.current) setDetection('failed')
    })
    return () => controller.abort()
  }, [mode, pairedWorld, canDetectPublicAddress, showPairing, accessMode, savedPublicAddress, publicAddress])

  useEffect(() => {
    if (mode !== 'nextgen') return
    const controller = new AbortController()
    api<Target>('/api/setup/nextgen/connection', { signal: controller.signal }).then(result => {
      if (controller.signal.aborted) return
      setTarget(result)
      if (result.configured) {
        if (result.lanHost) {
          setLocation('lan')
          setLanHost(result.lanHost)
        }
        setEndpoint(current => current || result.endpoint)
        setWorldId(current => current || result.worldId)
        setHostKey(current => current || result.hostKey || '')
        setKeyPath(current => current || result.keyPath || '')
      }
    }).catch((failure: unknown) => {
      if (!controller.signal.aborted) setError(failure instanceof Error ? failure.message : String(failure))
    })
    return () => controller.abort()
  }, [mode, connectionAttempt])

  useEffect(() => {
    if (mode !== 'nextgen' || editing || busy || !target?.configured || target.reachable !== false) return
    const controller = new AbortController()
    let timeout: number | undefined
    async function refresh() {
      try {
        const current = await api<Target>('/api/setup/nextgen/connection', { signal: controller.signal })
        if (controller.signal.aborted) return
        const refreshed = current.configured && current.reconnectAvailable
          ? await api<Target>('/api/setup/nextgen/reconnect', { method: 'POST', signal: controller.signal })
          : current
        if (!controller.signal.aborted) setTarget(refreshed)
      } catch {
        // Keep the last observation visible until the next read succeeds.
      }
      if (!controller.signal.aborted) timeout = window.setTimeout(() => void refresh(), 4000)
    }
    timeout = window.setTimeout(() => void refresh(), 4000)
    return () => { controller.abort(); window.clearTimeout(timeout) }
  }, [mode, editing, busy, target?.configured, target?.configured ? target.reachable : undefined])

  async function findSavedTarget() {
    setFindingSaved(true)
    setError('')
    try { setTarget(await api<Target>('/api/setup/nextgen/reconnect', { method: 'POST' })) }
    catch (failure) { setError(failure instanceof Error ? failure.message : String(failure)) }
    finally { setFindingSaved(false) }
  }

  async function savePlayerAccess() {
    if (!target?.configured || savingAccess) return
    setAccessError('')
    setSavingAccess(true)
    setAccessNotice('')
    setError('')
    try {
      const result = await api<{ publicAddress: string; restarted: boolean }>('/api/setup/nextgen/player-access', {
        method: 'PUT',
        body: JSON.stringify({ worldId: target.worldId, publicAddress: accessMode === 'public' ? publicAddress.trim() : '' }),
      })
      setTarget(current => current?.configured && current.worldId === target.worldId && current.playerAccess
        ? { ...current, playerAccess: { ...current.playerAccess, publicAddress: result.publicAddress } }
        : current)
      if (ddnsKey && accessMode === 'public' && ddnsHostname.trim()) {
        localStorage.setItem(ddnsKey, ddnsHostname.trim())
      }
      setAccessNotice(result.restarted
        ? 'Player access saved. The battlegroup is starting with the new settings.'
        : 'Player access saved. These settings will apply when the battlegroup starts.')
    } catch (failure) {
      setAccessError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setSavingAccess(false)
    }
  }

  async function resolveHostname() {
    setAccessError('')
    setResolvingHostname(true)
    setError('')
    setAccessNotice('')
    try {
      const result = await api<{ hostname: string; publicIp: string; candidates: string[] }>('/api/public-ip/resolve', {
        method: 'POST', body: JSON.stringify({ hostname: ddnsHostname.trim() }),
      })
      if (result.candidates.length > 1) {
        setAccessError('This hostname has multiple public IPv4 addresses. Enter the address that forwards to this VM.')
        return
      }
      editedPublicAddress.current = true
      setDdnsHostname(result.hostname)
      setPublicAddress(result.publicIp)
      setDetection('idle')
      setAccessNotice('Public IP filled from the hostname. Save Player Access to apply it.')
    } catch (failure) {
      setAccessError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setResolvingHostname(false)
    }
  }

  async function runConnectionCheck() {
    if (!pairedWorld || checkingConnection) return
    setCheckingConnection(true)
    setCheckError('')
    setCheckResult(null)
    try {
      const result = await api<ConnectionCheck>('/api/setup/nextgen/p34?world=' + encodeURIComponent(pairedWorld))
      setCheckResult({ worldId: pairedWorld, result })
    } catch (failure) {
      setCheckError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setCheckingConnection(false)
    }
  }

  async function discoverLocalGuest() {
    setDiscovering(true)
    setError('')
    try {
      const result = location === 'lan'
        ? await api<LocalGuest>('/api/setup/nextgen/lan-host', {
            method: 'POST', body: JSON.stringify({ lanHost: lanHost.trim(), user: lanUser.trim(), password: lanPassword }),
          })
        : await api<LocalGuest>('/api/setup/nextgen/local-vm')
      setLanPassword('')
      setLanUser('')
      setDestinationDrive(result.drives?.[0]?.drive || '')
      setLocalGuest(result)
      if (result.switches?.length && !result.switches.includes(importSwitch)) setImportSwitch(result.switches[0])
      if (result.addresses.length === 1) setEndpoint(result.addresses[0])
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setDiscovering(false)
    }
  }

  async function prepareWindows() {
    setPreparingWindows(true)
    setError('')
    try {
      const result = await api<{ restartRequired: boolean; localGuest: LocalGuest | null }>(
        '/api/setup/nextgen/windows-prerequisites', { method: 'POST', body: JSON.stringify({ location }) })
      setWindowsRestartRequired(result.restartRequired)
      const guest = result.localGuest
      if (guest) {
        setLocalGuest(guest)
        setImportSwitch(current => guest.switches?.includes(current) ? current : guest.switches?.[0] ?? '')
        if (guest.addresses.length === 1) setEndpoint(guest.addresses[0])
      } else if (!result.restartRequired) {
        await discoverLocalGuest()
      }
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setPreparingWindows(false)
    }
  }

  async function downloadGuestBundle() {
    setPreparingKey(true)
    setError('')
    try {
      await api('/api/setup/nextgen/pairing-key', { method: 'POST' })
      window.location.assign(authenticatedApiNavigation('/api/setup/nextgen/guest-bundle'))
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setPreparingKey(false)
    }
  }

  async function importPairingFile(file: File) {
    setError('')
    try {
      if (file.size > 4096) throw new Error('Choose the DST NextGen pairing file generated on the VM.')
      const data = JSON.parse(await file.text())
      if (data?.version !== 1 || typeof data.endpoint !== 'string' || !/^\d{1,3}(\.\d{1,3}){3}$/.test(data.endpoint) ||
          typeof data.worldId !== 'string' || !/^sh-[a-f0-9]+-[a-z]{6}$/.test(data.worldId) ||
          typeof data.hostKey !== 'string' || !/^ssh-ed25519 [A-Za-z0-9+/]{68}$/.test(data.hostKey)) {
        throw new Error('Choose the dst-nextgen-pairing.json file generated on your VM.')
      }
      setEndpoint(data.endpoint)
      setWorldId(data.worldId)
      setHostKey(data.hostKey)
      setManagedKey(data.managedKey === true)
      setKeyPath('')
    } catch (failure) {
      setError(failure instanceof SyntaxError ? 'The NextGen pairing file could not be read.' : String(failure instanceof Error ? failure.message : failure))
    }
  }

  useEffect(() => {
    if ((location === 'lan' && !lanHost.trim()) || !showPairing || startingInstall) return
    const controller = new AbortController()
    let timer: number | undefined
    async function check() {
      try {
        const result = await api<Provision>('/api/setup/nextgen/provision', { signal: controller.signal })
        if (controller.signal.aborted) return
        const matches = location === 'local'
          ? result.local === true
          : result.local !== true && result.lanHost === lanHost.trim()
        setProvision(matches ? result : null)
      } catch (failure) {
        if (!controller.signal.aborted && startingInstall) setError(failure instanceof Error ? failure.message : String(failure))
      }
      if (!controller.signal.aborted) timer = window.setTimeout(() => void check(), 2200)
    }
    void check()
    return () => { controller.abort(); window.clearTimeout(timer) }
  }, [location, lanHost, showPairing, startingInstall])

  const completeProvision = useCallback(async (result: Provision) => {
    if (!result.pairing || (!result.local && !result.lanHost)) return
    setFinishingInstall(true)
    setError('')
    try {
      const verified = await api<Target>('/api/setup/nextgen/profile', {
        method: 'PUT', body: JSON.stringify({ ...result.pairing, lanHost: result.local ? undefined : result.lanHost, managedKey: true }),
      })
      if (!verified.configured || verified.worldId !== result.pairing.worldId) throw new Error('DST could not verify the new world.')
      await api('/api/setup/nextgen/backend', { method: 'PUT', body: JSON.stringify({ target: verified.worldId }) })
      document.cookie = desktopTargetCookieName() + '=' + verified.worldId + '; Path=/; Max-Age=31536000; SameSite=Strict'
      if (setup) window.location.assign('/')
      else window.location.reload()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
      setFinishingInstall(false)
    }
  }, [setup])

  useEffect(() => {
    const readyWorld = provision?.phase === 'ready' ? provision.pairing?.worldId : undefined
    if ((requestedInstall || target?.configured === false) && readyWorld && automaticPairing.current !== readyWorld &&
        provision && provisionMatchesLocation && showPairing) {
      automaticPairing.current = readyWorld
      void completeProvision(provision)
    }
  }, [completeProvision, provision, provisionMatchesLocation, showPairing, requestedInstall, target?.configured])

  async function chooseWorldBackup() {
    setChoosingBackup(true)
    setError('')
    try {
      const backupPath = await pickLocalFile({
        description: 'Choose the exported world backup',
        filter: 'World backups (*.backup;*.dump)|*.backup;*.dump',
      })
      if (backupPath) setMove(current => ({ ...current, backupPath, sourceOffline: false }))
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setChoosingBackup(false)
    }
  }

  async function provisionGuest() {
    setStartingInstall(true)
    setError('')
    try {
      const result = await api<Provision>('/api/setup/nextgen/provision', {
        method: 'POST', body: JSON.stringify({
          location, lanHost: location === 'lan' ? lanHost.trim() : '', switchName: importSwitch, token: serverToken.trim(),
          ...(moveWorld ? { move: { ...move, worldId: move.worldId.trim(), name: move.name.trim() } } : {}),
        }),
      })
      setProvision(result)
      setRequestedInstall(true)
      setServerToken('')
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally { setStartingInstall(false) }
  }

  async function importGuest() {
    setImporting(true)
    setError('')
    try {
      const result = await api<LocalGuest>('/api/setup/nextgen/import-vm', {
        method: 'POST', body: JSON.stringify({ configurationPath: configurationPath.trim(), startAfterImport, switchName: importSwitch,
          ...(location === 'lan' ? { lanHost: lanHost.trim(), drive: destinationDrive } : {}),
        }),
      })
      setLocalGuest(result)
      if (result.addresses.length === 1) setEndpoint(result.addresses[0])
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
    } finally {
      setImporting(false)
    }
  }

  async function save(event: React.FormEvent) {
    event.preventDefault()
    if (importing || installRunning) return
    setBusy(true)
    setError('')
    try {
      if (mode === 'hyperv') {
        await api('/api/setup/nextgen/backend', { method: 'PUT', body: JSON.stringify({ target: 'windows' }) })
        document.cookie = `${desktopTargetCookieName()}=; Path=/; Max-Age=0; SameSite=Strict`
      } else {
        const verified = editing || target?.configured !== true || !target.control
          ? await api<Target>('/api/setup/nextgen/profile', {
              method: 'PUT', body: JSON.stringify({ endpoint, worldId, hostKey, keyPath: keyPath.trim() || undefined, managedKey,
                lanHost: location === 'lan' ? lanHost.trim() : undefined,
              }),
            })
          : target
        setTarget(verified)
        if (!verified.configured || !verified.control) throw new Error('Pair a NextGen server first.')
        await api('/api/setup/nextgen/backend', { method: 'PUT', body: JSON.stringify({ target: verified.worldId }) })
        document.cookie = `${desktopTargetCookieName()}=${verified.worldId}; Path=/; Max-Age=31536000; SameSite=Strict`
      }
      if (setup) window.location.assign('/')
      else window.location.reload()
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : String(failure))
      setBusy(false)
    }
  }

  return (
    <CollapsibleCard id="settings.nextgen" icon="ServerCog" title="Server backend">
      <form className="space-y-3" onSubmit={event => { void save(event) }}>
        {!setup && <label className="flex flex-col gap-1 text-sm">
          Backend
          <select className={input} value={mode} onChange={event => {
            setError('')
            setEditing(false)
            setTarget(null)
            setProvision(null)
            setRequestedInstall(false)
            setMode(event.target.value)
          }}>
            <option value="hyperv">Kubernetes</option>
            <option value="nextgen">NextGen</option>
          </select>
        </label>}
        {mode === 'nextgen' && !target && !editing && (error
          ? <div className="flex flex-wrap gap-2">
              <button type="button" className="btn-secondary" onClick={() => {
                setError('')
                setConnectionAttempt(value => value + 1)
              }}>Retry connection</button>
              <button type="button" className="btn-secondary" onClick={() => {
                setError('')
                setEditing(true)
                setManual(true)
              }}>Change connection</button>
            </div>
          : <p role="status">Checking the saved connection…</p>)}
        {mode === 'nextgen' && target?.configured && !showPairing &&
          <div className="space-y-2">
            <p className="text-sm text-text-muted">{target.name || target.worldId} · {target.endpoint}{target.lanHost && ' · Hyper-V over LAN (' + target.lanHost + ')'}{' '}
              <button className="btn-secondary ml-2" type="button" onClick={() => {
                setEditing(true)
                setManual(true)
                setError('')
              }}>Change connection</button>
            </p>
            {target.switchName && <p className="text-sm text-text-muted">Saved Hyper-V switch: {target.switchName}</p>}
            {target.switchName === 'Default Switch' && <SwitchHint name={target.switchName} />}
            {target.issue && target.issue !== error && <p className="text-sm text-text-muted" role="status">{target.issue}</p>}
            {target.reachable === false && <button className="btn-secondary" type="button"
              disabled={findingSaved || busy} onClick={() => void findSavedTarget()}>
              {findingSaved ? 'Finding saved VM…' : 'Find saved VM'}
            </button>}
            {target.playerAccess && (
              <fieldset className="space-y-2 rounded-lg border border-border p-3" disabled={busy || savingAccess || target.reachable === false}
                onKeyDown={event => {
                  // Text input must never implicitly submit the enclosing Save backend form.
                  if (event.key === 'Enter' && event.target instanceof HTMLInputElement) event.preventDefault()
                }}>
                <legend className="px-1 text-sm font-semibold">Player access</legend>
                <p className="text-sm text-text-muted">Saved mode: {savedPublicAddress ? 'Public (internet)' : 'Private (local network)'}</p>
                <label className="flex flex-col gap-1 text-sm">
                  Network mode
                  <select className={input} value={accessMode} onChange={event => {
                    setAccessError('')
                    setAccessMode(event.target.value === 'public' ? 'public' : 'private')
                    setAccessNotice('')
                    setDetection('idle')
                  }}>
                    <option value="private">Private (local network)</option>
                    <option value="public">Public (internet)</option>
                  </select>
                </label>
                {accessMode === 'public' && <>
                  <label className="flex flex-col gap-1 text-sm">
                    Public IPv4 address
                    <input className={input} value={publicAddress} maxLength={15} inputMode="decimal"
                      onChange={event => {
                        editedPublicAddress.current = true
                        setAccessError('')
                      setPublicAddress(event.target.value)
                        setDetection('idle')
                        setAccessNotice('')
                      }} />
                  </label>
                  {detection !== 'idle' && <p className="text-sm text-text-muted" role="status">
                    {detection === 'detecting' ? 'Detecting the VM’s public IPv4 address…' : 'Detection failed. Enter the VM’s public IPv4 address.'}
                  </p>}
                  {detection === 'idle' && !publicAddress.trim() && <p className="text-sm text-warning">Enter your public IPv4 address or resolve a DDNS hostname below to enable saving.</p>}
                  {publicAddress.trim() && publicAddress.trim() !== savedPublicAddress && <p className="text-sm text-text-muted">Check this address, then select Save player access to make the change.</p>}
                  <p className="text-sm text-text-muted">Reserve {target.endpoint} for this VM{target.vmMac ? ' (MAC ' + (target.vmMac.match(/.{2}/g) ?? []).join(':') + ')' : ''} on your router. Forward TCP 31982 and {target.playerAccess.mapUdpPorts ? 'UDP ' + target.playerAccess.mapUdpPorts : 'the game map UDP ports'} to that address.</p>
                  <div className="flex flex-wrap items-end gap-2">
                    <label className="flex flex-col gap-1 text-sm">
                      DDNS hostname
                      <input className={input} value={ddnsHostname} maxLength={253} autoCapitalize="none"
                        spellCheck={false} onChange={event => { setAccessError(''); setDdnsHostname(event.target.value) }} />
                    </label>
                    <button type="button" className="btn-secondary" disabled={!ddnsHostname.trim() || resolvingHostname}
                      onClick={() => void resolveHostname()}>{resolvingHostname ? 'Resolving…' : 'Resolve hostname'}</button>
                  </div>
                </>}
                <p className="text-sm text-text-muted">If the battlegroup is running, have everyone log out before saving. Saving restarts it. A stopped battlegroup stays stopped.</p>
                <button className="btn-secondary" type="button"
                  disabled={(accessMode === 'public' && !publicAddress.trim()) ||
                    (accessMode === 'public' ? publicAddress.trim() : '') === savedPublicAddress}
                  onClick={() => { void savePlayerAccess() }}>{savingAccess ? 'Applying player access…' : 'Save player access'}</button>
                {accessError && <p className="text-sm text-danger" role="alert">{accessError}</p>}
                {savingAccess && <p className="text-sm text-text-muted" role="status">Applying settings and restarting the battlegroup if it was running.</p>}
                {accessNotice && <p className="text-sm text-text-muted" role="status">{accessNotice}</p>}
                <div className="space-y-2 border-t border-border pt-3">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <span className="text-sm font-semibold">Connection check (P34 / can’t join)</span>
                    <button type="button" className="btn-secondary" disabled={checkingConnection}
                      onClick={() => { void runConnectionCheck() }}>{checkingConnection ? 'Checking…' : 'Run check'}</button>
                  </div>
                  {checkError && <p role="alert" className="text-sm text-danger">{checkError}</p>}
                  {connectionCheck && <div className="space-y-2 text-sm">
                    <p role="status">{connectionCheck.summary}</p>
                    {connectionCheck.detectedAddress && <p className="text-text-muted">
                      Saved IP {connectionCheck.configuredAddress} · Detected IP {connectionCheck.detectedAddress}
                    </p>}
                    {connectionCheck.maps.length > 0 && <p className="text-text-muted">
                      {connectionCheck.maps.map(map => `${map.map === 'Survival_1' ? 'Hagga Basin' : map.map} · ${map.gameReady ? 'Ready' : 'Not ready'}`).join(' · ')}
                    </p>}
                    {connectionCheck.repairAddress && <button type="button" className="btn-secondary" onClick={() => {
                      editedPublicAddress.current = true
                      setAccessError('')
                      setAccessMode('public')
                      setPublicAddress(connectionCheck.repairAddress)
                      setDetection('idle')
                      setAccessNotice('')
                    }}>Use detected IP</button>}
                  </div>}
                </div>
              </fieldset>
            )}
          </div>}
        {showPairing && (
          <div className="grid gap-3">
            <label className="flex flex-col gap-1 text-sm">
              {setup ? 'Where do you want to install NextGen?' : 'NextGen Hyper-V host'}
              <select className={input} value={location} disabled={discovering || importing || busy || installRunning || preparingWindows} onChange={event => {
                setLocation(event.target.value === 'lan' ? 'lan' : 'local')
                setLocalGuest(null)
                setConfigurationPath('')
                setProvision(null)
                setUseExport(false)
                setError('')
              }}>
                <option value="local">This PC</option>
                <option value="lan">Another Hyper-V host on your LAN</option>
              </select>
            </label>
            {location === 'lan' && <div className="grid gap-2">
              <label className="flex flex-col gap-1 text-sm">Hyper-V server name or IPv4 address
                <input className={input} value={lanHost} disabled={discovering || importing || busy || installRunning} onChange={event => {
                  setLanHost(event.target.value)
                  setLocalGuest(null)
                  setConfigurationPath('')
                  setProvision(null)
                }} />
              </label>
              <p className="text-xs text-text-muted">Use an administrator account on a Hyper-V server with PowerShell Remoting enabled. DST can reuse a saved credential for this server.</p>
              {!localGuest && <>
                <label className="flex flex-col gap-1 text-sm">Host administrator username
                  <input className={input} value={lanUser} autoComplete="off" disabled={discovering} onChange={event => setLanUser(event.target.value)} />
                </label>
                <label className="flex flex-col gap-1 text-sm">Host administrator password
                  <input className={input} value={lanPassword} type="password" autoComplete="off" disabled={discovering} onChange={event => setLanPassword(event.target.value)} />
                </label>
              </>}
            </div>}
            <div className="flex flex-wrap items-center gap-2">
              <button className="btn-secondary" type="button" disabled={discovering || importing || busy || installRunning || preparingWindows || (location === 'lan' && !lanHost.trim())}
                onClick={() => void discoverLocalGuest()}>{discovering ? 'Checking…' : location === 'lan' ? 'Test host connection and find VM' : 'Check this PC again'}</button>
              {localGuest?.found && <span className="text-sm text-text-muted">{localGuest.name} · {localGuest.state}{localGuest.switchName && ` · ${localGuest.switchName}`}</span>}
            </div>
            {localGuest?.issue && <p className="text-sm text-text-muted" role="status">{localGuest.issue}</p>}
            {(windowsRestartRequired || !!localGuest?.prerequisites?.missing.length) && (
              <div className="space-y-2 rounded-lg border border-border p-3">
                {windowsRestartRequired ? <p role="status" className="text-sm">
                  Restart Windows to finish preparing this PC. Reopen DST Setup to continue.
                </p> : <>
                  <p className="text-sm">DST needs {localGuest?.prerequisites?.missing.join(' and ')} on this PC to set up NextGen.</p>
                  <button type="button" className="btn-primary" disabled={preparingWindows}
                    onClick={() => void prepareWindows()}>{preparingWindows ? 'Preparing Windows…' : 'Prepare Windows'}</button>
                </>}
              </div>
            )}
            {localGuest && !localGuest.found && !localGuest.issue && !localGuest.prerequisites && !windowsRestartRequired && <p className="text-sm text-text-muted" role="status">{location === 'lan' ? 'No NextGen VM found on this server.' : 'No local NextGen VM found.'}</p>}
            {localGuest && canCreateGuest && !localGuest.issue && !localGuest.prerequisites && !windowsRestartRequired && !useExport && !installRunning &&
              <div className="space-y-2 rounded-lg border border-border p-3">
                <p className="text-sm text-text-muted">DST creates the VM, installs Ubuntu and the Dune server through SteamCMD, and pairs it automatically.</p>
                {!!localGuest.switches?.length && <label className="flex flex-col gap-1 text-sm">
                  Hyper-V network switch
                  <select className={input} value={importSwitch} onChange={event => setImportSwitch(event.target.value)}>
                    {localGuest.switches.map(name => <option key={name}>{name}</option>)}
                  </select>
                </label>}
                {!!localGuest.switches?.length && <SwitchHint name={importSwitch} />}
                <label className="flex flex-col gap-1 text-sm">
                  World setup
                  <select className={input} value={moveWorld ? 'move' : 'new'} onChange={event => {
                    setMoveWorld(event.target.value === 'move')
                    setServerToken('')
                    setMove(current => ({ ...current, sourceOffline: false }))
                  }}>
                    <option value="new">Create a new world</option>
                    <option value="move">Move an existing world</option>
                  </select>
                </label>
                {moveWorld && <fieldset className="space-y-2 rounded-lg border border-border p-3">
                  <legend className="px-1 text-sm font-semibold">Adopt the original Battlegroup ID</legend>
                  <p className="text-sm text-text-muted">Have players sign out, then export a database backup from DST Windows or DST Docker. Keep the original server available for rollback.</p>
                  <div className="flex flex-wrap items-center gap-2 text-sm">
                    <button type="button" className="btn-secondary" disabled={choosingBackup}
                      onClick={() => void chooseWorldBackup()}>{choosingBackup ? 'Choosing…' : 'Choose world backup'}</button>
                    {move.backupPath && <span>{move.backupPath.split(/[\\/]/).pop()}</span>}
                  </div>
                  <label className="flex flex-col gap-1 text-sm">Original Battlegroup ID
                    <input className={input} value={move.worldId} placeholder="sh-…"
                      autoCapitalize="none" spellCheck={false} maxLength={26}
                      onChange={event => setMove({ ...move, worldId: event.target.value, sourceOffline: false })} />
                  </label>
                  <label className="flex flex-col gap-1 text-sm">Original Funcom hosting slot
                    <input className={input} inputMode="numeric" maxLength={5} value={move.tokenIndex}
                      onChange={event => setMove({ ...move, tokenIndex: event.target.value, sourceOffline: false })} />
                  </label>
                  <label className="flex flex-col gap-1 text-sm">Server name
                    <input className={input} maxLength={50} value={move.name}
                      onChange={event => setMove({ ...move, name: event.target.value })} />
                  </label>
                  <label className="flex flex-col gap-1 text-sm">Region
                    <select className={input} value={move.region} onChange={event => setMove({ ...move, region: event.target.value })}>
                      {['Asia', 'Europe', 'North America', 'Oceania', 'South America'].map(region => <option key={region}>{region}</option>)}
                    </select>
                  </label>
                  <label className="flex items-center gap-2 text-sm">
                    <input type="checkbox" checked={move.sourceOffline}
                      onChange={event => setMove({ ...move, sourceOffline: event.target.checked })} />
                    The original battlegroup is shut down.
                  </label>
                  <p className="text-sm text-text-muted">Keep the original battlegroup off while the NextGen world is running. DST will leave the restored world stopped so you can review player access before starting it.</p>
                </fieldset>}
                <label className="flex flex-col gap-1 text-sm">{moveWorld ? 'Funcom self-hosting token for the original world' : 'Funcom self-hosting token for the new world'}
                  <input className={input} type="password" autoComplete="off" value={serverToken} onChange={event => setServerToken(event.target.value)} />
                </label>
                <button type="button" className="btn-primary" disabled={!serverToken.trim() || !localGuest.switches?.length ||
                  (moveWorld && (!move.backupPath || !/^sh-[a-f0-9]+-[a-z]{6}$/.test(move.worldId.trim()) ||
                    !/^\d{1,5}$/.test(move.tokenIndex) || !move.name.trim() || !move.sourceOffline))}
                  onClick={() => void provisionGuest()}>{provision?.phase === 'error' ? moveWorld ? 'Retry world move' : 'Retry NextGen installation'
                    : moveWorld ? 'Move world to NextGen' : location === 'local' ? 'Install NextGen on this PC' : 'Install NextGen on this server'}</button>
                {!localGuest.switches?.length && <p className="text-sm text-text-muted">DST needs a Hyper-V network switch with IPv4 enabled before it can install the server.</p>}
                {!localGuest.found && <button type="button" className="btn-secondary ml-2" onClick={() => setUseExport(true)}>Import a prepared export</button>}
              </div>}
            {installRunning && <p role="status" className="text-sm text-text-muted">
              {finishingInstall ? 'Pairing the new NextGen VM' :
                (provision?.phase === 'setting-up-guest' && guestInstallStage[provision.guestStage ?? '']) ||
                installPhase[provision?.phase || 'starting']}
              {provision?.phase === 'setting-up-guest' && typeof provision.guestPercent === 'number'
                ? ` (${provision.guestPercent}%)` : '…'}
            </p>}
            {provision?.phase === 'error' && <p role="alert" className="text-sm text-danger">{provision.error}</p>}
            {provision?.phase === 'ready' && provision.pairing && automaticPairing.current === provision.pairing.worldId && error && !finishingInstall &&
              <button type="button" className="btn-secondary" onClick={() => void completeProvision(provision)}>Retry pairing</button>}
            {localGuest && !localGuest.found && !localGuest.issue && useExport &&
              <div className="space-y-2 rounded-lg border border-border p-3">
                <label className="flex flex-col gap-1 text-sm">Prepared NextGen VM configuration
                  <input className={input} value={configurationPath} onChange={event => setConfigurationPath(event.target.value)} disabled={importing} />
                </label>
                <p className="text-xs text-text-muted"> {location === 'lan'
                  ? 'Enter the path to the .vmcx file inside the prepared Hyper-V export on the server. DST will copy and import it on that server.'
                  : 'Choose the .vmcx file inside your Hyper-V export.'}</p>
                {location === 'lan' && <label className="flex flex-col gap-1 text-sm">Server storage drive
                  <select className={input} value={destinationDrive} disabled={importing} onChange={event => setDestinationDrive(event.target.value)}>
                    {!localGuest.drives?.length && <option value="">No fixed drives found</option>}
                    {localGuest.drives?.map(({ drive, freeGB }) => <option key={drive} value={drive}>{drive} ({freeGB} GB free)</option>)}
                  </select>
                </label>}
                {location === 'lan' && !localGuest.switches?.length && <p className="text-sm text-text-muted">Create an external Hyper-V switch on the server, then test the connection again.</p>}
                {!!localGuest.switches?.length && <label className="flex flex-col gap-1 text-sm">
                  Hyper-V switch
                  <select className={input} value={importSwitch} onChange={event => setImportSwitch(event.target.value)}>
                    {localGuest.switches.map(name => <option key={name} value={name}>{name}</option>)}
                  </select>
                </label>}
                {!!localGuest.switches?.length && <SwitchHint name={importSwitch} />}
                <label className="flex items-center gap-2 text-sm">
                  <input type="checkbox" checked={startAfterImport} onChange={event => setStartAfterImport(event.target.checked)} disabled={importing} />
                  Start the imported VM
                </label>
                <button type="button" className="btn-secondary" disabled={!configurationPath.trim() || importing || busy || (location === 'lan' && (!destinationDrive || !localGuest.switches?.includes(importSwitch)))}
                  onClick={() => void importGuest()}>{importing ? 'Importing NextGen VM…' : 'Import NextGen VM'}</button>
              </div>}
            <details className="space-y-2 rounded-lg border border-border p-3">
              <summary className="cursor-pointer text-sm">Advanced pairing options</summary>
              <button className="btn-secondary" type="button" disabled={preparingKey || busy}
                onClick={() => void downloadGuestBundle()}>{preparingKey ? 'Preparing bundle…' : 'Download guest setup bundle'}</button>
              <p className="text-xs text-text-muted">DST creates your Windows SSH key. The bundle contains the public key and guest setup guide.</p>
              <label className="flex flex-col gap-1 text-sm">
                Import the pairing file created by guest setup
                <input type="file" accept=".json,application/json" className={input} disabled={busy}
                  onChange={event => {
                    const file = event.currentTarget.files?.[0]
                    if (file) void importPairingFile(file)
                    event.currentTarget.value = ''
                  }} />
              </label>
              {hostKey && endpoint && worldId && <p className="text-sm text-text-muted">Ready to pair {worldId} at {endpoint}.</p>}
            </details>
            {localGuest?.found && localGuest.state !== 'Off' && localGuest.addresses.length === 0 &&
              <p className="text-sm text-text-muted" role="status">Windows hasn’t found an IPv4 address for this VM. Check DHCP or the VM’s static network settings on {localGuest.switchName || 'its Hyper-V switch'}, then try again.</p>}
            {localGuest && localGuest.addresses.length > 1 &&
              <label className="flex flex-col gap-1 text-sm">Detected VM address
                <select className={input} value={localGuest.addresses.includes(endpoint) ? endpoint : ''}
                  onChange={event => setEndpoint(event.target.value)}>
                  <option value="">Choose an address</option>
                  {localGuest.addresses.map(address => <option key={address} value={address}>{address}</option>)}
                </select>
              </label>}
            <button className="btn-secondary justify-self-start" type="button" onClick={() => setManual(current => !current)}>
              {manual ? 'Hide manual connection' : 'Enter connection details manually'}
            </button>
            {manual && <>
            <label className="flex flex-col gap-1 text-sm">NextGen address
              <input className={input} value={endpoint} onChange={e => setEndpoint(e.target.value)} required />
            </label>
            <label className="flex flex-col gap-1 text-sm">World ID
              <input className={input} value={worldId} onChange={e => setWorldId(e.target.value)} required />
            </label>
            <div className="space-y-1">
              <label htmlFor="nextgen-host-key" className="text-sm">VM SSH host public key</label>
              <div className="flex flex-wrap items-center gap-2">
                <input id="nextgen-host-key" className={`${input} min-w-0 flex-1`} type={showHostKey ? 'text' : 'password'}
                  autoComplete="off" value={hostKey} onChange={e => setHostKey(e.target.value)} placeholder="ssh-ed25519 …" required />
                <button type="button" className="btn-secondary" aria-pressed={showHostKey}
                  onClick={() => setShowHostKey(value => !value)}>{showHostKey ? 'Hide key' : 'Show key'}</button>
              </div>
              <p className="text-xs text-text-muted">DST uses this public key to verify the VM’s identity.</p>
            </div>
            <label className="flex flex-col gap-1 text-sm">Windows SSH key path (optional)
              <input className={input} value={keyPath} onChange={e => setKeyPath(e.target.value)} />
              <span className="text-xs text-text-muted">Leave blank to use {managedKey ? 'the NextGen key prepared by setup' : 'the existing DST key for manual pairing'}.</span>
            </label>
            </>}
            {editing && target?.configured && <button className="btn-secondary justify-self-start" type="button"
              onClick={() => { setEditing(false); setError(''); setLocalGuest(null)
                setLocation(target.lanHost ? 'lan' : 'local'); setLanHost(target.lanHost || '')
                setEndpoint(target.endpoint); setWorldId(target.worldId); setHostKey(target.hostKey || ''); setKeyPath(target.keyPath || '') }}>Use saved connection</button>}
          </div>
        )}
        {error && <p className="text-sm text-danger" role="alert">{error}</p>}
        <button className="btn-primary" type="submit" disabled={busy || importing || installRunning || (mode === 'nextgen' && target === null && !hostKey) || (showPairing && (!(endpoint && worldId && hostKey) || (location === 'lan' && (!localGuest?.found || !localGuest.addresses.includes(endpoint)))))}>
          {busy ? 'Verifying…' : setup ? 'Pair NextGen' : 'Save backend'}
        </button>
      </form>
    </CollapsibleCard>
  )
}
