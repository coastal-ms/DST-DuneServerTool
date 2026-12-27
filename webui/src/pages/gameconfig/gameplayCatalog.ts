import type { GameConfigField } from '../../api/types'
import type { GameplayEditor } from '../GameConfig'
import { RETAIL_SETTING_GUIDANCE, type CustomEditor } from './OfficialRetailServerSettingsCard'
import type { MapEditor } from './PerMapSettings'

export type Control = {
  key: string
  label: string
  category: string
  help: string
  value: string
  globalValue?: string
  inheriting?: boolean
  saved: string
  base: string
  type: string
  min?: number
  max?: number
  inverted?: boolean
  options?: (string | { value: string; label?: string })[]
  file: string
  field?: GameConfigField
  experimental?: boolean
  dirty: boolean
  disabled: boolean
  source: string
  change: (value: string) => void
}

const subjects: [RegExp, string][] = [
  [/sandworm|wormthreat/i, 'Sandworms'],
  [/sandstorm|coriolis/i, 'Storms'],
  [/^PVPMode|^PVPDamage|ForceEnablePvp|DisablePvp|FriendlyPvP/i, 'PvP & Security'],
  [/^GatheringAmount|MiningOutput|ResourceRespawn|PvpResourceMultiplier/i, 'Harvesting'],
  [/^BaseBackup|^dw\..*BaseBackup/i, 'Base backups'],
  [/^bBuilding|^Building|Fiefdom|BuildingDamage|BuildingRestriction|FiefLimit/i, 'Building'],
  [/^crafting/i, 'Crafting'],
  [/^Inventory|ItemDurability|MaxDurability/i, 'Inventory'],
  [/^WaterExtraction|Thirst|WaterConsumption|StartingWater/i, 'Hydration'],
  [/^ColdBuildup|^HeatBuildup|ColdSurvival|PlayerStamina/i, 'Survival'],
  [/^LootRespawn|DeathLoot|DropEquipment/i, 'Loot & Death'],
  [/^(Combat|Global|Mission|Gathering)Xp|IntelPoints/i, 'Experience'],
  [/Landsraad/i, 'Landsraad'],
  [/^NPCRespawn/i, 'Encounters'],
  [/^(PlayerDamage|NPCDamage|NPCHealth|PlayerShield|NPCShield)/i, 'Combat & Shields'],
  [/^FuelBurn/i, 'Fuel & Power'],
]
function category(key: string, original: string) {
  return subjects.find(([pattern]) => pattern.test(key))?.[1]
    ?? ({ Sandworm: 'Sandworms', BaseBackUp: 'Base backups', 'Storm Cycle': 'Storms',
      'World and economy': 'World rules', 'Base Building & Backups': 'Building',
      'NPCs & Encounters': 'Encounters', 'Loot & Inventory': 'Inventory' } as Record<string,string>)[original] ?? original
}

export function buildControls(custom: CustomEditor, game: GameplayEditor, map?: MapEditor) {
  const rows: Control[] = []
  for (const item of map?.fields ?? custom.fields) {
    if (!item.editable && !RETAIL_SETTING_GUIDANCE[item.key]) continue
    const guide = RETAIL_SETTING_GUIDANCE[item.key]
    const value = (map ?? custom).values[item.key] ?? item.value
    const dirty = map ? value !== item.value : custom.dirty.includes(item.key)
    // An empty map edit removes the assignment. Preview the parent from the
    // same revision without ever writing its value into the local draft.
    const globalValue = map ? ('globalValue' in item ? item.globalValue : undefined)
      ?? custom.fields.find(f => f.key === item.key)?.value : undefined
    const inheriting = !!map && dirty && value === ''
    rows.push({
      key: item.key, label: item.label, category: category(item.key, item.group),
      type: item.type, inverted: item.inverted, options: item.options,
      min: item.key === 'm_LandsraadCycleDurationInHoursDedicatedServer' ? 0 : 'min' in item ? item.min : undefined, max: 'max' in item ? item.max : undefined,
      value: inheriting ? globalValue ?? '' : value, globalValue, inheriting, saved: item.value, dirty, base: guide?.defaultValue ?? '', help: guide?.effect ?? '',
      file: 'UserServerCustomSettings.ini', disabled: (map ?? custom).busy || !item.editable,
      source: !map ? 'Global rule' : (dirty ? !!value : 'mapOverride' in item && item.mapOverride) ? 'Map override' : 'From Global',
      change: next => (map ?? custom).change(item.key, next),
    })
  }
  for (const group of game.schema) for (const field of group.fields) {
    if (field.key === 'm_bTimeOfDayEnabled' || ['Network','Server Identity'].includes(group.category) || field.group === 'Server & Session'
      || /password|token|secret|^Bgd\.|^Vehicle\.(VehicleDamageSmoke|VehicleSmokeTrail|SeatChangeHotkeys)/i.test(field.key)) continue
    rows.push({
      ...field, field, saved: game.originals[field.key] ?? '', value: game.values[field.key] ?? '', dirty: game.dirty.includes(field.key),
      file: field.file === 'engine' ? 'UserEngine.ini' : 'UserGame.ini',
      help: field.key === 'Hydration.SunExposureEnabled' ? 'Sun exposure drains water while this is on.'
        : field.key === 'Vehicle.MaxVehiclesPerPlayer' ? 'Limits vehicles per player. Zero removes the limit. Players need the matching client setting.'
        : (field.help ?? '').replace(' Also needs client-side apply.', ''), base: field.default ?? '',
      experimental: group.category.startsWith('Experimental') || ['bPvPEnabled', 'bServerPVE'].includes(field.key),
      category: category(field.key, field.group ?? group.category), disabled: !!map || !game.ready,
      source: field.file === 'engine' ? 'Global engine' : 'Global game',
      change: next => game.change(field.key, next, next === ''),
    })
  }
  return rows.sort((a,b) => a.category.localeCompare(b.category) || Number(!!a.experimental) - Number(!!b.experimental)
    || Number(!!a.field) - Number(!!b.field) || a.label.localeCompare(b.label))
}

