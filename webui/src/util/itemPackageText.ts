import type { CatalogItem, PackageImportResult } from '../api/gameplay'

const itemKey = (value: string) => value.trim().replace(/\s+/g, ' ').toLowerCase()
const unbold = (value: string) => value.trim().replace(/^(\*\*|__)(.+)\1$/, '$2').trim()
const itemLink = /^\[([^\]]+)\]\(https:\/\/(?:gaming\.tools\/dune-awakening|dune\.gaming\.tools)\/items\/([a-z0-9_-]+)\/?(?:[?#][^)\s]*)?\)$/i
const quantity = /^(?:[x×]\s*)?(\d+|\d{1,3}(?:,\d{3})+)$/i

function tableCells(line: string): string[] {
  if (line.includes('|')) return line.replace(/^\||\|$/g, '').split('|').map(unbold)
  if (line.includes('\t')) return line.split(/\t+/).map(unbold)
  // A rendered HTML table may copy as plain text without tabs.
  const row = /^(.*\S)\s*([x×]\s*[\d,]+)$/i.exec(line)
  return row ? [unbold(row[1]), row[2]] : []
}

export function parseItemPackageText(raw: string, catalog: CatalogItem[]): PackageImportResult {
  const items: PackageImportResult['items'] = []
  const warnings: string[] = []
  const byName = new Map<string, CatalogItem | null>()
  const byTemplate = new Map<string, CatalogItem>()
  for (const item of catalog) {
    const key = itemKey(item.name)
    if (key) {
      if (!byName.has(key)) byName.set(key, item)
      else if (byName.get(key)?.template_id !== item.template_id) byName.set(key, null)
    }
    byTemplate.set(itemKey(item.template_id), item)
  }

  const lines = raw.split(/\r\n?|\n/).map((text, i) => ({ text: text.trim(), number: i + 1 })).filter(row => row.text)
  for (let i = 0; i < lines.length; i++) {
    const { text, number } = lines[i]
    // The website can put the quantity on its own line. tcno.co adds a colon to the name.
    const next = lines[i + 1]?.text
    let cells = tableCells(text)
    if (!cells.length && next && (text.endsWith(':') || quantity.test(unbold(next)))) {
      cells = [unbold(text.replace(/:$/, '')), unbold(next)]
      i++
    }
    if (cells.length !== 2 || !cells[0]) {
      warnings.push(`Line ${number}: expected an item and quantity.`)
      continue
    }
    const [label, amount] = cells
    if (cells.every(cell => /^:?-+:?$/.test(cell))) continue
    if (number === lines[0].number && /^(item( name)?|material|resource|name)$/i.test(label) && /^(qty|quantity|amount|count)$/i.test(amount)) continue

    // Resolve the database slug locally. Never request the pasted URL.
    const link = itemLink.exec(label)
    const name = link ? unbold(link[1]) : label.replace(/:$/, '').trim()
    const key = itemKey(name)
    const named = byName.has(key) ? byName.get(key) : byTemplate.get(key)
    const match = link ? byTemplate.get(itemKey(link[2])) : named
    if (match === null) {
      warnings.push(`Line ${number}: multiple items named "${name}". Use the item link or template ID.`)
      continue
    }
    if (!match) {
      warnings.push(`Unknown item "${name}"`)
      continue
    }
    if (link && named !== undefined && itemKey(match.name) !== key && itemKey(match.template_id) !== key) {
      warnings.push(`Line ${number}: the link for "${name}" points to "${match.name}".`)
      continue
    }
    const digits = quantity.exec(amount)?.[1]
    const qty = Number(digits?.replaceAll(',', ''))
    if (!Number.isSafeInteger(qty) || qty < 1 || qty > 100_000) {
      warnings.push(`Line ${number}: enter a whole quantity from 1 to 100,000 for "${name}".`)
      continue
    }
    items.push({ template: match.template_id, name: match.name, qty, quality: 0 })
  }
  if (items.length > 100) warnings.push('A package can contain at most 100 items.')
  return { items: warnings.length ? [] : items, warnings }
}
