import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { SoloMode } from '../src/pages/SoloMode'
import { BACKUP_MAPS_KEY } from '../src/pages/gameconfig/BackupMaps'

const fixture = vi.hoisted(() => ({
  status: { connected: true, dataRoot: 'C:/Solo', dbPath: 'C:/Solo/game.db', profileToken: 'fixture-profile', profiles: [] },
  runtime: { gameRunning: false, processes: [] },
  settings: { entries: [{ key: 'm_BaseBackupToolMapRestriction', value: '((Name="HaggaBasin"), (Name="FutureMap"))', present: true }] },
  saveSettings: vi.fn(),
}))

vi.mock('../src/hooks/useApi', () => ({
  useApi: (path: string) => ({
    data: path === '/api/solo/status' ? fixture.status
      : path === '/api/solo/runtime' ? fixture.runtime
      : path === '/api/solo/settings' ? fixture.settings : null,
    loading: false, error: null, refresh: vi.fn(),
  }),
}))

vi.mock('../src/api/solo', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/solo')>(),
  saveSoloSettings: fixture.saveSettings,
}))

afterEach(() => { cleanup(); localStorage.clear(); fixture.saveSettings.mockReset() })

it('preserves existing backup maps when enabling Deep Desert in Solo settings', async () => {
  fixture.saveSettings.mockResolvedValue({ ok: true })
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Settings', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Additional Rules', exact: true }))
  const on = within(screen.getByRole('group', { name: 'Deep Desert' })).getByRole('button', { name: 'On' })
  expect(on).toHaveAttribute('aria-pressed', 'false')
  fireEvent.click(on)
  fireEvent.click(screen.getByRole('button', { name: /^Save settings/ }))
  const review = screen.getByRole('alertdialog', { name: 'Review Solo settings' })
  fireEvent.click(within(review).getByRole('button', { name: 'Save settings', exact: true }))
  await waitFor(() => expect(fixture.saveSettings).toHaveBeenCalledWith({
    [BACKUP_MAPS_KEY]: '((Name="HaggaBasin"), (Name="FutureMap"), (Name="DeepDesert"))',
  }, 'fixture-profile'))
})
