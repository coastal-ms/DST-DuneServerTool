import React from 'react'
import { render, within } from '@testing-library/react'
import { expect, it, vi } from 'vitest'
import { NextGenStartupBanner } from '../src/layout/NextGenStartupBanner'

const maps = [
  { partition: 1, map: 'Survival_1', label: 'Hagga Basin', phase: 'Starting' },
  { partition: 2, map: 'Overmap', label: 'Overmap', phase: 'Ready' },
  { partition: 8, map: 'DeepDesert_1', label: 'Deep Desert', phase: 'Starting' },
  { partition: 38, map: 'PolarCap_1', label: 'Polar Sink', phase: 'Ready' },
]
vi.mock('../src/hooks/useStatus', () => ({
  useStatus: () => ({ status: { vm: { backend: 'nextgen' }, bg: { nextGenStartup: { maps } } } }),
}))

it('shows startup phases in Game Servers order without reordering the source queue', () => {
  const banner = render(<NextGenStartupBanner />).getByRole('status')
  expect(within(banner).getAllByRole('listitem').map(row => row.textContent)).toEqual([
    'Overmap · Ready', 'Hagga Basin · Starting', 'Deep Desert · Starting', 'Polar Sink · Ready',
  ])
  expect(maps.map(row => row.partition)).toEqual([1, 2, 8, 38])
})