export function sliderBounds(row: Pick<Control, 'base' | 'min' | 'max' | 'type'>) {
  const d = Number(row.base) || 0
  const min = row.min ?? Math.min(0, d)
  const ceiling = Math.max(min + 1, d <= 1 ? 10 : d <= 10 ? d + 10 : d * 2)
  const max = Math.min(row.max ?? Infinity, ceiling)
  const step = row.type === 'int' ? 1 : Math.min(0.1, (max - min) / 100, d > 0 ? d / 10 : 0.1)
  return { min, max, step: Number(step.toPrecision(5)) }
}

export const related = [
  { keys: ['bAllowSandworms', 'sandworm.dune.Enabled'], title: 'Sandworms', hint: 'Use the custom rule for normal play. The engine switch is a separate global override.', equivalent: true },
  { keys: ['GatheringAmount', 'Dune.GlobalMiningOutputMultiplier', 'Dune.GlobalVehicleMiningOutputMultiplier'], title: 'Harvest yield', hint: 'Gathering affects harvests broadly. Hand and vehicle mining have separate scales. Change one at a time.' },
  { keys: ['bAllowSandstorms', 'Sandstorm.Enabled', 'm_bCoriolisAutoSpawnEnabled'], title: 'Storms', hint: 'Storm permission, the engine switch and the automatic Coriolis cycle cover different parts of weather.' },
  { keys: ['PVPMode', 'm_bShouldForceEnablePvpOnAllPartitions','m_bAreSecurityZonesEnabled'], title: 'Combat rules', hint: 'Force PvP affects every partition. Choosing Deep Desert partitions in Specialized controls turns that override off.' },
  { keys: ['bOverrideFiefdomMapLimits','FiefdomLimit','m_MaxNumLandclaimSegments'], title: 'Base limits', hint: 'Turn on the override to change how many consoles a player can own. Extensions control the size of each claim.' },
  { keys: ['BaseBackupToolTimeRestriction','m_BaseBackupToolTimeRestrictionInSeconds','dw.OverrideBaseBackupToolTimeRestrictionInSeconds'], title: 'Backup window', hint: 'The custom rule uses hours. The game and engine controls use seconds.' },
  { keys: ['DST.PolarSink.ColdSurvivalEnabled','ColdBuildupRate'], title: 'Cold exposure', hint: 'Cold survival enables the mechanic. Buildup controls how quickly players get cold.' },
  { keys: ['bBuildingInfiniteStability','bEnableBuildingStability'], title: 'Building stability', hint: 'The custom key uses reversed logic. Both controls show whether stability checks are enabled.' },
  { keys: ['GlobalXpMultiplier','GatheringXp','CombatXp','MissionXp'], title: 'Experience', hint: 'Start with global XP for all activities. Use the individual controls to target a single activity.' },
  { keys: ['Sandworm.SandwormDangerZonesEnabled','m_bEnableDangerZones'], title: 'Danger zones', hint: 'The engine checks attack zones. The game setting controls zone generation. Neither switch controls equipment loss.' },
  { keys: ['InventoryVolumeMultiplier','PlayerInventoryStartingVolumeCapacity','m_InventoryWeightMultiplier'], title: 'Carrying capacity', hint: 'Capacity changes how much fits. Weight changes the load from the items you carry.' },
  { keys: ['ThirstMultiplier','m_bHydrationEnabled','m_WaterConsumptionRate'], title: 'Thirst', hint: 'Hydration enables the system. Thirst and water consumption tune the rate.' },
  { keys: ['ItemDurabilityDrainMultiplier','m_ItemDurabilityLossMultiplier'], title: 'Equipment wear', hint: 'These settings both affect wear. Test a single change before adjusting the other.' },
]
