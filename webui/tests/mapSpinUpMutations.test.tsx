import { act, cleanup, render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { MapSpinUp } from '../src/pages/MapSpinUp'
import { getKeepWarmStartupSequence, getMapSpinUp, setHaggaLifecycle, setMapPartySharing, setMapSpinUp } from '../src/api/mapSpinUp'
import { getMapState, type MapState } from '../src/api/maps'

vi.mock('../src/api/mapSpinUp', () => ({
  getKeepWarmStartupSequence: vi.fn(),
  getMapSpinUp: vi.fn(),
  setHaggaLifecycle: vi.fn(),
  setMapSpinUp: vi.fn(),
  setMapPartySharing: vi.fn(),
}))
vi.mock('../src/api/maps', () => ({
  fixOnDemandPartitions: vi.fn(),
  getMapState: vi.fn(),
  restartMapPods: vi.fn(),
}))
vi.mock('../src/hooks/useStatus', () => ({
  useStatus: () => ({ status: { vm: { running: true } } }),
}))
vi.mock('../src/hooks/useReducedRoutineUi', () => ({
  confirmRoutineAction: vi.fn(),
}))
vi.mock('../src/pages/gameconfig/SpicefieldsCard', () => ({
  SpicefieldsCard: () => null,
}))

const map = {
  map: 'CB_Story_DestroyedZanovar',
  label: 'Zanovar',
  group: 'supported' as const,
  minServers: 0,
  enabled: false,
  supportsPartySharing: true,
  sharedParties: false,
}

beforeEach(() => {
  localStorage.clear()
  vi.mocked(getKeepWarmStartupSequence).mockResolvedValue({ enabled: false })
  vi.mocked(getMapSpinUp).mockResolvedValue({ ok: true, maps: [map] })
})

afterEach(() => {
  cleanup()
  vi.clearAllMocks()
})

describe('Map Spin-Up mutation feedback', () => {
  it('requires the manual travel warning before stopping Hagga and exposes Start after it stops', async () => {
    const user = userEvent.setup()
    vi.mocked(getMapSpinUp).mockResolvedValue({ ok: true, maps: [], hagga: { state: 'ready' } })
    vi.mocked(setHaggaLifecycle).mockResolvedValue({ ok: true, message: 'Requested.' })
    const confirm = vi.spyOn(window, 'confirm').mockReturnValue(false)
    try {
      render(<MapSpinUp embedded />)
      const stop = await screen.findByRole('button', { name: 'Stop Hagga' })
      expect(screen.getByText(/travel will not start hagga automatically for any player/i)).toBeVisible()
      await user.click(stop)
      expect(confirm).toHaveBeenCalledWith(expect.stringMatching(/for any player/i))
      expect(setHaggaLifecycle).not.toHaveBeenCalled()
      confirm.mockReturnValue(true)
      vi.mocked(getMapSpinUp).mockResolvedValue({ ok: true, maps: [], hagga: { state: 'stopped' } })
      await user.click(stop)
      expect(setHaggaLifecycle).toHaveBeenCalledWith(false)
      const start = await screen.findByRole('button', { name: 'Start Hagga' })
      vi.mocked(getMapSpinUp).mockResolvedValue({ ok: true, maps: [], hagga: { state: 'starting' } })
      await user.click(start)
      expect(setHaggaLifecycle).toHaveBeenCalledWith(true)
      expect(screen.getByRole('status')).toHaveTextContent('Starting')
      expect(screen.getByRole('button', { name: 'Start Hagga' })).toBeDisabled()
    } finally {
      confirm.mockRestore()
    }
  })

  it('warns about memory before enabling Polar Sink and does nothing on Cancel', async () => {
    const user = userEvent.setup()
    const polar = { ...map, map: 'PolarCap_1', label: 'Polar Sink', supportsPartySharing: false }
    vi.mocked(getMapSpinUp).mockResolvedValue({ ok: true, maps: [polar] })
    vi.mocked(setMapSpinUp).mockResolvedValue({ ok: true, map: polar.map })
    const confirm = vi.spyOn(window, 'confirm').mockReturnValueOnce(false).mockReturnValueOnce(true)
    try {
      render(<MapSpinUp embedded />)
      const toggle = await screen.findByRole('checkbox', { name: /Polar Sink/ })
      await user.click(toggle)
      expect(confirm).toHaveBeenCalledWith(expect.stringContaining('48 GiB'))
      expect(setMapSpinUp).not.toHaveBeenCalled()
      expect(toggle).not.toBeChecked()
      await user.click(toggle)
      expect(setMapSpinUp).toHaveBeenCalledWith(polar.map, true)
    } finally {
      confirm.mockRestore()
    }
  })
  it('reports a warm Deep Desert as ready only after the game confirms it', async () => {
    const deepDesert = { ...map, map: 'DeepDesert_1', label: 'Deep Desert', minServers: 1, enabled: true }
    vi.mocked(getMapSpinUp).mockResolvedValueOnce({ ok: true, maps: [{ ...deepDesert, gameReady: false }] })
    const view = render(<MapSpinUp embedded />)
    expect(await screen.findByText('Waiting for game readiness')).toBeInTheDocument()
    expect(screen.queryByText('Ready for travel')).not.toBeInTheDocument()
    view.unmount()

    vi.mocked(getMapSpinUp).mockResolvedValueOnce({ ok: true, maps: [{ ...deepDesert, gameReady: true }] })
    render(<MapSpinUp embedded />)
    expect(await screen.findByText('Ready for travel')).toBeInTheDocument()
  })
  it('lets an operator turn off a loading map and ignores its outstanding readiness result', async () => {
    const user = userEvent.setup()
    const polar = { ...map, map: 'PolarCap_1', label: 'Polar Sink', minServers: 1, enabled: true, gameReady: false }
    vi.mocked(getMapSpinUp)
      .mockResolvedValueOnce({ ok: true, maps: [polar] })
      .mockResolvedValue({ ok: true, maps: [{ ...polar, minServers: 0, enabled: false }] })
    vi.mocked(setMapSpinUp).mockResolvedValue({ ok: true, map: polar.map })
    let resolveReadiness!: (state: MapState) => void
    vi.mocked(getMapState).mockReturnValueOnce(new Promise(resolve => { resolveReadiness = resolve }))

    render(<MapSpinUp embedded />)
    await screen.findByText(/Loading… 0:01/, {}, { timeout: 3000 })
    const toggle = screen.getByRole('checkbox', { name: /Polar Sink/ })
    expect(toggle).toBeChecked()
    expect(toggle).toBeEnabled()
    expect(getMapState).toHaveBeenCalledWith('polarsink')
    await user.click(toggle)
    expect(setMapSpinUp).toHaveBeenCalledExactlyOnceWith(polar.map, false)
    await screen.findByText('Polar Sink spin-up disabled.')

    await act(async () => resolveReadiness({
      ok: true, key: 'polarsink', label: 'Polar Sink', present: true, setCount: 1,
      totalReplicas: 1, hasDisabledPart: false, running: true, sets: [],
    }))
    expect(toggle).not.toBeChecked()
    expect(screen.queryByText(/ready for travel \(took/i)).not.toBeInTheDocument()
    expect(getMapSpinUp).toHaveBeenCalledTimes(2)
  })
  it('keeps a failed toggle result visible after refresh without a success-styled duplicate', async () => {
    const user = userEvent.setup()
    vi.mocked(setMapSpinUp).mockResolvedValue({
      ok: false,
      map: map.map,
      message: 'Spin-up update failed.',
    })
    render(<MapSpinUp embedded />)

    await screen.findByText('Zanovar')
    await user.click(screen.getByRole('checkbox', { name: /Zanovar CB_Story_DestroyedZanovar/ }))

    await waitFor(() => expect(getMapSpinUp).toHaveBeenCalledTimes(2))
    expect(screen.getByText('Spin-up update failed.')).toHaveClass('text-danger')
    expect(screen.getAllByText('Spin-up update failed.')).toHaveLength(1)
  })

  it('keeps a rejected party-sharing mutation visible after refresh', async () => {
    const user = userEvent.setup()
    vi.mocked(setMapPartySharing).mockRejectedValue(new Error('Party-sharing request failed.'))
    render(<MapSpinUp embedded />)

    await user.click(await screen.findByRole('checkbox', { name: /Shared multiplayer/ }))

    await waitFor(() => expect(getMapSpinUp).toHaveBeenCalledTimes(2))
    expect(screen.getByText(/Party-sharing request failed\./)).toHaveClass('text-danger')
  })
})
