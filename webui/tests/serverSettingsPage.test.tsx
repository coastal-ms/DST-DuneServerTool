import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { useEffect } from 'react'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import {
  api,
  ApiError,
  registerOnlinePlayerConfirmationHandler,
} from '../src/api/client'
import { useSettingsDraft } from '../src/pages/gameconfig/settingsApplyContext'
import { clearSettingsApplyResult } from '../src/hooks/useSettingsApplyOperation'
import { ServerSettings } from '../src/pages/ServerSettings'

const state = vi.hoisted(() => ({
  scopeUI: false,
  edit: false,
  save: vi.fn(async () => {}),
  status: {
    vm: { running: true },
    bg: { state: 'running', gameServers: [{ map: 'Arrakeen' }] },
  },
  forceRefresh: vi.fn(async () => {}),
}))

vi.mock('../src/pages/gameconfig/WindowsPerMapSettings', async importOriginal => {
  const actual = await importOriginal<typeof import('../src/pages/gameconfig/WindowsPerMapSettings')>()
  return { WindowsPerMapSettings: (props: Parameters<typeof actual.WindowsPerMapSettings>[0]) => state.scopeUI ? <actual.WindowsPerMapSettings {...props} /> : null }
})
vi.mock('../src/pages/GameConfig', () => ({ GameConfig: ({ children }: {children: (value: object) => React.ReactNode}) => {
  useSettingsDraft('official', { ready: true, changes: [], apply: state.save })
  useSettingsDraft('advanced', { ready: true, changes: state.edit ? [
    { label: 'Server Login Password', before: 'No password', after: 'New password', target: 'Server' },
  ] : [], apply: state.save })
  return children({
    schema: [{ category: 'Server Identity', fields: [{ key: 'Bgd.ServerLoginPassword' }] }],
    complex: (field: {key: string}) => <span key={field.key}>{field.key}</span>,
  })
} }))
vi.mock('../src/pages/gameconfig/GameplaySettings', () => ({GameplaySettings: ({map}: {map?: {label:string}}) => <div data-testid="rules-target">{map?.label ?? 'Global'}</div>}))
vi.mock('../src/pages/gameconfig/StartupSettingsSync', () => ({ StartupSettingsSync: () => null }))
vi.mock('../src/pages/gameconfig/RegisTankSetup', () => ({ RegisTankSetup: () => null }))
vi.mock('../src/pages/gameconfig/ServerIniBackups', () => ({ ServerIniBackups: () => null }))

vi.mock('../src/hooks/useStatus', () => ({
  useStatus: () => ({ status: state.status, forceRefresh: state.forceRefresh }),
}))

vi.mock('../src/api/client', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/client')>(),
  api: vi.fn(),
}))

vi.mock('../src/pages/gameconfig/OfficialRetailServerSettingsCard', () => ({
  RetailServerSettingsRows: () => null,
  OfficialRetailServerSettingsCard: ({
    children, vmRunning,
    statusRefreshKey,
    onActionStateChange,
  }: {
    children: (value: object) => React.ReactNode
    vmRunning: boolean
    statusRefreshKey?: string
    onActionStateChange?: (busy: boolean) => void
  }) => {
    useEffect(() => {
      onActionStateChange?.(false)
    }, [onActionStateChange])
    return (
      <>{children({})}<div data-testid="retail-settings-card">
        {vmRunning ? 'VM running' : 'VM stopped'} · {statusRefreshKey}
        <button type="button" onClick={() => onActionStateChange?.(true)}>Mark settings busy</button>
      </div></>
    )
  },
}))

let unregisterGuard: (() => void) | undefined

beforeEach(() => {
  state.edit = false
  clearSettingsApplyResult()
  state.scopeUI = false
  vi.clearAllMocks()
  vi.mocked(api).mockResolvedValue({ ok: true, name: 'stop', mode: 'Console', pid: null, started: '' })
  state.status = {
    vm: { running: true },
    bg: { state: 'running', gameServers: [{ map: 'Arrakeen' }] },
  }
})

afterEach(() => {
  unregisterGuard?.()
  unregisterGuard = undefined
  cleanup()
  vi.useRealTimers()
})

