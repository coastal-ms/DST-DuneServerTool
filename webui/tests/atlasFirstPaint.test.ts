import fs from 'node:fs'
import path from 'node:path'
import { expect, it, vi } from 'vitest'
const html=fs.readFileSync(path.resolve(import.meta.dirname,'../../app/tools/DuneAtlas/index.html'),'utf8')
const mapSource = html.slice(html.indexOf('const polarMap='), html.indexOf('function updatePolarLayers('))
it('pauses positions for the selected unloaded map and resumes when it becomes ready',async()=>{
 const source=html.slice(html.indexOf('const movementKeys='),html.indexOf('function mergeLiveLayers('))
 const api=vi.fn(async()=>({live:true}))
 const motion=new Function('api',`const region={value:'DeepDesert'},viewerHidden=()=>false,viewerIdle={paused:false},renderFeedAge=()=>{},draw=()=>{};let state;
 ${mapSource}${source}
 return {setAvailability:availability=>{state={live:true,separateMotion:true,connected:true,refreshSeconds:1,mapAvailability:{DeepDesert:availability}};syncMotion()},closeMotion}`)(api)
 vi.useFakeTimers()
 try {
  motion.setAvailability('unloaded')
  await vi.advanceTimersByTimeAsync(5000)
  expect(api).not.toHaveBeenCalled()
  motion.setAvailability('starting')
  await vi.advanceTimersByTimeAsync(5000)
  expect(api).not.toHaveBeenCalled()
  motion.setAvailability('ready')
  await vi.advanceTimersByTimeAsync(0)
  expect(api).toHaveBeenCalledExactlyOnceWith('/positions')
  motion.setAvailability('unloaded')
  await vi.advanceTimersByTimeAsync(5000)
  expect(api).toHaveBeenCalledTimes(1)
 } finally {
  motion.closeMotion()
  vi.useRealTimers()
 }
})

it('distinguishes an unloaded map from a connection outage',()=>{
 const render=html.slice(html.indexOf('function renderFeedAge('),html.indexOf('// Slow layers never block'))
 const elements=new Map(['#age','#status'].map(id=>[id,{textContent:'',classList:{remove:vi.fn()},setAttribute:vi.fn()}]))
 const draw=new Function('document',`let state,liveWait;const region={value:'DeepDesert'};${mapSource}${render};return value=>{state=value;renderFeedAge()}`)(
  {querySelector:(id:string)=>elements.get(id)},
 )
 const mapAvailability={DeepDesert:'unloaded'}
 draw({live:true,connected:true,mapAvailability})
 expect(elements.get('#status')?.textContent).toBe('Map not loaded')
 expect(elements.get('#age')?.textContent).toContain('Saved markers available')
 draw({live:true,connected:false,mapAvailability})
 expect(elements.get('#status')?.textContent).toBe('Live feed unavailable')
})

it('draws the first state before slow resource manifests finish',async()=>{
 const source=html.slice(html.indexOf('const movementKeys='),html.indexOf('let refreshTimer='))
 const draw=vi.fn(),elements=new Map()
 const element=(id:string)=>{if(!elements.has(id))elements.set(id,{textContent:'',dataset:{},classList:{toggle:vi.fn()},replaceChildren:vi.fn(),append:vi.fn()});return elements.get(id)}
 const document={querySelector:element,getElementById:element,createElement:()=>({className:''}),createTextNode:(v:string)=>v}
 let release!:()=>void
 const blocked=new Promise<void>(resolve=>release=resolve)
 const api=vi.fn(async(p:string)=>p==='/state'?{live:true,connected:true,gatheringUpdatedAt:'new',snapshot:{servers:[],spice:[]}}:(await blocked,{}))
 const update=new Function('api','draw','document','window',`let state=null,gatheringRevision=0,lastPointer=null,drag=null;const region={value:'DeepDesert'},renderFeedAge=()=>{},renderStormTiming=()=>{},renderCollectionControls=()=>{},restoreServerSelections=async()=>{},loadBaseArt=()=>{},hasLivePlaceSource=()=>false;${mapSource}${source};return updateState`)(api,draw,document,{})
 const pending=update()
 try {
  await pending
  expect(api).toHaveBeenCalledWith('/gathering')
  expect(api).toHaveBeenCalledWith('/gathering/HaggaBasin')
  expect(api).toHaveBeenCalledWith('/gathering/PolarCap_1')
  expect(draw).toHaveBeenCalled()
  const initialDrawCount = draw.mock.calls.length
  release()
  await vi.waitFor(()=>expect(draw.mock.calls.length).toBeGreaterThan(initialDrawCount))
 } finally {release()}
})

it('keeps live polling and redraws new worms while supplemental manifests are pending',async()=>{
 const source=html.slice(html.indexOf('const movementKeys='),html.indexOf('let refreshTimer='))
 const draw=vi.fn(),elements=new Map()
 const element=(id:string)=>{if(!elements.has(id))elements.set(id,{textContent:'',dataset:{},classList:{toggle:vi.fn()},replaceChildren:vi.fn(),append:vi.fn()});return elements.get(id)}
 const document={querySelector:element,getElementById:element,createElement:()=>({className:''}),createTextNode:(v:string)=>v}
 let release!:()=>void
 const blocked=new Promise<void>(resolve=>release=resolve)
 let count=0
 const api=vi.fn(async(p:string)=>p==='/state'?{live:true,connected:true,gatheringUpdatedAt:'new',wormFeed:{items:Array(count++?9:0).fill({})},snapshot:{servers:[],spice:[]}}:(await blocked,{}))
 const update=new Function('api','draw','document','window',`let state=null,gatheringRevision=0,lastPointer=null,drag=null;const region={value:'DeepDesert'},renderFeedAge=()=>{},renderStormTiming=()=>{},renderCollectionControls=()=>{},restoreServerSelections=async()=>{},loadBaseArt=()=>{},hasLivePlaceSource=()=>false;${mapSource}${source};return {updateState,getState:()=>state}`)(api,draw,document,{})
 try {
  let finished=false
  const first=update.updateState().then(()=>finished=true)
  await vi.waitFor(()=>expect(api).toHaveBeenCalledWith('/gathering/PolarCap_1'))
  expect(finished).toBe(true)
  await first
  expect(update.getState().wormFeed.items).toHaveLength(0)
  await update.updateState()
  expect(update.getState().wormFeed.items).toHaveLength(9)
  expect(api.mock.calls.filter(([p])=>p==='/gathering/HaggaBasin')).toHaveLength(1)
 } finally {release()}
})
