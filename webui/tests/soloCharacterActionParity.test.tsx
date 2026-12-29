import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import { SoloMode } from '../src/pages/SoloMode'
import { api } from '../src/api/client'

const fixture = vi.hoisted(() => ({
  status: {
    connected: true, dataRoot: 'C:/fixture', dbPath: 'C:/fixture/game.db', profileToken: 'fixture', profiles: [],
    inspection: {
      ok: true, characterCount: 1,
      inventories: [{ key: 'inventory:1', label: 'Backpack', kind: 'backpack', itemRows: 0, maxItemCount: 100, usedVolume: 0, maxItemVolume: 500 }],
      inventoryItems: [], rangedWeapons: [], fillables: [], currencies: { solari: 0, scrip: 0 },
      progression: { specializations: [], totalSkillPoints: 0, unspentSkillPoints: 0, skillsAtSeven: 0, intel: 0 },
    },
  },
  runtime: { gameRunning: false, processes: [] },
  journey: { profileToken: 'fixture', nodes: [
    { node_id: 'DA_MQ_Story.Done', is_complete: true, is_revealed: true, has_pending_reward: false },
    { node_id: 'DA_MQ_Story.Pending', is_complete: false, is_revealed: true, has_pending_reward: true },
  ] },
  refresh: vi.fn().mockResolvedValue(undefined),
}))
vi.mock('../src/hooks/useApi', () => ({
  useApi: (path: string) => ({
    data: path === '/api/solo/status' ? fixture.status
      : path === '/api/solo/runtime' ? fixture.runtime
        : path === '/api/solo/journey?expectedProfileToken=fixture' ? fixture.journey : null,
    loading: false, error: null, refresh: fixture.refresh,
  }),
}))
vi.mock('../src/api/client', () => ({ api: vi.fn().mockResolvedValue({ ok: true }) }))
vi.mock('../src/components/ItemPicker', () => ({
  ItemPicker: ({ onChange }: { onChange: (id: string, item: { name: string; gradeable: boolean }) => void }) =>
    <button type="button" onClick={() => onChange('TestPowerPack', { name: 'Test power pack', gradeable: true })}>Choose power pack</button>,
}))
vi.mock('../src/components/AugmentPicker', () => ({
  AugmentPicker: ({ templateId, onSelectedChange }: { templateId: string; onSelectedChange: (v: unknown[]) => void }) =>
    templateId ? <button type="button" onClick={() => onSelectedChange([{ id: 'TestAugment', quality: 3 }])}>Choose augment</button> : null,
}))

afterEach(() => { cleanup(); localStorage.clear(); vi.clearAllMocks() })

function openGiveItem() {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Items', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Give & repair', exact: true }))
  const disclosure = screen.getByRole('button', { name: 'Give Item', exact: true })
  fireEvent.click(disclosure)
  const row = within(disclosure.closest('.card') as HTMLElement)
  fireEvent.click(row.getByRole('button', { name: 'Choose power pack' }))
  return row
}

it('passes the shared Grade and augment selections through the connected Solo grant route', async () => {
  const row = openGiveItem()
  fireEvent.change(row.getByRole('combobox', { name: 'Grade' }), { target: { value: '4' } })
  fireEvent.click(row.getByRole('button', { name: 'Choose augment' }))
  expect(row.getByRole('button', { name: /Give all grades/ })).toBeDisabled()
  expect(row.queryByText(/drop to ground/i)).not.toBeInTheDocument()
  const submit = row.getAllByRole('button', { name: 'Give Item', exact: true }).find(button => !button.hasAttribute('aria-expanded'))!
  fireEvent.click(submit)
  await waitFor(() => expect(api).toHaveBeenCalledWith('/api/solo/items/grant', {
    method: 'POST',
    body: JSON.stringify({ destination: 'inventory:1', moddedStorageCapacity: false, items: [
      { templateId: 'TestPowerPack', quantity: 1, quality: 4, augments: [{ id: 'TestAugment', quality: 3 }] },
    ], expectedProfileToken: 'fixture', confirm: 'GIVE SOLO ITEMS' }),
  }))
})

it('delivers the entire grade set in one Solo transaction', async () => {
  const row = openGiveItem()
  fireEvent.change(row.getByRole('spinbutton', { name: 'Quantity' }), { target: { value: '2' } })
  fireEvent.click(row.getByRole('button', { name: /Give all grades/ }))
  await waitFor(() => expect(api).toHaveBeenCalledWith('/api/solo/items/grant', {
    method: 'POST',
    body: JSON.stringify({
      destination: 'inventory:1', moddedStorageCapacity: false,
      items: [0, 1, 2, 3, 4, 5].map(quality => ({ templateId: 'TestPowerPack', quantity: 2, quality })),
      expectedProfileToken: 'fixture', confirm: 'GIVE SOLO ITEMS',
    }),
  }))
})

it('filters actual Solo journey nodes with the shared browser controls', () => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Progression', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Journey', exact: true }))
  expect(screen.getByText('DA_MQ_Story.Done')).toBeVisible()
  expect(screen.getByText('DA_MQ_Story.Pending')).toBeVisible()
  fireEvent.click(screen.getByRole('button', { name: 'Reward (1)' }))
  expect(screen.queryByText('DA_MQ_Story.Done')).not.toBeInTheDocument()
  expect(screen.getByText('DA_MQ_Story.Pending')).toBeVisible()
})
