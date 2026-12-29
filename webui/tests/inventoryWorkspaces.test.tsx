import React from 'react'
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { BrowserRouter } from '../src/router'
import PlayersWorkspace from '../src/pages/workspaces/PlayersWorkspace'
import BasesWorkspace from '../src/pages/workspaces/BasesWorkspace'
import VehiclesWorkspace from '../src/pages/workspaces/VehiclesWorkspace'
import EconomyWorkspace from '../src/pages/workspaces/EconomyWorkspace'
import { downloadBlueprintFile, exportBlueprint, getBlueprints } from '../src/api/gameplay'

vi.mock('../src/pages/gameplay/PlayersTab', () => ({
  PlayersTab: () => <div>Player admin fixture</div>,
}))

vi.mock('../src/pages/gameplay/ChatCommandsCard', () => ({
  ChatCommandsCard: () => <div>In-game commands fixture</div>,
}))

vi.mock('../src/pages/gameplay/WelcomeBackCard', () => ({
  WelcomeBackCard: () => <div>Welcome back fixture</div>,
}))

vi.mock('../src/pages/gameplay/BasesTab', () => ({
  BasesTab: () => <div>Bases fixture</div>,
}))

vi.mock('../src/api/gameplay', async importOriginal => ({
  ...await importOriginal<typeof import('../src/api/gameplay')>(),
  getBlueprints: vi.fn(), exportBlueprint: vi.fn(), downloadBlueprintFile: vi.fn(),
}))

vi.mock('../src/components/inventory/SharedInventoryExplorer', () => ({
  SharedInventoryExplorer: ({
    entityTypes,
    unavailableReason,
  }: {
    entityTypes: string[]
    unavailableReason?: string
  }) => (
    <div>
      Inventory fixture: {entityTypes.join(',') || 'unavailable'}
      {unavailableReason && <span>{unavailableReason}</span>}
    </div>
  ),
}))

afterEach(() => {
  cleanup()
  window.history.replaceState(null, '', '/')
})

describe('inventory workspace embedding', () => {
  it('preserves Player admin as default and exposes every Players workspace view', () => {
    window.history.replaceState(null, '', '/players')
    const view = render(<BrowserRouter><PlayersWorkspace /></BrowserRouter>)
    expect(screen.getByText('Player admin fixture')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Player admin' })).toHaveAttribute('aria-current', 'page')
    expect(screen.getByRole('link', { name: 'Community tools' })).toHaveAttribute('href', '/players?view=community')

    view.unmount()
    window.history.replaceState(null, '', '/players?view=inventory')
    const inventory = render(<BrowserRouter><PlayersWorkspace /></BrowserRouter>)
    expect(screen.getByText('Player admin fixture')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'Inventory' })).not.toBeInTheDocument()

    inventory.unmount()
    window.history.replaceState(null, '', '/players?view=community')
    render(<BrowserRouter><PlayersWorkspace /></BrowserRouter>)
    expect(screen.getByText('In-game commands fixture')).toBeInTheDocument()
    expect(screen.getByText('Welcome back fixture')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Community tools' })).toHaveAttribute('aria-current', 'page')
  })

  it('limits the Bases inventory view to proven storage containers', () => {
    window.history.replaceState(null, '', '/bases?view=inventory')
    render(<BrowserRouter><BasesWorkspace /></BrowserRouter>)
    expect(window.location.pathname).toBe('/players')
    expect(new URLSearchParams(window.location.search).get('section')).toBe('inventory')
  })

  it('puts Base Builder beside blueprint export in the Bases workspace', async () => {
    const blueprint = { name: 'Export fixture', instances: [], placeables: [], pentashields: [] }
    vi.mocked(getBlueprints).mockResolvedValue({
      source: 'live', total: 1, blueprints: [{ id: 17, name: blueprint.name, owner_name: 'Fixture owner', item_id: 23, pieces: 8, placeables: 0 }],
    })
    vi.mocked(exportBlueprint).mockResolvedValue({ source: 'live', blueprint, filename: 'export-fixture.json' })
    window.history.replaceState(null, '', '/bases')
    render(<BrowserRouter><BasesWorkspace /></BrowserRouter>)
    expect(screen.getByText('Bases fixture')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Blueprints' })).toHaveAttribute('href', '/bases?view=blueprints')
    expect(screen.queryByRole('link', { name: 'Storage inventory' })).not.toBeInTheDocument()

    fireEvent.click(screen.getByRole('link', { name: 'Blueprints' }))
    expect(screen.getByRole('link', { name: 'Blueprints' })).toHaveAttribute('aria-current', 'page')
    const card = within(screen.getByRole('region', { name: 'Dune Base Builder' }))
    expect(card.getByRole('link', { name: 'Open Base Builder' })).toHaveAttribute('href', 'https://tinkertownhq.com/dune-base-builder')
    expect(card.getByText('Experimental')).toBeVisible()
    expect(card.getByText(/may skip pieces it doesn’t support/)).toBeVisible()
    expect(card.getByText('Save / load → Load file')).toBeVisible()
    fireEvent.click(within(await screen.findByRole('row', { name: /Export fixture/ })).getByRole('button', { name: 'Export' }))
    expect(await screen.findByText('Exported export-fixture.json.')).toBeVisible()
    expect(exportBlueprint).toHaveBeenCalledWith(17, false)
    expect(downloadBlueprintFile).toHaveBeenCalledWith(blueprint, 'export-fixture.json')
  })

  it('requires a vehicle selection before opening read-only cargo', () => {
    window.history.replaceState(null, '', '/vehicles?view=cargo')
    const view = render(<BrowserRouter><VehiclesWorkspace /></BrowserRouter>)
    expect(screen.getByText('No vehicle selected')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'Choose from fleet' })).toHaveAttribute('href', '/vehicles?view=fleet')
    expect(screen.queryByText('Inventory fixture: vehicle')).not.toBeInTheDocument()

    view.unmount()
    window.history.replaceState(null, '', '/vehicles?view=cargo&scope_type=vehicle&scope_id=7')
    render(<BrowserRouter><VehiclesWorkspace /></BrowserRouter>)
    expect(screen.getByText('Inventory fixture: vehicle')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /queue removal/i })).not.toBeInTheDocument()
  })

  it('offers the combined proven inventory projection from Economy', () => {
    window.history.replaceState(null, '', '/economy?view=inventory')
    render(<BrowserRouter><EconomyWorkspace /></BrowserRouter>)
    expect(window.location.pathname).toBe('/players')
    expect(new URLSearchParams(window.location.search).get('section')).toBe('inventory')
    expect(screen.queryByRole('link', { name: 'Inventory' })).not.toBeInTheDocument()
  })
})
