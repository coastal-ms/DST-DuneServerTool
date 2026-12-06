import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

const html = readFileSync(resolve(process.cwd(), '../app/tools/DuneAtlas/index.html'), 'utf8')
const source = html.split('// Map interaction geometry:')[1].split('// End map interaction geometry.')[0]
const geometry = new Function(`// Map interaction geometry:${source}; return {mapCompactBounds,mapDockedBounds,mapZoomPan,mapClampedPan}`)()

describe('Live Map viewport and navigation', () => {
  it('aligns Polar Sink tradeposts, shipwrecks, landmarks and ice without moving live markers', () => {
    const mapSource = html.slice(html.indexOf("const polarMap="), html.indexOf("function regionNative"))
    const projectionSource = html.slice(html.indexOf('function point(x,y)'), html.indexOf('function stormHull'))
    const region = { value: 'PolarCap_1' }
    const projection = new Function('region', mapSource + projectionSource + ';return {point,poiPoint,stormGeometry}')(region)
    const base = projection.point(-106779, 7238)
    const location = { x: -88318, y: -38838 }
    const tradepost = projection.poiPoint({ type: 'TradingPost', location })
    expect(base.v).toBeCloseTo(0.4822)
    expect(tradepost.v).toBeCloseTo(0.4044)
    expect(tradepost.u).toBeCloseTo(0.2827)
    for (const [type, x, y, u, v] of [
      ['Shipwreck', -143710, 55833, 0.1464, 0.6374],
      ['GlacialIce', 100000, 110000, 0.7461, 0.7707],
      ['ExplorationPointOfInterest', 115460, -130730, 0.7841, 0.1783],
      ['ExplorationPointOfInterest', -188205, -16138, 0.0369, 0.4603],
    ] as const) {
      const marker = projection.poiPoint({ type, location: { x, y } })
      expect(marker.u).toBeCloseTo(u, 3)
      expect(marker.v).toBeCloseTo(v, 3)
    }
    expect(projection.poiPoint({ type: 'PolarCave', location })).toEqual(tradepost)
    const storm = { location: [0, 0], rotation: [0, 30, 0], scale: [1, 1, 1],
      zones: [{ offset: [0, 0], lengthMeters: 30, widthMeters: 10, rotation: [0, 0, 0], warning: true }] }
    expect(projection.stormGeometry(storm)[0].a).toBeCloseTo(-Math.PI / 6)
    region.value = 'HaggaBasin'
    expect(projection.poiPoint({ type: 'TradingPost', location })).toEqual(projection.point(location.x, location.y))
    expect(projection.point(0, 7315).v).toBeGreaterThan(projection.point(0, -39014).v)
    expect(projection.stormGeometry(storm)[0].a).toBeCloseTo(Math.PI / 6)
  })
  it('uses the measured toolbar instead of reserving a fixed 150 pixels on a tablet', () => {
    const bounds = geometry.mapCompactBounds(820, 440, 80, 24)
    expect(bounds.top).toBe(88)
    expect(bounds.height).toBe(312)
    expect(Math.min(bounds.width, bounds.height) - 16).toBeGreaterThan(1.4 * (440 - 194 - 48))
  })
  it.each([[1830, 820], [1326, 410], [984, 520]])('fits the docked map beside Layers without centering it in the remaining width: %ix%i', (width, height) => {
    const bounds = geometry.mapDockedBounds(width, height, 70, 28, 276)
    expect(bounds.left).toBe(284)
    expect(bounds.top).toBe(82)
    expect(bounds.width).toBe(bounds.height)
    expect(bounds.left + bounds.width).toBeLessThanOrEqual(width - 8)
    expect(bounds.top + bounds.height).toBeLessThanOrEqual(height - 52)
  })
  it('uses the freed Layers space when the panel is hidden', () => {
    expect(geometry.mapDockedBounds(984, 520, 70, 28, 0).left).toBe(8)
  })
  it('keeps the pointed map position stationary through zoom in and back out', () => {
    const viewport = { left: 8, top: 88, width: 804, height: 312 }
    const layout = { viewport, x: 262, y: 96, size: 296 }
    const point = { x: 290, y: 120 }
    const pan = geometry.mapZoomPan(layout, 1, 2, point)
    const size = layout.size * 2
    const x = viewport.left + (viewport.width - size) / 2 + pan.x
    const y = viewport.top + (viewport.height - size) / 2 + pan.y
    expect((point.x - x) / size).toBeCloseTo((point.x - layout.x) / layout.size)
    expect((point.y - y) / size).toBeCloseTo((point.y - layout.y) / layout.size)
    const restored = geometry.mapZoomPan({ viewport, x, y, size }, 2, 1, point)
    expect(restored.x).toBeCloseTo(0)
    expect(restored.y).toBeCloseTo(0)
  })
  it.each([{ x: 100000, y: 100000 }, { x: -100000, y: -100000 }])('keeps part of the map visible after a large drag: %j', offset => {
    const viewport = { left: 8, top: 88, width: 804, height: 312 }, size = 592
    const pan = geometry.mapClampedPan(viewport, size, offset)
    const x = viewport.left + (viewport.width - size) / 2 + pan.x
    const y = viewport.top + (viewport.height - size) / 2 + pan.y
    expect(Math.min(x + size, viewport.left + viewport.width) - Math.max(x, viewport.left)).toBeGreaterThanOrEqual(96)
    expect(Math.min(y + size, viewport.top + viewport.height) - Math.max(y, viewport.top)).toBeGreaterThanOrEqual(96)
  })
})
