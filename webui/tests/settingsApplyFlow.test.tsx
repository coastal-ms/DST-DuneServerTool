import { useState } from 'react'
import { act, cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { ServerSettings } from '../src/pages/ServerSettings'
import { clearSettingsApplyResult, useSettingsApplyOperation } from '../src/hooks/useSettingsApplyOperation'
import { useSettingsDraft } from '../src/pages/gameconfig/settingsApplyContext'

const state = vi.hoisted(() => ({
  managed: true, stopped: false, outsideEdit: false, fail: '', events: [] as string[],
  gameOpen: false, advancedNeedsLocalFile: false, localChecks: 0,
  landsraadGoalAfterStart: '' as string,
  api: vi.fn(),
}))
vi.mock('../src/hooks/useStatus', () => ({ useStatus: () => ({
  status: { vm: { running: true }, bg: { state: state.stopped ? 'stopped' : 'running', gameServers: state.stopped ? [] : [{}] } },
  forceRefresh: async () => {},
}) }))
vi.mock('../src/api/client', async original => ({ ...await original<typeof import('../src/api/client')>(), api: state.api }))
vi.mock('../src/pages/gameconfig/StartupSettingsSync', () => ({ StartupSettingsSync: () => null }))
vi.mock('../src/pages/gameconfig/RegisTankSetup', () => ({ RegisTankSetup: () => null }))
vi.mock('../src/pages/gameconfig/ServerIniBackups', () => ({ ServerIniBackups: () => null }))
vi.mock('../src/pages/gameconfig/OfficialRetailServerSettingsCard', () => ({ OfficialRetailServerSettingsCard: ({ children }: { children: (arg: object) => React.ReactNode }) => <><Draft id="official" />{children({})}</> }))
vi.mock('../src/pages/GameConfig', () => ({ GameConfig: () => <Draft id="advanced" /> }))

function Draft({ id }: { id: string }) {
  const [value, setValue] = useState('old')
  const validateLocal = async () => {
    if (id !== 'advanced' || !state.advancedNeedsLocalFile) return
    state.localChecks++
    if (state.gameOpen) throw new Error('Close Dune: Awakening before applying client Game.ini settings.')
  }
  useSettingsDraft(id, {
    ready: true,
    changes: value === 'old' ? [] : [{ label: id, before: 'old', after: value, target: 'Server only' }],
    validateLocal,
    validate: async () => {
      await validateLocal()
      if (state.outsideEdit) throw new Error('Outside edit detected')
    },
    apply: async () => {
      state.events.push(`save:${id}:${value}`)
      if (state.fail === id) throw new Error(`${id} write failed`)
      setValue('old')
      if (id === 'advanced' && state.landsraadGoalAfterStart) return { landsraadGoalAfterStart: state.landsraadGoalAfterStart }
    },
  })
  return <input aria-label={`${id} value`} value={value} onChange={e => setValue(e.target.value)} />
}

beforeEach(() => {
  clearSettingsApplyResult()
  state.managed = true; state.stopped = false; state.outsideEdit = false; state.fail = ''; state.events = []
  state.gameOpen = false; state.advancedNeedsLocalFile = false; state.localChecks = 0
  state.landsraadGoalAfterStart = ''
  state.api.mockReset().mockImplementation(async (path: string, options?: RequestInit) => {
    if (path === '/api/map-settings') return { targets: [] }
    if (path === '/api/gameconfig/retail-startup-sync') return { enabled: state.managed }
    if (path === '/api/status/refresh') return { vm: { running: true }, bg: { state: state.stopped ? 'stopped' : 'running', gameServers: state.stopped ? [] : [{}] } }
    if (path.startsWith('/api/commands/run/stop')) { state.events.push('stop'); state.stopped = true; return { ok: true } }
    if (path.startsWith('/api/gameconfig/reload-pods')) {
      state.events.push('deploy:start')
      expect(JSON.parse(options?.body as string)).toEqual({ startStopped: true, ...(state.landsraadGoalAfterStart ? { landsraadGoalAfterStart: state.landsraadGoalAfterStart } : {}) })
      return { message: state.landsraadGoalAfterStart ? 'Start launched. Updated the current term goal.' : 'Start launched' }
    }
    throw new Error(`Unexpected ${path}`)
  })
})
afterEach(() => { cleanup(); vi.useRealTimers() })

async function editBothAndReview() {
  fireEvent.change(screen.getByLabelText('official value'), { target: { value: 'official draft' } })
  fireEvent.click(screen.getByRole('button', {name:'Additional Rules'}))
  fireEvent.change(screen.getByLabelText('advanced value'), { target: { value: 'advanced draft' } })
  fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))
  return await screen.findByRole('alertdialog')
}

