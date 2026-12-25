import fs from 'node:fs'
import path from 'node:path'
import {expect,it} from 'vitest'
const html=fs.readFileSync(path.resolve(import.meta.dirname,'../../app/tools/DuneAtlas/index.html'),'utf8')
const source=html.slice(html.indexOf('function stormTrailExtent('),html.indexOf('\n',html.indexOf('function stormTrailExtent(')))
const extent=new Function('point',source+';return stormTrailExtent')((u:number,v:number)=>({u,v}))
it.each([[1,0],[-1,0],[0,1],[0,-1],[1,1],[-1,-1],[1,-1],[-1,1]])('spans the whole map for a short observed direction %s,%s',(u,v)=>{
 const trail=[{location:[.4,.4,0]},{location:[.4+u*.02,.4+v*.02,0]}]
 const result=extent(trail),length=Math.hypot(u,v),direction={u:u/length,v:v/length}
 const projection=(p:{u:number;v:number})=>p.u*direction.u+p.v*direction.v
 const corners=[{u:0,v:0},{u:0,v:1},{u:1,v:0},{u:1,v:1}].map(projection)
 expect(projection(result.start)).toBeCloseTo(Math.min(...corners))
 expect(projection(result.end)).toBeCloseTo(Math.max(...corners))
 expect(result.delta.u*u+result.delta.v*v).toBeGreaterThan(0)
})
it('uses observed motion even when native route endpoints disagree',()=>{
 const result=extent([{location:[.2,.2,0],start:[0,0,0],finish:[0,1,0]},{location:[.21,.2,0]}])
 expect(result.delta.u).toBeCloseTo(1);expect(result.delta.v).toBeCloseTo(0)
})
it('uses the native direction for one observation and rejects an unknown direction',()=>{
 const delta=extent([{location:[.1,.1,0],start:[0,0,0],finish:[1,1,0]}]).delta
 expect(delta.u).toBeCloseTo(1);expect(delta.v).toBeCloseTo(1)
 expect(extent([{location:[.1,.1,0]}])).toBeNull()
})

const geometryStart=html.indexOf('function stormGeometry(')
const geometryEnd=html.indexOf('// A completed trail',geometryStart)
const footprintSource=html.slice(geometryStart,geometryEnd)
const hagga={origin:-457200,span:812800}
const project=(x:number,y:number)=>({u:(x-hagga.origin)/hagga.span,v:(y-hagga.origin)/hagga.span})
const footprint=new Function('point','currentMap',source+'\n'+footprintSource+';return (trail,profile)=>{const extent=stormTrailExtent(trail);return recordedStormZones(trail,profile,extent).map(e=>stormHull([e],extent.delta))}')(project,()=>hagga)
const stormProfile={
 rotation:[0,.202445966,0],
 scale:[.4,.6,.4],
 zones:[{offset:[-87750,0,45000],rotation:[0,0,0],widthMeters:9000,lengthMeters:6750,damaging:true,warning:true}],
}
const recordedPass=[
 {location:[-755000,-727722,0]},
 {location:[650091,-722758,0]},
]

it('shows a glancing Hagga footprint even when both recorded centers are north of the map',()=>{
 expect(recordedPass.every(({location:[x,y]})=>project(x,y).v<0)).toBe(true)
 const polygon=footprint(recordedPass,stormProfile)[0] as {u:number;v:number}[]
 expect(polygon.some(({v})=>v>0)).toBe(true)
 expect(Math.max(...polygon.map(({v})=>v))).toBeLessThan(.01)
})

it('keeps a Hagga near miss outside the map and excludes warning-only zones',()=>{
 const northOfPass=recordedPass.map(({location:[x,y,z]})=>({location:[x,y-10000,z]}))
 const polygon=footprint(northOfPass,stormProfile)[0] as {u:number;v:number}[]
 expect(polygon.every(({v})=>v<0)).toBe(true)
 expect(footprint(recordedPass,{...stormProfile,zones:stormProfile.zones.map(zone=>({...zone,damaging:false}))})).toEqual([])
})

it('extends a short Hagga observation or a known native route across the map',()=>{
 const middle={location:[-50800,-50800,0],start:[-757200,-50800,0],finish:[655600,-50800,0]}
 for(const trail of [[middle],[middle,{location:[-50500,-50800,0]}]]){
  const polygon=footprint(trail,stormProfile)[0] as {u:number;v:number}[]
  expect(Math.min(...polygon.map(p=>p.u))).toBeLessThan(0)
  expect(Math.max(...polygon.map(p=>p.u))).toBeGreaterThan(1)
 }
 expect(footprint([{location:middle.location}],stormProfile)).toEqual([])
})

const activeGeometry=new Function('point','currentMap',footprintSource+';return activeStormGeometry')(project,()=>hagga)
const blizzard={id:7,location:[0,0,0],scale:[1,1,1],rotation:[0,0,0]}
const weatherZone={widthMeters:700,lengthMeters:900,rotation:[0,0,0],offset:[0,0,0]}
it('draws measured Polar weather even without sandstorm flags',()=>{
 const storm={...blizzard,zones:[weatherZone]}
 expect(activeGeometry(storm,{},null,true)[0].rx).toBeCloseTo(45000/hagga.span)
 expect(activeGeometry(storm,{},null,false)).toEqual([])
})
it('only restores a missing footprint from the same process, start and storm',()=>{
 const profiles={'1:2:7':{zones:[weatherZone]}}
 expect(activeGeometry(blizzard,{pid:1,startTime:2},profiles,true)).toHaveLength(1)
 expect(activeGeometry(blizzard,{pid:1,startTime:3},profiles,true)).toEqual([])
 expect(activeGeometry(blizzard,{},profiles,true)).toEqual([])
})

it('draws only two outer damage edges, including a grazing zone and ignoring wider warnings',()=>{
 const edges=new Function('point','currentMap',footprintSource+';return (trail,profile,extent)=>recordedStormEdges(recordedStormZones(trail,profile,extent),extent)')(project,()=>hagga)
 const zone=stormProfile.zones[0]
 const profile={rotation:[0,0,0],scale:[1,1,1],zones:[
  {...zone,offset:[0,0,0],widthMeters:1},
  {...zone,offset:[0,0,0],rotation:[0,37,0]},
  {...zone,offset:[0,444444,0],widthMeters:.00001},
  {...zone,widthMeters:30000,damaging:false},
 ]}
 const lines=edges([{location:[hagga.origin,hagga.origin,0]}],profile,{start:{u:0,v:0},end:{u:1,v:0},shift:{u:0,v:0}})
 expect(lines).toHaveLength(2)
 const a=37*Math.PI/180
 expect(lines[0][0].v).toBeCloseTo(-Math.hypot(337500*Math.sin(a),450000*Math.cos(a))/hagga.span,12)
 expect(lines[1][1].v).toBeCloseTo(444444.0005/hagga.span,12)
})
