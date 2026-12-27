import fs from 'node:fs'
import path from 'node:path'
import { expect, it } from 'vitest'

const engine=(folder:string)=>{
  const html=fs.readFileSync(path.resolve(import.meta.dirname,'../../app',folder,'index.html'),'utf8').replace(/\r\n/g, '\n')
  return html.slice(html.indexOf('function createMarkerMotion('),html.indexOf('const markerMotion='))
}
const source=engine('tools/DuneAtlas')

it('keeps both standalone viewer motion implementations aligned',()=>{
  expect(source).toContain('function createMarkerMotion')
  expect(engine('resources/solo-mods/dst-solo-live-map/Companion')).toEqual(source)
})

function fixture(continuousMotion=false){
  let time=0
  let frame:((clock:number)=>void)|undefined
  const media={matches:false}
  const motion=new Function('performance','requestAnimationFrame','cancelAnimationFrame','document','window',
    source+';return createMarkerMotion(800,'+continuousMotion+')')({now:()=>time},(cb:typeof frame)=>{frame=cb;return 1},
    ()=>{frame=undefined},{hidden:false,addEventListener:()=>{}},{matchMedia:()=>media})
  function fix(x:number,region='DD',live=true,id=1,kind='worm'){
    motion.begin(region,time,live)
    return motion.observe(kind,id,x,10)
  }
  return {motion,fix,media,at:(ms:number)=>{time=ms},tick:()=>frame?.(time)}
}

it.each(['worm','vehicle','player','storm'])('smooths %s, retains continuity through turns, and stops at the fix',kind=>{
  const {motion,at,fix}=fixture()
  const move=(x:number)=>fix(x,'DD',true,1,kind)
  move(0);at(1000)
  const first=move(1000)
  expect(motion.position(first,1400)).toEqual([500,10])
  expect(move(1000)).toBe(first)
  at(1400)
  const turn=move(200)
  expect(motion.position(turn,1400)).toEqual([500,10])
  expect(motion.position(turn,1600)[0]).toBeGreaterThan(200)
  expect(motion.position(turn,10000)).toEqual([200,10])
})

it('snaps teleports, restarts, map switches, missing actors, old feeds and reduced motion',()=>{
  const {motion,at,fix,media}=fixture()
  fix(0);at(1000)
  expect(fix(999999).duration).toBe(0)
  at(2000);expect(fix(999990,'HB').duration).toBe(0)
  at(3000);expect(fix(999900,'HB',false)).toBeNull()
  at(4000);expect(fix(999800,'HB').duration).toBe(0)
  at(11000);expect(fix(999700,'HB').duration).toBe(0)
  motion.begin('HB',12000,true);motion.animate(()=>{},()=>true)
  at(13000);expect(fix(999600,'HB').duration).toBe(0)
  media.matches=true;expect(fix(1)).toBeNull()
})

it('cancels animation when the feed is no longer valid',()=>{
  const {motion,at,fix,tick}=fixture()
  fix(0);at(1000);fix(1000)
  motion.animate(()=>{throw Error('stale animation')},()=>false)
  at(1200);tick()
  expect(fix(800).duration).toBe(0)
})

it.each(['worm','player','vehicle','storm'])('continues %s motion between samples without guessing beyond a fix',kind=>{
  const {at,fix:observe,motion}=fixture(true)
  const fix=(x:number)=>observe(x,'DD',true,1,kind)
  fix(0);at(1000)
  const first=fix(1000)
  expect(motion.position(first,2000)[0]).toBeGreaterThan(motion.position(first,1900)[0])
  at(2100)
  const second=fix(2100)
  expect(motion.position(second,2100)).toEqual(motion.position(first,2100))
  expect(motion.position(second,3100)[0]).toBeGreaterThan(motion.position(second,3000)[0])
  expect(motion.position(second,6000)).toEqual([2100,10])
  at(3200)
  const stopped=fix(2100)
  expect(motion.position(stopped,3500)).toEqual(motion.position(second,3500))
  expect(motion.position(stopped,6000)).toEqual([2100,10])
})

it('continues from the displayed coordinate when a packet arrives just before animation paint',()=>{
  const {motion,at,fix,tick}=fixture(true)
  fix(0)
  for(let i=1;i<=10;i++){
    at(i*1000)
    const current=fix(i*1000)
    expect(current.duration).toBeGreaterThan(1000)
    expect(current.x).toBeLessThan(current.tx)
    motion.animate(()=>{throw Error('painted superseded frame')},()=>'replaced')
    at(i*1000+995)
    tick()
  }
})

it.each(['player','vehicle','worm','storm'])('recovers a missed %s turn and rejects stale samples',kind=>{
  const {motion,at,fix}=fixture(true)
  fix(0,'DD',true,1,kind)
  at(2000)
  motion.begin('DD',2000,true)
  const path=motion.observe(kind,1,2000,10,[[new Date(1000).toISOString(),1000,500]])
  expect(motion.position(path,2000+path.duration/2)).toEqual([1000,500])
  expect(motion.position(path,6000)).toEqual([2000,10])
  motion.begin('DD',1000,true)
  expect(motion.observe(kind,1,0,10)).toBe(path)
  at(4000)
  motion.begin('DD',4000,true)
  expect(motion.observe(kind,1,2100,10,[[new Date(3000).toISOString(),999999,500]]).duration).toBe(0)
})

for(const region of ['HaggaBasin','DeepDesert','PolarCap_1']){
  it.each(['player','vehicle','worm','storm'])('keeps constant %s speed through a duplicate and 1.941s gap on '+region,kind=>{
    const {motion,at}=fixture(true)
    const sample=(i:number,arrival:number)=>{
      at(arrival)
      motion.begin(region,1000*i,true)
      const trail=i>0?[[new Date((i-1)*1000).toISOString(),(i-1)*5000,10]]:[]
      return motion.observe(kind,7,i*5000,10,trail)
    }
    let track=sample(0,0)
    for(let i=1;i<=10;i++)track=sample(i,i*1000)
    const check=(t:number)=>{
      const [x,y]=motion.position(track,t)
      expect(y).toBe(10)
      expect(x).toBeCloseTo((t-2000)*5,5)
    }
    for(const [seq,arrival] of [[11,11000],[11,11900],[13,12941],[14,14030],[15,14990]]){
      check(arrival-20)
      check(arrival)
      track=sample(seq,arrival)
      check(arrival)
      check(arrival+20)
    }
    expect(motion.position(track,20000)).toEqual([75000,10])
    at(21000)
    motion.begin(region+'-restarted',21000,true)
    expect(motion.observe(kind,7,50,10).duration).toBe(0)
  })
}
