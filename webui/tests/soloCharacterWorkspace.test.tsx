import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { SoloMode } from '../src/pages/SoloMode'
import { api } from '../src/api/client'

const runtime = vi.hoisted(() => ({ gameRunning: false, refreshStatus: vi.fn().mockResolvedValue(undefined) }))
vi.mock('../src/hooks/useApi', () => ({ useApi: (path: string) => ({
  data: path === '/api/solo/runtime' ? { gameRunning: runtime.gameRunning, processes: [] } : null,
  loading: false, error: null, refresh: path === '/api/solo/status' ? runtime.refreshStatus : vi.fn(),
}) }))
vi.mock('../src/api/client', () => ({ api: vi.fn().mockRejectedValue(new Error('No live backend in this test')) }))
afterEach(() => { cleanup(); localStorage.clear(); runtime.gameRunning = false; runtime.refreshStatus.mockClear() })

it('refreshes the saved identity when the game closes', () => {
  runtime.gameRunning = true
  const view = render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Currency & identity', exact: true }))
  expect(runtime.refreshStatus).not.toHaveBeenCalled()

  runtime.gameRunning = false
  view.rerender(<SoloMode />)
  expect(runtime.refreshStatus).toHaveBeenCalledTimes(1)
})

it.each([
  ['lost harvest', 'Journey', 'Progression', 'Journey'],
  ['backpack', 'Character Inventory', 'Items', 'Character Inventory'],
  ['chests', 'Storage containers', 'Items', 'Storage containers'],
  ['bank', 'Bank', 'Items', 'Bank'],
  ['repair', 'Give & repair', 'Items', 'Give & repair'],
  ['swatch', 'Appearance', 'Items', 'Appearance'],
  ['blueprint', 'Import Blueprint', 'Items', 'Blueprints'],
  ['diagnostics', 'Solo diagnostics', 'Advanced', ''],
  ['backup', 'Retained backups', 'Activity', ''],
])('finds %s without executing a character action', (query, label, home, view) => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  const input = screen.getByRole('searchbox', { name: 'Find a character tool' })
  fireEvent.change(input, { target: { value: query } })
  const results = within(screen.getByRole('region', { name: 'Character tool search results' }))
  fireEvent.click(results.getByRole('button', { name: `${label} ${home}`, exact: true }))
  expect(within(screen.getByRole('navigation', { name: 'Solo character sections' }))
    .getByRole('button', { name: home, exact: true })).toHaveAttribute('aria-pressed', 'true')
  if (view) expect(within(screen.getByRole('navigation', { name: `Solo ${home} views` }))
    .getByRole('button', { name: view, exact: true })).toHaveAttribute('aria-pressed', 'true')
  expect(input).toHaveValue('')
  expect(vi.mocked(api).mock.calls.some(([, options]) => options?.method && options.method !== 'GET')).toBe(false)
})

it('keeps the current view for an empty or unmatched tool search', () => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  fireEvent.change(screen.getByRole('searchbox', { name: 'Find a character tool' }), { target: { value: 'no-such-character-tool' } })
  expect(screen.getByRole('status')).toHaveTextContent('No matching character tools.')
  expect(screen.getByText('Character snapshot')).toBeInTheDocument()
})

it('organizes character tools into the shared sections and returns recovery to the existing Backups page', () => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  const nav = within(screen.getByRole('navigation', { name: 'Solo character sections' }))
  expect(nav.getAllByRole('button').map(button => button.textContent)).toEqual(['Overview', 'Items', 'Progression', 'Activity', 'Advanced'])
  expect(screen.getByText('Character snapshot')).toBeInTheDocument()
  fireEvent.click(nav.getByRole('button', { name: 'Items', exact: true }))
  const itemViews = within(screen.getByRole('navigation', { name: 'Solo Items views' }))
  expect(itemViews.getAllByRole('button').map(button => button.textContent)).toEqual(['Character Inventory', 'Storage containers', 'Give & repair', 'Appearance', 'Blueprints', 'Vehicles', 'Bank'])
  expect(screen.queryByText('Character fillables')).not.toBeInTheDocument()
  fireEvent.click(itemViews.getByRole('button', { name: 'Give & repair', exact: true }))
  expect(screen.getByText('Character fillables')).toBeInTheDocument()
  expect(screen.getByText('Repair equipment')).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: 'Max Augment Attributes', exact: true }))
  expect(screen.getByText(/learn it and craft the augment first/)).toBeVisible()
  fireEvent.click(itemViews.getByRole('button', { name: 'Vehicles', exact: true }))
  expect(screen.getByText('Give Vehicle Kit')).toBeInTheDocument()
  expect(screen.queryByText('Character fillables')).not.toBeInTheDocument()
  fireEvent.click(itemViews.getByRole('button', { name: 'Blueprints', exact: true }))
  expect(screen.getByRole('button', { name: 'Import blueprint', exact: true })).toBeInTheDocument()
  const exportSection = within(screen.getByRole('region', { name: 'Export Base Blueprint' }))
  expect(exportSection.getByRole('link', { name: 'Open Base Builder' })).toHaveAttribute('href', 'https://tinkertownhq.com/dune-base-builder')
  expect(screen.queryByText('Currencies')).not.toBeInTheDocument()
  fireEvent.click(nav.getByRole('button', { name: 'Progression', exact: true }))
  const progressionViews = within(screen.getByRole('navigation', { name: 'Solo Progression views' }))
  expect(progressionViews.getAllByRole('button').map(button => button.textContent)).toEqual(['Specializations', 'Journey', 'Unlocks & rewards'])
  fireEvent.click(progressionViews.getByRole('button', { name: 'Unlocks & rewards', exact: true }))
  for (const name of ['Complete Story','Trainers and Skills','Complete Codex','Complete Tutorials','Faction Progression Unlocks']) {
    expect(screen.getByRole('button', { name, exact: true })).toBeInTheDocument()
  }
  fireEvent.click(progressionViews.getByRole('button', { name: 'Journey', exact: true }))
  expect(screen.getByPlaceholderText('Search node id…')).toBeVisible()
  expect(screen.queryByRole('button', {name:'Complete Tutorials',exact:true})).not.toBeInTheDocument()
  expect(screen.getByRole('button', {name:'Reset to Post-NPE (keep skills & points)'})).toBeDisabled()
  expect(screen.queryByRole('button', {name:/Back to unlocks/})).not.toBeInTheDocument()
  expect(screen.queryByText('Character tags')).not.toBeInTheDocument()
  fireEvent.click(nav.getByRole('button', { name: 'Advanced', exact: true }))
  expect(screen.getByText('Solo diagnostics')).toBeInTheDocument()
  fireEvent.click(nav.getByRole('button', { name: 'Activity', exact: true }))
  expect(screen.getByText('Recovery history')).toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: 'Open Backups', exact: true }))
  expect(screen.queryByRole('navigation', { name: 'Solo character sections' })).not.toBeInTheDocument()
  expect(screen.getAllByRole('button', { name: 'Backups', exact: true })).toHaveLength(1)
})

