import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { GameplaySettings } from '../src/pages/gameconfig/GameplaySettings'
import { PlayerInstructions } from '../src/pages/gameconfig/PlayerInstructions'

vi.mock('../src/api/gameconfig', async original => ({
  ...await original<typeof import('../src/api/gameconfig')>(),
  getLandclaimTimer: async () => ({server:{available:true,enabled:false}}),
}))
afterEach(cleanup)

function showRule(file: 'game' | 'engine', clientApply: boolean) {
  const open = vi.fn()
  const key = 'SampleRule'
  const field = { key, file, clientApply, label:'Sample rule', type:'bool', section:'Sample', default:'True' }
  const editor = { schema:[{category:'Sandworm',fields:[field]}],values:{[key]:'True'},originals:{[key]:'False'},
    dirty:[key],ready:true,error:null,refresh:vi.fn(),change:vi.fn(),complex:()=>null }
  render(<GameplaySettings world={false} onPlayerFile={open}
    custom={{fields:[],values:{},change:vi.fn(),busy:false,refresh:vi.fn(),dirty:[]}} game={editor} />)
  expect(screen.queryByText('File details')).toBeNull()
  return open
}

it.each(['game','engine'] as const)('opens matching saved %s instructions without saving a draft', async file => {
  const open = showRule(file,true)
  const name = file === 'game' ? 'Game.ini' : 'Engine.ini'
  fireEvent.click(screen.getByRole('button',{name:'Player Compatibility → '+name}))
  expect(open).toHaveBeenCalledWith(name)
  render(<PlayerInstructions initialFile={open.mock.calls[0][0]} ready entries={[
    {file,block:'[Sample]\nSampleRule=False',path:name},
  ]}/>)
  expect(await screen.findByRole('textbox',{name:name+' player settings'})).toHaveValue('[Sample]\nSampleRule=False')
  fireEvent.click(screen.getByRole('button',{name:'Share instructions'}))
  expect(screen.getByRole('button',{name:'Share instructions'})).toHaveAttribute('aria-pressed','true')
})

it('does not send server-only settings to an unrelated player file', () => {
  showRule('engine',false)
  expect(screen.getByText(/No player INI entry/)).toBeVisible()
  expect(screen.queryByRole('button',{name:/Player Compatibility/})).toBeNull()
})
