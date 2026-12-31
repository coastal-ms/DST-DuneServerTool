import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import { flattenItemCatalog, parseItemPackageText } from '../src/api/gameplay'

const data = JSON.parse(readFileSync('../app/data/item-catalog.json', 'utf8').replace(/^\uFEFF/, ''))
const catalog = flattenItemCatalog(data.items)
const table = `| [**Chromium Ingot**](https://gaming.tools/dune-awakening/items/chromiumingot)                  | x270 |
| :--------------------------------------------------------------------------------------------- | :--: |
| [**Silicone Block**](https://gaming.tools/dune-awakening/items/silicone)                       | x340 |
| [**Industrial Thermocore**](https://gaming.tools/dune-awakening/items/polarcapcomponent8)      |  x55 |
| [**Heating Coil**](https://gaming.tools/dune-awakening/items/polarcapcomponent9)               |  x45 |
| [**Insulated Polymer Sheeting**](https://gaming.tools/dune-awakening/items/polarcapcomponent6) | x100 |
| [**Cryo Adapters**](https://gaming.tools/dune-awakening/items/polarcapcomponent5)              |  x45 |
| [**Cryo Insulated Foam**](https://gaming.tools/dune-awakening/items/polarcapcomponent4)        |  x70 |`
const expected = [
  ['ChromiumIngot', 270],
  ['Silicone', 340],
  ['PolarCapComponent8', 55],
  ['PolarCapComponent9', 45],
  ['PolarCapComponent6', 100],
  ['PolarCapComponent5', 45],
  ['PolarCapComponent4', 70],
] as const

describe('Item package paste', () => {
  it('keeps the first ingredient above the Markdown divider and resolves all seven local template IDs', () => {
    const { items, warnings } = parseItemPackageText(table, catalog)
    expect(warnings).toEqual([])
    expect(items.map(item => [item.template, item.qty])).toEqual(expected)
    expect(items.every(item => item.quality === 0)).toBe(true)
    expect(items.reduce((sum, item) => sum + item.qty, 0)).toBe(925)
  })

  it.each(['\r\n', '\n\n', '\t', ' ', '\u00a0', ''])('accepts unedited browser text with separator %j', separator => {
    const text = expected.map(([id, qty]) => {
      const name = catalog.find(item => item.template_id === id)!.name
      return name + separator + 'x' + qty
    }).join('\r\n')
    const { items, warnings } = parseItemPackageText(text, catalog)
    expect(warnings).toEqual([])
    expect(items.map(item => [item.template, item.qty])).toEqual(expected)
  })

  it('handles a real header, thousands separators and multiplication signs', () => {
    const text = '| Item | Quantity |\n| --- | ---: |\n| **Silicone Block** | × 1,234 |'
    expect(parseItemPackageText(text, catalog).items).toEqual([
      { name: 'Silicone Block', template: 'Silicone', qty: 1234, quality: 0 },
    ])
  })

  it('uses a linked template to distinguish duplicate names and refuses to guess from a plain name', () => {
    const sameName = [
      { template_id: 'First', name: 'Ore', category: 'Resources' },
      { template_id: 'Second', name: 'Ore', category: 'Resources' },
    ]
    const linked = '| [**Ore**](https://gaming.tools/dune-awakening/items/second) | x5 |'
    expect(parseItemPackageText(linked, sameName).items[0].template).toBe('Second')
    expect(parseItemPackageText('Ore x5', sameName).warnings[0]).toMatch(/multiple items/i)
  })

  it.each(['x0', 'x-2', 'x2.5', 'x3abc', 'x100001', 'x1,00', 'x'])('rejects invalid quantities like %s without a partial package', qty => {
    const result = parseItemPackageText('Chromium Ingot x2\n| Silicone Block | ' + qty + ' |', catalog)
    expect(result.items).toEqual([])
    expect(result.warnings[0]).toMatch(/Line 2/)
  })

  it('flags mismatched links, unknown items and missing quantities', () => {
    for (const row of [table.replace('/chromiumingot)', '/silicone)'), 'Unknown Metal x7', 'Heating Coil']) {
      const result = parseItemPackageText(row, catalog)
      expect(result.items).toEqual([])
      expect(result.warnings.length).toBeGreaterThan(0)
    }
  })
})