it('expands Solo item tools inline while keeping sibling cards accessible', () => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button', { name: 'Character tools', exact: true }))
  const homes = within(screen.getByRole('navigation', { name: 'Solo character sections' }))
  fireEvent.click(homes.getByRole('button', { name: 'Items', exact: true }))
  const views = within(screen.getByRole('navigation', { name: 'Solo Items views' }))
  fireEvent.click(views.getByRole('button', { name: 'Give & repair', exact: true }))
  expect(screen.queryByRole('button', { name: 'Repair all carried equipment', exact: true })).not.toBeInTheDocument()
  fireEvent.click(screen.getByRole('button', { name: 'Repair equipment', exact: true }))
  expect(screen.getByRole('button', { name: 'Repair all carried equipment', exact: true })).toBeDisabled()
  expect(screen.queryByRole('button', { name: 'Give item', exact: true })).not.toBeInTheDocument()
  expect(screen.queryByRole('button', { name: 'Back to give & repair', exact: true })).not.toBeInTheDocument()
  expect(screen.getByRole('button', { name: 'Repair equipment', exact: true })).toHaveAttribute('aria-expanded','true')
  fireEvent.click(screen.getByRole('button', { name: 'Give Item', exact: true }))
  expect(screen.getByRole('combobox', { name: 'Grade' })).toBeDisabled()
  expect(screen.getAllByRole('button', { name: 'Give Item', exact: true }).find(button => !button.hasAttribute('aria-expanded'))).toBeDisabled()
  expect(screen.queryByRole('button', { name: 'Repair all carried equipment', exact: true })).not.toBeInTheDocument()
  fireEvent.click(views.getByRole('button', { name: 'Character Inventory', exact: true }))
  fireEvent.click(views.getByRole('button', { name: 'Give & repair', exact: true }))
  expect(screen.queryByRole('button', { name: 'Give item', exact: true })).not.toBeInTheDocument()
  expect(screen.getByRole('button', { name: 'Give Item', exact: true })).toBeInTheDocument()
  expect(vi.mocked(api).mock.calls.some(([, options]) => options?.method && options.method !== 'GET')).toBe(false)
})

it('groups trainer unlock and all skills under one Trainers and Skills card', () => {
  render(<SoloMode />)
  fireEvent.click(screen.getByRole('button',{name:'Character tools',exact:true}))
  fireEvent.click(screen.getByRole('button',{name:'Progression',exact:true}))
  fireEvent.click(screen.getByRole('button',{name:'Unlocks & rewards',exact:true}))
  const toggle=screen.getByRole('button',{name:'Trainers and Skills',exact:true})
  const card=toggle.closest('.card') as HTMLElement
  fireEvent.click(toggle)
  expect(within(card).getAllByRole('button',{name:'Unlock',exact:true})).toHaveLength(5)
  expect(within(card).getAllByRole('button',{name:'Unlock',exact:true})[0]).toBeDisabled()
  expect(within(card).getByRole('heading',{name:'Enable all skills',exact:true})).toBeInTheDocument()
  expect(within(card).getByText('Connect and inspect a Solo save to read skill totals.')).toBeInTheDocument()
  expect(screen.queryByText('Enable all skills',{selector:'summary'})).not.toBeInTheDocument()
})
