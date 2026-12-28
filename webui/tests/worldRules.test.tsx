import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { useState } from 'react'
import { menu } from '../src/pages/gameconfig/inGameRules'
import { sliderBounds } from '../src/pages/gameconfig/gameplayCatalog'
import { GameplaySettings } from '../src/pages/gameconfig/GameplaySettings'
import type { RetailServerSetting } from '../src/api/types'

afterEach(cleanup)
const change = vi.fn()
const fields = [
  {key:'GatheringAmount',label:'Gathering',type:'float',value:'1'},
  {key:'bAllowSandworms',label:'Sandworms',type:'bool',value:'False'},
  {key:'bBuildingInfiniteStability',label:'Stability limits',type:'bool',value:'False'},
].map(r => ({...r, editable:true, inverted:r.key==='bBuildingInfiniteStability'})) as RetailServerSetting[]

function Editor({ engine='', copy=false }: {engine?:string;copy?:boolean}) {
  const original = Object.fromEntries(fields.map(r=>[r.key,r.value]))
  const [values,setValues]=useState(original)
  const edit=(key:string,v:string)=>setValues({...values,[key]:v})
  return <GameplaySettings custom={{fields,values,change:edit,busy:false,refresh:vi.fn(),dirty:Object.keys(values).filter(k=>values[k]!==original[k])}}
    game={{schema:[{category:'Sandworm', fields:[{label:'Sandworm Enabled',key:'sandworm.dune.Enabled',type:'bool01',file:'engine',section:'ConsoleVariables',default:'1'}]}],
    values:{'sandworm.dune.Enabled':engine}, originals:{},dirty:[],refresh:vi.fn(),complex:()=>null,ready:true,error:null,change}}
    map={copy ? {fields:fields.map(r=>({...r,id:r.key,value:''})),values:{},label:'Hagga',change,busy:false,overridden:true} : undefined} />
}
it('separates an absent engine switch from an explicit custom Off',()=>{
  render(<Editor />)
  fireEvent.click(screen.getByText('Survival'))
  expect(screen.getByText(/Sandworm Enabled · No override/)).toBeVisible()
  expect(within(screen.getByRole('group',{name:'Sandworms'})).getByText('Off')).toHaveAttribute('aria-pressed','true')
  expect(screen.queryByText(/switches disagree/)).toBeNull()
  expect(change).not.toHaveBeenCalled()
})
it('flags disagreement and uses the console variable encoding',()=>{
  render(<Editor engine="1" />)
  fireEvent.click(screen.getByText(/switches disagree/))
  fireEvent.click(screen.getByText('Additional settings'))
  fireEvent.click(within(screen.getByRole('group',{name:'Sandworm Enabled'})).getByText('Off'))
  expect(change).toHaveBeenCalledWith('sandworm.dune.Enabled','0',false)
})
it('keeps missing map entries separate from the global comparison and locks world controls',()=>{
  render(<Editor copy />)
  fireEvent.click(screen.getByText('Survival'))
  expect(screen.getByText(/Global rule · Off/)).toBeVisible()
  expect(within(screen.getByRole('group',{name:'Sandworms'})).getByText('Off')).toHaveAttribute('aria-pressed','false')
  fireEvent.click(screen.getByText('Additional settings'))
  expect(within(screen.getByRole('group',{name:'Sandworm Enabled'})).getByText('On')).toBeDisabled()
})
it('supports zero, exact values beyond the slider, undo and reversed Boolean keys',()=>{
  render(<Editor />)
  const search = screen.getByRole('searchbox')
  fireEvent.change(search,{target:{value:'GatheringAmount'}})
  const input=screen.getByRole('spinbutton')
  for (const v of [0,25]) {
    fireEvent.change(input,{target:{value:String(v)}})
    expect(input).toHaveValue(v)
  }
  fireEvent.click(screen.getByText('Undo'))
  expect(input).toHaveValue(1)
  fireEvent.change(search,{target:{value:'stability'}})
  expect(screen.getByText('On')).toHaveAttribute('aria-pressed','true')
  fireEvent.click(screen.getByText('Off'))
  expect(screen.getByText('Off')).toHaveAttribute('aria-pressed','true')
})
it('respects hard limits independently of slider examples',()=>{
  expect(sliderBounds({base:'1',type:'float'})).toMatchObject({min:0,max:10})
  expect(sliderBounds({base:'5',type:'int'})).toMatchObject({min:0,max:15})
  expect(sliderBounds({base:'5',type:'int',min:2,max:7})).toMatchObject({min:2,max:7})
})

