import React from 'react'
import { cleanup, render, within } from '@testing-library/react'
import { afterEach, describe, expect, it } from 'vitest'
import { GameServerList } from '../src/pages/Dashboard'

afterEach(() => cleanup())

describe('Game Servers responsive layout', () => {
  it('shows the four primary maps first, then alphabetizes the rest by display name on both layouts', () => {
    const maps = ['SH_HarkoVillage', 'DeepDesert_1', 'CB_Story_DestroyedZanovar', 'PolarCap_1', 'Overmap', 'SH_Arrakeen', 'Survival_1']
    const rows = maps.map(map => ({ map, phase: 'Running', ready: 'true', players: '0', age: '2m' }))
    const { container } = render(<GameServerList servers={rows} />)
    const expected = ['Overmap', 'Hagga Basin', 'Deep Desert', 'Polar Sink', 'Arrakeen', 'Harko Village', 'Zanovar']
    const table = container.querySelectorAll('[data-game-server-layout="table"] tbody tr td:first-child')
    const stacked = container.querySelectorAll('[data-game-server-layout="stacked"] li p:first-child')
    expect(Array.from(table, cell => cell.textContent)).toEqual(expected)
    expect(Array.from(stacked, cell => cell.textContent)).toEqual(expected)
    expect(rows.map(row => row.map)).toEqual(maps)
  })

  it('shows the scheduling reason for a pending Polar Sink pod in both layouts', () => {
    const { container } = render(<GameServerList servers={[{
      map: 'PolarCap_1', phase: 'Pending', ready: 'false', players: '0', age: '32m',
      schedulingMessage: 'Insufficient memory',
    }]} />)
    for (const layout of ['stacked', 'table']) {
      const text = container.querySelector(`[data-game-server-layout="${layout}"]`)?.textContent
      expect(text).toContain('Polar Sink')
      expect(text).toContain('Pending')
      expect(text).toContain('Insufficient memory')
    }
  })
  const servers = [{
    map: 'Survival_1',
    sietchName: 'Long Sietch Name That Must Wrap',
    phase: 'Startup',
    ready: 'false',
    players: '3',
    age: '6h23m',
  }]

  it('keeps every pod field in a compact stacked mobile row without horizontal scrolling', () => {
    const { container } = render(<GameServerList servers={servers} />)
    const stacked = container.querySelector('[data-game-server-layout="stacked"]')

    expect(stacked).toHaveClass('md:hidden')
    expect(stacked).not.toHaveClass('overflow-x-auto')
    expect(within(stacked as HTMLElement).getByText('Long Sietch Name That Must Wrap')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('Hagga Basin')).toBeInTheDocument()
    const phaseLabel = stacked?.querySelector('.sr-only')
    expect(phaseLabel).toHaveTextContent('Phase:')
    expect(phaseLabel?.parentElement).toHaveTextContent('Phase: Startup')
    expect(within(stacked as HTMLElement).getByText('Ready')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('false')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('Players')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('3')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('Age')).toBeInTheDocument()
    expect(within(stacked as HTMLElement).getByText('6h23m')).toBeInTheDocument()
  })

  it('preserves a fixed-layout desktop table without a minimum-width overflow trap', () => {
    const { container } = render(<GameServerList servers={servers} />)
    const desktop = container.querySelector('[data-game-server-layout="table"]')
    const table = within(desktop as HTMLElement).getByRole('table')

    expect(desktop).toHaveClass('min-w-0', 'md:block')
    expect(desktop).not.toHaveClass('overflow-x-auto')
    expect(table).toHaveClass('table-fixed', 'w-full')
    expect(table).not.toHaveClass('min-w-[540px]')
    for (const heading of ['Map', 'Phase', 'Ready', 'Players', 'Age']) {
      expect(within(table).getByRole('columnheader', { name: heading })).toBeInTheDocument()
    }
  })
})
