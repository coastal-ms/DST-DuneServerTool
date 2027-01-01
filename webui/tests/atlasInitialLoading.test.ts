import fs from 'node:fs'
import path from 'node:path'
import { describe, expect, it } from 'vitest'
const html = fs.readFileSync(path.resolve(import.meta.dirname, '../../app/tools/DuneAtlas/index.html'), 'utf8')
const availability = html.slice(html.indexOf('function mapUnloaded('), html.indexOf('function mapGathering('))
const source = availability + html.slice(html.indexOf('const loadedLayerCounts='), html.indexOf('function spiceLayer('))
describe('initial layer count loading', () => {
 it('shows dashes instead of loading indicators while map reads are paused', () => {
  document.body.innerHTML = '<span id="playersCount"></span><span id="wormsCount"></span>'
  const region = { value: 'DeepDesert' }
  const state = { live: true, mapAvailability: { DeepDesert: 'unloaded' } }
  const render = new Function('document', 'region', 'state', 'currentPartition', source + ';return renderLayerCount')(
   document, region, state, () => null,
  )
  for (const id of ['playersCount', 'wormsCount']) {
   render(id, false, 0)
   const count = document.getElementById(id)!
   expect(count.textContent).toBe('-')
   expect(count.classList.contains('initial-loading')).toBe(false)
   expect(count.hasAttribute('aria-busy')).toBe(false)
  }
  state.mapAvailability.DeepDesert = 'starting'
  render('playersCount', false, 0)
  expect(document.getElementById('playersCount')!.textContent).toBe('-')
  state.mapAvailability.DeepDesert = 'ready'
  render('playersCount', false, 0)
  expect(document.getElementById('playersCount')!.classList.contains('initial-loading')).toBe(true)
 })

 it('spins only until the first result per partition, including a zero result', () => {
  document.body.innerHTML = '<span id="count">-</span>'
  const region = { value: 'DeepDesert' }, state = { live: true, refreshing: false }
  let partition = 8
  const render = new Function('document', 'region', 'state', 'currentPartition', source + ';return renderLayerCount')(
   document, region, state, () => ({ partition }),
  )
  const count = document.getElementById('count')!
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(true)
  expect(count.getAttribute('aria-label')).toBe('Loading')
  render('count', true, 0)
  expect(count.textContent).toBe('0')
  expect(count.hasAttribute('aria-busy')).toBe(false)
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(false)
  partition = 39
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(true)
  region.value = 'HaggaBasin'
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(true)
  state.live = false
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(false)
  state.refreshing = true
  render('count', false, 0)
  expect(count.classList.contains('initial-loading')).toBe(true)
  render('count', true, 12)
  expect(count.textContent).toBe('12')
  expect(count.classList.contains('initial-loading')).toBe(false)
 })
})
