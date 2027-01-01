// Friendly display names for the technical map/section identifiers reported by
// the battlegroup (e.g. "SH_Arrakeen" -> "Arrakeen"). Mirrors the backend
// _Get-DuneSpinUpLabel in app/server/lib/MapSpinUp.ps1 so the Dashboard "Game
// Servers" table reads the same way as the Map Spin-Up page. Anything not in
// the table falls back to a generic prettifier (strip known prefixes,
// underscores -> spaces).

const MAP_LABELS: Record<string, string> = {
  // Always-on maps that never appear in director.ini but do show up in the
  // battlegroup status game-servers table.
  Survival_1: 'Hagga Basin',
  HaggaBasin: 'Hagga Basin',
  Overmap: 'Overmap',
  // On-demand / instanced maps (kept in sync with the backend label table).
  SH_Arrakeen: 'Arrakeen',
  SH_HarkoVillage: 'Harko Village',
  DeepDesert_1: 'Deep Desert',
  DeepDesert: 'Deep Desert',
  PolarCap_1: 'Polar Sink',
  CB_Dungeon_TheFacility: 'The Facility',
  CB_Ecolab_Bronze_Green_024: 'Testing Station 24',
  CB_Ecolab_Bronze_Green_089: 'Testing Station 89',
  CB_Ecolab_Bronze_Green_136: 'Testing Station 136',
  CB_Ecolab_Bronze_Green_152: 'Testing Station 152',
  CB_Ecolab_Bronze_Green_195: 'Testing Station 195',
  DLC_Story_LostHarvest_EcolabA: 'Lost Harvest: Ecolab A',
  DLC_Story_LostHarvest_EcolabB: 'Lost Harvest: Ecolab B',
  DLC_Story_LostHarvest_ForgottenLab: 'Lost Harvest: Forgotten Lab',
  CB_Dungeon_Hephaestus: 'Dungeon: Hephaestus',
  CB_Dungeon_OldCarthag: 'Dungeon: Old Carthag',
  CB_Dungeon_ThePit: 'Dungeon: The Pit',
  CB_Story_BanditFortress01: 'Bandit Fortress',
  CB_Story_DestroyedZanovar: 'Zanovar',
  CB_Story_OrbitalMonitor: 'Arrakeen Spaceport',
  CB_Arrakis_Story_Paranoid_PrayerRoom: 'Place of Contemplation',
  CB_Arrakis_Story_Glutton_DiningRoom: "The Glutton's Dining Room",
  CB_Arrakis_Generic_Sietch_Room: 'Sietch Talab',
  Story_ArtOfKanly: 'The Art of Kanly',
  Story_ProcesVerbal: 'Procès-Verbal',
  Story_Faction_Outpost_Atre: 'Faction Outpost: Atreides',
  Story_Faction_Outpost_Hark: 'Faction Outpost: Harkonnen',
  Story_HeighlinerDungeon: 'Heighliner Dungeon',
}

const PREFIXES = [
  'CB_Ecolab_',
  'CB_Overland_',
  'CB_Story_',
  'CB_Dungeon_',
  'DLC_Story_',
  'Story_',
  'CB_',
  'SH_',
]

export function mapLabel(map: string | null | undefined): string {
  const raw = (map ?? '').trim()
  if (!raw) return '—'
  if (MAP_LABELS[raw]) return MAP_LABELS[raw]
  let s = raw
  for (const p of PREFIXES) {
    if (s.startsWith(p)) {
      s = s.slice(p.length)
      break
    }
  }
  return s.replace(/_/g, ' ').trim() || raw
}

export interface MapInstanceName {
  map: string
  sietchName?: string | null
  partitionId?: number
}

export function mapInstanceLabel(instance: MapInstanceName, showPartition = false): string {
  const name = instance.sietchName?.trim() || mapLabel(instance.map)
  return showPartition && instance.partitionId && instance.partitionId > 0
    ? `${name} (partition ${instance.partitionId})`
    : name
}

export function playerMapLabel(
  player: { map: string; partition_id?: number; map_display_name?: string },
  instances: MapInstanceName[] = [],
): string {
  const partitionId = player.partition_id
  const instance = partitionId && partitionId > 0
    ? instances.find(row => row.partitionId === partitionId && mapLabel(row.map) === mapLabel(player.map))
    : undefined
  return mapInstanceLabel({
    map: player.map,
    sietchName: instance?.sietchName || player.map_display_name,
    partitionId,
  }, Boolean(player.map))
}

/** Resolve only known map IDs from Funcom's lower-case Kubernetes slug. */
export function mapLabelFromPodSlug(slug: string): string | null {
  const key = Object.keys(MAP_LABELS).find(k => k.toLowerCase().replace(/_/g, '-') === slug)
  return key ? MAP_LABELS[key]! : null
}

const OVERVIEW_MAP_ORDER = new Map([
  ['overmap', 0],
  ['survival_1', 1],
  ['deepdesert_1', 2],
  ['polarcap_1', 3],
])

const rank = (map: string) => OVERVIEW_MAP_ORDER.get(map.trim().toLowerCase()) ?? OVERVIEW_MAP_ORDER.size

export function compareGameServers(a: { map: string }, b: { map: string }) {
  return rank(a.map) - rank(b.map) || mapLabel(a.map).localeCompare(mapLabel(b.map), undefined, { numeric: true })
}
