import fs from 'node:fs'
import path from 'node:path'
import { beforeEach, expect, it } from 'vitest'
const html=fs.readFileSync(path.resolve(import.meta.dirname,'../../app/tools/DuneAtlas/index.html'),'utf8')
const source=html.slice(html.indexOf('let selectedBase='),html.indexOf('canvas.onclick=e=>'))
const items=[{type:'bases',label:'Base 145\n930 pieces',details:{baseId:145,model:{name:'Base 145'}}},{type:'vehicles',label:'Scout\nFuel 75%'}]
let controls: {showNearbyMarkers:(items:unknown[])=>void,showMarkerDetails:(marker:unknown,nearby?:unknown[])=>void,selected:()=>number|null}
beforeEach(()=>{
 document.body.innerHTML='<aside id="infoRail"><div id="inspect"></div></aside>'
 controls=new Function('document','resourceUrl','infoRail','draw','requestAnimationFrame',
  'let hoverGroup=null;'+source+';return {showNearbyMarkers,showMarkerDetails,selected:()=>selectedBase}')(
  document,(p:string)=>p,document.querySelector('#infoRail'),()=>{},(draw:()=>void)=>draw())
})
it('opens every clustered item and returns to the list without hover',()=>{
 controls.showNearbyMarkers(items)
 const list=()=>[...document.querySelectorAll<HTMLButtonElement>('.nearby-item')]
 expect(list()).toHaveLength(2)
 list()[0].click()
 expect(controls.selected()).toBe(145)
 expect(document.querySelector('#infoRail')?.classList.contains('inspecting')).toBe(true)
 expect(document.querySelector('#inspect')?.textContent).toContain('930 pieces')
 expect(document.querySelector('img')?.getAttribute('src')).toBe('/bases/145.svg')
 document.querySelector<HTMLButtonElement>('.details-back')!.click()
 expect(controls.selected()).toBeNull()
 list()[1].click()
 expect(document.querySelector('#inspect')?.textContent).toContain('Fuel 75%')
 document.querySelector<HTMLButtonElement>('[aria-label="Close details"]')!.click()
 expect(document.querySelector<HTMLElement>('#inspect')!.style.display).toBe('none')
 expect(document.querySelector('#infoRail')?.classList.contains('inspecting')).toBe(false)
})
it('renders marker labels as text and preserves base download access',()=>{
 controls.showMarkerDetails({...items[0],label:'<img src=x onerror=alert(1)>\n930 pieces'})
 expect(document.querySelectorAll('img')).toHaveLength(1)
 expect(document.querySelector('.details-heading strong')?.textContent).toContain('<img')
 expect(document.querySelector('a')?.getAttribute('download')).toBe('base-145.json')
 expect(document.querySelector('.details-back')).toBeNull()
})
