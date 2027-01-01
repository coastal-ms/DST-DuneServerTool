import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { api, ApiError, registerOnlinePlayerConfirmationHandler } from '../src/api/client'
import type { Command, CommandsResponse, StatusSnapshot } from '../src/api/types'
import type { PortalAccountRole } from '../src/auth/portalAccess'
import { COMMAND_DECK_KEY } from '../src/hooks/useCommandDeck'
import { Commands } from '../src/pages/Commands'
import { COMMAND_CATEGORIES, getCommandCategory } from '../src/pages/commands/categories'

const state = vi.hoisted(() => ({
  local: true,
  role: null as PortalAccountRole,
  data: null as CommandsResponse | null,
  catalogue: null as CommandsResponse | null,
  loading: false,
  error: null as string | null,
  refresh: vi.fn(async () => {}),
  forceRefresh: vi.fn(async () => {}),
  navigate: vi.fn(),
  search: '',
  status: null as StatusSnapshot | null,
}))
vi.mock('../src/hooks/useStatus', () => ({
  useStatus: () => ({ status: state.status, refresh: state.refresh, forceRefresh: state.forceRefresh }),
}))
vi.mock('../src/hooks/useApi', () => ({ useApi: (path: string) => ({
  data: path.includes('?catalogue=') ? state.catalogue ?? state.data : state.data,
  loading: state.loading, error: state.error, refresh: state.refresh, replaceData: vi.fn(),
}) }))
vi.mock('../src/util/viewer', () => ({ isLocalViewer: () => state.local, desktopServerTarget: () => undefined }))
vi.mock('../src/auth/PortalAuthGate', () => ({ usePortalAuth: () => ({
  status: { account: state.role ? { role: state.role } : null },
}) }))
vi.mock('../src/router', async importOriginal => ({
  ...await importOriginal<typeof import('../src/router')>(),
  useNavigate: () => state.navigate,
  useSearch: () => state.search,
}))
vi.mock('../src/api/client', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/client')>(),
  api: vi.fn(),
}))

function command(name: string, label: string, overrides: Partial<Command> = {}): Command {
  return {
    name, label, section: 'Battlegroup', key: '1', mode: 'Console', requires: 'running',
    external: true, desc: `Run the ${label.toLowerCase()} operation.`, available: true, reason: '',
    ...overrides,
  }
}

function fixture(): CommandsResponse {
  const commands = [
    command('start-vm', 'Start VM', { section: 'VM', requires: 'exists' }),
    command('reboot', 'Reboot VM', { section: 'VM' }),
    command('startup', 'Startup'),
    command('start', 'Start battlegroup'),
    command('restart', 'Restart battlegroup', { desc: 'Restart the game servers safely.' }),
    command('apply-inis', 'Apply INIs'),
    command('update', 'Update server'),
    command('delete-vm', 'Delete VM', { section: 'VM', requires: 'exists' }),
    command('inspect/logs', 'Inspect logs', { section: 'Tools', requires: 'none', mode: 'InApp' }),
    command('stop', 'Stop battlegroup', { available: false, reason: 'VM is not running.' }),
  ]
  return {
    state: {
      vmExists: true, vmRunning: true, bgState: 'running',
      vm: { exists: true, running: true, name: 'Test VM', state: 'Running', ip: null, uptime: 0 },
    },
    sectionNames: ['My VM', 'Game services', 'Tools'],
    sections: [
      ['start-vm', 'reboot', 'delete-vm'],
      ['startup', 'start', 'restart', 'apply-inis', 'update', 'stop'],
      ['inspect/logs'],
    ],
    commands,
  }
}

let unregisterGuard: (() => void) | undefined
beforeEach(() => {
  vi.useFakeTimers()
  vi.clearAllMocks()
  vi.mocked(api).mockReset()
  vi.mocked(api).mockResolvedValue({ ok: true, name: 'restart', mode: 'Console', pid: null, started: '' })
  localStorage.setItem(COMMAND_DECK_KEY, '1')
  vi.stubGlobal('matchMedia', () => ({ matches: false }))
  state.local = true
  state.search = ''
  state.role = null
  state.data = fixture()
  state.catalogue = null
  state.loading = false
  state.error = null
  state.status = null
})
afterEach(() => {
  unregisterGuard?.()
  unregisterGuard = undefined
  cleanup()
  vi.clearAllTimers()
  vi.useRealTimers()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  localStorage.clear()
})