it('lists all 49 World Rules and excludes the Solo cycle',()=>{
  expect(menu.size).toBe(49)
  expect(menu.get('m_LandsraadCycleDurationInHoursDedicatedServer')?.group).toBe('Landsraad')
  expect(menu.has('m_LandsraadCycleDurationInHoursSinglePlayer')).toBe(false)
  render(<Editor />)
  fireEvent.change(screen.getByRole('searchbox'),{target:{value:'sandworm'}})
  expect(screen.getByRole('group',{name:'Sandworms'})).toBeVisible()
  expect(screen.queryByRole('group',{name:'Sandworm Enabled'})).toBeNull()
  fireEvent.click(screen.getByText('Additional settings'))
  expect(screen.queryByRole('group',{name:'Sandworms'})).toBeNull()
  expect(screen.getByRole('group',{name:'Sandworm Enabled'})).toBeVisible()
})

it('keeps tenths exact on wheel, shows two decimals and supports a larger typed override', () => {
  render(<Editor />)
  const box = screen.getByRole('spinbutton') as HTMLInputElement
  expect(box.value).toBe('1.00')
  fireEvent.wheel(box, {deltaY: -100})
  expect(box.value).toBe('1.10')
  fireEvent.wheel(box, {deltaY: 100})
  expect(box.value).toBe('1.00')
  fireEvent.change(box, {target:{value:'24.4'}})
  fireEvent.blur(box)
  expect(box.value).toBe('24.40')
})

it('puts Preset first and restores the exact Custom draft when leaving a preview', () => {
  const profile = {key:'DifficultyLevel',label:'Difficulty',type:'select',value:'Custom',editable:true,
    profiles:{Easy:{GatheringAmount:'1.2'},Medium:{GatheringAmount:'1.1'},Hard:{GatheringAmount:'1'}}}
  function Preview() {
    const [values,setValues] = useState<Record<string,string>>({DifficultyLevel:'Custom',GatheringAmount:'22.35'})
    return <GameplaySettings custom={{fields:[profile,{...fields[0],value:'22.35'}] as RetailServerSetting[],
      values,change:(key,v)=>setValues(old=>({...old,[key]:v})),busy:false,refresh:vi.fn(),dirty:[]}}
      game={{schema:[],values:{},originals:{},dirty:[],refresh:vi.fn(),complex:()=>null,ready:true,error:null,change}}/>
  }
  render(<Preview/>)
  const categories=within(screen.getByRole('navigation',{name:'Categories'}))
  expect(categories.getAllByRole('button')[0]).toHaveTextContent('Preset')
  expect(categories.getByText('Preset')).toHaveAttribute('aria-pressed','true')
  expect(screen.getByLabelText('Difficulty preset')).toHaveValue('Custom')
  for (const [name,amount] of [['Easy',1.2],['Medium',1.1],['Hard',1],['Custom',22.35]] as const) {
    fireEvent.click(categories.getByText('Preset'))
    fireEvent.change(screen.getByLabelText('Difficulty preset'),{target:{value:name}})
    fireEvent.click(categories.getByText('Building'))
    expect(screen.getByRole('spinbutton')).toHaveValue(amount)
  }
})

