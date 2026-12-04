export const LANDCLAIM_GLOBAL_KEY = 'm_MaxNumLandclaimSegments'
export const LANDCLAIM_MAP_KEY = 'm_MaxLandclaimSegmentsPerMap'
export const LANDCLAIM_METADATA_SECTION = 'DST.LandclaimSegments'
export const LANDCLAIM_METADATA_KEY = 'InheritedLandclaimSegments'

export const LANDCLAIM_MAPS = [
  { id: 'HaggaBasin', label: 'Hagga Basin' },
  { id: 'PolarCap_1', label: 'Polar Sink' },
  { id: 'DeepDesert', label: 'Deep Desert' },
]

const MAP_ENTRY = String.raw`\(\s*\(\s*Name\s*=\s*"([^"]+)"\s*\)\s*,\s*(\d+)\s*\)`
const MAP_LIST = new RegExp(String.raw`^\s*\(\s*${MAP_ENTRY}(?:\s*,\s*${MAP_ENTRY})*\s*\)\s*$`, 'i')

export function readLandclaimEntries(raw: string): { id: string; limit: string; raw: string }[] | undefined {
  if (!raw.trim() || /^\(\s*\)$/.test(raw.trim())) return []
  if (!MAP_LIST.test(raw)) return undefined
  const entries = Array.from(raw.matchAll(new RegExp(MAP_ENTRY, 'gi')), ([text, id, limit]) => ({ id, limit, raw: text }))
  if (new Set(entries.map(entry => entry.id.toLowerCase())).size !== entries.length) return undefined
  return entries
}

export function explicitLandclaimSegments(value: string, metadata: string): string {
  const entries = readLandclaimEntries(value)
  if (!metadata || !entries) return value
  // A map whose number changed outside DST becomes an explicit override.
  const generated = new Set(metadata.toLowerCase().split(','))
  return '(' + entries.filter(entry => !generated.has(entry.id.toLowerCase() + ':' + entry.limit))
    .map(entry => entry.raw).join(', ') + ')'
}

export function resolveLandclaimSegments(explicit: string, defaults: string, global: string) {
  if (!/^[1-9]\d*$/.test(global) || Number(global) > 2147483647) return undefined
  const mapIds = new Set(LANDCLAIM_MAPS.map(map => map.id.toLowerCase()))
  const entries = explicit.trim()
    ? readLandclaimEntries(explicit)
    : readLandclaimEntries(defaults)?.filter(entry => !mapIds.has(entry.id.toLowerCase()))
  if (!entries) return undefined

  const existing = new Set(entries.map(entry => entry.id.toLowerCase()))
  const inherited = LANDCLAIM_MAPS.filter(map => !existing.has(map.id.toLowerCase()))
  const effective = [...entries.map(entry => entry.raw), ...inherited.map(map => '((Name="' + map.id + '"), ' + global + ')')]
  return {
    value: '(' + effective.join(', ') + ')',
    metadata: inherited.map(map => map.id + ':' + global).join(','),
  }
}
