import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { CrossMapRestorePanel } from '../src/pages/gameconfig/CrossMapRestorePanel'
import { getCrossMapRestore, saveCrossMapRestore } from '../src/api/gameconfig'

vi.mock('../src/api/gameconfig', () => ({
  getCrossMapRestore: vi.fn(),
  saveCrossMapRestore: vi.fn(),
}))

afterEach(() => {
  cleanup()
  vi.resetAllMocks()
})

describe('cross-map base restoration', () => {
  it('does not display Off while an enabled preference loads after navigation', async () => {
    const enabled = { available: true, supported: true, enabled: true, applied: true }
    vi.mocked(getCrossMapRestore).mockResolvedValueOnce(enabled)
    const first = render(<CrossMapRestorePanel vmRunning />)
    const name = 'Allow cross-map base restoration'
    await waitFor(() => expect(screen.getByRole('checkbox', { name })).toBeChecked())
    first.unmount()

    let confirmSavedState!: (value: typeof enabled) => void
    vi.mocked(getCrossMapRestore).mockReturnValueOnce(new Promise(resolve => { confirmSavedState = resolve }))
    render(<CrossMapRestorePanel vmRunning />)
    expect(screen.getByRole('status')).toHaveTextContent('Checking battlegroup settings')
    expect(screen.queryByRole('checkbox', { name })).not.toBeInTheDocument()

    confirmSavedState(enabled)
    expect(await screen.findByRole('checkbox', { name })).toBeChecked()
  })

  it('loads Off and reflects each confirmed change', async () => {
    const disabled = { available: true, supported: true, enabled: false, applied: false }
    const enabled = { ...disabled, enabled: true, applied: true }
    vi.mocked(getCrossMapRestore).mockResolvedValue(disabled)
    vi.mocked(saveCrossMapRestore).mockResolvedValueOnce(enabled).mockResolvedValueOnce(disabled)
    render(<CrossMapRestorePanel vmRunning />)

    const toggle = await screen.findByRole('checkbox', { name: 'Allow cross-map base restoration' })
    await waitFor(() => expect(toggle).toBeEnabled())
    expect(toggle).not.toBeChecked()
    fireEvent.click(toggle)
    await waitFor(() => expect(toggle).toBeChecked())
    expect(saveCrossMapRestore).toHaveBeenNthCalledWith(1, true)
    fireEvent.click(toggle)
    await waitFor(() => expect(toggle).not.toBeChecked())
    expect(saveCrossMapRestore).toHaveBeenNthCalledWith(2, false)
  })

  it('shows changed database definitions and keeps the current preference visible', async () => {
    vi.mocked(getCrossMapRestore).mockResolvedValue({ available: true, supported: false, enabled: true, applied: false })
    render(<CrossMapRestorePanel vmRunning />)

    await screen.findByText(/The game changed the backup lookups/)
    const toggle = screen.getByRole('checkbox', { name: 'Allow cross-map base restoration' })
    expect(toggle).toBeChecked()
    expect(toggle).toBeDisabled()
    expect(saveCrossMapRestore).not.toHaveBeenCalled()
  })
})
