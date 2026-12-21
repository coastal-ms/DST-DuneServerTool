import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

const html = readFileSync(resolve(process.cwd(), '../app/tools/DuneAtlas/index.html'), 'utf8')
const source = html.split('// Map interaction geometry:')[1].split('// End map interaction geometry.')[0]
const geometry = new Function(`// Map interaction geometry:${source}; return {mapCompactBounds,mapDockedBounds,mapZoomPan,mapClampedPan,mapViewportContains,hitMapMarker}`)()
const markerSource = html.slice(html.indexOf('const playerMarkers='), html.indexOf('const paint=(p,large=false)'))
const groupMarkers = new Function('pending', 'vp', 'zoom', 'mapViewportContains',
  `let groups; ${markerSource}; return { groups, playerMarkers }`)

describe('Live Map viewport and navigation', () => {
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

  it('keeps a Polar Sink base in the render list as it moves through the old edge cutoff', () => {
    const viewport = { left: 100, top: 40, width: 600, height: 600 }
    for (const zoom of [1, 1.25]) {
      for (const x of [128, 121, 101, 100]) {
        const marker = { type: 'bases', x, y: 250 }
        const { groups } = groupMarkers([marker], viewport, zoom, geometry.mapViewportContains)
        expect(groups[0].items).toEqual([marker])
      }
    }
    const { groups } = groupMarkers([
      { type: 'bases', x: 99, y: 250 },
      { type: 'bases', x: 101, y: 250 },
    ], viewport, 1.25, geometry.mapViewportContains)
    expect(groups[0].items).toEqual([{ type: 'bases', x: 101, y: 250 }])
  })

  it('hits the visible part of a clipped marker and ignores input past the viewport', () => {
    const viewport = { left: 100, top: 40, width: 600, height: 600 }
    const marker = { x: 101, y: 250, hitRadius: 20 }
    expect(geometry.hitMapMarker([marker], viewport, 104, 250)).toBe(marker)
    expect(geometry.hitMapMarker([marker], viewport, 99, 250)).toBeUndefined()
  })
})
