import { fireEvent, render, screen } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { cleanup } from '@testing-library/react'
import { SoloFactionProgression } from '../src/components/solo/SoloFactionProgression'

afterEach(() => { cleanup(); vi.restoreAllMocks() })
describe('Solo faction controls', () => {
  it('completes selected faction journeys separately from reputation and allegiance changes', () => {
    const onRun=vi.fn(), onComplete=vi.fn()
    render(<SoloFactionProgression disabled={false} onRun={onRun} onComplete={onComplete} />)
    fireEvent.change(screen.getByLabelText('Faction'), {target:{value:'harkonnen'}})
    fireEvent.click(screen.getByRole('button',{name:'Complete faction journeys'}))
    expect(onComplete).toHaveBeenCalledWith('harkonnen', false)
    expect(onRun).not.toHaveBeenCalled()
  })
  it('requires confirmation and sends the chosen faction and stage', () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onRun = vi.fn()
    render(<SoloFactionProgression onComplete={vi.fn()} disabled={false} onRun={onRun} />)
    fireEvent.change(screen.getByLabelText('Faction'), { target: { value: 'harkonnen' } })
    fireEvent.click(screen.getByRole('button', { name: 'Apply Unlock' }))
    expect(onRun).toHaveBeenCalledWith('harkonnen', 'rank19_eligible', 0)
  })
  it('offers Rank 20 and submits it only after confirmation', () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onRun = vi.fn()
    render(<SoloFactionProgression onComplete={vi.fn()} disabled={false} onRun={onRun} />)
    fireEvent.change(screen.getByLabelText('Stage'), { target: { value: 'rank20' } })
    fireEvent.click(screen.getByRole('button', { name: 'Apply Unlock' }))
    expect(onRun).toHaveBeenCalledWith('atreides', 'rank20', 0)
  })

  it('includes contracts only when selected', () => {
    const onComplete = vi.fn()
    render(<SoloFactionProgression onComplete={onComplete} disabled={false} onRun={vi.fn()} />)
    fireEvent.click(screen.getByRole('checkbox', { name: 'Include faction contracts' }))
    fireEvent.click(screen.getByRole('button', { name: 'Complete faction journeys and contracts' }))
    expect(onComplete).toHaveBeenCalledWith('atreides', true)
  })

  it('offers either War Profiteer ending only for Atreides contracts and resets after use', () => {
    const onComplete = vi.fn()
    render(<SoloFactionProgression onComplete={onComplete} disabled={false} onRun={vi.fn()} />)
    expect(screen.queryByLabelText('The War Profiteer')).toBeNull()
    fireEvent.click(screen.getByLabelText('Include faction contracts'))
    for (const value of ['no-poison', 'poison']) {
      const picker = screen.getByLabelText('The War Profiteer')
      expect(picker).toHaveValue('')
      fireEvent.change(picker, { target: { value } })
      fireEvent.click(screen.getByRole('button', { name: 'Complete faction journeys and contracts' }))
      expect(onComplete).toHaveBeenLastCalledWith('atreides', true, value)
    }
    fireEvent.change(screen.getByLabelText('Faction'), {target:{value:'harkonnen'}})
    expect(screen.queryByLabelText('The War Profiteer')).toBeNull()
  })

  it('sends the selected journal action without changing faction or completing a preset', () => {
    const onComplete = vi.fn(), onRun = vi.fn()
    render(<SoloFactionProgression onComplete={onComplete} disabled={false} onRun={onRun} />)
    fireEvent.click(screen.getByLabelText('Include faction contracts'))
    expect(screen.queryByText('Clear stuck card')).toBeNull()
    fireEvent.change(screen.getByLabelText('The War Profiteer'), { target: { value: 'no-poison' } })
    fireEvent.click(screen.getByRole('button', { name: 'Clear stuck card' }))
    fireEvent.click(screen.getByRole('button', { name: 'Restore history' }))
    expect(onComplete.mock.calls).toEqual([['atreides', true, 'clear-journal'], ['atreides', true, 'restore-journal']])
    expect(onRun).not.toHaveBeenCalled()
  })

  it('does not write when a progression unlock is cancelled', () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false)
    const onRun = vi.fn()
    render(<SoloFactionProgression onComplete={vi.fn()} disabled={false} onRun={onRun} />)
    fireEvent.click(screen.getByRole('button', { name: 'Apply Unlock' }))
    expect(onRun).not.toHaveBeenCalled()
  })
  it('distinguishes adding reputation from replacing it', () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onRun = vi.fn()
    render(<SoloFactionProgression onComplete={vi.fn()} disabled={false} onRun={onRun} />)
    fireEvent.click(screen.getByRole('button', { name: 'Add reputation' }))
    fireEvent.click(screen.getByRole('button', { name: 'Set reputation' }))
    expect(onRun.mock.calls).toEqual([['atreides', 'add-reputation', 100], ['atreides', 'set-reputation', 100]])
  })
  it.each(['', '-1', '12476', '1.5'])('blocks invalid reputation %s', amount => {
    render(<SoloFactionProgression onComplete={vi.fn()} disabled={false} onRun={vi.fn()} />)
    fireEvent.change(screen.getByLabelText('Faction reputation / XP amount (0–12,475)'), { target: { value: amount } })
    expect((screen.getByRole('button', { name: 'Add reputation' }) as HTMLButtonElement).disabled).toBe(true)
  })
  it('disables every write for a running game or unvalidated profile', () => {
    render(<SoloFactionProgression onComplete={vi.fn()} disabled onRun={vi.fn()} />)
    for (const button of screen.getAllByRole('button')) expect((button as HTMLButtonElement).disabled).toBe(true)
  })
})