it.each(['global', 'map'])('preserves independent World Rule edits across every preset on %s', scope => {
  const cycle = 'm_LandsraadCycleDurationInHoursDedicatedServer'
  const original: Record<string,string> = {DifficultyLevel:'Custom', GatheringAmount:'22.35', [cycle]:'168', PVPMode:'Limited', PlayerDeathLootRule:'DependsOnSecurityZone', bLandsraadDisableDecreeRerollLimit:'False'}
  const items = [
    {key:'DifficultyLevel',label:'Difficulty',type:'select',editable:true,
      profiles:{Easy:{GatheringAmount:'1.2'},Medium:{GatheringAmount:'1.1'},Hard:{GatheringAmount:'1'}}},
    fields[0], {...fields[0], key:cycle},
    {...fields[0], key:'PVPMode', type:'select', options:['Limited','Full']},
    {...fields[0], key:'PlayerDeathLootRule', type:'select', options:['DependsOnSecurityZone','NeverAllowOtherPlayers']},
    {...fields[1], key:'bLandsraadDisableDecreeRerollLimit'},
  ].map(f => ({...f, id:f.key, value:original[f.key]})) as RetailServerSetting[]
  function Preview() {
    const [values,setValues] = useState(original)
    const edit = (key:string,v:string) => setValues(old=>({...old,[key]:v}))
    const dirty = Object.keys(values).filter(key => values[key] !== original[key])
    return <GameplaySettings custom={{fields:items,values,change:edit,busy:false,refresh:vi.fn(),dirty}}
      game={{schema:[],values:{},originals:{},dirty:[],refresh:vi.fn(),complex:()=>null,ready:true,error:null,change}}
      map={scope === 'map' ? {fields:items.map(f=>({...f,id:f.key})),values,label:'Hagga',change:edit,busy:false,overridden:true} : undefined}/>
  }
  render(<Preview/>)
  const category = (name:string) => fireEvent.click(within(screen.getByRole('navigation',{name:'Categories'})).getByText(name))
  const pick = (value:string) => {
    category('Preset')
    const selector = screen.getByLabelText('Difficulty preset')
    expect(selector).toBeEnabled()
    fireEvent.change(selector,{target:{value}})
    expect(selector).toHaveValue(value)
  }
  pick('Easy')
  category('Combat')
  fireEvent.change(screen.getByLabelText('PvP Mode'), {target:{value:'Full'}})
  category('Survival')
  fireEvent.change(screen.getByLabelText('Player Death Loot Rule'), {target:{value:'NeverAllowOtherPlayers'}})
  category('Landsraad')
  const rerolls = () => within(screen.getByRole('group',{name:'Unlimited Landsraad Decree Rerolls'})).getByText('On')
  fireEvent.click(rerolls())
  fireEvent.change(screen.getByRole('spinbutton'), {target:{value:'122.7'}})
  for (const name of ['Medium','Hard','Custom','Easy','Custom']) {
    pick(name)
    category('Combat')
    expect(screen.getByLabelText('PvP Mode')).toHaveValue('Full')
    category('Survival')
    expect(screen.getByLabelText('Player Death Loot Rule')).toHaveValue('NeverAllowOtherPlayers')
    category('Landsraad')
    expect(rerolls()).toHaveAttribute('aria-pressed','true')
    expect(screen.getByRole('spinbutton')).toHaveValue(122.7)
  }
  category('Building')
  expect(screen.getByRole('spinbutton')).toHaveValue(22.35)
  fireEvent.change(screen.getByRole('spinbutton'), {target:{value:'4'}})
  category('Preset')
  expect(screen.getByLabelText('Difficulty preset')).toBeDisabled()
})

