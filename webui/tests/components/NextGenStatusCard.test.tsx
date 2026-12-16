import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { api } from '../../src/api/client'
import { NextGenStatusCard } from '../../src/pages/settings/NextGenStatusCard'

const world = 'sh-0123456789abcdef-abcdef'
const detectUrl = '/api/setup/nextgen/public-address?world=' + world
vi.mock('../../src/api/client', () => ({ api: vi.fn() }))
vi.mock('../../src/util/viewer', () => ({ desktopServerTarget: () => world }))

function mockApis(saved: string, detect: () => Promise<{ publicAddress: string }>,
  save?: () => Promise<{ publicAddress: string; restarted: boolean }>) {
  vi.mocked(api).mockImplementation(async path => {
    if (path === '/api/setup/nextgen/connection') {
      return { configured: true, control: true, reachable: true, name: 'Lab', endpoint: '192.168.4.30', worldId: world,
        playerAccess: { publicAddress: saved, mapUdpPorts: '7777-7814' } }
    }
    if (path === detectUrl) return detect()
    if (path === '/api/setup/nextgen/player-access' && save) return save()
    if (path === '/api/setup/nextgen/local-vm') return { found: false, addresses: [] }
    if (path === '/api/setup/nextgen/provision') return { phase: 'idle' }
    throw new Error('Unexpected request: ' + path)
  })
}

beforeEach(() => localStorage.clear())
afterEach(() => { cleanup(); vi.clearAllMocks() })

it('guides missing Windows prerequisites before offering local guest installation', async () => {
  vi.mocked(api).mockImplementation(async path => {
    if (path === '/api/setup/nextgen/connection') return { configured: false }
    if (path === '/api/setup/nextgen/local-vm') return { found: false, addresses: [], prerequisites: { missing: ['Hyper-V'] } }
    if (path === '/api/setup/nextgen/provision') return { phase: 'idle' }
    if (path === '/api/setup/nextgen/windows-prerequisites') return {
      restartRequired: true, localGuest: { found: false, addresses: [], switches: ['Default Switch'] },
    }
    throw new Error('Unexpected request: ' + path)
  })
  render(<NextGenStatusCard setup />)
  expect(screen.queryByRole('button', { name: 'Install NextGen on this PC' })).not.toBeInTheDocument()
  fireEvent.click(await screen.findByRole('button', { name: 'Prepare Windows' }))
  expect(await screen.findByText(/Restart Windows to finish preparing/)).toBeVisible()
  expect(api).toHaveBeenCalledWith('/api/setup/nextgen/windows-prerequisites', {
    method: 'POST', body: JSON.stringify({ location: 'local' }),
  })
  expect(screen.queryByRole('button', { name: 'Install NextGen on this PC' })).not.toBeInTheDocument()
})

it('guides a fresh local installation and submits pairing without manual connection details', async () => {
  const pairing = { endpoint: '192.168.4.30', worldId: world, hostKey: 'fixture-key' }
  let provisioned = false
  vi.mocked(api).mockImplementation(async (path, options) => {
    if (path === '/api/setup/nextgen/connection') return { configured: false }
    if (path === '/api/setup/nextgen/local-vm') return { found: false, addresses: [], switches: ['Default Switch'] }
    if (path === '/api/setup/nextgen/provision') {
      if (options?.method === 'POST') provisioned = true
      return provisioned ? { phase: 'ready', local: true, pairing } : { phase: 'idle' }
    }
    if (path === '/api/setup/nextgen/profile') return { configured: true, worldId: world }
    if (path === '/api/setup/nextgen/backend') return new Promise(() => {})
    throw new Error('Unexpected request: ' + path)
  })

  render(<NextGenStatusCard setup />)
  const install = await screen.findByRole('button', { name: 'Install NextGen on this PC' })
  expect(install).toBeDisabled()
  fireEvent.change(screen.getByLabelText('Funcom self-hosting token for the new world'), { target: { value: 'fixture.header.signature' } })
  fireEvent.click(install)
  expect(api).toHaveBeenCalledWith('/api/setup/nextgen/provision', {
    method: 'POST', body: JSON.stringify({ location: 'local', lanHost: '', switchName: 'Default Switch', token: 'fixture.header.signature' }),
  })
  await waitFor(() => expect(api).toHaveBeenCalledWith('/api/setup/nextgen/profile', {
    method: 'PUT', body: JSON.stringify({ ...pairing, managedKey: true }),
  }))
  expect(api).toHaveBeenCalledWith('/api/setup/nextgen/backend', {
    method: 'PUT', body: JSON.stringify({ target: world }),
  })
})

