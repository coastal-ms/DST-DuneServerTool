import {readFileSync} from 'node:fs'
import {resolve} from 'node:path'
import {expect,it,vi} from 'vitest'

const html=readFileSync(resolve(process.cwd(),'../app/tools/DuneAtlas/index.html'),'utf8')
const section=(from:string,to:string)=>html.slice(html.indexOf(from),html.indexOf(to))
const visible=new Function(section('function tileRoot(', 'function loadDesertTile(')+';return visibleDesertTiles')()
const merge=new Function(section('function mergeMapPoints(', '// Map interaction geometry:')+';return mergeMapPoints')()

it('loads only the visible 16K tiles and stops at the world boundary',()=>{
 const vp={left:0,top:0,width:512,height:512}
 const tiles=visible(11,-8192,-8192,16384,vp,1)
 expect(tiles).toHaveLength(4)
 expect(visible(null,-8192,-8192,16384,vp,1)[0].path).toBe('/tiles/polar/6/32/32.webp')
 expect(tiles[0].path).toBe('/tiles/dd/11/6/32/32.webp')
 expect(visible(0,-16300,-16300,16384,vp,2)).toHaveLength(1)
 expect(visible(0,0,0,256,vp,1)[0].path).toBe('/tiles/dd/0/0/0/0.webp')
})

it('merges across negative bucket edges, keeps first metadata and preserves the exact 100 unit cutoff',()=>{
 const a={type:'Cave',location:{x:-1,y:-1}}
 const saved=[{...a,location:{x:98,y:-1},name:'first'},{...a,name:'second'},
  {...a,location:{x:99,y:-1}},{...a,type:'Ecolab'}]
 expect(merge([a],saved)).toEqual([{...a,name:'first'},saved[2],saved[3]])
})

it('shares in-flight reads and shows native POIs before gathering finishes',async()=>{
 let finish!:()=>void
 const gathering=new Promise<void>(resolve=>finish=resolve)
 const pois={items:[{type:'Cave'}]}
 const api=vi.fn(async()=>pois),draw=vi.fn()
 const target={nativePois:null}
 const refresh=new Function('api','draw','window','readGathering',
  'let gatheringRevision=0;'+section('let supplementalRefresh=', 'let refreshTimer=')+';return refreshSupplemental')(api,draw,target,async()=>{await gathering;return {}})
 const first=refresh()
 expect(refresh()).toBe(first)
 await vi.waitFor(()=>expect(target.nativePois).toBe(pois))
 expect(api).toHaveBeenCalledTimes(1)
 expect(draw).toHaveBeenCalledTimes(1)
 finish()
 await first
 expect(draw).toHaveBeenCalledTimes(2)
})
