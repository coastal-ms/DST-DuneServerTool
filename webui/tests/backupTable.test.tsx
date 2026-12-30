import { render, screen } from '@testing-library/react'
import { expect, it } from 'vitest'
import { BackupDateCell, BackupTable } from '../src/components/BackupTable'

it('shows a compact backup date in its own cell and retains the full timestamp', () => {
  const timestamp = '2026-12-29T21:27:03.851239+00:00'
  render(<BackupTable>
    <tr>
      <BackupDateCell value={timestamp} />
      <td>128.0 MB</td>
      <td>example.backup</td>
      <td>Download</td>
    </tr>
  </BackupTable>)

  const date = screen.getByRole('cell', { name: new Date(timestamp).toLocaleString() })
  expect(date).toHaveClass('truncate')
  expect(date.querySelector('time')).toHaveAttribute('datetime', timestamp)
  expect(date.querySelector('time')).toHaveAttribute('title', timestamp)
  expect(date.nextElementSibling).toHaveTextContent('128.0 MB')
})