describe('NextGen public address prefill', () => {
  it('checks the paired world for P34 and leaves the detected address unsaved', async () => {
    mockApis('9.9.9.9', async () => ({ publicAddress: '8.8.4.4' }))
    const existing = vi.mocked(api).getMockImplementation()!
    const checkPath = '/api/setup/nextgen/p34?world=' + world
    vi.mocked(api).mockImplementation(async (path, options) => {
      if (path === checkPath) {
        return { configuredAddress: '9.9.9.9', detectedAddress: '8.8.4.4', repairAddress: '8.8.4.4',
          summary: 'The saved public IP differs from the public IP detected on the VM.', maps: [] }
      }
      return existing(path, options)
    })
    render(<NextGenStatusCard />)
    fireEvent.click(await screen.findByRole('button', { name: 'Run check' }))
    fireEvent.click(await screen.findByRole('button', { name: 'Use detected IP' }))
    expect(api).toHaveBeenCalledWith(checkPath)
    expect(screen.getByLabelText('Public IPv4 address')).toHaveValue('8.8.4.4')
    expect(screen.getByRole('button', { name: 'Save player access' })).toBeEnabled()
    expect(api).not.toHaveBeenCalledWith('/api/setup/nextgen/player-access', expect.anything())
  })

  it('shows that saving Player Access is in progress, then that the battlegroup is starting', async () => {
    let complete!: (value: { publicAddress: string; restarted: boolean }) => void
    mockApis('9.9.9.9', async () => ({ publicAddress: '8.8.4.4' }),
      () => new Promise(resolve => { complete = resolve }))
    render(<NextGenStatusCard />)
    expect(await screen.findByLabelText('Public IPv4 address')).toHaveValue('9.9.9.9')
    fireEvent.change(screen.getByLabelText('Network mode'), { target: { value: 'private' } })
    fireEvent.click(screen.getByRole('button', { name: 'Save player access' }))
    expect(screen.getByRole('status')).toHaveTextContent('Applying settings and restarting the battlegroup')
    await act(async () => complete({ publicAddress: '', restarted: true }))
    expect(screen.getByRole('status')).toHaveTextContent('The battlegroup is starting with the new settings.')
  })

  it('detects when Public is selected and leaves saving to the user', async () => {
    let complete!: (value: { publicAddress: string }) => void
    mockApis('', () => new Promise(resolve => { complete = resolve }))
    // Settle the paired world's saved settings before changing the mode.
    await act(async () => { render(<NextGenStatusCard />) })
    const mode = screen.getByLabelText('Network mode')
    expect(mode).toHaveValue('private')
    expect(api).not.toHaveBeenCalledWith(detectUrl, expect.anything())
    fireEvent.change(mode, { target: { value: 'public' } })
    const address = screen.getByLabelText('Public IPv4 address')
    expect(address).toHaveValue('')
    expect(api).toHaveBeenCalledWith(detectUrl, expect.objectContaining({ signal: expect.any(AbortSignal) }))
    await act(async () => complete({ publicAddress: '8.8.4.4' }))
    expect(address).toHaveValue('8.8.4.4')
    expect(screen.getByRole('button', { name: 'Save player access' })).toBeEnabled()
    expect(api).not.toHaveBeenCalledWith('/api/setup/nextgen/player-access', expect.anything())
  })

  it('keeps a manual edit even if detection returns afterward', async () => {
    let complete!: (value: { publicAddress: string }) => void
    mockApis('', () => new Promise(resolve => { complete = resolve }))
    await act(async () => { render(<NextGenStatusCard />) })
    fireEvent.change(screen.getByLabelText('Network mode'), { target: { value: 'public' } })
    const input = screen.getByLabelText('Public IPv4 address')
    fireEvent.change(input, { target: { value: '9.9.9.9' } })
    await act(async () => complete({ publicAddress: '8.8.4.4' }))
    expect(input).toHaveValue('9.9.9.9')
  })

  it('keeps the saved public address without trying another lookup', async () => {
    mockApis('9.9.9.9', async () => ({ publicAddress: '8.8.4.4' }))
    render(<NextGenStatusCard />)
    expect(await screen.findByLabelText('Public IPv4 address')).toHaveValue('9.9.9.9')
    expect(api).not.toHaveBeenCalledWith(detectUrl, expect.anything())
  })
})
