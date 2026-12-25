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

function fixture(){
  let time=0
  let frame:((clock:number)=>void)|undefined
  const media={matches:false}
  const motion=new Function('performance','requestAnimationFrame','cancelAnimationFrame','document','window',
    source+';return createMarkerMotion(800)')({now:()=>time},(cb:typeof frame)=>{frame=cb;return 1},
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