describe('Server Settings page', () => {
  it('preserves edits on a failed stop and lets the operator stage them without stopping again', async () => {
    state.edit = true
    Object.assign(state.status.vm, { backend: 'nextgen' })
    vi.mocked(api).mockImplementation(async path => {
      if (path === '/api/gameconfig/retail-startup-sync') return { enabled: true }
      if (path === '/api/status/refresh') return state.status
      if (path === '/api/commands/run/stop') throw new Error('Maps did not stop cleanly (partitions: 1).')
      throw new Error('Unexpected request ' + path)
    })
    render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))
    fireEvent.click(await screen.findByRole('button', { name: 'Save & start battlegroup' }))
    expect(await screen.findByText(/No settings were saved.*Save for next restart/)).toBeVisible()
    expect(state.save).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))
    fireEvent.click(await screen.findByRole('radio', { name: 'Save for next restart' }))
    fireEvent.click(screen.getByRole('button', { name: 'Save for next restart' }))
    await waitFor(() => expect(state.save).toHaveBeenCalledOnce())
    expect(vi.mocked(api).mock.calls.filter(([path]) => path === '/api/commands/run/stop')).toHaveLength(1)
  })

  it('finds the same login setting from both the name and network tools', () => {
    render(<ServerSettings />)
    for (const section of ['Specialized Controls', 'File Tools']) {
      fireEvent.click(screen.getByRole('button', { name: section }))
      fireEvent.change(screen.getByRole('searchbox', { name: 'Search ' + section }), { target: { value: 'password' } })
      const panel = screen.getByRole('region', { name: section })
      expect(panel).toHaveTextContent('Bgd.ServerLoginPassword')
      expect(screen.getAllByText('Bgd.ServerLoginPassword').find(node => panel.contains(node))).toBeVisible()
    }
  })

  it('keeps both Console command controls visible with the current battlegroup state', () => {
    render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))

    expect(screen.getByRole('heading', { name: 'Server Settings' })).toBeInTheDocument()
    expect(screen.getByRole('region', { name: 'Settings actions' })).toContainElement(screen.getByRole('button', { name: 'Apply saved settings' }))
    expect(screen.getByRole('button', { name: 'Stop Battlegroup' })).toBeEnabled()
    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeEnabled()
    expect(screen.getAllByText('Console')).toHaveLength(2)
    expect(screen.getByTestId('retail-settings-card')).toHaveTextContent('VM running · running:1')
  })

  it('retains the online-player confirmation contract and suppresses duplicate submissions', async () => {
    let answer!: (allow: boolean) => void
    unregisterGuard = registerOnlinePlayerConfirmationHandler(() => new Promise(resolve => { answer = resolve }))
    vi.mocked(api).mockRejectedValueOnce(new ApiError(409, 'Players online', {
      conflict: 'players_online',
      playersOnline: 1,
      playerNames: ['Test player'],
    }))
    render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))

    fireEvent.click(screen.getByRole('button', { name: 'Stop Battlegroup' }))
    expect(await screen.findByRole('button', { name: 'Launching stop…' })).toBeDisabled()
    fireEvent.click(screen.getByRole('button', { name: 'Launching stop…' }))
    expect(api).toHaveBeenCalledOnce()

    await act(async () => { answer(true) })

    expect(api).toHaveBeenNthCalledWith(1, '/api/commands/run/stop', { method: 'POST' })
    expect(api).toHaveBeenNthCalledWith(2, '/api/commands/run/stop?force=true', { method: 'POST' })
    expect(await screen.findByRole('button', { name: 'Stopping battlegroup…' })).toBeDisabled()
    expect(state.forceRefresh).toHaveBeenCalledOnce()
  })

  it('reports launch errors and allows a retry', async () => {
    vi.mocked(api).mockRejectedValueOnce(new Error('console unavailable'))
    render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))

    fireEvent.click(screen.getByRole('button', { name: 'Stop Battlegroup' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Stop failed: console unavailable')
    expect(screen.getByRole('button', { name: 'Stop Battlegroup' })).toBeEnabled()
    expect(state.forceRefresh).not.toHaveBeenCalled()
  })

  it('polls without overlap until stopped with zero pods, then reloads settings and cleans up its timer', async () => {
    vi.useFakeTimers()
    let rejectStoppedWithPod!: (reason: Error) => void
    let resolveFullyStopped!: () => void
    const stoppedWithPod = new Promise<void>((_resolve, reject) => { rejectStoppedWithPod = reject })
    const fullyStoppedRefresh = new Promise<void>(resolve => { resolveFullyStopped = resolve })
    state.forceRefresh
      .mockResolvedValueOnce(undefined)
      .mockReturnValueOnce(stoppedWithPod)
      .mockReturnValueOnce(fullyStoppedRefresh)

    const view = render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    fireEvent.click(screen.getByRole('button', { name: 'Stop Battlegroup' }))
    await act(async () => {})
    expect(state.forceRefresh).toHaveBeenCalledOnce()

    await act(async () => { vi.advanceTimersByTime(1000) })
    expect(state.forceRefresh).toHaveBeenCalledTimes(2)
    await act(async () => { vi.advanceTimersByTime(5000) })
    expect(state.forceRefresh).toHaveBeenCalledTimes(2)

    state.status = {
      vm: { running: true },
      bg: { state: 'stopped', gameServers: [{ map: 'Arrakeen' }] },
    }
    view.rerender(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    await act(async () => { rejectStoppedWithPod(new Error('status temporarily unavailable')) })
    expect(screen.getByRole('button', { name: 'Stopping battlegroup…' })).toBeDisabled()
    expect(screen.getByTestId('retail-settings-card')).toHaveTextContent('stopped:1')
    expect(screen.getByRole('alert')).toHaveTextContent('status temporarily unavailable')
    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeEnabled()

    vi.mocked(api).mockRejectedValueOnce(new Error('Battlegroup still has one server pod'))
    fireEvent.click(screen.getByRole('button', { name: 'Start Battlegroup' }))
    await act(async () => {})
    expect(api).toHaveBeenLastCalledWith('/api/commands/run/start', { method: 'POST' })
    expect(screen.getByRole('alert')).toHaveTextContent('Start failed: Battlegroup still has one server pod')

    await act(async () => { vi.advanceTimersByTime(1000) })
    expect(state.forceRefresh).toHaveBeenCalledTimes(3)
    state.status = {
      vm: { running: true },
      bg: { state: 'stopped', gameServers: [] },
    }
    view.rerender(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    await act(async () => { resolveFullyStopped() })

    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeEnabled()
    expect(screen.getByTestId('retail-settings-card')).toHaveTextContent('stopped:0')
    expect(screen.getByRole('status')).toHaveTextContent('settings can now be saved')
    expect(vi.getTimerCount()).toBe(0)
    await act(async () => { vi.advanceTimersByTime(5000) })
    expect(state.forceRefresh).toHaveBeenCalledTimes(3)
  })

  it('launches the existing start command once and reflects the running transition', async () => {
    state.status = {
      vm: { running: true },
      bg: { state: 'stopped', gameServers: [] },
    }
    const view = render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))

    const start = await screen.findByRole('button', { name: 'Start Battlegroup' })
    await waitFor(() => expect(start).toBeEnabled())
    expect(start).toBeEnabled()
    fireEvent.click(start)
    expect(await screen.findByRole('button', { name: 'Starting battlegroup…' })).toBeDisabled()
    fireEvent.click(screen.getByRole('button', { name: 'Starting battlegroup…' }))

    expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/run/start', { method: 'POST' })
    expect(state.forceRefresh).toHaveBeenCalledOnce()
    expect(screen.getByRole('status')).toHaveTextContent('Start launched')

    state.status = {
      vm: { running: true },
      bg: { state: 'running', gameServers: [{ map: 'Arrakeen' }] },
    }
    view.rerender(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    expect(await screen.findByRole('status')).toHaveTextContent('reports running')
    expect(screen.getByRole('button', { name: 'Stop Battlegroup' })).toBeEnabled()
  })

  it('reports start errors and allows retry without leaving the page', async () => {
    state.status = {
      vm: { running: true },
      bg: { state: 'stopped', gameServers: [] },
    }
    vi.mocked(api).mockRejectedValueOnce(new Error('start unavailable'))
    render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))

    const start = await screen.findByRole('button', { name: 'Start Battlegroup' })
    await waitFor(() => expect(start).toBeEnabled())
    fireEvent.click(start)

    expect(await screen.findByRole('alert')).toHaveTextContent('Start failed: start unavailable')
    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeEnabled()
    expect(state.forceRefresh).not.toHaveBeenCalled()
  })

  it('keeps Start disabled during settings work and reflects the running transition', async () => {
    state.status = {
      vm: { running: true },
      bg: { state: 'stopped', gameServers: [] },
    }
    const view = render(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    fireEvent.click(screen.getByText('Mark settings busy'))
    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeDisabled()

    fireEvent.click(screen.getByRole('button', { name: 'Start Battlegroup' }))
    expect(api).not.toHaveBeenCalled()

    state.status = {
      vm: { running: true },
      bg: { state: 'running', gameServers: [{ map: 'Arrakeen' }] },
    }
    view.rerender(<ServerSettings />)
    fireEvent.click(screen.getByRole('button', { name: 'Management & Recovery' }))
    expect(screen.getByRole('button', { name: 'Start Battlegroup' })).toBeDisabled()
    expect(screen.getByRole('button', { name: 'Stop Battlegroup' })).toBeEnabled()
  })
})