it('reviews both drafts, preserves them across tabs, and stops before writing and deploying once', async () => {
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  expect(dialog).toHaveTextContent('old → official draft')
  expect(dialog).toHaveTextContent('old → advanced draft')
  expect(state.events).toEqual([])
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  fireEvent.click(screen.getByRole('button', { name: 'Applying settings… (2)' }))
  await waitFor(() => expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft', 'deploy:start']), { timeout: 4000 })
  expect(await screen.findByRole('status')).toHaveTextContent('Start launched')
  expect(within(screen.getByRole('region', { name: 'Settings actions' })).getByRole('status')).toHaveTextContent('Start launched')
})

it('blocks Save before review with Dune open for local edits, and retries the same draft after it closes', async () => {
  state.gameOpen = true
  state.advancedNeedsLocalFile = true
  render(<ServerSettings />)
  fireEvent.click(screen.getByRole('button', { name: 'Additional Rules' }))
  fireEvent.change(screen.getByLabelText('advanced value'), { target: { value: 'advanced draft' } })
  fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))

  expect(await screen.findByRole('alert')).toHaveTextContent('Close Dune: Awakening')
  expect(screen.queryByRole('alertdialog')).not.toBeInTheDocument()
  expect(screen.getByLabelText('advanced value')).toHaveValue('advanced draft')
  expect(state.events).toEqual([])

  state.gameOpen = false
  fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))
  const dialog = await screen.findByRole('alertdialog')
  expect(dialog).toHaveTextContent('old → advanced draft')
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(state.events).toEqual(['stop', 'save:advanced:advanced draft', 'deploy:start']), { timeout: 4000 })
})

it('passes the saved Landsraad goal to startup only after the reviewed edits are saved', async () => {
  state.landsraadGoalAfterStart = '5000'
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(within(screen.getByRole('region', { name: 'Settings actions' })).getByRole('status')).toHaveTextContent('Updated the current term goal'), { timeout: 4000 })
  expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft', 'deploy:start'])
})

it('still reviews server-only settings while Dune is open', async () => {
  state.gameOpen = true
  state.advancedNeedsLocalFile = true
  render(<ServerSettings />)
  fireEvent.change(screen.getByLabelText('official value'), { target: { value: 'server draft' } })
  fireEvent.click(screen.getByRole('button', { name: /Save settings/ }))

  expect(await screen.findByRole('alertdialog')).toHaveTextContent('old → server draft')
  expect(state.localChecks).toBe(0)
})

it('blocks the approved save before stopping if Dune opens during review', async () => {
  state.advancedNeedsLocalFile = true
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  state.gameOpen = true
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))

  expect(await screen.findByRole('alert')).toHaveTextContent('Close Dune: Awakening')
  expect(state.events).toEqual([])
})

it('keeps manual mode off, saves files only and leaves the battlegroup stopped', async () => {
  state.managed = false
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  expect(dialog).toHaveTextContent('stop the battlegroup and save the files')
  expect(dialog).toHaveTextContent('Configuration management stays off')
  expect(within(dialog).queryByRole('checkbox')).not.toBeInTheDocument()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save files; leave stopped' }))
  expect(await screen.findByText(/Settings saved to files only/, {}, { timeout: 4000 })).toBeInTheDocument()
  expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft'])
})

it('rejects an outside edit before sending stop or any writes', async () => {
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  state.outsideEdit = true
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  expect(await screen.findByRole('alert')).toHaveTextContent('Outside edit detected')
  expect(state.events).toEqual([])
  expect(screen.getByLabelText('advanced value')).toHaveValue('advanced draft')
})

it('reports a partial save, preserves the failed draft, and never starts after a write failure', async () => {
  state.fail = 'advanced'
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  expect(await screen.findByRole('alert', {}, { timeout: 4000 })).toHaveTextContent('Already saved: official')
  expect(within(screen.getByRole('region', { name: 'Settings actions' })).getByRole('alert')).toHaveTextContent('Already saved: official')
  expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft'])
  expect(screen.getByLabelText('advanced value')).toHaveValue('advanced draft')
})

it('cancels the review without changing files or server state', async () => {
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }))
  expect(state.events).toEqual([])
  expect(screen.getByLabelText('advanced value')).toHaveValue('advanced draft')
})

it('defaults to deploying and starting an already stopped managed battlegroup', async () => {
  state.stopped = true
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  expect(within(dialog).getByRole('checkbox')).toBeChecked()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(state.events).toEqual(['save:official:official draft', 'save:advanced:advanced draft', 'deploy:start']))
})

