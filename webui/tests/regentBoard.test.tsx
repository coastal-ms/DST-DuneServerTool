import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { api } from '../src/api/client'
import { RegentTab } from '../src/pages/gameplay/RegentTab'

vi.mock('../src/api/client', () => ({ api: vi.fn() }))
vi.mock('../src/util/viewer', () => ({ desktopServerTarget: () => 'windows' }))
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
})

function status(board: string, live = false) {
  return { kind: 'current', manage: true, hostLive: live, scheduler: true, target: 'demo:15432',
    data: { board, live, enabled: true, ready: true, revision: '1', side: 'Both', minutes: 15,
      atreides_pct: 12, harkonnen_pct: 8, pause_empty: false, allow_win: true, history: [] } }
}

it.each(['won', 'between', 'invalid'])('keeps paused settings editable on a %s board', async board => {
  vi.mocked(api).mockResolvedValueOnce(status(board))
  render(<RegentTab />)
  expect(await screen.findByText('Enable live scoring')).toBeDisabled()
  expect(screen.getByText(/Scoring stays paused/)).toBeInTheDocument()
  fireEvent.change(screen.getByRole('spinbutton'), { target: { value: '30' } })
  expect(screen.getByText('Save changes')).toBeEnabled()
})

it('explains automatic resumption when already enabled and still offers pause', async () => {
  vi.mocked(api).mockResolvedValueOnce(status('won', true))
  render(<RegentTab />)
  expect(await screen.findByText(/Scoring will resume automatically/)).toBeInTheDocument()
  expect(screen.getByText('Pause scoring')).toBeEnabled()
})

it('requires a refresh after a failed activation without substituting defaults', async () => {
  vi.spyOn(window, 'confirm').mockReturnValue(true)
  vi.mocked(api).mockResolvedValueOnce(status('active'))
    .mockRejectedValueOnce(new Error('Board or settings changed. Refresh before retrying.'))
    .mockResolvedValueOnce(status('won'))
  render(<RegentTab />)
  fireEvent.click(await screen.findByText('Enable live scoring'))
  expect(await screen.findByRole('alert')).toHaveTextContent('Board or settings changed. Live status is unverified.')
  expect(screen.queryByText('Faction simulation')).not.toBeInTheDocument()
  fireEvent.click(screen.getByText('Refresh status'))
  expect(await screen.findByText('Enable live scoring')).toBeDisabled()
  expect(screen.getByText('12%')).toBeInTheDocument()
})