function choices() {
  return within(screen.getByRole('navigation', { name: 'Command categories' }))
}
function selectTask(name: RegExp) {
  const command = state.data?.commands.find(command => name.test(command.label || command.name))
  const category = command ? getCommandCategory(command) : 'tools'
  fireEvent.click(choices().getByRole('button', { name: COMMAND_CATEGORIES.find(group => group.id === category)!.label, exact: true }))
}

describe('Contextual Commands workbench', () => {
  it('shows the catalogue and keeps actions disabled while the live check is pending', () => {
    state.catalogue = fixture()
    state.catalogue.commands = state.catalogue.commands.map(command => ({
      ...command, available: false, reason: 'Checking command availability.',
    }))
    state.data = null
    state.loading = true
    const view = render(<Commands />)
    fireEvent.click(choices().getByRole('button', { name: COMMAND_CATEGORIES.find(group => group.id === getCommandCategory(state.catalogue!.commands.find(command => command.name === 'restart')!))!.label, exact: true }))
    expect(screen.getByText('Checking command availability…')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeDisabled()
    state.data = fixture()
    state.loading = false
    view.rerender(<Commands />)
    expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeEnabled()
  })

  it('shows Restart BG progress immediately and leaves a declined request visible', async () => {
    const data = fixture()
    data.state.vm.backend = 'nextgen'
    state.data = data
    let reject!: (error: Error) => void
    vi.mocked(api).mockReturnValueOnce(new Promise((_resolve, fail) => { reject = fail }))
    render(<Commands />)
    selectTask(/^Restart battlegroup/)
    fireEvent.click(screen.getByRole('button', { name: 'Run Restart battlegroup' }))
    expect(screen.getByText(/Restart BG requested/)).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Launching…' })).toBeDisabled()
    fireEvent.click(screen.getByRole('button', { name: 'Launching…' }))
    expect(api).toHaveBeenCalledOnce()
    await act(async () => { reject(new Error('Guest is still stopping.')) })
    await act(async () => { await vi.advanceTimersByTimeAsync(5000) })
    expect(screen.getByRole('alert')).toHaveTextContent('Restart BG failed: Guest is still stopping.')
  })

  it('opens server updates directly from Classic without running an operation', () => {
    localStorage.removeItem(COMMAND_DECK_KEY)
    state.search = 'task=updates'
    render(<Commands />)
    expect(screen.getByRole('heading', { name: 'Server updates', exact: true })).toBeInTheDocument()
    expect(screen.getAllByRole('article').map(article => article.getAttribute('aria-label'))).toEqual(['Update server'])
    expect(screen.getByRole('link', { name: 'All commands' })).toHaveAttribute('href', '/commands')
    expect(api).not.toHaveBeenCalled()
    expect(screen.queryByRole('log')).not.toBeInTheDocument()
  })

  it('exports logs from Server updates on the desktop', async () => {
    state.search = 'task=updates'
    state.status = { vm: { backend: 'nextgen' }, bg: { state: 'running' } } as StatusSnapshot
    vi.mocked(api).mockResolvedValue({ message: 'Export saved to your desktop.' })
    render(<Commands />)
    expect(screen.getByRole('button', { name: 'Log exports' })).toBeInTheDocument()
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Management service logs' })) })
    expect(api).toHaveBeenCalledWith('/api/commands/run/operator-logs-export', { method: 'POST' })
    expect(screen.getByText('Export saved to your desktop.')).toBeInTheDocument()
  })

  it.each(['windows', 'nextgen'] as const)('checks for a Funcom update in the %s Server updates view', async backend => {
    state.search = 'task=updates'
    if (backend === 'nextgen') state.data!.state.vm!.backend = backend
    let resolve!: (result: unknown) => void
    vi.mocked(api).mockReturnValueOnce(new Promise(done => { resolve = done }))
    render(<Commands />)
    fireEvent.click(screen.getByRole('button', { name: 'Check for server update' }))
    expect(screen.getByRole('button', { name: 'Checking for server update…' })).toBeDisabled()
    expect(screen.getByRole('button', { name: 'Run Update server' })).toBeDisabled()
    expect(api).toHaveBeenCalledExactlyOnceWith('/api/restart-schedule/check-update', { method: 'POST' })
    await act(async () => { resolve({ ok: true, available: true, message: 'A newer Funcom server build is available.' }) })
    expect(screen.getByText('A newer Funcom server build is available.')).toHaveAttribute('role', 'status')
    expect(state.forceRefresh).toHaveBeenCalledOnce()
    expect(screen.getByRole('button', { name: 'Run Update server' })).toBeEnabled()
  })

  it('shows a check error on Server updates and lets the Owner retry', async () => {
    state.local = false
    state.role = 'owner'
    state.search = 'task=updates'
    vi.mocked(api).mockRejectedValueOnce(new ApiError(502, 'Could not reach Steam.'))
    render(<Commands />)
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Check for server update' })) })
    expect(screen.getByRole('alert')).toHaveTextContent('Could not reach Steam.')
    expect(screen.getByRole('button', { name: 'Check for server update' })).toBeEnabled()
  })

  it('shows NextGen update progress without starting an update from the status panel', () => {
    state.search = 'task=updates'
    state.status = {
      vm: { ...fixture().state.vm!, backend: 'nextgen' },
      bg: null, ports: null, ts: '2026-12-10T20:00:00Z',
      nextGenUpdate: {
        phase: 'downloading', running: true, previous: '10', current: '12',
        steps: [{ phase: 'downloading', time: '2026-12-10T20:00:00Z' }],
        steam: { action: 'downloading', percent: 42.5 },
      },
    }
    const { unmount } = render(<Commands />)
    expect(screen.getByText('Installed before update: 10 · Target build: 12')).toBeInTheDocument()
    expect(within(screen.getByRole('log')).getByText(/Downloading Funcom server files/)).toBeInTheDocument()
    expect(within(screen.getByRole('log')).getByText(/downloading 42.5%/)).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Dismiss' })).not.toBeInTheDocument()
    expect(state.refresh).toHaveBeenCalled()
    expect(api).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    expect(within(screen.getByRole('log')).getByText(/downloading 42.5%/)).toBeInTheDocument()
    unmount()
    state.status.nextGenUpdate = {
      phase: 'done', running: false, steps: [
        { phase: 'downloading', time: '2026-12-10T20:00:00Z' },
        { phase: 'starting', time: '2026-12-10T20:00:45Z' },
        { phase: 'done', time: '2026-12-10T20:01:00Z' },
      ],
    }
    render(<Commands />)
    expect(within(screen.getByRole('log')).getByText(/Starting the battlegroup on the updated build/)).toBeInTheDocument()
    expect(within(screen.getByRole('log')).getByText(/Server update complete/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    expect(within(screen.getByRole('log')).getByText(/Server update complete/)).toBeInTheDocument()
  })

  it('remembers a dismissed completed log and shows the next update automatically', () => {
    state.search = 'task=updates'
    const completed = {
      phase: 'done', running: false,
      steps: [{ phase: 'done', time: '2026-12-10T20:01:00Z' }],
    }
    state.status = {
      vm: { ...fixture().state.vm!, backend: 'nextgen' },
      bg: null, ports: null, ts: '2026-12-10T20:01:00Z',
      nextGenUpdate: completed,
    }

    const { unmount } = render(<Commands />)
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss' }))
    expect(screen.queryByRole('log')).not.toBeInTheDocument()
    unmount()

    const { rerender } = render(<Commands />)
    expect(screen.queryByRole('log')).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Show last update log' }))
    expect(screen.getByRole('log')).toHaveTextContent('Server update complete')
    fireEvent.click(screen.getByRole('button', { name: 'Dismiss' }))

    state.status.nextGenUpdate = { phase: 'done', running: false, steps: [
      { phase: 'done', time: '2026-12-11T20:01:00Z' },
    ] }
    rerender(<Commands />)
    expect(screen.getByRole('log')).toHaveTextContent('Server update complete')
    expect(api).not.toHaveBeenCalled()
  })

  it('shows the recorded update failure and recovery after navigation', () => {
    state.search = 'task=updates'
    state.status = {
      vm: { ...fixture().state.vm!, backend: 'nextgen' },
      bg: null, ports: null, ts: '2026-12-10T20:01:00Z',
      nextGenUpdate: {
        phase: 'error', running: false, recoveryRequired: true,
        steps: [{ phase: 'error', time: '2026-12-10T20:00:00Z' }],
      },
    }
    render(<Commands />)
    expect(within(screen.getByRole('log')).getByText(/Server update failed/)).toBeInTheDocument()
    expect(screen.getByRole('alert')).toHaveTextContent('Recovery is required before another update.')
    expect(screen.queryByRole('button', { name: 'Dismiss' })).not.toBeInTheDocument()
  })

  it('opens the NextGen File Browser using the paired guest link', async () => {
    state.search = 'category=logs'
    state.data!.commands.push(command('open-file-browser', 'Open File Browser', { mode: 'InApp' }))
    state.data!.sections[1].push('open-file-browser')
    state.status = {
      vm: { ...fixture().state.vm!, backend: 'nextgen' },
      bg: null, ports: null, ts: '2026-12-10T20:00:00Z',
    }
    const popup = { opener: window, location: { replace: vi.fn() }, close: vi.fn() }
    vi.spyOn(window, 'open').mockReturnValue(popup as unknown as Window)
    vi.mocked(api)
      .mockResolvedValueOnce({ ok: true, nextGenTool: 'fileBrowser' })
      .mockResolvedValueOnce({ url: 'http://192.168.23.116:48100/' })
    render(<Commands />)
    await act(async () => {
      fireEvent.click(screen.getByRole('button', { name: /Open File Browser/ }))
    })
    expect(vi.mocked(api).mock.calls.map(([path]) => path)).toEqual([
      '/api/commands/run/open-file-browser', '/api/links/nextgen/fileBrowser',
    ])
    expect(popup.opener).toBeNull()
    expect(popup.location.replace).toHaveBeenCalledWith('http://192.168.23.116:48100/')
  })

  it('offers only update controls on the remote Owner updates shortcut', () => {
    state.local = false
    state.role = 'owner'
    state.search = 'task=updates'
    render(<Commands />)
    expect(screen.getAllByRole('article')).toHaveLength(1)
    expect(screen.getByRole('button', { name: 'Run Update server' })).toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
  })

  it('opens a requested command category from Classic without dispatch', () => {
    localStorage.removeItem(COMMAND_DECK_KEY)
    state.search = 'category=vm'
    render(<Commands />)
    expect(screen.getByRole('button', { name: 'Run Reboot VM' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Run Update server' })).not.toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
  })
  it('offers a mobile category picker and clears global search when choosing a category', () => {
    render(<Commands />)
    fireEvent.change(screen.getByRole('searchbox', { name: 'Search all commands' }), { target: { value: 'inspect/logs' } })
    expect(screen.getByRole('combobox', { name: 'Category' })).toHaveValue('search')
    fireEvent.change(screen.getByRole('combobox', { name: 'Category' }), { target: { value: 'vm' } })
    expect(screen.getByRole('searchbox', { name: 'Search all commands' })).toHaveValue('')
    expect(screen.getAllByRole('article')).toHaveLength(4)
    expect(screen.queryByRole('button', { name: 'Run Inspect logs' })).not.toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
  })
  it('opens a purpose-based category with several controls, and keeps all operations reachable', () => {
    render(<Commands />)
    expect(screen.getAllByRole('article').map(article => article.getAttribute('aria-label'))).toEqual([
      'Start battlegroup', 'Restart battlegroup', 'Update server', 'Stop battlegroup',
    ])
    expect(screen.queryByRole('button', { name: 'Run Reboot VM' })).not.toBeInTheDocument()
    fireEvent.click(choices().getByRole('button', { name: 'All controls' }))
    expect(screen.getAllByRole('article')).toHaveLength(11)
    selectTask(/^Apply INIs/)
    expect(screen.getAllByRole('article')).toHaveLength(1)
    expect(screen.getByRole('heading', { name: 'Configuration' })).toBeInTheDocument()
    selectTask(/^Start VM/)
    expect(screen.getAllByRole('article').map(article => article.getAttribute('aria-label'))).toEqual([
      'Start VM', 'Reboot VM', 'Delete VM', 'Startup',
    ])
    expect(screen.queryByRole('button', { name: /^Reorder / })).not.toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
    expect(state.navigate).not.toHaveBeenCalled()
  })

  it('searches across every category and restores the category after clearing without executing', () => {
    const confirm = vi.spyOn(window, 'confirm')
    render(<Commands />)
    const search = screen.getByRole('searchbox', { name: 'Search all commands' })
    fireEvent.change(search, { target: { value: 'game safely' } })
    expect(screen.getAllByRole('article')).toHaveLength(1)
    const run = screen.getByRole('button', { name: 'Run Restart battlegroup' })
    expect(run).toBeEnabled()
    fireEvent.change(search, { target: { value: 'inspect/logs' } })
    expect(screen.getAllByRole('article')).toHaveLength(1)
    expect(screen.getByRole('button', { name: 'Run Inspect logs' })).toBeInTheDocument()
    fireEvent.change(search, { target: { value: 'VM is not running' } })
    expect(screen.getByRole('button', { name: 'Run Stop battlegroup' })).toBeInTheDocument()
    fireEvent.change(search, { target: { value: 'no such operation' } })
    expect(screen.getByText('No matching commands.')).toBeInTheDocument()
    expect(screen.queryByRole('article')).not.toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Clear search' }))
    expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeInTheDocument()
    fireEvent.change(search, { target: { value: 'My VM' } })
    expect(screen.getAllByRole('article')).toHaveLength(3)
    expect(api).not.toHaveBeenCalled()
    expect(confirm).not.toHaveBeenCalled()
    expect(state.navigate).not.toHaveBeenCalled()
  })

  it('supports keyboard selection without dispatch and uses the original encoded run endpoint only on Run', async () => {
    vi.useRealTimers()
    const user = userEvent.setup()
    render(<Commands />)
    choices().getByRole('button', { name: 'Terminals & Tools' }).focus()
    await user.keyboard('{Enter}')
    expect(api).not.toHaveBeenCalled()
    vi.useFakeTimers()
    vi.mocked(api).mockResolvedValueOnce({ ok: true, name: 'inspect/logs', mode: 'InApp', pid: 42, started: '' })
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Run Inspect logs' })) })
    expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/run/inspect%2Flogs', { method: 'POST' })
    expect(screen.getByText("Launched 'inspect/logs' (PID 42) in a new console window.")).toBeInTheDocument()
    await act(async () => { await vi.advanceTimersByTimeAsync(1500) })
    expect(state.refresh).toHaveBeenCalledOnce()
    expect(state.forceRefresh).toHaveBeenCalledOnce()
  })

  it.each(['players_online', 'player_status_unknown'] as const)(
    'retains the %s guard, busy state, cancellation, and explicit forced retry',
    async conflict => {
      vi.mocked(api).mockRejectedValueOnce(new ApiError(409, 'Player safety check', {
        conflict, playersOnline: conflict === 'players_online' ? 1 : null,
        playerNames: ['Test player'], message: 'Confirm before continuing.',
      }))
      let answer!: (allow: boolean) => void
      const confirmation = new Promise<boolean>(resolve => { answer = resolve })
      const guard = vi.fn(() => confirmation)
      unregisterGuard = registerOnlinePlayerConfirmationHandler(guard)
      render(<Commands />)
      selectTask(/^Restart battlegroup/)
      expect(guard).not.toHaveBeenCalled()
      await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Run Restart battlegroup' })) })
      expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/run/restart', { method: 'POST' })
      expect(guard).toHaveBeenCalledOnce()
      expect(screen.getByRole('button', { name: 'Launching…' })).toBeDisabled()
      expect(screen.getAllByRole('button', { name: /^Run / }).every(button => button.hasAttribute('disabled'))).toBe(true)
      expect(choices().getAllByRole('button').every(button => button.hasAttribute('disabled'))).toBe(true)
      fireEvent.click(screen.getByRole('button', { name: 'Launching…' }))
      expect(api).toHaveBeenCalledOnce()
      await act(async () => { answer(false) })
      expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeEnabled()
      expect(api).toHaveBeenCalledOnce()
      expect(screen.queryByText(/Launch failed/)).not.toBeInTheDocument()

      unregisterGuard()
      unregisterGuard = registerOnlinePlayerConfirmationHandler(async () => true)
      vi.mocked(api).mockRejectedValueOnce(new ApiError(409, 'Player safety check', { conflict }))
      await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Run Restart battlegroup' })) })
      expect(vi.mocked(api).mock.calls).toEqual([
        ['/api/commands/run/restart', { method: 'POST' }],
        ['/api/commands/run/restart', { method: 'POST' }],
        ['/api/commands/run/restart?force=true', { method: 'POST' }],
      ])
    },
  )

  it('shows current VM requirements and unavailable reasons, updating the selected task from refreshed data', () => {
    const view = render(<Commands />)
    selectTask(/^Stop battlegroup/)
    expect(within(screen.getByRole('article', { name: 'Stop battlegroup' })).getByText('Requires a running VM.')).toBeInTheDocument()
    expect(screen.getByText('VM is not running.')).toBeInTheDocument()
    const run = screen.getByRole('button', { name: 'Run Stop battlegroup' })
    expect(run).toBeDisabled()
    fireEvent.click(run)
    expect(api).not.toHaveBeenCalled()
    const fresh = fixture()
    fresh.commands = fresh.commands.map(item => item.name === 'stop' ? { ...item, available: true, reason: '' } : item)
    state.data = fresh
    view.rerender(<Commands />)
    expect(screen.getByRole('button', { name: 'Run Stop battlegroup' })).toBeEnabled()
    expect(screen.queryByText('VM is not running.')).not.toBeInTheDocument()
  })

  it('keeps server actions unavailable to a remote player Admin even through a direct command view', () => {
    state.local = false
    state.role = 'admin'
    state.search = 'task=updates'
    render(<Commands />)
    expect(screen.queryByRole('button', { name: /^Run / })).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Check for server update' })).not.toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
  })

  it.each<PortalAccountRole>(['owner', null])(
    'preserves the remote command list for role %s, including an unplaced Owner update',
    role => {
      state.local = false
      state.role = role
      const data = fixture()
      data.sections[1] = data.sections[1].filter(name => name !== 'update')
      state.data = data
      render(<Commands />)
      fireEvent.click(choices().getByRole('button', { name: 'All controls' }))
      expect(screen.getAllByRole('article')).toHaveLength(role === 'owner' ? 8 : 6)
      for (const label of ['Start VM', 'Reboot VM', 'Startup', 'Start battlegroup', 'Restart battlegroup', 'Apply INIs']) {
        expect(screen.getByRole('button', { name: `Run ${label}` })).toBeInTheDocument()
      }
      expect(screen.queryByRole('button', { name: 'Run Update server' }) !== null).toBe(role === 'owner')
      expect(screen.queryByRole('button', { name: /Delete VM|Inspect logs|Open PowerShell/ })).not.toBeInTheDocument()
      expect(screen.queryByRole('button', { name: 'Run Stop battlegroup' }) !== null).toBe(role === 'owner')
      expect(screen.queryByRole('button', { name: 'Custom layout' })).not.toBeInTheDocument()
      expect(screen.queryByRole('button', { name: 'Reset layout' })).not.toBeInTheDocument()
      selectTask(/^Restart battlegroup/)
      expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeEnabled()
      expect(api).not.toHaveBeenCalled()
    },
  )

  it('opens the existing local PowerShell route only after the explicit Open action', () => {
    render(<Commands />)
    selectTask(/^Open PowerShell/)
    expect(state.navigate).not.toHaveBeenCalled()
    expect(screen.getByText("Open DST's embedded PowerShell terminal on this computer.")).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Open PowerShell' }))
    expect(state.navigate).toHaveBeenCalledExactlyOnceWith('/terminal')
    expect(api).not.toHaveBeenCalled()
  })

  it('retains saved custom sections without overriding the purpose-based categories', async () => {
    render(<Commands />)
    selectTask(/^Restart battlegroup/)
    fireEvent.click(screen.getByRole('button', { name: 'Custom layout' }))
    expect(screen.queryByRole('region', { name: 'Command controls' })).not.toBeInTheDocument()
    expect(screen.getAllByRole('button', { name: /^Reorder / })).toHaveLength(10)
    expect(screen.getByRole('button', { name: 'Reset layout' })).toBeInTheDocument()
    expect(api).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Game services' }))
    fireEvent.change(screen.getByRole('textbox'), { target: { value: 'Server tasks' } })
    fireEvent.keyDown(screen.getByRole('textbox'), { key: 'Enter' })
    expect(api).not.toHaveBeenCalled()
    await act(async () => { await vi.advanceTimersByTimeAsync(400) })
    expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/layout', {
      method: 'PUT',
      body: JSON.stringify({ sectionNames: ['My VM', 'Server tasks', 'Tools'], sections: fixture().sections }),
    })
    fireEvent.click(screen.getByRole('button', { name: 'Back to categories' }))
    expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeInTheDocument()
    expect(choices().getByRole('button', { name: 'Battlegroup', exact: true })).toHaveAttribute('aria-pressed', 'true')
  })

  it('retains the exact layout-reset confirmation and does not reset when declined', async () => {
    const confirm = vi.spyOn(window, 'confirm').mockReturnValue(false)
    render(<Commands />)
    fireEvent.click(screen.getByRole('button', { name: 'Custom layout' }))
    fireEvent.click(screen.getByRole('button', { name: 'Reset layout' }))
    expect(confirm).toHaveBeenCalledExactlyOnceWith('Reset the Commands page to its default layout (section names, order, and assignments)?')
    expect(api).not.toHaveBeenCalled()
    confirm.mockReturnValue(true)
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Reset layout' })) })
    expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/layout/reset', { method: 'POST' })
  })

  it('retains keyboard ordering through the original local drag handles without running a command', async () => {
    vi.useRealTimers()
    const user = userEvent.setup()
    const data = fixture()
    const order = data.sections.flat()
    const getRect = HTMLElement.prototype.getBoundingClientRect
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const label = this.firstElementChild?.getAttribute('aria-label')
      const index = order.indexOf(label?.replace('Reorder ', '') ?? '')
      return index < 0 ? getRect.call(this) : new DOMRect(0, index * 80, 300, 64)
    })
    render(<Commands />)
    await user.click(screen.getByRole('button', { name: 'Custom layout' }))
    screen.getByRole('button', { name: 'Reorder start-vm' }).focus()
    await user.keyboard('[Space][ArrowDown][Space]')
    await waitFor(() => expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/layout', {
      method: 'PUT',
      body: JSON.stringify({
        sectionNames: data.sectionNames,
        sections: [['reboot', 'start-vm', 'delete-vm'], data.sections[1], data.sections[2]],
      }),
    }))
  })

  it('retains classic sections, card actions, layout controls, and the local PowerShell link outside opt-in', async () => {
    localStorage.setItem(COMMAND_DECK_KEY, '0')
    render(<Commands />)
    expect(screen.queryByRole('searchbox')).not.toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Custom layout' })).not.toBeInTheDocument()
    expect(screen.getAllByRole('button', { name: /^Reorder / })).toHaveLength(10)
    expect(screen.getByRole('button', { name: 'Reset layout' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: /^Open PowerShell/ })).toBeInTheDocument()
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: /^1Restart battlegroup Console/ })) })
    expect(api).toHaveBeenCalledExactlyOnceWith('/api/commands/run/restart', { method: 'POST' })
  })

  it('preserves loading, error, refresh, and launch-failure feedback', async () => {
    state.data = null
    state.loading = true
    const view = render(<Commands />)
    expect(screen.getByText('Loading commands…')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Refresh' })).toBeDisabled()
    state.loading = false
    state.error = 'Commands could not be loaded.'
    view.rerender(<Commands />)
    expect(screen.getByText('Commands could not be loaded.')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Refresh' }))
    expect(state.refresh).toHaveBeenCalledOnce()
    expect(state.forceRefresh).toHaveBeenCalledOnce()

    state.data = fixture()
    state.error = null
    view.rerender(<Commands />)
    selectTask(/^Restart battlegroup/)
    vi.mocked(api).mockRejectedValueOnce(new Error('VM unavailable'))
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Run Restart battlegroup' })) })
    expect(screen.getByText('Launch failed: VM unavailable')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Run Restart battlegroup' })).toBeEnabled()
  })
})
