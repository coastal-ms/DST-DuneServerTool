import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { ServerNameCard } from '../src/pages/gameconfig/ServerNameCard'
import { api } from '../src/api/client'

vi.mock('../src/api/client', () => ({ api: vi.fn(), ApiError: Error }))
afterEach(() => { cleanup(); vi.clearAllMocks() })

it('renames a stopped Ubuntu world without asking for a restart', async () => {
  vi.mocked(api).mockResolvedValue({ ok: true, newName: 'New' })
  const refresh = vi.fn()
  render(<ServerNameCard vmRunning nextGen stopped currentName="Old" onRenamed={refresh} />)
  fireEvent.click(screen.getByRole('button', { name: 'Rename' }))
  expect(screen.queryByPlaceholderText('RESTART')).toBeNull()
  fireEvent.change(screen.getByPlaceholderText('My Dune server'), { target: { value: 'New' } })
  fireEvent.click(screen.getByRole('button', { name: 'Rename server' }))
  await waitFor(() => expect(refresh).toHaveBeenCalledOnce())
  expect(api).toHaveBeenCalledWith('/api/server/name', { method: 'POST', body: JSON.stringify({ name: 'New', stoppedOnly: true }) })
})

it.each([true, false])('retains restart confirmation when required (Ubuntu %s)', nextGen => {
  render(<ServerNameCard vmRunning nextGen={nextGen} stopped={!nextGen} currentName="Old" onRenamed={vi.fn()} />)
  fireEvent.click(screen.getByRole('button', { name: 'Rename' }))
  fireEvent.change(screen.getByPlaceholderText('My Dune server'), { target: { value: 'New' } })
  const save = screen.getByRole('button', { name: nextGen ? 'Rename server' : 'Rename & restart' })
  expect(save).toBeDisabled()
  fireEvent.change(screen.getByPlaceholderText('RESTART'), { target: { value: 'RESTART' } })
  expect(save).toBeEnabled()
})