it('keeps Global as default, switches rule lists, and displays the selected partition', async () => {
  state.scopeUI = true
  vi.mocked(api).mockImplementation(async path => path === '/api/map-settings' ? { targets: [{id:'world:0:1',label:'Hagga - partition 1'}] } : path.startsWith('/api/map-settings?') ? { target:'world:0:1',file:'server',fields:[],revision:'a'.repeat(64),raw:'',canSave:false,overridden:false } : {ok:true})
  render(<ServerSettings />)
  expect(screen.getByLabelText('Map settings target')).toHaveValue('global')
  expect(screen.getByTestId('rules-target')).toHaveTextContent('Global')
  fireEvent.click(screen.getByRole('button', {name:'Additional Rules'}))
  expect(screen.getByRole('button', {name:'Additional Rules'})).toHaveAttribute('aria-pressed','true')
  await screen.findByRole('option',{name:'Hagga - partition 1'})
  fireEvent.change(screen.getByLabelText('Map settings target'), {target:{value:'world:0:1'}})
  expect(screen.queryByLabelText('Global settings file')).not.toBeInTheDocument()
  expect(await screen.findByTestId('rules-target')).toHaveTextContent('Hagga - partition 1')
  expect(screen.queryByRole('region', { name: 'Settings actions' })).toBeNull()
})
