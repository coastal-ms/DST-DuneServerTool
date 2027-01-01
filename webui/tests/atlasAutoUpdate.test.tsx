// @vitest-environment jsdom
import { act, cleanup, render } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { StatusProvider } from '../src/hooks/useStatus'

const fixture = vi.hoisted(() => ({ api: vi.fn(), vm: { running: false, backend: '', name: 'test' } }))
vi.mock('../src/hooks/useApi', () => ({ useApi: () => ({ data: { vm: fixture.vm } }) }))
vi.mock('../src/hooks/useHealthRefresh', () => ({ useHealthRefreshPreset: () => ({}) }))
vi.mock('../src/hooks/useInstallationMode', () => ({ useSoloInstallation: () => false }))
vi.mock('../src/api/client', () => ({ api: fixture.api, ApiError: class extends Error { status = 409 } }))
import { ApiError } from '../src/api/client'

afterEach(() => { cleanup(); vi.useRealTimers(); fixture.api.mockReset() })

it.each([['nextgen', '/api/commands/run/update-runtime'], ['kubernetes', '/api/v1/maps/vm-helper/resume']])(
  'updates %s on connection, retries pending and busy, and stops after success', async (backend, path) => {
    vi.useFakeTimers()
    fixture.vm = { running: false, backend, name: 'test' }
    fixture.api.mockResolvedValueOnce({ pending: true }).mockRejectedValueOnce(new ApiError(409, 'busy')).mockResolvedValue({ ok: true })
    const view = () => <StatusProvider><span /></StatusProvider>
    const screen = render(view())
    expect(fixture.api).not.toHaveBeenCalled()
    fixture.vm.running = true
    screen.rerender(view())
    await act(async () => { await vi.advanceTimersByTimeAsync(180000) })
    expect(fixture.api.mock.calls.map(call => call[0])).toEqual([path, path, path])
    expect(fixture.api.mock.calls[0][1]).toEqual({ method: 'POST', body: JSON.stringify({ automatic: true }) })
    fixture.vm.running = false
    screen.rerender(view())
    fixture.vm.running = true
    screen.rerender(view())
    expect(fixture.api).toHaveBeenCalledTimes(4)
  })