it('edits base backup maps independently and preserves hidden entries', () => {
  const key = 'm_BaseBackupToolMapRestriction'
  const original = '((Name="HaggaBasin"), (Name="Editor_Default"), (Name="FutureMap"), (Name="PolarCap_1"))'
  const update = vi.fn()
  function Maps() {
    const [value,set] = useState(original)
    return <GameplaySettings world={false} custom={{fields:[],values:{},change,busy:false,refresh:vi.fn(),dirty:[]}}
      game={{panels:{crossMapRestore:<label><input type="checkbox" />Allow cross-map base restoration</label>},
      schema:[{category:'BaseBackUp',fields:[{key,type:'string',label:'Allowed Maps',file:'game',section:'BuildingSettings',default:original}]}],
      values:{[key]:value}, originals:{[key]:original}, dirty:value===original?[]:[key], ready:true,error:null,refresh:vi.fn(),complex:()=>null,
      change:(k,v)=>{update(k,v);set(v)}}}/>
  }
  render(<Maps/>)
  const details = within(screen.getByRole('complementary', {name:'Setting details'}))
  expect(details.getByRole('heading', {name:'Allowed Maps'})).toBeVisible()
  expect(details.getByRole('checkbox', {name:'Allow cross-map base restoration'})).toBeVisible()
  const toggle = (map:string,button:string) => within(screen.getByRole('group',{name:map})).getByText(button)
  expect(toggle('Deep Desert','Off')).toHaveAttribute('aria-pressed','true')
  expect(toggle('Hagga Basin','On')).toHaveAttribute('aria-pressed','true')
  fireEvent.click(toggle('Deep Desert','On'))
  fireEvent.click(toggle('Polar Sink','Off'))
  expect(update).toHaveBeenLastCalledWith(key,'((Name="HaggaBasin"), (Name="Editor_Default"), (Name="FutureMap"), (Name="DeepDesert"))')
  fireEvent.click(toggle('Hagga Basin','Off'))
  expect(toggle('Polar Sink','Off')).toHaveAttribute('aria-pressed','true')
  fireEvent.click(screen.getByText('Undo'))
  expect(update).toHaveBeenLastCalledWith(key,original)
})

it('offers Auto and all twelve fixed Coriolis seeds without a numeric slider', () => {
  const key = 'm_ForcedCoriolisWorldSeed'
  const update = vi.fn()
  function Seeds() {
    const [value,set] = useState('')
    return <GameplaySettings world={false} custom={{fields:[],values:{},change,busy:false,refresh:vi.fn(),dirty:[]}}
      game={{schema:[{category:'Storm Cycle',fields:[{key,type:'int',label:'Forced Coriolis World Seed',file:'game',section:'CoriolisSubsystem',default:'-1',min:-1,max:11}]}],
      values:{[key]:value}, originals:{}, dirty:value?[key]:[], ready:true,error:null,refresh:vi.fn(),complex:()=>null,
      change:(k,v)=>{update(k,v);set(v)}}}/>
  }
  render(<Seeds/>)
  const choices = within(screen.getByRole('group',{name:'Configured world seed'})).getAllByRole('button')
  expect(choices).toHaveLength(13)
  expect(choices[0]).toHaveAttribute('aria-pressed','true')
  expect(screen.queryByRole('slider')).toBeNull()
  for (const i of [1,2,3,4,5,6,7,8,9,10,11,12,0]) {
    fireEvent.click(choices[i])
    expect(update).toHaveBeenLastCalledWith(key,String(i-1))
    expect(choices[i]).toHaveAttribute('aria-pressed','true')
  }
  fireEvent.click(screen.getByText('Undo'))
  expect(update).toHaveBeenLastCalledWith(key,'')
})

it('allows an independent map worm rule and previews Global On without a cross-scope warning', () => {
  function Partition() {
    const [value, setValue] = useState('False')
    const worm = fields[1]
    return <GameplaySettings
      custom={{fields:[worm],values:{bAllowSandworms:'True'},change:vi.fn(),busy:false,refresh:vi.fn(),dirty:[]}}
      game={{schema:[{category:'Sandworm',fields:[{label:'Sandworm Enabled',key:'sandworm.dune.Enabled',type:'bool01',file:'engine',section:'ConsoleVariables',default:'1'}]}],
        values:{'sandworm.dune.Enabled':'1'}, originals:{},dirty:[],refresh:vi.fn(),complex:()=>null,ready:true,error:null,change}}
      map={{fields:[{...worm,id:worm.key,mapOverride:true,globalValue:'True'}],values:{[worm.key]:value},
        change:(_,next)=>setValue(next),label:'Deep Desert',busy:false,overridden:true}} />
  }
  render(<Partition />)
  fireEvent.click(screen.getByText('Survival'))
  expect(screen.queryByText(/switches disagree/)).toBeNull()
  fireEvent.click(screen.getByText(/Sandworms · Map override/))
  fireEvent.click(screen.getByText('Use Global'))
  expect(within(screen.getByRole('group',{name:'Sandworms'})).getByText('On')).toHaveAttribute('aria-pressed','true')
  expect(screen.queryByText(/switches disagree/)).toBeNull()
})

