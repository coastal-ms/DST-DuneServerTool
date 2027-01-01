import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { getSietches, setDeepDesertEnabled, setSietchConfig } from '../src/api/sietches'
import { Sietches } from '../src/pages/Sietches'

const target = vi.hoisted(() => ({ backend: 'nextgen' }))
vi.mock('../src/hooks/useStatus', () => ({
  useStatus: () => ({ status: { vm: { backend: target.backend } } }),
}))
vi.mock('../src/api/sietches', () => ({ getSietches: vi.fn(), setSietchConfig: vi.fn(), setDeepDesertEnabled: vi.fn() }))

afterEach(() => {
  cleanup()
  vi.useRealTimers()
  vi.restoreAllMocks()
})

it.each(['nextgen', 'kubernetes'])('saves changed names by partition on %s', async backend => {
  target.backend = backend
  sessionStorage.setItem('dune.sietches.unlocked', '1')
  vi.mocked(getSietches).mockResolvedValue({
    ok: true, ns: 'world', name: 'World', sietchCount: 1, sietches: [],
    desertCount: 2, desertInstances: [{ partitionId: 8, name: 'North' }, { partitionId: 37, name: 'South' }],
    vmRamGB: 64, hostRamGB: 64, ramPerSietchGB: 15, baseInfraGB: 3,
    estimatedAfterAddGB: 33, willExceedHostRam: false, maxPartitionId: 37,
  })
  vi.mocked(setSietchConfig).mockResolvedValue({ ok: true })
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  render(<Sietches />)

  const south = await screen.findByRole('textbox', { name: 'Partition 37' })
  expect(screen.getByRole('combobox', { name: 'Number of instances' })).toHaveValue('2')
  expect(screen.getByRole('textbox', { name: 'Partition 8' })).toHaveValue('North')
  expect(south).toHaveValue('South')
  fireEvent.change(south, { target: { value: '' } })

  vi.useFakeTimers()
  fireEvent.click(screen.getByRole('button', { name: 'Apply & clean-restart' }))
  expect(setSietchConfig).toHaveBeenCalledWith(1, [], false, 2, { 37: '' },
    backend === 'kubernetes' ? true : undefined)
})

it.each(['nextgen', 'kubernetes'])('can name the only Hagga partition on %s', async backend => {
  target.backend = backend
  sessionStorage.setItem('dune.sietches.unlocked', '1')
  vi.mocked(getSietches).mockResolvedValue({
    ok: true, ns: 'world', name: 'World', sietchCount: 1,
    sietches: [{ setIndex: 0, sietchNumber: 1, partitionId: 1, map: 'Survival_1', partitions: [1] }],
    desertCount: 1, desertInstances: [{ partitionId: 8, name: 'North' }],
    vmRamGB: 64, hostRamGB: 64, ramPerSietchGB: 15, baseInfraGB: 3,
    estimatedAfterAddGB: 33, willExceedHostRam: false, maxPartitionId: 8,
  })
  vi.mocked(setSietchConfig).mockResolvedValue({ ok: true })
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  render(<Sietches />)

  fireEvent.change(await screen.findByRole('textbox', { name: 'Partition 1' }), { target: { value: 'Makab' } })
  vi.useFakeTimers()
  fireEvent.click(screen.getByRole('button', { name: 'Apply & clean-restart' }))
  expect(setSietchConfig).toHaveBeenCalledWith(1, ['Makab'], true, 1, undefined, undefined)
})

it.each(['nextgen', 'kubernetes'])('disables and re-enables only the selected extra Deep Desert on %s', async backend => {
  target.backend = backend
  sessionStorage.setItem('dune.sietches.unlocked', '1')
  vi.mocked(getSietches).mockResolvedValue({
    ok: true, ns: 'world', name: 'World', sietchCount: 1, sietches: [],
    desertCount: 2, desertInstances: [
      { partitionId: 8, name: 'North', enabled: true, canDisable: false },
      { partitionId: 39, name: 'South', enabled: true, canDisable: true },
    ],
    vmRamGB: 64, hostRamGB: 64, ramPerSietchGB: 15, baseInfraGB: 3,
    estimatedAfterAddGB: 33, willExceedHostRam: false, maxPartitionId: 39,
  })
  vi.mocked(setDeepDesertEnabled).mockResolvedValue({ ok: true })
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  render(<Sietches />)
  fireEvent.click(await screen.findByRole('button', { name: 'Disable Deep Desert partition 39' }))
  expect(screen.queryByRole('button', { name: 'Disable Deep Desert partition 8' })).toBeNull()
  fireEvent.click(await screen.findByRole('button', { name: 'Enable Deep Desert partition 39' }))
  expect(setDeepDesertEnabled).toHaveBeenNthCalledWith(1, 39, false)
  expect(setDeepDesertEnabled).toHaveBeenNthCalledWith(2, 39, true)
  expect(await screen.findByRole('button', { name: 'Disable Deep Desert partition 39' })).toBeInTheDocument()
})
