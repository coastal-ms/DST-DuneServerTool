import { afterEach, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { StatusProvider, useStatus } from '../src/hooks/useStatus'

const request = vi.hoisted(() => vi.fn())
vi.mock('../src/api/client', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/client')>(),
  api: (path: string, ...args: unknown[]) => path === '/api/v1/maps/vm-helper/resume'
    ? Promise.resolve({ pending: false })
    : request(path, ...args),
}))
vi.mock('../src/hooks/useInstallationMode', () => ({ useSoloInstallation: () => false }))
vi.mock('../src/hooks/useHealthRefresh', () => ({ useHealthRefreshPreset: () => ({ statusIntervalMs: 0 }) }))

afterEach(() => { cleanup(); localStorage.clear(); vi.clearAllMocks() })

it('publishes the manual forced response immediately and rejects an older poll completing afterward', async () => {
  let finishPoll!: (value: unknown) => void
  const snapshot = (status: string) => ({
    ts: new Date().toISOString(), vm: { running: true },
    bg: { state: 'running' }, ports: { results: [{ port: 31982, status }] },
  })
  localStorage.setItem('dst.status.last.v1', JSON.stringify({ savedAt: Date.now(), status: snapshot('closed') }))
  request.mockImplementation((path: string) => {
    if (path === '/api/status') return new Promise(resolve => { finishPoll = resolve })
    if (path === '/api/status/refresh') return Promise.resolve(snapshot('open'))
    throw new Error(`Unexpected ${path}`)
  })
  function Consumer() {
    const status = useStatus()
    return <button onClick={() => void status.forceRefresh()}>{status.status?.ports?.results[0].status}</button>
  }
  render(<StatusProvider><Consumer /></StatusProvider>)
  fireEvent.click(screen.getByRole('button', { name: 'closed' }))
  await waitFor(() => expect(screen.getByRole('button')).toHaveTextContent('open'))
  expect(request).toHaveBeenCalledWith('/api/status/refresh', { method: 'POST' })
  await act(async () => { finishPoll(snapshot('closed')) })
  expect(screen.getByRole('button')).toHaveTextContent('open')
  expect(request.mock.calls.filter(([path]) => path === '/api/status')).toHaveLength(1)
  expect(JSON.parse(localStorage.getItem('dst.status.last.v1')!).status.ports.results[0].status).toBe('open')
})

it('shows manual refresh progress, coalesces repeat clicks and surfaces failures without waiting for a poll', async () => {
  let rejectRefresh!: (error: Error) => void
  const snapshot = {ts: new Date().toISOString(), vm: {running:true}, ports:{results:[{port:31982,status:'unknown'}]}}
  request.mockImplementation((path: string) => path === '/api/status'
    ? Promise.resolve(snapshot)
    : new Promise((_resolve, reject) => { rejectRefresh = reject }))
  function Consumer() {
    const status = useStatus()
    return <><button onClick={() => void status.forceRefresh()}>Check now</button>
      <output>{status.loading ? 'Checking' : 'Idle'}</output>
      {status.error && <p role="alert">{status.error}</p>}</>
  }
  render(<StatusProvider><Consumer /></StatusProvider>)
  await screen.findByText('Idle')
  fireEvent.click(screen.getByRole('button', {name:'Check now'}))
  fireEvent.click(screen.getByRole('button', {name:'Check now'}))
  expect(screen.getByText('Checking')).toBeInTheDocument()
  expect(request.mock.calls.filter(([path]) => path === '/api/status/refresh')).toHaveLength(1)
  await act(async () => { rejectRefresh(new Error('Connection interrupted')) })
  expect(screen.getByRole('alert')).toHaveTextContent('Status refresh failed: Connection interrupted')
  expect(screen.getByText('Idle')).toBeInTheDocument()
})

it('surfaces a failed automatic VM management update and lets the user retry it', async () => {
  const update = vi.fn()
    .mockRejectedValueOnce(new Error('The guest is busy.'))
    .mockResolvedValueOnce({ ok: true, changed: 1 })
  request.mockImplementation((path: string) => {
    if (path === '/api/status') {
      return Promise.resolve({ ts: new Date().toISOString(), vm: { name: 'NextGen', running: true, backend: 'nextgen' } })
    }
    if (path === '/api/commands/run/update-runtime') return update()
    throw new Error(`Unexpected ${path}`)
  })
  function Consumer() {
    const { vmManagementUpdate, retryVmManagementUpdate } = useStatus()
    return <>
      <output>{vmManagementUpdate?.phase ?? 'Idle'}</output>
      {vmManagementUpdate?.phase === 'failed' && <>
        <p role="alert">{vmManagementUpdate.message}</p>
        <button onClick={retryVmManagementUpdate}>Retry update</button>
      </>}
    </>
  }
  render(<StatusProvider><Consumer /></StatusProvider>)
  expect(await screen.findByRole('alert')).toHaveTextContent('The guest is busy.')
  expect(update).toHaveBeenCalledTimes(1)
  fireEvent.click(screen.getByRole('button', { name: 'Retry update' }))
  await screen.findByText('current')
  expect(update).toHaveBeenCalledTimes(2)
  expect(screen.queryByRole('alert')).toBeNull()
  expect(request).toHaveBeenCalledWith('/api/commands/run/update-runtime', {
    method: 'POST', body: JSON.stringify({ automatic: true }),
  })
})

it('keeps the VM management status current after an already-up-to-date check', async () => {
  request.mockImplementation((path: string) => {
    if (path === '/api/status' || path === '/api/status/refresh') {
      return Promise.resolve({ ts: new Date().toISOString(), vm: { name: 'NextGen', running: true, backend: 'nextgen' } })
    }
    if (path === '/api/commands/run/update-runtime') return Promise.resolve({ ok: true, changed: 0 })
    throw new Error(`Unexpected ${path}`)
  })
  function Consumer() {
    const { vmManagementUpdate, forceRefresh } = useStatus()
    return <>
      <output>{vmManagementUpdate?.phase ?? 'Idle'}</output>
      <button onClick={() => void forceRefresh()}>Refresh status</button>
    </>
  }
  render(<StatusProvider><Consumer /></StatusProvider>)
  await screen.findByText('current')
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Refresh status' })) })
  expect(screen.getByText('current')).toBeInTheDocument()
  expect(request.mock.calls.filter(([path]) => path === '/api/commands/run/update-runtime')).toHaveLength(1)
})