it('leaves a managed battlegroup stopped when the user deliberately unchecks starting', async () => {
  state.stopped = true
  render(<ServerSettings />)
  const dialog = await editBothAndReview()
  expect(within(dialog).getByRole('checkbox')).toBeChecked()
  fireEvent.click(within(dialog).getByRole('checkbox'))
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save files; leave stopped' }))
  await waitFor(() => expect(state.events).toEqual(['save:official:official draft', 'save:advanced:advanced draft']))
  expect(await screen.findByRole('status')).toHaveTextContent('remains stopped')
})

it.each([true, false])('deploys saved timer settings without new drafts (stopped: %s)', async stopped => {
  state.stopped = stopped
  render(<ServerSettings />)
  fireEvent.click(screen.getByRole('button', { name: 'Apply saved settings' }))
  const dialog = await screen.findByRole('alertdialog')
  expect(dialog).toHaveTextContent('Apply saved server settings')
  expect(dialog).toHaveTextContent('including changes saved by specialized controls such as the land-claim timer')
  expect(within(dialog).getByRole('checkbox')).toBeChecked()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Apply saved settings & start battlegroup' }))
  await waitFor(() => expect(state.events).toEqual(stopped ? ['deploy:start'] : ['stop', 'deploy:start']), { timeout: 4000 })
  const checks = state.api.mock.calls.filter(([path]) => path === '/api/status/refresh')
  expect(checks.length).toBeGreaterThan(0)
  for (const [, options] of checks) expect(JSON.parse(options.body)).toEqual({ lifecycleOnly: true })
})

function ApplyObserver() {
  const state = useSettingsApplyOperation()
  return <output data-testid="apply-observer">{JSON.stringify(state)}</output>
}

it('finishes the approved saves and restart after navigating away while stop is pending', async () => {
  let releaseStop!: () => void
  const stopped = new Promise<void>(resolve => { releaseStop = resolve })
  const original = state.api.getMockImplementation()!
  state.api.mockImplementation(async (path: string, options?: RequestInit) => {
    if (path.startsWith('/api/commands/run/stop')) await stopped
    return original(path, options)
  })
  const settings = render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(state.api).toHaveBeenCalledWith('/api/commands/run/stop', expect.anything()))
  // A later form render must not replace the values the user already approved.
  fireEvent.change(screen.getByLabelText('advanced value'), { target: { value: 'not approved' } })
  settings.unmount()
  render(<ApplyObserver />)
  expect(screen.getByTestId('apply-observer')).toHaveTextContent('"running":true')
  await act(async () => { releaseStop() })
  await waitFor(() => expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft', 'deploy:start']), { timeout: 4000 })
  await waitFor(() => expect(screen.getByTestId('apply-observer')).toHaveTextContent('"running":false'))
  expect(screen.getByTestId('apply-observer')).toHaveTextContent('Start launched')
})

it('keeps the second mounted settings page locked while the original apply continues', async () => {
  let releaseStop!: () => void
  const stopped = new Promise<void>(resolve => { releaseStop = resolve })
  const original = state.api.getMockImplementation()!
  state.api.mockImplementation(async (path: string, options?: RequestInit) => {
    if (path.startsWith('/api/commands/run/stop')) await stopped
    return original(path, options)
  })
  const settings = render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(state.api).toHaveBeenCalledWith('/api/commands/run/stop', expect.anything()))
  settings.unmount()
  render(<ServerSettings />)
  expect(screen.getByRole('button', { name: /Applying settings/ })).toBeDisabled()
  await act(async () => { releaseStop() })
  await waitFor(() => expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft', 'deploy:start']), { timeout: 4000 })
})

it('reports a save failure after navigation and does not restart', async () => {
  state.fail = 'advanced'
  let releaseStop!: () => void
  const stopped = new Promise<void>(resolve => { releaseStop = resolve })
  const original = state.api.getMockImplementation()!
  state.api.mockImplementation(async (path: string, options?: RequestInit) => {
    if (path.startsWith('/api/commands/run/stop')) await stopped
    return original(path, options)
  })
  const settings = render(<ServerSettings />)
  const dialog = await editBothAndReview()
  fireEvent.click(within(dialog).getByRole('button', { name: 'Save & start battlegroup' }))
  await waitFor(() => expect(state.api).toHaveBeenCalledWith('/api/commands/run/stop', expect.anything()))
  settings.unmount()
  render(<ApplyObserver />)
  await act(async () => { releaseStop() })
  await waitFor(() => expect(screen.getByTestId('apply-observer')).toHaveTextContent('Already saved: official'), { timeout: 4000 })
  expect(state.events).toEqual(['stop', 'save:official:official draft', 'save:advanced:advanced draft'])
})