function DifferenceEditor({ target = 'Deep Desert' }: {target?: string}) {
  const rules = [
    {key:'WaterExtractionRate', label:'Water extraction speed', type:'float', value:'5', globalValue:'7'},
    {key:'GatheringAmount', label:'Mining efficiency', type:'float', value:'1.000000', globalValue:'1'},
    {key:'CraftingCost', label:'Crafting cost', type:'float', value:'0', globalValue:'0.00'},
    {key:'bAllowSandworms', label:'Sandworms', type:'bool', value:'False', globalValue:'TRUE'},
    {key:'bBuildingInfiniteStability', label:'Stability limits', type:'bool', value:'False', globalValue:'0'},
  ].map(r => ({...r, id:r.key, editable:true, group:'Rules', mapOverride:true,
    globalValue:target === 'Hagga' ? r.value : r.globalValue}))
  const [values, setValues] = useState<Record<string,string>>({})
  return <GameplaySettings
    custom={{fields:[],values:{},dirty:[],change:vi.fn(),busy:false,refresh:vi.fn()}}
    game={{schema:[],values:{},originals:{},dirty:[],refresh:vi.fn(),complex:()=>null,ready:true,error:null,change}}
    map={{fields:rules,values,label:target,overridden:true,busy:false,change:(key,v)=>setValues({...values,[key]:v})}} />
}

it('shows only actual map differences across categories, independently of unsaved edits', () => {
  render(<DifferenceEditor />)
  const toggle = screen.getByRole('button',{name:'Different from Global (2)'})
  expect(screen.getByText('0 edited')).toBeDisabled()
  fireEvent.click(toggle)
  expect(toggle).toHaveAttribute('aria-pressed','true')
  expect(screen.getByText(/Sandworms · Map override/)).toBeVisible()
  expect(screen.queryByText(/Mining efficiency/)).toBeNull()
  expect(screen.queryByText(/Crafting cost/)).toBeNull()
  const input = screen.getByRole('spinbutton',{name:'Water extraction speed'})
  fireEvent.focus(input)
  fireEvent.change(input,{target:{value:''}})
  expect(input).toBeVisible()
  fireEvent.change(input,{target:{value:'7.00'}})
  fireEvent.blur(input)
  expect(input).not.toBeInTheDocument()
  expect(screen.getByText('Different from Global (1)')).toHaveAttribute('aria-pressed','true')
  fireEvent.click(screen.getByText('1 edited'))
  expect(screen.queryByText(/Sandworms · Map override/)).toBeNull()
  fireEvent.change(screen.getByRole('spinbutton'),{target:{value:'3'}})
  fireEvent.click(screen.getByText('Different from Global (2)'))
  fireEvent.click(screen.getByText('Use Global'))
  expect(screen.getByText('Different from Global (1)')).toBeVisible()
  fireEvent.click(screen.getByText('Use Global'))
  expect(screen.getByText('All rules on this map match Global.')).toBeVisible()
  fireEvent.click(screen.getByText('Different from Global (0)'))
  expect(screen.getByText(/Mining efficiency · Map override/)).toBeVisible()
})
it('recomputes on map switch and stays out of Global and additional settings', () => {
  const {rerender} = render(<DifferenceEditor />)
  fireEvent.click(screen.getByText('Different from Global (2)'))
  rerender(<DifferenceEditor target="Hagga" />)
  expect(screen.getByText('All rules on this map match Global.')).toBeVisible()
  fireEvent.click(screen.getByText('Additional settings'))
  expect(screen.queryByText(/Different from Global/)).toBeNull()
  rerender(<Editor />)
  expect(screen.queryByText(/Different from Global/)).toBeNull()
})
