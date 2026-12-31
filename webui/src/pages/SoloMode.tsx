import { TrainerUnlockList } from '../components/TrainerUnlockList'
import { JourneyNodesBrowser } from '../components/JourneyNodesBrowser'
import type { JourneyNode } from '../api/gameplay'
import { CharacterActionRow } from '../components/CharacterActionRow'
import { authenticatedApiNavigation } from '../api/client'
import { BackupDateCell, BackupTable } from '../components/BackupTable'
import { DuneBaseBuilderCard } from '../components/DuneBaseBuilderCard'
import { GameplaySettings } from './gameconfig/GameplaySettings'
import { BACKUP_MAPS_KEY, parseBackupMapList } from './gameconfig/BackupMaps'
import { menu as worldMenu } from './gameconfig/inGameRules'
import type { GameConfigField, RetailServerSetting } from '../api/types'
import { SettingsSections, type SettingsSection } from './gameconfig/SettingsSections'
import { CrossMapRestorePanel } from './gameconfig/CrossMapRestorePanel'
import { SettingsTools } from './gameconfig/SettingsTools'
import { ConfirmationModal } from '../components/ConfirmationModal'
import { SpecializationLevelRow } from '../components/SpecializationLevelRow'
import { CosmeticMultiSelect, type CosmeticGrantSummary } from '../components/CosmeticMultiSelect'
import './gameplay/players/playerManagement.css'
import './gameplay/players/playersDesk.css'
import { useEffect, useMemo, useRef, useState } from 'react'
import { Icon } from '../components/Icon'
import { BlueprintFileInput } from '../components/BlueprintFileInput'
import { parseBlueprintFile } from '../util/blueprintFile'
import { PageHeader } from '../components/PageHeader'
import { CollapsibleCard } from '../components/CollapsibleCard'
import { GiveItemForm } from '../components/GiveItemForm'
import { SoloMods } from '../components/solo/SoloMods'
import { SoloLiveMap } from '../components/solo/SoloLiveMap'
import { SoloRegisTanks } from '../components/solo/SoloRegisTanks'
import { SoloFactionProgression } from '../components/solo/SoloFactionProgression'
import { SoloCharacterXp } from '../components/solo/SoloCharacterXp'
import { CodexOwnership } from '../components/CodexOwnership'
import { SoloJourneyCompletion } from '../components/solo/SoloJourneyCompletion'
import { CHARACTER_HOMES, CHARACTER_ITEM_VIEWS, CHARACTER_PROGRESSION_VIEWS, CharacterHomeNavigation, CharacterViewNavigation, type CharacterItemView, type CharacterProgressionView, type CharacterHome } from '../components/CharacterHomeNavigation'
import { CharacterToolSearch } from '../components/CharacterToolSearch'
import { SoloBackupSettings } from '../components/solo/SoloBackupSettings'
import { SoloRecoveryActivity } from '../components/solo/SoloRecoveryActivity'
import { SoloGameActivity } from '../components/solo/SoloGameActivity'
import { WickMaps } from './WickMaps'
import {
  SoloInventoryExplorer,
  SoloWeaponAmmoEditor,
} from '../components/solo/SoloInventoryExplorer'
import { ViewportNotice } from '../components/ViewportNotice'
import { GivePackageForm } from './gameplay/players/sections'
import { useApi } from '../hooks/useApi'
import {
  connectSolo,
  createSoloBackup,
  deleteSoloBackup,
  deleteSoloBackups,
  deleteSoloInventoryItem,
  editSoloInventoryItem,
  discoverSolo,
  fillSoloWaterContainer,
  completeSoloFindTheFremen,
  completeSoloNpe,
  resetSoloPostNpe,
  enableSoloAllSkills,
  unlockSoloTrainer,
  unlockSoloTestingStations,
  exportSoloBlueprint,
  exportSoloDiagnostics,
  setSoloSpecialization,
  resetSoloSpecializationRewards,
  grantSoloItems,
  grantSoloUnlocks,
  grantSoloReviewedCustomization,
  type SoloUnlockKind,
  type SoloCosmeticOwnership,
  importSoloBlueprint,
  maxSoloAugmentAttributes,
  restoreSoloBackup,
  restoreSoloBackupFile,
  saveSoloConsoleSettings,
  saveSoloBlueprintSettings,
  type SoloBlueprintSettings,
  saveSoloSettings,
  setSoloWeaponAmmo,
  repairSoloEquipment,
  renameSoloCharacter,
  setSoloCurrencies,
  setSoloProgressionPoints,
  setSoloFactionProgression,
  setSoloCharacterXp,
  maxSoloSpecializations,
  unlockSoloMainQuest,
  type SoloBackup,
  type SoloBackupsResponse,
  type SoloConsoleSettingsResponse,
  type SoloGiveItem,
  type SoloInventoryDestination,
  type SoloInventoryItemGroup,
  type SoloInventoryItemOccurrence,
  type SoloProfile,
  type SoloRuntime,
  type SoloSavedBlueprint,
  type SoloSetting,
  type SoloSettingsResponse,
  type SoloStatus,
} from '../api/solo'
import {
  downloadBlueprintFile,
  filterCosmeticsCatalog,
  getCosmeticsCatalog,
  getBuildingSetCosmetics,
  getSkinCosmetics,
  getHouseSwatchCosmetics,
  getVehicleKitCatalog,
  type BlueprintFile,
  type CosmeticEntry,
  type GiveItemEntry,
  type VehicleKitCatalog,
} from '../api/gameplay'
import { pickLocalFolder, pickLocalFile } from '../util/pathPicker'
import { soloSaveFolder } from '../util/soloSaveFolder'
import { COSMETIC_LICENSE_NOTICE } from '../util/cosmeticEntitlements'

const SOLO_ITEM_TOOLS = [
  { id: 'give-item', label: 'Give Item', icon: 'PackagePlus' },
  { id: 'give-package', label: 'Give Package', icon: 'Package' },
  { id: 'repair', label: 'Repair equipment', icon: 'Wrench' },
  { id: 'water', label: 'Character fillables', icon: 'Droplets' },
  { id: 'augments', label: 'Max Augment Attributes', icon: 'Sparkles' },
] as const

const SOLO_UNLOCK_TOOLS = [
  { id: 'story', label: 'Complete Story', icon: 'Zap' },
  { id: 'trainers', label: 'Trainers and Skills', icon: 'GraduationCap' },
  { id: 'codex', label: 'Complete Codex', icon: 'BookOpen' },
  { id: 'tutorials', label: 'Complete Tutorials', icon: 'BookOpen' },
  { id: 'faction', label: 'Faction Progression Unlocks', icon: 'Flag' },
  { id: 'stations', label: 'Testing Stations', icon: 'FlaskConical' },
  { id: 'points', label: 'Progression points', icon: 'Gauge' },
] as const

const SOLO_TRAINERS = [
  { job: 'Swordmaster', name: 'Swordmaster' },
  { job: 'Trooper', name: 'Trooper' },
  { job: 'Mentat', name: 'Mentat' },
  { job: 'BeneGesserit', name: 'Bene Gesserit' },
  { job: 'Planetologist', name: 'Planetologist' },
] as const

const SOLO_OVERVIEW_VIEWS = ['Snapshot', 'Currency & identity'] as const
const SOLO_ADVANCED_VIEWS = ['Diagnostics'] as const

type Tab = 'overview' | 'settings' | 'mods' | 'backups' | 'character' | 'dd-map'
const SOLO_PROGRESSION_VIEWS: readonly (CharacterProgressionView | 'Codex')[] = CHARACTER_PROGRESSION_VIEWS
const TABS: Array<{ id: Tab; label: string; icon: string }> = [
  { id: 'overview', label: 'Solo overview', icon: 'LayoutGrid' },
  { id: 'settings', label: 'Settings', icon: 'SlidersHorizontal' },
  { id: 'mods', label: 'Solo mods', icon: 'Package' },
  { id: 'backups', label: 'Backups', icon: 'ArchiveRestore' },
  { id: 'character', label: 'Character tools', icon: 'UserRound' },
  { id: 'dd-map', label: 'DD Map', icon: 'Map' },
]

export const SOLO_FIRST_USE_STEPS = [
  'Launch Dune: Awakening at least once.',
  'Start or load Solo Mode, enter the world, and wait until the character finishes loading so the game creates and saves game.db.',
  'Quit all the way to the desktop. Do not leave the game, launcher handoff, or anti-cheat process running.',
  'Open DST Solo Mode, select the DuneSandbox Saved folder or exact profile folder, then choose Connect and validate.',
] as const

export const SOLO_ACTION_RULES = [
  {
    title: 'Connect and inspect',
    state: 'Game may be open',
    detail: 'DST reads a shared snapshot and never edits the live save.',
  },
  {
    title: 'Create save backup',
    state: 'Game may be open',
    detail: 'DST takes a stable shared copy and validates it. For a clean milestone backup, exiting the game first is still preferred.',
  },
  {
    title: 'Apply Solo settings',
    state: 'Game must be closed',
    detail: 'DST checks Dune processes, retains the prior INI, writes atomically, and verifies only changed settings.',
  },
  {
    title: 'Items, currencies, and fillables',
    state: 'Game must be closed',
    detail: 'DST retains game.db, performs one verified transaction, and rolls back automatically if replacement verification fails.',
  },
  {
    title: 'Progression actions',
    state: 'Game must be closed',
    detail: 'Each progression action runs as one transaction with its own retained pre-progression backup.',
  },
  {
    title: 'Restore save',
    state: 'Game must be closed',
    detail: 'DST validates the selected backup and retains the current game.db as a separate pre-restore backup.',
  },
] as const

const SOLO_INPUT_CLASS = 'w-full px-3 py-2 rounded-lg bg-surface-2 border border-border text-text text-sm focus:outline-none focus:ring-2 focus:ring-ibad focus:border-ibad/50 disabled:opacity-50 disabled:cursor-not-allowed'
const SOLO_DISABLED_PRIMARY_CLASS = 'disabled:bg-surface-2 disabled:text-text-dim disabled:border disabled:border-border disabled:opacity-100'
export const SOLO_READ_ONLY_SETTINGS = new Set(['DifficultyLevel'])
export const SOLO_HIDDEN_SETTINGS = new Set([
  'PVPMode',
  'PlayerDamageToPlayer',
  'PlayerDamageToVehicle',
  'PVPDamageStructures',
])

export function isSoloSettingVisible(key: string): boolean {
  return !SOLO_HIDDEN_SETTINGS.has(key)
}

type SoloSettingOption = { value: string; label: string }
export type SoloSettingControl =
  | { type: 'boolean' }
  | { type: 'number'; step: 'any' | 1 }
  | { type: 'select'; options: SoloSettingOption[] }
  | { type: 'text' }

const SOLO_BOOLEAN_SETTINGS = new Set([
  'm_bAreSecurityZonesEnabled',
  'bEnableItemMaxDurabilityLoss',
  'bAllowDynamicBuildingDamage',
  'bAllowSandstorms',
  'bAllowSandworms',
  'bIsBuildingRestrictionsEnabled',
  'bBuildingInfiniteStability',
  'bLandsraadDisableDecreeRerollLimit',
])

const SOLO_BACKUP_MAPS_DEFAULT = '((Name="HaggaBasin"), (Name="Editor_Default"), (Name="IGW_Test_Small"), (Name="PolarCap_1"))'

const SOLO_INTEGER_SETTINGS = new Set([
  'FiefdomLimit',
  'MaxLandclaimSegments',
  'PlayerInventoryStartingSize',
])

const SOLO_SELECT_SETTINGS: Record<string, SoloSettingOption[]> = {
  DropEquipmentOnDeath: [
    { value: 'Default', label: 'Default' },
    { value: 'None', label: 'None' },
    { value: 'Backpack', label: 'Backpack only' },
    { value: 'All', label: 'All equipment' },
  ],
  SandwormConsequences: [
    { value: 'Default', label: 'Default' },
    { value: 'None', label: 'None' },
    { value: 'Backpack', label: 'Backpack only' },
    { value: 'All', label: 'All equipment' },
  ],
  PlayerDeathLootRule: [
    { value: 'DependsOnSecurityZone', label: 'Depends on security zone' },
    { value: 'NeverAllowOtherPlayers', label: 'Never allow other players' },
    { value: 'AlwaysAllowOtherPlayers', label: 'Always allow other players' },
  ],
}

export function getPendingSoloSettingChanges(entries: SoloSetting[], draft: Record<string, string>): Record<string, string> {
  const changed: Record<string, string> = {}
  for (const entry of entries) {
    if (SOLO_READ_ONLY_SETTINGS.has(entry.key) || SOLO_HIDDEN_SETTINGS.has(entry.key)) continue
    const next = draft[entry.key] ?? ''
    if (next !== entry.value || (entry.needsApply && next !== '') || (entry.key === 'm_DayLengthMinutes' && entry.present && next === '')) changed[entry.key] = next
  }
  return changed
}

export function getSoloSettingControl(key: string): SoloSettingControl {
  if (SOLO_BOOLEAN_SETTINGS.has(key)) return { type: 'boolean' }
  const options = SOLO_SELECT_SETTINGS[key]
  if (options) return { type: 'select', options }
  if (SOLO_READ_ONLY_SETTINGS.has(key) || SOLO_HIDDEN_SETTINGS.has(key)) return { type: 'text' }
  return { type: 'number', step: SOLO_INTEGER_SETTINGS.has(key) ? 1 : 'any' }
}

export function validateSoloSettingChanges(settings: Record<string, string>): string | null {
  for (const [key, rawValue] of Object.entries(settings)) {
    const value = rawValue.trim()
    if (key === BACKUP_MAPS_KEY) {
      if (!parseBackupMapList(value)) return 'Choose a valid list of maps for the Solo Base Backup Tool.'
      continue
    }
    if (key === 'm_DayLengthMinutes' && value === '') continue
    const control = getSoloSettingControl(key)
    if (control.type === 'boolean' && value !== 'True' && value !== 'False') {
      return `${key} must be enabled or disabled.`
    }
    if (control.type === 'select' && !control.options.some(option => option.value === value)) {
      return `${key} has an unsupported option.`
    }
    if (control.type === 'number') {
      const valid = control.step === 1
        ? /^-?\d+$/.test(value)
        : /^-?(?:\d+(?:\.\d*)?|\.\d+)$/.test(value)
      if (key === 'm_DayLengthMinutes' && (!Number.isFinite(Number(value)) || Number(value) <= 0)) return 'Day length must be a finite number greater than zero.'
      if (key === 'm_NodeValueToSpiceResourceRatio' && (!Number.isFinite(Number(value)) || Number(value) <= 0)) return 'Spice harvest ratio must be greater than zero.'
      if (!valid) return `${key} must be ${control.step === 1 ? 'a whole number' : 'a number'}.`
    }
  }
  return null
}

const SOLO_GAME_FIELDS: Record<string, Omit<GameConfigField, 'key' | 'file'> & { category: string }> = {
  [BACKUP_MAPS_KEY]: {
    section: '/Script/DuneSandbox.BuildingSettings', label: 'Allowed Maps', type: 'string',
    category: 'Base backups', default: SOLO_BACKUP_MAPS_DEFAULT,
    help: 'Choose where you can back up and restore bases.',
  },
  m_DayLengthMinutes: {
    section: '/Script/DuneSandbox.TimeOfDaySettings', label: 'Day length (minutes)', type: 'float',
    category: 'Time of Day', min: 0,
    help: 'Default: 30 minutes. Leave blank to remove the override and use the game default.',
  },
  m_NodeValueToSpiceResourceRatio: {
    section: '/Script/DuneSandbox.SpiceHarvestingSystem', label: 'Spice harvest yield', type: 'float',
    category: 'Spice', min: 0, help: 'Lower values give more spice. Higher values give less.',
  },
  m_bAreSecurityZonesEnabled: {
    section: '/Script/DuneSandbox.SecurityZonesSubsystem', label: 'Security zones enabled', type: 'bool',
    category: 'PvP & Security', help: 'Controls the security-zone restrictions in Solo.',
  },
  PlayerInventoryStartingSize: {
    section: '/Script/DuneSandbox.InventorySystemSettings', label: 'Starting inventory size', type: 'int',
    category: 'Inventory', min: 1, max: 2147483647,
  },
}

function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 B'
  const units = ['B', 'KB', 'MB', 'GB']
  let value = bytes
  let unit = 0
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024
    unit += 1
  }
  return `${value.toFixed(unit === 0 ? 0 : 2)} ${units[unit]}`
}

function shortHash(value?: string): string {
  if (!value) return 'Unavailable'
  return `${value.slice(0, 12)}...${value.slice(-8)}`
}

function normalizeWindowsPath(value: string): string {
  return value.replaceAll('/', '\\').replace(/\\+$/, '').toLowerCase()
}

function StatusPill({ ok, children }: { ok: boolean; children: React.ReactNode }) {
  return (
    <span className={`inline-flex items-center gap-1.5 px-2 py-1 rounded border text-xs font-medium ${
      ok
        ? 'bg-success/10 border-success/30 text-success'
        : 'bg-warning/10 border-warning/30 text-warning'
    }`}>
      <span className={`w-1.5 h-1.5 rounded-full ${ok ? 'bg-success' : 'bg-warning'}`} />
      {children}
    </span>
  )
}

export const SOLO_COSMETIC_ENTITLEMENT_WARNING =
  'Grants apply only to this Solo character. They do not create Funcom account ownership.'

export function groupSoloCosmetics(
  catalog: CosmeticEntry[],
  query: string,
): Array<[string, CosmeticEntry[]]> {
  const groups = new Map<string, CosmeticEntry[]>()
  for (const entry of filterCosmeticsCatalog(catalog, query)) {
    const current = groups.get(entry.group)
    if (current) current.push(entry)
    else groups.set(entry.group, [entry])
  }
  return Array.from(groups.entries()).sort(([left], [right]) => left.localeCompare(right))
}

export function getSoloCosmeticBackpackDestination(
  inventories: SoloInventoryDestination[],
): string {
  return inventories.find(inventory => inventory.kind === 'backpack')?.key ?? ''
}

export function getPreferredSoloInventoryDestination(
  inventories: SoloInventoryDestination[],
): string {
  return inventories.find(inventory => inventory.kind === 'backpack')?.key
    ?? inventories[0]?.key
    ?? ''
}

export function buildSoloCosmeticGrant(
  templateId: string,
  inventories: SoloInventoryDestination[],
): {
  destination: string
  items: Array<{ templateId: string; quantity: number; quality: number }>
} {
  return {
    destination: getSoloCosmeticBackpackDestination(inventories),
    items: [{ templateId, quantity: 1, quality: 0 }],
  }
}

export function buildSoloPackageGrant(
  items: GiveItemEntry[],
): Array<{ templateId: string; quantity: number; quality: number }> {
  return items.map(item => ({
    templateId: item.template,
    quantity: item.qty,
    quality: item.quality ?? 0,
  }))
}

export function SoloCosmeticGrantCard({
  busy,
  disabled,
  loadCatalog = getCosmeticsCatalog,
  onGrant,
  onBulkGrant,
  ownership,
  onGrantSummary,
}: {
  busy: boolean
  disabled: boolean
  loadCatalog?: () => Promise<CosmeticEntry[]>
  onGrant: (templateId: string, label: string, entry?: CosmeticEntry) => Promise<boolean | void>
  onBulkGrant?: (kind: SoloUnlockKind, label: string) => Promise<void>
  onGrantSummary?: (summary:CosmeticGrantSummary)=>void
  ownership?: SoloCosmeticOwnership
}) {
  const [catalog, setCatalog] = useState<CosmeticEntry[] | null>(null)
  const [catalogError, setCatalogError] = useState('')

  useEffect(() => {
    let active = true
    loadCatalog()
      .then(entries => {
        if (active) setCatalog(entries)
      })
      .catch(error => {
        if (active) setCatalogError(error instanceof Error ? error.message : String(error))
      })
    return () => { active = false }
  }, [loadCatalog])

  const controlsDisabled = disabled || busy
  const owned = new Set((ownership?.owned ?? []).map(id => id.toLowerCase()))
  const pending = new Set((ownership?.pending ?? []).map(id => id.toLowerCase()))
  const saved = new Set((ownership?.unlocked ?? []).map(id => id.toLowerCase()))
  const bulkGroups: Array<[SoloUnlockKind, string, CosmeticEntry[]]> = [
    ['building-sets', 'All Building Sets', getBuildingSetCosmetics(catalog ?? [])],
    ['armor', 'All Armor Skins', getSkinCosmetics(catalog ?? [], 'armor')],
    ['weapon', 'All Weapon Skins', getSkinCosmetics(catalog ?? [], 'weapon')],
    ['vehicle', 'All Vehicle Skins', getSkinCosmetics(catalog ?? [], 'vehicle')],
    ['dyes', 'All Dyes', getSkinCosmetics(catalog ?? [], 'dyes')],
    ['house', 'House Swatches', getHouseSwatchCosmetics(catalog ?? [])],
    ['placeables', 'Buildable House Swatches', getHouseSwatchCosmetics(catalog ?? [], 'placeables')],
  ]

  return (
    <div className="card p-5 xl:col-span-2">
      <h3 className="font-semibold mb-1">Grant Cosmetic / Building Set</h3>
      <p className="text-xs text-text-muted mb-4">
        Search character appearances and unlock items together. Character appearances are saved directly; unlock items go to the Solo backpack.
      </p>
      <div className="rounded border border-warning/30 bg-warning/5 p-3 mb-4 text-xs text-text-muted">
        <p>{COSMETIC_LICENSE_NOTICE}</p>
        <p className="mt-2">{SOLO_COSMETIC_ENTITLEMENT_WARNING} Saved unlocks do not guarantee in-game usability. Bulk grants skip saved unlocks and held tokens; new tokens are processed on next login.</p>
      </div>
      {catalogError ? (
        <div className="text-xs text-danger">Cosmetics catalog failed to load: {catalogError}</div>
      ) : !catalog ? (
        <div className="text-xs text-text-dim flex items-center gap-2">
          <Icon name="LoaderCircle" size={13} className="animate-spin" /> Loading cosmetics catalog...
        </div>
      ) : (
        <>
          {onBulkGrant && <div className="grid sm:grid-cols-2 gap-2 mb-4">
            {bulkGroups.map(([kind, label, entries]) => {
              const missing = entries.filter(entry => !owned.has(entry.template.toLowerCase())).length
              return <button key={kind} className="btn-secondary" disabled={controlsDisabled || !ownership?.available || missing === 0}
                onClick={() => void onBulkGrant(kind, label)}>{label} ({missing} missing)</button>
            })}
            {!ownership?.available && <p className="text-xs text-warning sm:col-span-2">{ownership?.error || 'Reconnect and validate the save to check unlock ownership.'}</p>}
          </div>}
          <CosmeticMultiSelect onComplete={async summary=>onGrantSummary?.(summary)} catalog={catalog} owned={owned} saved={saved} pending={pending} disabled={controlsDisabled}
            onGrant={entry => entry.grant_method === 'character' ? onGrant(entry.template,entry.name,entry) : onGrant(entry.template,entry.name)} />
        </>
      )}
    </div>
  )
}

export function SoloMode() {
  const [tab, setTab] = useState<Tab>('overview')
  const [itemTool, setItemTool] = useState<string | null>(null)
  const [characterHome, setCharacterHome] = useState<CharacterHome>('Overview')
  const [overviewView, setOverviewView] = useState<typeof SOLO_OVERVIEW_VIEWS[number]>('Snapshot')
  const [advancedView, setAdvancedView] = useState<typeof SOLO_ADVANCED_VIEWS[number]>('Diagnostics')
  const [itemView, setItemView] = useState<CharacterItemView>('Character Inventory')
  const [unlockTool, setUnlockTool] = useState<string | null>(null)
  const [progressionView, setProgressionView] = useState<CharacterProgressionView | 'Codex'>('Specializations')
  const statusState = useApi<SoloStatus>('/api/solo/status')
  const journeyToken = statusState.data?.profileToken ?? ''
  const soloJourneyState = useApi<{ nodes: JourneyNode[]; profileToken: string }>(
    '/api/solo/journey?expectedProfileToken=' + encodeURIComponent(journeyToken),
    { enabled: !!journeyToken && tab === 'character' && characterHome === 'Progression' && progressionView === 'Journey' },
  )
  const runtimeState = useApi<SoloRuntime>('/api/solo/runtime', { intervalMs: 3000 })
  const connected = statusState.data?.connected === true
  const activeProfileToken = statusState.data?.profileToken ?? ''
  const [connectionRevision, setConnectionRevision] = useState(0)
  const [settingsSection, setSettingsSection] = useState<SettingsSection>('official')
  const [settingsReview, setSettingsReview] = useState(false)
  const settingsState = useApi<SoloSettingsResponse>('/api/solo/settings', { enabled: connected })
  const consoleSettingsState = useApi<SoloConsoleSettingsResponse>(
    '/api/solo/console-settings',
    { enabled: connected },
  )
  const backupsState = useApi<SoloBackupsResponse>('/api/solo/backups', { enabled: connected })
  const blueprintSettingsState = useApi<SoloBlueprintSettings>(
    `/api/solo/blueprint-settings?expectedProfileToken=${encodeURIComponent(activeProfileToken)}`,
    { enabled: connected },
  )
  const blueprintsState = useApi<{ ok: boolean; profileToken: string; blueprints: SoloSavedBlueprint[] }>(
    `/api/solo/blueprints?expectedProfileToken=${encodeURIComponent(activeProfileToken)}`,
    { enabled: connected && Boolean(activeProfileToken) },
  )
  const [dataRoot, setDataRoot] = useState('')
  const [selectedDb, setSelectedDb] = useState('')
  const [discoveredProfiles, setDiscoveredProfiles] = useState<SoloProfile[]>([])
  const [savePlatform, setSavePlatform] = useState<'auto' | 'steam' | 'xbox'>('auto')
  const [draft, setDraft] = useState<Record<string, string>>({})
  const [consoleDraft, setConsoleDraft] = useState<Record<string, string>>({})
  const [busy, setBusy] = useState<string | null>(null)
  const [backupPage, setBackupPage] = useState(0)
  const [backupView, setBackupView] = useState<'local' | 'archive'>('local')
  const [backupSearch, setBackupSearch] = useState('')
  const [backupSort, setBackupSort] = useState<'newest' | 'oldest' | 'largest' | 'smallest' | 'name'>('newest')
  const allBackups = backupsState.data?.backups ?? []
  const localBackups = allBackups.filter(backup => backup.source !== 'archive')
  const archivedBackups = allBackups.filter(backup => backup.source === 'archive')
  const viewBackups = (backupView === 'local' ? localBackups : archivedBackups)
    .filter(backup => `${backup.characterName ?? ''} ${backup.name} ${backup.relativePath} ${backup.modifiedAt} ${new Date(backup.modifiedAt).toLocaleString()}`.toLowerCase().includes(backupSearch.trim().toLowerCase()))
    .sort((a, b) => {
      if (backupSort === 'name') return a.name.localeCompare(b.name)
      if (backupSort === 'largest' || backupSort === 'smallest') return (backupSort === 'largest' ? -1 : 1) * (a.bytes - b.bytes)
      return (backupSort === 'newest' ? -1 : 1) * a.modifiedAt.localeCompare(b.modifiedAt)
    })
  const backupCount = viewBackups.length
  const backupPageCount = Math.max(1, Math.ceil(backupCount / 25))
  const currentBackupPage = Math.min(backupPage, backupPageCount - 1)
  const visibleBackups = viewBackups.slice(currentBackupPage * 25, (currentBackupPage + 1) * 25)
  const [selectedBackupPaths, setSelectedBackupPaths] = useState<Set<string>>(new Set())
  const [notice, setNotice] = useState<{ kind: 'ok' | 'warn' | 'err'; text: string } | null>(null)
  const [inventoryDestination, setInventoryDestination] = useState('')
  const [moddedStorageCapacity, setModdedStorageCapacity] = useState(false)
  const [vehicleKits, setVehicleKits] = useState<VehicleKitCatalog | null>(null)
  const [vehicleKitId, setVehicleKitId] = useState('')
  const [blueprint, setBlueprint] = useState<BlueprintFile | null>(null)
  const [blueprintFileName, setBlueprintFileName] = useState('')
  const [blueprintError, setBlueprintError] = useState<string | null>(null)
  const [blueprintInputKey, setBlueprintInputKey] = useState(0)
  const [solariDraft, setSolariDraft] = useState(0)
  const [nameDraft, setNameDraft] = useState('')
  const [scripDraft, setScripDraft] = useState(0)
  const [skillPointsDraft, setSkillPointsDraft] = useState(0)
  const [intelDraft, setIntelDraft] = useState(0)
  const [testingStation, setTestingStation] = useState('all')
  const [soloChallengeLevel, setSoloChallengeLevel] = useState(100)
  const validSoloChallengeLevel = Number.isInteger(soloChallengeLevel) && soloChallengeLevel >= 1 && soloChallengeLevel <= 999
  const initializedFromStatus = useRef(false)

  useEffect(() => {
    if (!statusState.data || initializedFromStatus.current) return
    initializedFromStatus.current = true
    setDataRoot(statusState.data.dataRoot)
    setSelectedDb(statusState.data.dbPath)
    setDiscoveredProfiles(statusState.data.profiles)
  }, [statusState.data])

  useEffect(() => {
    if (!settingsState.data) return
    const settings = settingsState.data
    setDraft(Object.fromEntries(settings.entries.map(entry => [entry.key,
      entry.key === 'DifficultyLevel' ? settings.difficulty?.value ?? entry.value : entry.value])))
  }, [settingsState.data])

  useEffect(() => {
    const currentPaths = new Set(
      (backupsState.data?.backups ?? []).map(backup => backup.relativePath),
    )
    setSelectedBackupPaths(current => new Set(
      [...current].filter(path => currentPaths.has(path)),
    ))
  }, [backupsState.data?.backups])

  useEffect(() => {
    setSelectedBackupPaths(new Set())
    setBackupPage(0)
    setBackupView('local')
  }, [statusState.data?.profileToken])

  useEffect(() => {
    if (!consoleSettingsState.data) return
    setConsoleDraft(Object.fromEntries(
      consoleSettingsState.data.entries.map(entry => [entry.key, entry.value]),
    ))
  }, [consoleSettingsState.data])

  useEffect(() => {
    const inventories = statusState.data?.inspection?.inventories ?? []
    if (inventories.length === 0) {
      setInventoryDestination('')
      return
    }
    if (!inventories.some(inventory => inventory.key === inventoryDestination)) {
      setInventoryDestination(getPreferredSoloInventoryDestination(inventories))
    }
  }, [statusState.data?.inspection?.inventories, inventoryDestination])

  const savedDatabaseName = statusState.data?.inspection?.characterName ?? ''
  const savedPickerName = statusState.data?.inspection?.characterPickerName ?? ''
  const savedCharacterName = savedPickerName || savedDatabaseName
  useEffect(() => {
    setNameDraft(savedCharacterName)
  }, [savedCharacterName, activeProfileToken])

  useEffect(() => {
    const currencies = statusState.data?.inspection?.currencies
    if (!currencies) return
    setSolariDraft(currencies.solari)
    setScripDraft(currencies.scrip)
  }, [statusState.data?.inspection?.currencies])

  useEffect(() => {
    const progression = statusState.data?.inspection?.progression
    if (!progression) return
    setSkillPointsDraft(progression.unspentSkillPoints)
    setIntelDraft(progression.intel)
  }, [statusState.data?.inspection?.progression])

  useEffect(() => {
    if (!connected || vehicleKits) return
    getVehicleKitCatalog()
      .then(setVehicleKits)
      .catch(() => setVehicleKits(null))
  }, [connected, vehicleKits])

  const changedSettings = useMemo(() => {
    const changes = getPendingSoloSettingChanges(settingsState.data?.entries ?? [], draft)
    const saved = settingsState.data?.difficulty
    if (saved && draft.DifficultyLevel !== undefined && draft.DifficultyLevel !== saved.value)
      changes.DifficultyLevel = draft.DifficultyLevel || 'Custom'
    return changes
  }, [draft, settingsState.data])
  const changedConsoleSettings = useMemo(() => {
    const changed: Record<string, string> = {}
    for (const entry of consoleSettingsState.data?.entries ?? []) {
      const next = consoleDraft[entry.key] ?? ''
      if (next !== entry.value) changed[entry.key] = next
    }
    return changed
  }, [consoleDraft, consoleSettingsState.data])

  const extraGameGroups = settingsState.data?.additionalGameFields ?? []
  const extraGameFields = new Map(extraGameGroups.flatMap(group => group.fields.map(field => [field.key, field] as const)))
  const settingEdits = Object.keys(changedSettings).length + Object.keys(changedConsoleSettings).length

  const scanPath = async (path: string) => {
    const discovery = await discoverSolo(path, savePlatform)
    setDataRoot(discovery.dataRoot || discovery.profiles.find(p => p.dbPath === discovery.suggestedDbPath)?.dataRoot || '')
    setDiscoveredProfiles(discovery.profiles)
    setSelectedDb(discovery.suggestedDbPath)
    return discovery
  }

  const browse = async () => {
    const path = await pickLocalFolder({
      initialPath: soloSaveFolder(dataRoot, selectedDb),
      description: 'Select the Steam account folder (long number) containing game.db',
    })
    if (path) {
      setBusy('discover')
      setNotice(null)
      try {
        const discovery = await scanPath(path)
        if (discovery.profiles.length > 1 && !discovery.suggestedDbPath) {
          setNotice({ kind: 'ok', text: `Found ${discovery.profiles.length} Solo saves. Choose the profile to connect.` })
        }
      } catch (error) {
        setDataRoot(path)
        setSelectedDb('')
        setDiscoveredProfiles([])
        setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
      } finally {
        setBusy(null)
      }
    }
  }

  const connect = async () => {
    setBusy('connect')
    setNotice(null)
    try {
      const discovery = await scanPath(dataRoot)
      const dbPath = selectedDb || discovery.suggestedDbPath
      if (!dbPath && discovery.profiles.length > 1) {
        setNotice({ kind: 'err', text: 'Choose which Solo profile to connect.' })
        return
      }
      const result = await connectSolo(discovery.dataRoot, dbPath)
      setConnectionRevision(value => value + 1)
      setDataRoot(result.dataRoot)
      setSelectedDb(result.dbPath)
      setDiscoveredProfiles(result.profiles)
      setNotice({ kind: 'ok', text: 'Solo save connected and validated.' })
      await statusState.refresh()
      await runtimeState.refresh()
      await settingsState.refresh()
      await consoleSettingsState.refresh()
      await blueprintSettingsState.refresh()
      await backupsState.refresh()
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const gameRunning = runtimeState.data?.gameRunning ?? statusState.data?.gameRunning ?? false
  const refreshSoloStatus = statusState.refresh
  const viewingCharacterIdentity = tab === 'character' && characterHome === 'Overview' && overviewView === 'Currency & identity'
  useEffect(() => {
    if (viewingCharacterIdentity && !gameRunning) void refreshSoloStatus()
  }, [viewingCharacterIdentity, gameRunning, refreshSoloStatus])
  const selectionMatchesActive = connected
    && normalizeWindowsPath(dataRoot) === normalizeWindowsPath(statusState.data?.dataRoot ?? '')
    && normalizeWindowsPath(selectedDb) === normalizeWindowsPath(statusState.data?.dbPath ?? '')
  useEffect(() => { setItemTool(null); setUnlockTool(null) }, [activeProfileToken])
  const canMutateActiveProfile = selectionMatchesActive && busy === null
  const blueprintsMatchActiveProfile = blueprintsState.data?.profileToken === activeProfileToken
  const savedBlueprints = blueprintsMatchActiveProfile ? blueprintsState.data?.blueprints ?? [] : []

  const saveSettings = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before applying settings.' })
      return
    }

    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before applying Solo settings.' })
      return
    }
    const restoring = changedSettings.DifficultyLevel === 'Custom' && settingsState.data?.difficulty?.customValues
    const validationError = validateSoloSettingChanges(Object.fromEntries(Object.entries(changedSettings)
      .filter(([key, value]) => key !== 'DifficultyLevel' && !extraGameFields.has(key) && !(restoring && value === '' && restoring[key] === ''))))
    if (validationError) {
      setNotice({ kind: 'err', text: validationError })
      return
    }
    setBusy('settings')
    setNotice(null)
    try {
      const token = statusState.data?.profileToken ?? ''
      if (Object.keys(changedSettings).length) {
        await saveSoloSettings(changedSettings, token)
        await settingsState.refresh()
      }
      if (Object.keys(changedConsoleSettings).length) {
        await saveSoloConsoleSettings(changedConsoleSettings, token)
        await consoleSettingsState.refresh()
      }
      setNotice({ kind: 'ok', text: 'Solo settings saved and verified.' })
      await Promise.all([statusState.refresh(), runtimeState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const changeBlueprintSettings = async (enabled: boolean) => {
    if (!selectionMatchesActive || gameRunning) {
      setNotice({ kind: 'err', text: 'Connect the selected Solo profile and close Dune: Awakening before changing blueprint settings.' })
      return
    }
    setBusy('blueprint-settings')
    setNotice(null)
    try {
      await saveSoloBlueprintSettings(enabled, activeProfileToken)
      setNotice({ kind: 'ok', text: enabled ? 'Instant blueprint build settings saved and verified.' : 'Previous blueprint build settings restored and verified.' })
      await Promise.all([blueprintSettingsState.refresh(), runtimeState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally { setBusy(null) }
  }

  const createBackup = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before creating a backup.' })
      return
    }
    setBusy('backup')
    setNotice(null)
    try {
      const result = await createSoloBackup(statusState.data?.profileToken ?? '')
      setNotice({ kind: 'ok', text: `Validated Solo backup created: ${result.path}` })
      await backupsState.refresh()
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const renderSoloJourney = (category: 'story' | 'tutorial') => (
    <SoloJourneyCompletion category={category} disabled={!canMutateActiveProfile || gameRunning || !!busy}
      busy={busy === 'progression:journey'} progression={inspection?.progression}
      onRun={quest => void runProgressionAction('journey',
        quest === 'npe' ? 'Complete Solo tutorial (NPE)' : 'Complete Solo main quest',
        quest === 'npe' ? completeSoloNpe
          : quest === 'DA_MQ_FindTheFremen' ? completeSoloFindTheFremen
            : token => unlockSoloMainQuest(quest, token))} />
  )

  const downloadBackup = (backup: SoloBackup) => {
    const url = new URL(authenticatedApiNavigation('/api/solo/backups/download'), window.location.origin)
    url.searchParams.set('relativePath', backup.relativePath)
    url.searchParams.set('expectedProfileToken', activeProfileToken)
    const link = document.createElement('a')
    link.href = url.href
    link.download = backup.name
    link.click()
  }

  const restoreBackup = async (backup: SoloBackup, filePath?: string) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before restoring a backup.' })
      return
    }

    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before restoring a Solo save.' })
      return
    }
    if (!window.confirm(
      `Restore ${backup.name}?\n\n`
      + (backup.characterName ? `Character in backup: ${backup.characterName}.\n\n` : '')
      + 'This replaces the save database, including its character. Current cloud custom settings and device overrides are kept.\n\n'
      + 'DST will validate this backup, preserve the current save as a separate pre-restore backup, '
      + 'atomically replace game.db, and verify the restored wrapper and SQLite database.',
    )) return
    setBusy(`restore:${backup.relativePath}`)
    setNotice(null)
    try {
      if (filePath) await restoreSoloBackupFile(filePath, statusState.data?.profileToken ?? '')
      else await restoreSoloBackup(backup.relativePath, statusState.data?.profileToken ?? '')
      setNotice({ kind: 'ok', text: `Restore verified. Recovery snapshot available in Backups.` })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const deleteBackup = async (backup: SoloBackup) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before deleting a backup.' })
      return
    }
    if (!window.confirm(
      `Permanently delete ${backup.name}?\n\n`
      + 'This removes only this retained backup. It does not change the live Solo save and cannot be undone.',
    )) return
    setBusy(`delete:${backup.relativePath}`)
    setNotice(null)
    try {
      await deleteSoloBackup(
        backup.relativePath,
        statusState.data?.profileToken ?? '',
      )
      setNotice({ kind: 'ok', text: `Deleted Solo backup ${backup.name}.` })
      await backupsState.refresh()
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const browseBackupFile = async () => {
    if (!canMutateActiveProfile || gameRunning || busy) return
    try {
      const path = await pickLocalFile({ initialPath: backupsState.data?.archiveRoot || undefined, description: 'Choose an older Solo backup to restore' })
      if (!path) return
      await restoreBackup({ name: path.split(/[\\/]/).pop() || 'selected backup', relativePath: '', bytes: 0, createdAt: '', modifiedAt: '' }, path)
    } catch (error) { setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) }) }
  }

  const deleteSelectedBackups = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before deleting backups.' })
      return
    }
    const selected = (backupsState.data?.backups ?? [])
      .filter(backup => selectedBackupPaths.has(backup.relativePath))
    if (selected.length === 0) return
    const preview = selected.slice(0, 5).map(backup => `- ${backup.name}`).join('\n')
    const more = selected.length > 5 ? `\n- ...and ${selected.length - 5} more` : ''
    if (!window.confirm(
      `Permanently delete ${selected.length} selected Solo backup(s)?\n\n`
      + `${preview}${more}\n\n`
      + 'This does not change the live Solo save and cannot be undone.',
    )) return

    setBusy('delete-selected')
    setNotice(null)
    try {
      const result = await deleteSoloBackups(
        selected.map(backup => backup.relativePath),
        statusState.data?.profileToken ?? '',
      )
      setSelectedBackupPaths(new Set())
      setNotice({ kind: 'ok', text: `Deleted ${result.deletedCount} Solo backup(s).` })
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      await backupsState.refresh()
      setBusy(null)
    }
  }

  const giveSoloItems = async (
    items: SoloGiveItem[],
    label: string,
    destination = inventoryDestination,
    targetLabel = 'selected Solo inventory',
    throwOnFailure = false,
  ): Promise<boolean> => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before giving items.' })
      return false
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before giving Solo items.' })
      return false
    }
    if (!destination) {
      setNotice({ kind: 'err', text: 'Choose a backpack or built storage destination.' })
      return false
    }

    setBusy('give-items')
    setNotice(null)
    try {
      await grantSoloItems(
        destination,
        items,
        statusState.data?.profileToken ?? '',
        moddedStorageCapacity,
      )
      setNotice({
        kind: 'ok',
        text: `${label} granted to the ${targetLabel} and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
      return true
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
      if(throwOnFailure)throw error
      return false
    } finally {
      setBusy(null)
    }
  }

  const giveVehicleKit = async () => {
    const kit = vehicleKits?.vehicles.find(vehicle => vehicle.id === vehicleKitId)
    if (!kit || kit.kit.length === 0) {
      setNotice({ kind: 'err', text: 'Choose a vehicle kit with deliverable parts.' })
      return
    }
    const templates = [...kit.kit, ...kit.unique, vehicleKits!.fuelTemplate, vehicleKits!.torchTemplate]
    const uniqueTemplates = [...new Set(templates)]
    await giveSoloItems(
      uniqueTemplates.map(templateId => ({
        templateId,
        quantity: Math.max(1, Math.trunc(kit.qty?.[templateId] ?? 1)),
        quality: 0,
      })),
      `${kit.label} vehicle kit`,
    )
  }

  const chooseBlueprintFile = async (file?: File) => {
    setBlueprint(null)
    setBlueprintFileName('')
    setBlueprintError(null)
    if (!file) return
    if (file.size > 20 * 1024 * 1024) {
      setBlueprintError('Blueprint files must be 20 MB or smaller.')
      return
    }
    try {
      const parsed = parseBlueprintFile(await file.text())
      const instances = Array.isArray(parsed.instances) ? parsed.instances : null
      const placeables = Array.isArray(parsed.placeables) ? parsed.placeables : null
      const pentashields = Array.isArray(parsed.pentashields) ? parsed.pentashields : []
      if (!instances || !placeables || instances.length + placeables.length === 0) {
        throw new Error('Not a portable DST blueprint file.')
      }
      setBlueprint({
        name: typeof parsed.name === 'string' ? parsed.name : '',
        instances,
        placeables,
        pentashields,
      })
      setBlueprintFileName(file.name)
    } catch (error) {
      setBlueprintError(error instanceof Error ? error.message : String(error))
    }
  }

  const exportSavedBlueprint = async (saved: SoloSavedBlueprint) => {
    if (!selectionMatchesActive || !blueprintsMatchActiveProfile) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before exporting a blueprint.' })
      return
    }
    setBusy(`export-blueprint-${saved.id}`)
    setNotice(null)
    try {
      const result = await exportSoloBlueprint(saved.id, activeProfileToken)
      downloadBlueprintFile(result.blueprint, result.filename || `${saved.name || 'blueprint'}.json`)
      setNotice({ kind: 'ok', text: `Exported ${result.filename || saved.name || 'blueprint'}.` })
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const importBlueprint = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before importing a blueprint.' })
      return
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before importing a Solo blueprint.' })
      return
    }
    if (!blueprint) {
      setBlueprintError('Choose a portable DST blueprint file.')
      return
    }
    const label = blueprint.name || blueprintFileName || 'Unnamed blueprint'

    setBusy('import-blueprint')
    setNotice(null)
    try {
      const result = await importSoloBlueprint(
        blueprint,
        statusState.data?.profileToken ?? '',
      )
      setNotice({
        kind: 'ok',
        text: `${result.name || label} imported into the Solo backpack and verified. Recovery snapshot available in Backups.`,
      })
      setBlueprint(null)
      setBlueprintFileName('')
      setBlueprintError(null)
      setBlueprintInputKey(key => key + 1)
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const validRename = !!savedPickerName && !!nameDraft.trim()
    && (nameDraft.trim() !== savedPickerName || nameDraft.trim() !== savedDatabaseName)
    && new TextEncoder().encode(nameDraft.trim()).length <= 256
  const saveCharacterName = async () => {
    if (!validRename || !canMutateActiveProfile || gameRunning || !activeProfileToken) return
    const requestedName = nameDraft.trim()
    setBusy('character-name')
    setNotice(null)
    try {
      const result = await renameSoloCharacter(requestedName, savedPickerName, activeProfileToken)
      if (result.inspection.characterName !== requestedName || result.inspection.characterPickerName !== requestedName) {
        await statusState.refresh()
        throw new Error('The saved name did not match the requested name. Check the current name before trying again.')
      }
      setNotice({ kind: 'ok', text: `Character renamed to ${requestedName}. Recovery snapshot available in Backups.` })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const saveCurrencies = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before setting currencies.' })
      return
    }

    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before setting Solo currencies.' })
      return
    }
    const solari = Math.max(0, Math.min(2_000_000_000, Math.trunc(solariDraft || 0)))
    const scrip = Math.max(0, Math.min(2_000_000_000, Math.trunc(scripDraft || 0)))
    setBusy('currencies')
    setNotice(null)
    try {
      await setSoloCurrencies(
        solari,
        scrip,
        statusState.data?.profileToken ?? '',
      )
      setNotice({
        kind: 'ok',
        text: `Currencies set and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const fillWaterContainer = async (itemId: number, label: string, capacity: number) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before filling an item.' })
      return
    }

    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before filling a Solo item.' })
      return
    }
    setBusy(`fill:${itemId}`)
    setNotice(null)
    try {
      await fillSoloWaterContainer(
        itemId,
        statusState.data?.profileToken ?? '',
      )
      setNotice({
        kind: 'ok',
        text: `${label} filled to ${capacity.toLocaleString()} mL and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const editInventoryItem = async (item: SoloInventoryItemOccurrence, field: 'stack' | 'water' | 'durability', values: Record<string, number>) => {
    if (!canMutateActiveProfile || gameRunning || busy !== null) throw new Error('Close Dune and connect the intended Solo profile before editing inventory.')
    setBusy(`edit-item:${item.itemId}`); setNotice(null)
    try {
      await editSoloInventoryItem(item, field, values, activeProfileToken)
      setNotice({kind:'ok',text:'Inventory change saved and verified. Recovery snapshot available in Backups.'})
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({kind:'err',text:error instanceof Error ? error.message : String(error)})
      throw error
    } finally { setBusy(null) }
  }

  const deleteInventoryItem = async (
    item: SoloInventoryItemOccurrence,
    location: SoloInventoryItemGroup,
    quantity: number,
  ) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before deleting an item.' })
      return
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before deleting a Solo item.' })
      return
    }
    const wholeStack = quantity === item.stackSize
    const action = item.stackSize === 0
      ? `Delete empty ${location.displayName} stack from ${location.destinationLabel}`
      : `${wholeStack ? 'Delete' : 'Remove'} ${quantity.toLocaleString()} x ${location.displayName} from ${location.destinationLabel}`
    if (!window.confirm(
      `${action}?\n\n`
      + 'DST will retain the current game.db, require the stack to still match, apply the deletion transactionally, and verify the save.',
    )) return
    setBusy(`delete-item:${item.itemId}`)
    setNotice(null)
    try {
      const result = await deleteSoloInventoryItem(
        item.itemId,
        item.stackSize,
        quantity,
        statusState.data?.profileToken ?? '',
      )
      setNotice({
        kind: 'ok',
        text: `${item.stackSize === 0 ? `Empty ${location.displayName} stack deleted` : `${result.removed.toLocaleString()} x ${location.displayName} removed`} and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const [repairContainer, setRepairContainer] = useState('')
  const repairEquipment = async (destination = 'carried') => {
    if (!canMutateActiveProfile || gameRunning || busy !== null) return
    setBusy('repair-equipment'); setNotice(null)
    try {
      const result = await repairSoloEquipment(statusState.data?.profileToken ?? '', destination)
      setNotice({kind: 'ok', text: `Repaired ${result.repaired} equipment item(s).${result.safetyBackup ? ` Backup: ${result.safetyBackup}` : ''}`})
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) { setNotice({kind: 'err', text: error instanceof Error ? error.message : String(error)}) }
    finally { setBusy(null) }
  }

  const setWeaponAmmo = async (itemId: number, label: string, ammo: number) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before changing weapon ammo.' })
      return
    }

    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before changing Solo weapon ammo.' })
      return
    }
    setBusy(`ammo:${itemId}`)
    setNotice(null)
    try {
      const result = await setSoloWeaponAmmo(itemId, ammo, statusState.data?.profileToken ?? '')
      setNotice({
        kind: 'ok',
        text: `Set ${label} to ${result.currentAmmo.toLocaleString()} loaded ammo. Backup: ${result.safetyBackup}`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const maxAugmentAttributes = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before changing augments.' })
      return
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before changing Solo augments.' })
      return
    }
    setBusy('max-augments')
    setNotice(null)
    try {
      const result = await maxSoloAugmentAttributes(statusState.data?.profileToken ?? '')
      setNotice(result.updated > 0
        ? {
            kind: 'ok',
            text: `Maximized attributes on ${result.updated} carried augment(s). Recovery snapshot available in Backups.`,
          }
        : {
            kind: 'warn',
            text: 'No carried augments with attribute rolls were found. Developer Storage is intentionally excluded.',
          })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const runProgressionAction = async (
    key: string,
    label: string,
    action: (profileToken: string) => Promise<{ safetyBackup: string; details?: Record<string, unknown> }>,
  ) => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before changing progression.' })
      return
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before changing Solo progression.' })
      return
    }
    if (key === 'skills' && !window.confirm(
      'Enable all five trainers and skills? A full save backup is kept in Backups. Undoing this requires restoring that backup, which also rolls back world progress made afterward.',
    )) return
    if (key === 'testing-stations' && !window.confirm(
      'Unlock the selected Testing Station difficulties? DST will back up the save and record completion progress. Choose your difficulty in-game; faction requirements still apply.',
    )) return
    if (key === 'reset-specialization-rewards' && !window.confirm(
      `${label}?\n\n`
      + 'This action retains the current game.db, writes one transaction, verifies progression semantics and SQLite integrity, then replaces the save atomically.',
    )) return
    if (key === 'reset-post-npe') {
      if (!window.confirm('Reset story, contracts, faction progression, Codex and Find the Fremen rewards to the post-NPE starting point? Learned skills, skill points, tech points, other research, inventory and property are kept. The Base Reconstruction Tool and Fremen quest rewards, including the full Scavenger Stillsuit bundle, both Deathstills and Prescience/third ability-slot unlock, must be earned again. The tutorial remains complete. The character returns to Griffin\'s Reach. A safety backup is retained.')) return
      const typed = window.prompt('Reset to post-NPE. Type  i acknowledge  to proceed:') || ''
      if (typed.trim().toLowerCase() !== 'i acknowledge') return
    }
    setBusy(`progression:${key}`)
    setNotice(null)
    try {
      const result = await action(statusState.data?.profileToken ?? '')
      const journal = result.details?.journal
      setNotice({
        kind: 'ok',
        text: journal === 'cleared' || journal === 'restored'
          ? `Contractual Obligations history ${journal}. Your no-poison choice is unchanged. Recovery snapshot available in Backups.`
          : result.details?.endingOpen
          ? 'The War Profiteer is still open. Choose an ending to finish it. Other changes saved. Recovery snapshot available in Backups.'
          : `${label} completed and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh(), soloJourneyState.refresh()])
      return true
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
      return false
    } finally {
      setBusy(null)
    }
  }

  const saveProgressionPoints = async () => {
    if (!selectionMatchesActive) {
      setNotice({ kind: 'err', text: 'Connect and validate the selected Solo profile before setting progression points.' })
      return
    }
    if (gameRunning) {
      setNotice({ kind: 'err', text: 'Close Dune: Awakening completely before setting Solo progression points.' })
      return
    }
    const skillPoints = Math.max(0, Math.min(2_000_000_000, Math.trunc(skillPointsDraft || 0)))
    const intel = Math.max(0, Math.min(2_000_000_000, Math.trunc(intelDraft || 0)))
    setBusy('progression:points')
    setNotice(null)
    try {
      await setSoloProgressionPoints(
        skillPoints,
        intel,
        statusState.data?.profileToken ?? '',
      )
      setNotice({
        kind: 'ok',
        text: `Progression points set and verified. Recovery snapshot available in Backups.`,
      })
      await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
    } catch (error) {
      setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
    } finally {
      setBusy(null)
    }
  }

  const status = statusState.data
  const runtime = runtimeState.data
  const inspection = status?.inspection

  const itemDelivery = (inspection?.inventories.length ?? 0) === 0 ? (
    <p className="text-xs text-warning">Connect a Solo save with an available inventory before giving items.</p>
  ) : (
    <div className="space-y-2">
      <label className="block text-[11px] uppercase tracking-wider text-text-dim">
        Destination
        <select className={SOLO_INPUT_CLASS} value={inventoryDestination} disabled={busy !== null}
          onChange={event => setInventoryDestination(event.target.value)}>
          {inspection!.inventories.map(inventory => (
            <option key={inventory.key} value={inventory.key}>
              {inventory.label} · {inventory.itemRows}/{inventory.maxItemCount || 'unlimited'} slots
              {inventory.maxItemVolume > 0 && ' · ' + inventory.usedVolume.toFixed(2) + '/' + inventory.maxItemVolume.toFixed(2) + ' volume'}
            </option>
          ))}
        </select>
      </label>
      <label className="flex items-center gap-2 text-xs text-text-muted">
        <input className="accent-ibad" type="checkbox" checked={moddedStorageCapacity} disabled={busy !== null}
          onChange={event => setModdedStorageCapacity(event.target.checked)} />
        Modded storage capacity (skip volume checks)
      </label>
    </div>
  )
  const inventoryKindMatches = (kind: string) => itemView === 'Bank' ? kind === 'bank'
    : itemView === 'Storage containers' ? ['storage', 'developer-storage'].includes(kind)
      : ['backpack', 'equipment'].includes(kind)

  return (
    <>
      <PageHeader
        title="Solo Mode"
        icon="Orbit"
        description="Manage one local Dune: Awakening Solo save without a VM, battlegroup, or server injection."
        actions={
          <button
            className="btn-secondary"
            onClick={() => void Promise.all([
              statusState.refresh(), runtimeState.refresh(), settingsState.refresh(),
              consoleSettingsState.refresh(), blueprintSettingsState.refresh(),
            ])}
            disabled={statusState.loading}
          >
            <Icon name="RefreshCw" size={14} className={statusState.loading ? 'animate-spin' : ''} />
            Refresh
          </button>
        }
      />

      {notice && tab !== 'character' && (
        <ViewportNotice
          kind={notice.kind}
          text={notice.text}
          onDismiss={() => setNotice(null)}
        />
      )}

      {connected && !selectionMatchesActive && (
        <div role="status" className="card p-3 mb-4 text-sm border-warning/40 text-warning flex items-start gap-2">
          <Icon name="ShieldAlert" size={15} className="mt-0.5 shrink-0" />
          <span>
            Folder or profile selection changed. Existing settings and backups remain read-only until the new selection is connected and validated.
          </span>
        </div>
      )}

      <CollapsibleCard id="solo-setup" title="Solo setup" icon="FolderCog" summary={connected ? 'Connected' : 'Not connected'}>


      <CollapsibleCard
        id="solo-first-use"
        title="Before first use"
        icon="ListChecks"
        subtitle="Create a real Solo save once before asking DST to manage it."
        summary="Launch once, enter Solo, exit fully"
      >
        <div className="grid grid-cols-1 xl:grid-cols-[1.15fr_1fr] gap-5">
          <ol className="space-y-3">
            {SOLO_FIRST_USE_STEPS.map((step, index) => (
              <li key={step} className="flex items-start gap-3 text-sm">
                <span className="w-6 h-6 rounded-full border border-accent/35 bg-accent/10 text-accent-bright flex items-center justify-center text-xs font-semibold shrink-0">
                  {index + 1}
                </span>
                <span className="pt-0.5">{step}</span>
              </li>
            ))}
          </ol>
          <div className="rounded-lg border border-border bg-surface-2/50 p-4">
            <div className="font-medium text-sm mb-3">When the game can be open</div>
            <div className="space-y-3">
              {SOLO_ACTION_RULES.map(rule => {
                const closed = rule.state.includes('must')
                return (
                  <div key={rule.title} className="text-sm">
                    <div className="flex items-center justify-between gap-3">
                      <span className="font-medium">{rule.title}</span>
                      <span className={`text-[10px] uppercase tracking-wider px-1.5 py-0.5 rounded border ${
                        closed
                          ? 'border-warning/35 bg-warning/10 text-warning'
                          : 'border-success/35 bg-success/10 text-success'
                      }`}>
                        {rule.state}
                      </span>
                    </div>
                    <p className="text-xs text-text-muted mt-1">{rule.detail}</p>
                  </div>
                )
              })}
            </div>
          </div>
        </div>
        <div className="mt-4 rounded border border-warning/30 bg-warning/5 px-3 py-2 text-xs text-text-muted flex items-start gap-2">
          <Icon name="ShieldCheck" size={14} className="text-warning mt-0.5 shrink-0" />
          <span>
            After applying settings or restoring a save, launch Solo Mode and verify the result in game before removing any retained backup. Optional backup management keeps 50 locally and preserves older backups in your archive.
          </span>
        </div>
      </CollapsibleCard>

      <CollapsibleCard
        id="solo-connection"
        title="Solo save connection"
        icon="FolderCog"
        subtitle="Find a Steam or Xbox app / Microsoft Store PC Solo save."
        summary={connected ? 'Connected' : 'Not connected'}
      >
        <div className="space-y-3">
          <div className="flex gap-2 items-end">
            <label className="block flex-1">
              <span className="text-xs text-text-muted">Game platform</span>
              <select className={`${SOLO_INPUT_CLASS} mt-1`} value={savePlatform} onChange={event => {
                setSavePlatform(event.target.value as 'auto' | 'steam' | 'xbox')
                setDataRoot(''); setSelectedDb(''); setDiscoveredProfiles([])
              }}>
                <option value="auto">Auto — Steam and Xbox PC</option>
                <option value="steam">Steam</option>
                <option value="xbox">Xbox app / Microsoft Store PC</option>
              </select>
            </label>
            <button type="button" className="btn-secondary" disabled={busy !== null} onClick={() => {
              setBusy('discover')
              void scanPath('').then(result => setNotice({ kind: 'ok', text: `Found ${result.profiles.length} Solo saves. Select a save and connect.` }))
                .catch(error => setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) }))
                .finally(() => setBusy(null))
            }}>Find saves automatically</button>
          </div>
          {status?.channel === 'Xbox' && <p className="text-xs text-text-muted">Xbox save edits retain a complete WGS account backup and validate a staged copy before replacing the current save. Settings use Config\WinGDK. Close Dune before writing.</p>}
          <label className="block">
            <span className="text-xs text-text-muted">Solo save folder</span>
            <div className="flex gap-2 mt-1">
              <input
                className={`${SOLO_INPUT_CLASS} font-mono text-xs flex-1`}
                value={soloSaveFolder(dataRoot, selectedDb)}
                onChange={event => {
                  setDataRoot(event.target.value)
                  setSelectedDb('')
                  setDiscoveredProfiles([])
                }}
                placeholder="%LOCALAPPDATA%\DuneSandbox\Saved\Cloud\PlayerClientStorage\FLS_retail\<SteamID>"
              />
              <button type="button" className="btn-secondary" onClick={() => void browse()}>
                <Icon name="FolderOpen" size={14} /> Browse
              </button>
            </div>
          </label>

          {discoveredProfiles.length > 0 && (
            <label className="block">
              <span className="text-xs text-text-muted">Account / Solo profile</span>
              <select
                className={`${SOLO_INPUT_CLASS} mt-1`}
                style={{ colorScheme: 'inherit' }}
                value={selectedDb}
                onChange={event => {
                  setSelectedDb(event.target.value)
                  const profile = discoveredProfiles.find(p => p.dbPath === event.target.value)
                  if (profile?.dataRoot) setDataRoot(profile.dataRoot)
                }}
              >
                <option value="">Choose one save...</option>
                {discoveredProfiles.map(profile => (
                  <option key={profile.dbPath} value={profile.dbPath}>
                    {profile.platform === 'xbox' ? 'Xbox PC' : profile.channel === 'FLS_retail' ? 'Steam Retail' : 'Steam Legacy'} / {profile.id}
                  </option>
                ))}
              </select>
            </label>
          )}

          <div className="flex items-center justify-between gap-3">
            <div className="text-xs text-text-dim break-all">
              {status?.dbPath || 'No game.db selected.'}
            </div>
            <button className={`btn-primary shrink-0 ${SOLO_DISABLED_PRIMARY_CLASS}`} onClick={() => void connect()} disabled={!dataRoot || busy !== null}>
              <Icon name={busy === 'connect' ? 'LoaderCircle' : 'PlugZap'} size={14} className={busy === 'connect' ? 'animate-spin' : ''} />
              Connect and validate
            </button>
          </div>
        </div>
      </CollapsibleCard>

      </CollapsibleCard>

      <div className="flex items-center gap-1 mb-5 border-b border-border overflow-x-auto overflow-y-hidden">
        {TABS.map(item => (
          <button
            key={item.id}
            onClick={() => setTab(item.id)}
            className={`flex items-center gap-2 px-4 py-2.5 text-sm font-medium border-b-2 -mb-px transition-colors whitespace-nowrap ${
              tab === item.id
                ? 'border-accent text-accent-bright'
                : 'border-transparent text-text-muted hover:text-text'
            }`}
          >
            <Icon name={item.icon} size={15} /> {item.label}
          </button>
        ))}
      </div>

      {tab === 'character' && (
      <section className="player-management player-management-focused players-desk" aria-label="Solo character management">
        <header className="player-character-banner">
          <span className="player-character-avatar"><Icon name="User" size={28} /></span>
          <div className="player-character-title"><h2>Solo character</h2><p>{status?.legacyAdapter ? 'Legacy Solo save' : 'Solo save'}</p></div>
          <span className="player-character-status" data-online={gameRunning}><span />{gameRunning ? 'Game running' : connected ? 'Connected' : 'Not connected'}</span>
        </header>

        <CharacterToolSearch onSelect={destination => {
          setCharacterHome(destination.home)
          setItemTool(null); setUnlockTool(null)
          if (destination.home === 'Overview') setOverviewView(destination.view === 'Currency & identity' ? 'Currency & identity' : 'Snapshot')
          if (destination.home === 'Advanced') setAdvancedView('Diagnostics')
          if (destination.itemView) setItemView(destination.itemView)
          if (destination.progressionView === 'Journey') { setProgressionView('Journey') }
          else if (destination.progressionView) setProgressionView(destination.progressionView)
        }} />
        <CharacterHomeNavigation options={CHARACTER_HOMES} value={characterHome} onChange={value => { setCharacterHome(value); setItemTool(null); setUnlockTool(null) }} ariaLabel="Solo character sections" className="player-home-nav" buttonClassName="" />
        {characterHome === 'Overview' && <CharacterViewNavigation views={SOLO_OVERVIEW_VIEWS} value={overviewView} onChange={setOverviewView} ariaLabel="Solo Overview views" className="player-view-nav" buttonClassName="" />}
        {characterHome === 'Items' && <CharacterViewNavigation views={CHARACTER_ITEM_VIEWS} value={itemView} onChange={value => { setItemView(value); setItemTool(null); setUnlockTool(null) }} ariaLabel="Solo Items views" className="player-view-nav" buttonClassName="" />}
        {characterHome === 'Progression' && <CharacterViewNavigation views={SOLO_PROGRESSION_VIEWS} value={progressionView} onChange={value => { setProgressionView(value); setUnlockTool(null) }} ariaLabel="Solo Progression views" className="player-view-nav" buttonClassName="" />}
        {characterHome === 'Advanced' && <CharacterViewNavigation views={SOLO_ADVANCED_VIEWS} value={advancedView} onChange={setAdvancedView} ariaLabel="Solo Advanced views" className="player-view-nav" buttonClassName="" />}
        <div className="player-management-content" key={activeProfileToken}>

        {characterHome === 'Advanced' && (
            <div className="space-y-4">
{advancedView === 'Diagnostics' && (<div className="card p-5">
            <h3 className="font-semibold mb-2">Solo diagnostics</h3>
            <p className="text-sm text-text-muted mb-3">Export a read-only report of save integrity, specializations, journey conditions and progression unlock flags for support. Account IDs, character names, inventory and local paths are excluded. Close the game first, then review the downloaded report before sharing it.</p>
            <button className="btn btn-secondary" disabled={!selectionMatchesActive || gameRunning || !!busy} onClick={async () => {
              setBusy('diagnostics')
              try {
                const result = await exportSoloDiagnostics(activeProfileToken)
                const url = URL.createObjectURL(new Blob([JSON.stringify(result.report, null, 2)], { type: 'application/json' }))
                const link = document.createElement('a')
                link.href = url
                link.download = result.filename
                link.click()
                URL.revokeObjectURL(url)
                setNotice({ kind: 'ok', text: 'Solo diagnostics exported. Your save was not changed.' })
              } catch (error) {
                setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
              } finally { setBusy(null) }
            }}>Export Solo diagnostics</button>
          </div>)}
</div>
        )}
        {characterHome === 'Activity' && <div className="space-y-4"><SoloGameActivity profileToken={activeProfileToken} /><SoloRecoveryActivity backups={selectionMatchesActive ? localBackups : []} onOpenBackups={() => setTab('backups')} /></div>}

{tab === 'character' && characterHome === 'Overview' && (
        <div className="space-y-4">
          {overviewView === 'Snapshot' && (<section className="card p-5">
            <h2 className="font-semibold">Character snapshot</h2>
            {inspection ? <dl className="mt-4 grid grid-cols-2 gap-3 text-sm">
              <div><dt className="text-text-muted">Saved characters</dt><dd>{inspection.characterCount}</dd></div>
              <div><dt className="text-text-muted">Inventory locations</dt><dd>{inspection.inventories.length}</dd></div>
              <div><dt className="text-text-muted">Item groups</dt><dd>{inspection.inventoryItems.length}</dd></div>
              <div><dt className="text-text-muted">Map seed</dt><dd>{inspection.mapSeed ?? 'Unavailable'}</dd></div>
            </dl> : <p className="mt-2 text-sm text-text-muted">Connect and validate a Solo profile to see its saved state.</p>}
          </section>)}
          {overviewView === 'Currency & identity' && (<div className="card p-5">
            <div className="flex items-start justify-between gap-4 mb-4">
              <div>
                <h2 className="font-semibold flex items-center gap-2">
                  <Icon name="Coins" size={16} /> Currencies
                </h2>
                <p className="text-sm text-text-muted mt-1">
                  Exact Solari and Landsraad Scrip balances are supported in Retail Solo.
                </p>
              </div>
              <StatusPill ok={!gameRunning}>
                {gameRunning ? 'Close game to write' : 'Offline writes available'}
              </StatusPill>
            </div>
            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <label>
                <span className="text-xs text-text-muted">Solari</span>
                <input
                  type="number"
                  min={0}
                  max={2_000_000_000}
                  className={`${SOLO_INPUT_CLASS} mt-1`}
                  value={solariDraft}
                  onChange={event => setSolariDraft(Number(event.target.value))}
                  disabled={!canMutateActiveProfile || gameRunning}
                />
              </label>
              <label>
                <span className="text-xs text-text-muted">Landsraad Scrip</span>
                <input
                  type="number"
                  min={0}
                  max={2_000_000_000}
                  className={`${SOLO_INPUT_CLASS} mt-1`}
                  value={scripDraft}
                  onChange={event => setScripDraft(Number(event.target.value))}
                  disabled={!canMutateActiveProfile || gameRunning}
                />
              </label>
            </div>
            <button
              className={`btn-primary w-full mt-4 justify-center ${SOLO_DISABLED_PRIMARY_CLASS}`}
              disabled={!canMutateActiveProfile || gameRunning}
              onClick={() => void saveCurrencies()}
            >
              <Icon name={busy === 'currencies' ? 'LoaderCircle' : 'Save'} size={14} className={busy === 'currencies' ? 'animate-spin' : ''} />
              Set currency balances
            </button>
            <section className="mt-6 border-t border-border pt-4">
              <h2 className="font-semibold">Character identity</h2>
              {statusState.loading
                ? <p className="mt-1 text-sm text-text-muted" role="status">Reading current name…</p>
                : savedCharacterName && <p className="mt-1 text-sm">Current name: <strong>{savedCharacterName}</strong></p>}
              <p className="mt-1 text-sm text-text-muted">Close Dune before renaming your character. DST keeps a recovery snapshot in Backups.</p>
              {!!status?.connected && !statusState.loading && !savedPickerName && (
                <p className="mt-1 text-sm text-text-muted">Renaming requires a Steam Solo save with character picker data.</p>
              )}
              <label className="mt-3 block">
                <span className="text-xs text-text-muted">Character name</span>
                <input
                  className={`${SOLO_INPUT_CLASS} mt-1`}
                  value={nameDraft}
                  onChange={event => setNameDraft(event.target.value)}
                  disabled={statusState.loading || !savedPickerName || !canMutateActiveProfile || gameRunning || !!status?.legacyAdapter}
                />
              </label>
              <button
                type="button"
                className={`btn-primary mt-3 ${SOLO_DISABLED_PRIMARY_CLASS}`}
                disabled={statusState.loading || !validRename || !canMutateActiveProfile || gameRunning || !!status?.legacyAdapter}
                onClick={() => void saveCharacterName()}
              >
                {busy === 'character-name' ? 'Renaming…' : 'Rename character'}
              </button>
            </section>
          </div>)}

        </div>
      )}
{tab === 'character' && characterHome === 'Items' && (
        <div className="space-y-4">
{['Appearance', 'Vehicles'].includes(itemView) && <div className="card p-4">{itemDelivery}</div>}
{['Character Inventory', 'Storage containers', 'Bank'].includes(itemView) && <>
<SoloInventoryExplorer
            key={(activeProfileToken ?? 'disconnected') + ':' + itemView}
            title={itemView}
            items={(inspection?.inventoryItems ?? []).filter(item => inventoryKindMatches(item.destinationKind))}
            onRefresh={() => { void Promise.all([statusState.refresh(), runtimeState.refresh()]) }}
            refreshing={statusState.loading || busy !== null}
            inventories={(inspection?.inventories ?? []).filter(inventory => inventoryKindMatches(inventory.kind))}
            connected={connected}
            disabled={!canMutateActiveProfile || gameRunning || busy !== null}
            busyItemId={busy?.startsWith('delete-item:') ? Number(busy.slice('delete-item:'.length))
              : busy?.startsWith('edit-item:') ? Number(busy.slice('edit-item:'.length))
              : busy?.startsWith('progression:quantity:') ? Number(busy.slice('progression:quantity:'.length))
              : busy?.startsWith('progression:durability:') ? Number(busy.slice('progression:durability:'.length)) : null}
            onDelete={(item, location, quantity) => { void deleteInventoryItem(item, location, quantity) }}
            onEdit={status?.legacyAdapter ? undefined : editInventoryItem}
          />
{itemView === 'Character Inventory' && <SoloWeaponAmmoEditor
            weapons={inspection?.rangedWeapons ?? []}
            disabled={!canMutateActiveProfile || gameRunning || busy !== null}
            busy={busy?.startsWith('ammo:') ?? false}
            onSave={(weapon, ammo) => { void setWeaponAmmo(weapon.itemId, weapon.displayName, ammo) }}
          />}
</>}
{itemView === "Give & repair" && <>
<div className="space-y-3">{SOLO_ITEM_TOOLS.map(choice => <CharacterActionRow key={choice.id}
  label={choice.label} buttonLabel={choice.label} icon={choice.icon} open={itemTool === choice.id}
  requirement={gameRunning ? 'Close Dune' : 'Game closed'}
  onToggle={() => setItemTool(current => current === choice.id ? null : choice.id)}>
  <div className="space-y-3">
{itemTool === 'repair' && <section className="space-y-3"><button className="btn-secondary" disabled={!canMutateActiveProfile || gameRunning || busy !== null} onClick={() => void repairEquipment()}>Repair all carried equipment</button>
<div className="flex flex-wrap gap-2 items-center">
            <label htmlFor="solo-repair-container">Repair a storage container</label>
            <select id="solo-repair-container" value={repairContainer} disabled={!canMutateActiveProfile || gameRunning || busy !== null} onChange={event => setRepairContainer(event.target.value)}>
              <option value="">Select a container</option>
              {(inspection?.inventories ?? []).filter(inv => inv.kind === 'storage' || inv.kind === 'developer-storage').map(inv => <option key={inv.key} value={inv.key}>{inv.label} ({inv.itemRows} items)</option>)}
            </select>
            <button className="btn-secondary" disabled={!repairContainer || !canMutateActiveProfile || gameRunning || busy !== null} onClick={() => void repairEquipment(repairContainer)}>Repair contents</button>
          </div></section>}
{itemTool === 'water' && <div>
<div className="card p-5">
            <div className="flex items-start justify-between gap-4 mb-4">
              <div>
                <h2 className="font-semibold flex items-center gap-2">
                  <Icon name="Droplets" size={16} /> Character fillables
                </h2>
                <p className="text-sm text-text-muted mt-1">
                  Fill carried water containers to their exact stored or verified capacity.
                </p>
              </div>
              <StatusPill ok={!gameRunning}>
                {gameRunning ? 'Close game to write' : 'Offline writes available'}
              </StatusPill>
            </div>
            {(inspection?.fillables.length ?? 0) === 0 ? (
              <p className="text-sm text-text-muted">
                No refillable water container was found in the connected character inventory. After adding a Literjon, Dewpack, or Decajon, click Refresh.
              </p>
            ) : (
              <div className="space-y-2">
                {inspection!.fillables.map(item => (
                  <div key={item.itemId} className="rounded border border-border bg-surface-2/50 px-3 py-3 flex items-center justify-between gap-4">
                    <div>
                      <div className="font-medium text-sm">{item.label}</div>
                      <div className="text-xs text-text-muted">
                        {item.currentAmount.toLocaleString()} / {item.capacity.toLocaleString()} mL
                      </div>
                    </div>
                    <button
                      className={`btn-primary shrink-0 ${SOLO_DISABLED_PRIMARY_CLASS}`}
                      disabled={!canMutateActiveProfile || gameRunning || item.currentAmount >= item.capacity}
                      onClick={() => void fillWaterContainer(item.itemId, item.label, item.capacity)}
                    >
                      <Icon name={busy === `fill:${item.itemId}` ? 'LoaderCircle' : 'Droplet'} size={14} className={busy === `fill:${item.itemId}` ? 'animate-spin' : ''} />
                      Fill to capacity
                    </button>
                  </div>
                ))}
              </div>
            )}
          </div>
</div>}
{itemTool === 'give-item' && <>
  {itemDelivery}
  <p className="text-xs text-text-dim italic mb-3 leading-relaxed">Close Dune before giving items to the selected inventory.</p>
  <GiveItemForm busy={busy === 'give-items'} disabled={!canMutateActiveProfile || gameRunning || !inventoryDestination}
    submitLabel="Give Item" playerOnline={false} showOverflow={false} maxQuantity={100000}
    onSubmit={(templateId, quantity, quality, _overflow, augments, name) =>
      giveSoloItems([{ templateId, quantity, quality, augments }], quantity + ' × ' + name)
    }
    onSubmitTierSet={(templateId, quantity) =>
      giveSoloItems([0, 1, 2, 3, 4, 5].map(quality => ({ templateId, quantity, quality })), 'Grade 0–5 items')
    } />
</>}
{itemTool === 'give-package' && <>
            {itemDelivery}
            <GivePackageForm
              busy={busy !== null}
              giveDisabled={!canMutateActiveProfile || gameRunning}
              targetLabel="selected Solo inventory"
              showOverflow={false}
              onGive={(items, packageName) => {
                void giveSoloItems(
                  buildSoloPackageGrant(items),
                  `${packageName} package`,
                )
              }}
            />
</>}
{itemTool === 'augments' && <div>
<div className="card p-5 xl:col-span-2">
              <h3 className="font-semibold mb-1">Max Augment Attributes</h3>
              <p className="text-xs text-text-muted">If you only have a schematic, learn it and craft the augment first. This maximizes existing non-zero rolls on carried augments. Developer Storage is excluded.</p>
              <div className="rounded border border-warning/30 bg-warning/5 p-3 mt-4 text-xs text-text-muted">
                Close the game fully; DST retains the current save before writing. Relog after the action.
              </div>
              <button
                className={`btn-primary w-full mt-4 justify-center ${SOLO_DISABLED_PRIMARY_CLASS}`}
                disabled={!canMutateActiveProfile || gameRunning}
                onClick={() => void maxAugmentAttributes()}
              >
                <Icon name={busy === 'max-augments' ? 'LoaderCircle' : 'Sparkles'} size={14} className={busy === 'max-augments' ? 'animate-spin' : ''} />
                Max carried augment attributes
              </button>
            </div>
</div>}
  </div>
</CharacterActionRow>)}</div>
</>}
{itemView === "Appearance" && <>
<div className="grid grid-cols-1 xl:grid-cols-2 gap-4">
<SoloCosmeticGrantCard
              onGrantSummary={summary=>setNotice({kind:summary.incomplete?'err':'ok',text:summary.message})}
              busy={busy === 'give-items'}
              ownership={statusState.data?.cosmeticOwnership}
              onBulkGrant={async (kind, label) => {
                setBusy('give-items')
                setNotice(null)
                try {
                  const result = await grantSoloUnlocks(kind, statusState.data?.profileToken ?? '')
                  setNotice({ kind: 'ok', text: `${label}: ${result.submitted} tokens saved for next login; ${result.skipped} already saved or held.${result.remaining ? ` ${result.remaining} remain: log in to process tokens, exit, and grant again after freeing backpack slots.` : ''}${result.safetyBackup ? ` Recovery snapshot available in Backups.` : ''}` })
                  await Promise.all([statusState.refresh(), runtimeState.refresh(), backupsState.refresh()])
                } catch (error) {
                  setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) })
                } finally { setBusy(null) }
              }}
              disabled={
                !canMutateActiveProfile
                || gameRunning
                || !inspection?.inventories.some(inventory => inventory.kind === 'backpack')
              }
              onGrant={async (templateId, label, entry) => {
                if (entry?.grant_method === 'character') {
                  setBusy('give-items'); setNotice(null)
                  try {
                    await grantSoloReviewedCustomization(statusState.data?.profileToken ?? '', entry.customization_id || templateId)
                    setNotice({kind:'ok',text:`${label} saved to this character.`})
                    await Promise.all([statusState.refresh(), backupsState.refresh()])
                    return true
                  } catch (error) { setNotice({kind:'err',text:error instanceof Error ? error.message : String(error)}); throw error }
                  finally { setBusy(null) }
                }
                const grant = buildSoloCosmeticGrant(templateId, inspection?.inventories ?? [])
                return await giveSoloItems(
                  grant.items,
                  label,
                  grant.destination,
                  'Solo backpack',
                  true,
                )
              }}
            />
<div className="grid grid-cols-1 xl:grid-cols-3 gap-3 xl:col-span-2">
            {[
              { id: 'ObservedCharacterSwatches', label: 'Character Swatches (311)' },
              { id: 'ObservedGearAppearances', label: 'Gear Appearances (401)' },
              { id: 'ObservedSchematicRecipes', label: 'Schematic Recipes' },
              { id: 'MaxAugmentationSchematics', label: 'Augmentation Schematics — Max Level' },
            ].map(choice => <button key={choice.id} className="btn-primary w-full flex-col gap-1 py-3 justify-center text-center whitespace-normal" disabled={!canMutateActiveProfile || gameRunning || !!busy}
              onClick={async () => {
                if (!window.confirm(`Grant the reviewed ${choice.label}? A safety backup will be created.${choice.id === 'ObservedSchematicRecipes' ? ' Only missing or exhausted recipes are granted; recipes with uses remaining and unlimited unlocks are preserved.' : choice.id === 'MaxAugmentationSchematics' ? ' This grants another use of every mapped augmentation at its highest supported level.' : ''}\n\n${COSMETIC_LICENSE_NOTICE}`)) return
                setBusy('reviewed-customization')
                setNotice(null)
                try {
                  await grantSoloReviewedCustomization(statusState.data?.profileToken ?? '', choice.id)
                  setNotice({ kind: 'ok', text: `${choice.label} saved. ${choice.id === 'ObservedSchematicRecipes' || choice.id === 'MaxAugmentationSchematics' ? 'Open the game and check Research and your crafting recipes.' : 'Open the game and select the appearance or swatch in the customization menu.'}` })
                  await Promise.all([statusState.refresh(), backupsState.refresh()])
                } catch (error) { setNotice({ kind: 'err', text: error instanceof Error ? error.message : String(error) }) }
                finally { setBusy(null) }
              }}>
              Grant All {choice.label} (experimental)
              <span className="block text-xs font-normal">{statusState.data?.cosmeticOwnership?.reviewedCounts?.[choice.id]
                ? `${statusState.data.cosmeticOwnership.reviewedCounts[choice.id].owned}/${statusState.data.cosmeticOwnership.reviewedCounts[choice.id].total} owned · ${statusState.data.cosmeticOwnership.reviewedCounts[choice.id].remaining} missing · ${statusState.data.cosmeticOwnership.reviewedCounts[choice.id].reissuable ?? 0} to reissue`
                : 'Character counts unavailable'}</span>
            </button>)}
            </div>
</div>
</>}
{itemView === "Blueprints" && <>
<div className="grid grid-cols-1 xl:grid-cols-2 gap-4">
<section aria-labelledby="solo-blueprint-export-heading" className="card p-5 xl:col-span-2">
              <div className="mb-1 flex flex-wrap items-center justify-between gap-2">
                <h3 id="solo-blueprint-export-heading" className="flex items-center gap-2 font-semibold">
                  <Icon name="Download" size={15} /> Export Base Blueprint
                </h3>
                <button type="button" className="btn-secondary"
                  disabled={!selectionMatchesActive || blueprintsState.loading || busy !== null}
                  onClick={() => { void blueprintsState.refresh() }}>
                  <Icon name="RefreshCw" size={14} className={blueprintsState.loading ? 'animate-spin' : ''} /> Refresh blueprints
                </button>
              </div>
              <p className="text-xs text-text-muted mb-4">
                Download a saved Solo solido as portable DST JSON for backup or transfer.
              </p>
              <div className="mb-4"><DuneBaseBuilderCard /></div>
              {savedBlueprints.length === 0 ? (
                <div className="rounded border border-border bg-surface-2/50 p-3 text-xs text-text-muted">
                  {blueprintsState.loading
                    ? 'Reading saved blueprints…'
                    : 'No saved base blueprints in this Solo profile.'}
                </div>
              ) : (
                <div className="space-y-2">
                  {savedBlueprints.map(saved => (
                    <div key={saved.id} className="flex items-center gap-3 rounded border border-border bg-surface-2/40 px-3 py-2">
                      <div className="min-w-0 flex-1">
                        <div className="font-medium text-text truncate">{saved.name || `Blueprint ${saved.id}`}</div>
                        <div className="text-xs text-text-muted">
                          {saved.instances} pieces · {saved.placeables} placeables · {saved.pentashields} pentashields
                        </div>
                      </div>
                      <button
                        className="btn-secondary shrink-0"
                        disabled={!selectionMatchesActive || !blueprintsMatchActiveProfile || busy === `export-blueprint-${saved.id}`}
                        onClick={() => void exportSavedBlueprint(saved)}
                      >
                        <Icon name={busy === `export-blueprint-${saved.id}` ? 'LoaderCircle' : 'Download'} size={14} className={busy === `export-blueprint-${saved.id}` ? 'animate-spin' : ''} />
                        Export
                      </button>
                    </div>
                  ))}
                </div>
              )}
              {blueprintsState.error && (
                <div className="rounded border border-danger/30 bg-danger/5 p-3 mt-3 text-xs text-danger">
                  {blueprintsState.error}
                </div>
              )}
            </section>
<div className="card p-5 xl:col-span-2">
              <h3 className="font-semibold mb-1 flex items-center gap-2">
                <Icon name="ScrollText" size={15} /> Import Base Blueprint
              </h3>
              <a className="btn-secondary inline-flex items-center gap-2 mb-3" href="https://dune.layout.tools/" target="_blank" rel="noopener noreferrer">
                <Icon name="ExternalLink" size={15} /> Blueprint Designer
              </a>
              <p className="text-xs text-text-muted mb-4">
                Import a DST blueprint or downloaded Live Map base layout into the connected Retail Solo save. DST retains the current save and verifies the result.
              </p>
              <label htmlFor="solo-blueprint-file" className="block text-[11px] uppercase tracking-wider text-text-dim mb-1">
                Blueprint file (.json)
              </label>
              <BlueprintFileInput key={blueprintInputKey} id="solo-blueprint-file"
                disabled={!canMutateActiveProfile || gameRunning} maxBytes={20 * 1024 * 1024}
                fileName={blueprintFileName} onFile={chooseBlueprintFile} onError={message => {
                  setBlueprint(null); setBlueprintFileName(''); setBlueprintError(message)
                }} />
              {blueprint && (
                <div className="rounded border border-success/30 bg-success/5 p-3 mt-3 text-xs text-text-muted">
                  <div className="font-medium text-text">{blueprint.name || 'Unnamed blueprint'}</div>
                  <div>{blueprintFileName}</div>
                  <div className="mt-1">
                    {blueprint.instances.length} pieces · {blueprint.placeables.length} placeables · {blueprint.pentashields.length} pentashields
                  </div>
                </div>
              )}
              {blueprintError && (
                <div className="rounded border border-danger/30 bg-danger/5 p-3 mt-3 text-xs text-danger">
                  {blueprintError}
                </div>
              )}
              <div className="rounded border border-warning/30 bg-warning/5 p-3 mt-4 text-xs text-text-muted">
                Close Dune: Awakening fully before importing. Choose a DST blueprint or a downloaded Live Map base layout.
              </div>
              <button
                className={`btn-primary w-full mt-4 justify-center ${SOLO_DISABLED_PRIMARY_CLASS}`}
                disabled={!canMutateActiveProfile || gameRunning || !blueprint}
                onClick={() => void importBlueprint()}
              >
                <Icon name={busy === 'import-blueprint' ? 'LoaderCircle' : 'Upload'} size={14} className={busy === 'import-blueprint' ? 'animate-spin' : ''} />
                Import blueprint
              </button>
            </div>
</div>
</>}
{itemView === "Vehicles" && <>
<div className="grid grid-cols-1 xl:grid-cols-2 gap-4">
<div className="card p-5">
              <h3 className="font-semibold mb-1">Give Vehicle Kit</h3>
              <p className="text-xs text-text-muted mb-4">
                Delivers the canonical parts, unique modules, fuel cells, and repair torch for Retail Solo.
              </p>
              <label>
                <span className="text-xs text-text-muted">Vehicle</span>
                <select
                  className={`${SOLO_INPUT_CLASS} mt-1`}
                  style={{ colorScheme: 'inherit' }}
                  value={vehicleKitId}
                  onChange={event => setVehicleKitId(event.target.value)}
                  disabled={!canMutateActiveProfile || gameRunning}
                >
                  <option value="">Choose a vehicle...</option>
                  {(vehicleKits?.vehicles ?? [])
                    .filter(vehicle => vehicle.kit.length > 0)
                    .map(vehicle => (
                      <option key={vehicle.id} value={vehicle.id}>{vehicle.label}</option>
                    ))}
                </select>
              </label>
              <div className="rounded border border-border bg-surface-2/50 p-3 mt-4 text-xs text-text-muted">
                Kit contents come from DST's versioned vehicle catalog. Each non-stackable part needs a free slot; DST checks current contents before writing. If the package is not delivered, check the selected destination's free slots and volume.
              </div>
              <button
                className={`btn-primary w-full mt-4 justify-center ${SOLO_DISABLED_PRIMARY_CLASS}`}
                disabled={!canMutateActiveProfile || gameRunning || !vehicleKitId}
                onClick={() => void giveVehicleKit()}
              >
                <Icon name={busy === 'give-items' ? 'LoaderCircle' : 'Truck'} size={14} className={busy === 'give-items' ? 'animate-spin' : ''} />
                Give vehicle kit
              </button>
            </div>
<SoloRegisTanks connectionToken={`${activeProfileToken}:${connectionRevision}`} />
</div>
</>}
</div>
      )}
{tab === 'character' && characterHome === 'Progression' && (
        <div className="space-y-4">
<div className="rounded-lg border border-warning/30 bg-warning/5 px-4 py-3 text-sm flex items-start gap-2">
            <Icon name="ShieldAlert" size={15} className="text-warning mt-0.5 shrink-0" />
            <span>
              Retail Solo progression actions require the game to be fully closed. Recovery snapshots protect changes; optional backup management archives older copies.
            </span>
          </div>
{progressionView === "Specializations" && <>
<div className="space-y-4">
<SoloCharacterXp disabled={!canMutateActiveProfile || gameRunning || !!busy}
            currentXp={inspection?.progression.characterXp}
            onRun={(action, amount) => void runProgressionAction('character-xp', 'Solo character XP change', token => setSoloCharacterXp(action, amount, token))} />
<SoloSpecializationEditor
            key={`${activeProfileToken}:${inspection?.progression.specializations.map(track => `${track.trackType}:${track.level}`).join(',')}`}
            tracks={inspection?.progression.specializations ?? []}
            legacyAdapter={status?.legacyAdapter}
            disabled={!canMutateActiveProfile || gameRunning || !!busy}
            onSet={(track, level) => void runProgressionAction('set-specialization', `Set ${track} to level ${level} (existing rewards stay unlocked; journey triggers are not replayed)`, token => setSoloSpecialization(track, level, token))}
            onResetRewards={track => void runProgressionAction('reset-specialization-rewards', `Reset ${track} reward claims so they can be purchased again in-game. Keep its level and XP. Remove its claimed skill-point bonus from unspent points; respec first if needed. No journey objectives are completed by this action`, token => resetSoloSpecializationRewards(track, token))}
          />
<ProgressionActionCard
              icon="Medal"
              title="Max specializations"
              description="Set all five specialization tracks to level 100 and grant their rewards and skill points."
              status={`${countMaxSoloSpecializations(inspection?.progression.specializations ?? [], status?.legacyAdapter ?? false)}/5 tracks at 100 · ${inspection?.progression.purchasedRewards ?? 0}${inspection?.progression.availableRewards == null ? '' : `/${inspection.progression.availableRewards}`} unlocked rewards`}
              busy={busy === 'progression:specializations'}
              disabled={!canMutateActiveProfile || gameRunning}
              onRun={() => void runProgressionAction(
                'specializations',
                'Max all Solo specializations',
                maxSoloSpecializations,
              )}
            />
</div>
</>}
{progressionView === 'Journey' && <JourneyNodesBrowser
  key={journeyToken}
  nodes={selectionMatchesActive && soloJourneyState.data?.profileToken === journeyToken ? soloJourneyState.data.nodes : []}
  loading={selectionMatchesActive && !!journeyToken && soloJourneyState.loading}
  err={selectionMatchesActive ? soloJourneyState.error : null}
  emptyMessage="No journey nodes recorded for this character yet."
  actions={<button type="button" className="btn-secondary shrink-0 text-xs"
    aria-label="Reset to Post-NPE (keep skills & points)"
    title="Replay after the tutorial, keep learned skills and point balances, and return to Griffin’s Reach"
    disabled={!canMutateActiveProfile || gameRunning || !!busy}
    onClick={() => void runProgressionAction('reset-post-npe', 'Reset to post-NPE', resetSoloPostNpe)}>
    <Icon name="RefreshCw" size={12} /> {busy === 'progression:reset-post-npe' ? 'Resetting…' : 'Reset to Post-NPE'}
  </button>} />}
{progressionView === "Unlocks & rewards" && <>
<div className="space-y-2">{SOLO_UNLOCK_TOOLS.map(tool => <CharacterActionRow key={tool.id}
  label={tool.label} buttonLabel={tool.label} icon={tool.icon} open={unlockTool === tool.id}
  requirement={gameRunning ? 'Close Dune' : 'Game closed'}
  onToggle={() => setUnlockTool(current => current === tool.id ? null : tool.id)}>
{tool.id === 'story' && renderSoloJourney('story')}
{tool.id === 'tutorials' && renderSoloJourney('tutorial')}
{tool.id === 'codex' && <>
{activeProfileToken && selectionMatchesActive && <div>
            <CodexOwnership key={activeProfileToken} profileToken={activeProfileToken}
              grant={{ path: '/api/solo/codex/grant', body: { expectedProfileToken: activeProfileToken },
                disabled: !canMutateActiveProfile || gameRunning, reason: 'Close Dune before granting codex fragments.' }}
              path={`/api/solo/codex?profile=${encodeURIComponent(activeProfileToken)}`} />
          </div>}
{(!activeProfileToken || !selectionMatchesActive) && <p className="text-sm text-text-muted">Connect and validate a Solo profile to inspect its codex.</p>}
</>}
{tool.id === 'faction' && <div>
<SoloFactionProgression key={statusState.data?.profileToken} disabled={!canMutateActiveProfile || gameRunning || !!busy}
            onComplete={(faction, includeContracts, ending) => void runProgressionAction('faction', 'Complete faction journeys', token => unlockSoloMainQuest(`faction_${faction}_complete`, token, includeContracts, ending))}
            onRun={(faction, action, amount) => void runProgressionAction('faction', 'Solo faction change', token => setSoloFactionProgression(faction, action, amount, token))} />
</div>}
{tool.id === 'stations' && <div>
<div className="card p-5 flex flex-col">
              <h2 className="font-semibold">Testing Stations</h2>
              <p className="text-sm text-text-muted mt-1 mb-3">Unlock selectable difficulties by recording completion progress. Choose your difficulty in-game; faction requirements still apply. Existing higher progress is preserved. Close Dune before applying.</p>
              <label htmlFor="solo-testing-station" className="text-sm">Station</label>
              <select id="solo-testing-station" className={`${SOLO_INPUT_CLASS} mt-1 mb-3`} value={testingStation} onChange={event => setTestingStation(event.target.value)} disabled={!canMutateActiveProfile || gameRunning || !!busy}>
                <option value="all">All seven dungeons</option>
                <option value="DA_Dgn_024_Darkness">Station 24 — Darkness</option>
                <option value="DA_Dgn_089_Radiation">Station 89 — Radiation</option>
                <option value="DA_Dgn_136_Fire">Station 136 — Fire</option>
                <option value="DA_Dgn_152_Electric">Station 152 — Electric</option>
                <option value="DA_Dgn_195_Poison">Station 195 — Poison</option>
                <option value="DA_Dgn_Pit">The Quarry</option>
                <option value="DA_Dgn_Facility">The Facility</option>
              </select>
              <label htmlFor="solo-challenge-level" className="text-sm">Challenge level</label>
              <input id="solo-challenge-level" className={`${SOLO_INPUT_CLASS} mt-1 mb-3`} type="number" min={1} max={999} step={1} value={soloChallengeLevel || ''} onChange={event => setSoloChallengeLevel(Number(event.target.value))} disabled={!canMutateActiveProfile || gameRunning || !!busy} />
              <button className={`btn-primary ${SOLO_DISABLED_PRIMARY_CLASS}`} disabled={!canMutateActiveProfile || gameRunning || !!busy || !validSoloChallengeLevel} onClick={() => void runProgressionAction('testing-stations', 'Unlock Solo Testing Stations', token => unlockSoloTestingStations(testingStation, token, soloChallengeLevel))}>
                {busy === 'progression:testing-stations' ? 'Applying...' : 'Unlock difficulties'}
              </button>
            </div>
</div>}
{tool.id === 'trainers' && <div className="space-y-3">
  <p className="text-xs text-text-muted">Complete a trainer’s contracts and unlock their skill tree. Takes effect on next launch.</p>
  <TrainerUnlockList trainers={SOLO_TRAINERS} busy={busy === 'progression:trainer'}
    disabled={!canMutateActiveProfile || gameRunning}
    onUnlock={(job, name) => void runProgressionAction('trainer', 'Unlock ' + name + ' training', token => unlockSoloTrainer(job, token))} />
<ProgressionActionCard
              icon="Sparkles"
              title="Enable all skills"
              description="Unlock all five trainers and raise 143 approved skills to value 7. Leave Bindu Sprint and Voice Ignore learnable, preserve unknown Solo keys, keep at least 20 unspent points, and raise Intel to 100."
              status={inspection ? `${Math.max(0, inspection.progression.totalSkillPoints - inspection.progression.unspentSkillPoints)} skill points spent · ${inspection.progression.unspentSkillPoints} unspent · ${inspection.progression.skillsAtSeven}/143 skills at level 7 · ${inspection.progression.intel} Intel` : 'Connect and inspect a Solo save to read skill totals.'}
              busy={busy === 'progression:skills'}
              disabled={!canMutateActiveProfile || gameRunning}
              onRun={() => void runProgressionAction(
                'skills',
                'Enable all approved Solo skills',
                enableSoloAllSkills,
              )}
            />
</div>}
{tool.id === 'points' && <div>
<div className="card p-5 flex flex-col">
              <div className="w-9 h-9 rounded-lg bg-accent/10 border border-accent/25 flex items-center justify-center text-accent-bright mb-3">
                <Icon name="Gauge" size={17} />
              </div>
              <h2 className="font-semibold">Progression points</h2>
              <p className="text-sm text-text-muted mt-1">
                Read the current balances and set exact unspent skill-point and Intel amounts without changing learned skills.
              </p>
              <div className="grid grid-cols-1 sm:grid-cols-2 gap-3 mt-4">
                <label>
                  <span className="text-xs text-text-muted">Unspent skill points</span>
                  <input
                    type="number"
                    min={0}
                    max={2_000_000_000}
                    step={1}
                    className={`${SOLO_INPUT_CLASS} mt-1`}
                    value={skillPointsDraft}
                    onChange={event => setSkillPointsDraft(Number(event.target.value))}
                    disabled={!canMutateActiveProfile || gameRunning}
                  />
                </label>
                <label>
                  <span className="text-xs text-text-muted">Intel points</span>
                  <input
                    type="number"
                    min={0}
                    max={2_000_000_000}
                    step={1}
                    className={`${SOLO_INPUT_CLASS} mt-1`}
                    value={intelDraft}
                    onChange={event => setIntelDraft(Number(event.target.value))}
                    disabled={!canMutateActiveProfile || gameRunning}
                  />
                </label>
              </div>
              <div className="rounded border border-border bg-surface-2/50 px-3 py-2 text-xs text-text-muted mt-4">
                Current: {(inspection?.progression.unspentSkillPoints ?? 0).toLocaleString()} unspent · {(inspection?.progression.intel ?? 0).toLocaleString()} Intel
              </div>
              <button
                className={`btn-primary w-full justify-center mt-4 ${SOLO_DISABLED_PRIMARY_CLASS}`}
                disabled={
                  !canMutateActiveProfile
                  || gameRunning
                  || (
                    skillPointsDraft === (inspection?.progression.unspentSkillPoints ?? 0)
                    && intelDraft === (inspection?.progression.intel ?? 0)
                  )
                }
                onClick={() => void saveProgressionPoints()}
              >
                <Icon name={busy === 'progression:points' ? 'LoaderCircle' : 'Save'} size={14} className={busy === 'progression:points' ? 'animate-spin' : ''} />
                {busy === 'progression:points' ? 'Saving...' : 'Set progression points'}
              </button>
            </div>
</div>}
</CharacterActionRow>)}
</div>
</>}

</div>
      )}
        </div>
        {busy && <div className="player-operation-feedback" data-kind="info" role="status">
          <Icon name="Loader2" size={18} className="animate-spin motion-reduce:animate-none" />
          <span>Working…</span>
        </div>}
        {!busy && notice && <ViewportNotice kind={notice.kind} text={notice.text}
          onDismiss={() => setNotice(null)} />}
      </section>)}


      {tab === 'mods' && <SoloMods connectionToken={`${activeProfileToken}:${connectionRevision}`} />}
      {tab === 'dd-map' && <><SoloLiveMap connectionToken={`${activeProfileToken}:${connectionRevision}`} /><WickMaps embedded solo /></>}
      {tab === 'overview' && (
        <div className="grid grid-cols-1 xl:grid-cols-2 gap-4">
          <div className="card p-5">
            <div className="flex items-center justify-between gap-3 mb-4">
              <h2 className="font-semibold flex items-center gap-2"><Icon name="Activity" size={16} /> Runtime safety</h2>
              <StatusPill ok={!gameRunning}>{gameRunning ? 'Game running - writes locked' : 'Game closed - writes available'}</StatusPill>
            </div>
            <dl className="grid grid-cols-[9rem_1fr] gap-x-3 gap-y-2 text-sm">
              <dt className="text-text-muted">Adapter</dt><dd className="font-mono">{status?.adapter ?? 'retail-auto'}</dd>
              <dt className="text-text-muted">Platform</dt><dd>{status?.platform || runtime?.platform || 'Unknown'}</dd>
              <dt className="text-text-muted">Helper</dt><dd>{(runtime?.helperAvailable ?? status?.helperAvailable) ? 'Available' : 'Missing'}</dd>
              <dt className="text-text-muted">Profiles found</dt><dd>{discoveredProfiles.length}</dd>
              <dt className="text-text-muted">Map seed</dt>
              <dd className="font-mono">{inspection?.mapSeed ?? 'Unavailable'}</dd>
              <dt className="text-text-muted">Process state</dt>
              <dd>{runtime?.processes.length ? runtime.processes.map(process => `${process.name} (${process.pid})`).join(', ') : 'No Dune process detected'}</dd>
            </dl>
          </div>

          <div className="card p-5">
            <div className="flex items-center justify-between gap-3 mb-4">
              <h2 className="font-semibold flex items-center gap-2"><Icon name="Database" size={16} /> Save health</h2>
              <StatusPill ok={inspection?.integrity === 'ok' && inspection?.foreignKeyViolations === 0 && inspection?.characterCount === 1}>
                {inspection ? 'Validated' : 'Unavailable'}
              </StatusPill>
            </div>
            {inspection ? (
              <dl className="grid grid-cols-[9rem_1fr] gap-x-3 gap-y-2 text-sm">
                <dt className="text-text-muted">Wrapper</dt><dd>v{inspection.wrapperVersion}</dd>
                <dt className="text-text-muted">SQLite</dt><dd>{formatBytes(inspection.actualSqliteBytes)}</dd>
                <dt className="text-text-muted">Tables</dt><dd>{inspection.tableCount}</dd>
                <dt className="text-text-muted">Characters</dt><dd>{inspection.characterCount}</dd>
                <dt className="text-text-muted">Integrity</dt><dd>{inspection.integrity}</dd>
                <dt className="text-text-muted">Foreign keys</dt><dd>{inspection.foreignKeyViolations} violation(s)</dd>
                <dt className="text-text-muted">Schema</dt><dd className="font-mono text-xs" title={inspection.schemaFingerprint}>{shortHash(inspection.schemaFingerprint)}</dd>
              </dl>
            ) : (
              <p className="text-sm text-text-muted">{status?.inspectionError || 'Connect a Solo save to inspect it.'}</p>
            )}
          </div>
        </div>
      )}

      {tab === 'settings' && (
        <div className="space-y-4">
          {!connected ? (
            <div className="card p-5 text-sm text-text-muted">Connect a Solo save first.</div>
          ) : settingsState.loading && !settingsState.data ? (
            <div className="card p-5 text-sm text-text-muted">Loading Solo settings...</div>
          ) : (
            <>
              {settingsState.data && <div className="wr-shell">
                <div className="wr-heading flex-wrap" role="region" aria-label="Settings actions">
                  <h2>Solo Settings</h2>
                  <button className="btn-primary" type="button"
                    disabled={!canMutateActiveProfile || gameRunning || settingsReview || !settingEdits}
                    onClick={() => setSettingsReview(true)}>
                    {busy === 'settings' ? 'Applying settings…' : 'Save settings'}{settingEdits > 0 && ' (' + settingEdits + ')'}
                  </button>
                </div>
                <SettingsSections sections={['official', 'advanced', 'tools']} active={settingsSection}
                  disabled={busy !== null || settingsReview} onChange={setSettingsSection} />
                <fieldset disabled={busy !== null || settingsReview} className="min-w-0">
                  <div hidden={settingsSection === 'tools'}>
                    <GameplaySettings key={activeProfileToken} solo world={settingsSection === 'official'}
                      onWorld={world => setSettingsSection(world ? 'official' : 'advanced')} custom={{
                        fields: settingsState.data.entries.filter(e => !SOLO_GAME_FIELDS[e.key] && !extraGameFields.has(e.key) && isSoloSettingVisible(e.key)).map((entry): RetailServerSetting => {
                          const control = getSoloSettingControl(entry.key)
                          const preset = entry.key === 'DifficultyLevel' ? settingsState.data?.difficulty : undefined
                          const value = preset?.value ?? entry.value
                          const editable = !!preset || !SOLO_READ_ONLY_SETTINGS.has(entry.key)
                          return { ...entry, ...preset, value, displayValue: value,
                            label: worldMenu.get(entry.key)?.name ?? entry.key,
                            group: worldMenu.get(entry.key)?.group ?? 'World rules', inverted: false, valid: true, validationError: '',
                            editable, supported: true, readOnly: !editable,
                            type: preset || control.type === 'select' ? 'select' : control.type === 'boolean' ? 'bool'
                              : control.type === 'number' && control.step === 1 ? 'int' : 'float',
                            options: control.type === 'select' ? control.options.map(option => option.value) : [] }
                        }),
                        values: draft, dirty: Object.keys(changedSettings), busy: !canMutateActiveProfile || gameRunning,
                        change: (key, value) => setDraft(previous => ({ ...previous, [key]: value })),
                        refresh: () => void settingsState.refresh(),
                      }} game={{
                        panels: status?.channel === 'FLS_retail' && activeProfileToken ? {
                          crossMapRestore: <CrossMapRestorePanel key={activeProfileToken}
                            soloProfileToken={activeProfileToken} vmRunning={canMutateActiveProfile && !gameRunning} />,
                        } : undefined,
                        schema: [
                          ...extraGameGroups,
                          ...settingsState.data.entries.flatMap(entry => {
                            const spec = SOLO_GAME_FIELDS[entry.key]
                            if (!spec) return []
                            const { category, ...field } = spec
                            return [{ category, fields: [{ ...field, key: entry.key, file: 'game' as const,
                              default: entry.key === BACKUP_MAPS_KEY && entry.present ? '' : field.default }] }]
                          }),
                          ...(consoleSettingsState.data?.entries ?? []).map(entry => ({
                            category: entry.category || (entry.key.startsWith('Vehicle.') || entry.key.startsWith('dw.Vehicle') ? 'Vehicles'
                              : entry.key === 'Hydration.SunExposureEnabled' ? 'Hydration'
                                : entry.key === 'Dune.DisableShieldOnShooting' ? 'Combat & Shields' : 'Building'),
                            fields: [{ section: 'ConsoleVariables', key: entry.key, file: 'engine' as const, label: entry.label,
                              type: entry.type, default: entry.default, help: entry.help, min: entry.min ?? undefined, max: entry.max ?? undefined }],
                          })),
                        ],
                        values: { ...draft, ...consoleDraft },
                        originals: Object.fromEntries([...settingsState.data.entries, ...(consoleSettingsState.data?.entries ?? [])]
                          .map(entry => [entry.key, entry.value])),
                        dirty: [...Object.keys(changedSettings), ...Object.keys(changedConsoleSettings)],
                        ready: canMutateActiveProfile && !gameRunning, error: consoleSettingsState.error,
                        change: (key, value) => {
                          const setter = SOLO_GAME_FIELDS[key] || extraGameFields.has(key) ? setDraft : setConsoleDraft
                          setter(previous => ({ ...previous, [key]: value }))
                        },
                        complex: () => null, refresh: () => void consoleSettingsState.refresh(),
                      }} />
                  </div>
                  <div hidden={settingsSection !== 'tools'}>
                    <SettingsTools label="Specialized Controls" items={[{
                      name: 'Blueprint building', hint: 'Manage instant blueprint placement.', icon: 'Wrench', panel: <>
                {blueprintSettingsState.error ? (
                  <div className="text-sm text-danger">
                    {blueprintSettingsState.error}
                    <button className="btn-secondary ml-3" onClick={() => void blueprintSettingsState.refresh()}>Retry</button>
                  </div>
                ) : !blueprintSettingsState.data ? (
                  <div className="text-sm text-text-muted">Loading blueprint settings...</div>
                ) : !blueprintSettingsState.data.supported ? (
                  <div className="text-sm text-text-muted">{status?.channel === 'Xbox' ? 'Xbox settings are unavailable in this preview while save synchronization is being tested.' : 'These controls require a verified Retail Solo profile.'}</div>
                ) : (
                  <div className="space-y-3">
                    <p className="text-sm text-text-muted">Set blueprint piece build timers to zero. Your previous settings are saved for restoration. Close Dune: Awakening before making changes.</p>
                    <div className="text-sm">Instant build settings: {blueprintSettingsState.data.enabled ? 'Enabled' : 'Not enabled'}</div>
                    {blueprintSettingsState.data.conflict && <p className="text-sm text-warning">Blueprint settings changed outside DST. Restore previous settings will restore the saved blueprint timers and preserve unrelated settings. The current file is backed up first.</p>}
                    <button className="btn-primary" disabled={!!busy || gameRunning || !selectionMatchesActive}
                      onClick={() => void changeBlueprintSettings(!blueprintSettingsState.data?.canRestore)}>
                      {busy === 'blueprint-settings' ? 'Saving...' : blueprintSettingsState.data.canRestore ? 'Restore previous settings' : 'Enable instant build'}
                    </button>
                  </div>
                )}
                      </>,
                    }]} />
                  </div>
                </fieldset>
              </div>}
              {settingsReview && <ConfirmationModal title="Review Solo settings"
                description="DST will save these settings for your next Solo launch. Close Dune before saving."
                confirmLabel="Save settings" onCancel={() => setSettingsReview(false)}
                onConfirm={() => { setSettingsReview(false); void saveSettings() }}>
                <div className="space-y-3 text-sm">
                  {Object.entries({ ...changedSettings, ...changedConsoleSettings }).map(([key, value]) => {
                    const engine = (consoleSettingsState.data?.entries ?? []).find(entry => entry.key === key)
                    const previous = engine?.value ?? settingsState.data?.entries.find(entry => entry.key === key)?.value
                    return <div key={key} className="border-b border-border pb-2">
                      <strong>{worldMenu.get(key)?.name ?? SOLO_GAME_FIELDS[key]?.label ?? extraGameFields.get(key)?.label ?? engine?.label ?? key}</strong>
                      <div className="text-xs text-text-muted">{engine ? 'Engine.ini' : SOLO_GAME_FIELDS[key] || extraGameFields.has(key) ? 'Game.ini' : 'ServerCustomSettings.ini'}</div>
                      <div className="break-all font-mono text-xs">{previous || '(unset)'} → {value || '(unset)'}</div>
                    </div>
                  })}
                </div>
              </ConfirmationModal>}
            </>
          )}
        </div>
      )}

      {tab === 'backups' && (
        <div className="space-y-4">
        <SoloBackupSettings profileToken={activeProfileToken} disabled={!selectionMatchesActive || !!busy} onSaved={async () => { await Promise.all([backupsState.refresh(), statusState.refresh()]); setBackupPage(0) }} />
        <div className="card p-5">
          <div className="flex items-start justify-between gap-4 mb-4">
            <div>
              <h2 className="font-semibold flex items-center gap-2"><Icon name="ArchiveRestore" size={16} /> Retained save backups</h2>
              <p className="text-sm text-text-muted mt-1">Restore keeps a backup of your current save.</p>
              <p className="text-sm text-text-muted mt-1">These backups contain the save database. Restoring one keeps your current cloud custom settings and device overrides.</p>
              {allBackups.some(backup => !backup.characterName) && <p className="mt-1 text-sm text-text-muted">Older or imported backups may have no character name recorded. You can still validate and restore them.</p>}
            </div>
            <div className="flex items-center gap-2 shrink-0 flex-wrap">
              <button type="button" className="btn-secondary" disabled={!canMutateActiveProfile || gameRunning || !!busy} onClick={() => void browseBackupFile()}><Icon name="FolderOpen" size={14} /> Browse backup file…</button>
              {backupView === 'local' && <button
                className="btn-secondary"
                disabled={!canMutateActiveProfile || selectedBackupPaths.size === 0}
                onClick={() => void deleteSelectedBackups()}
              >
                <Icon name={busy === 'delete-selected' ? 'LoaderCircle' : 'Trash2'} size={14} className={busy === 'delete-selected' ? 'animate-spin' : ''} />
                Delete selected ({selectedBackupPaths.size})
              </button>}
              <button className={`btn-primary ${SOLO_DISABLED_PRIMARY_CLASS}`} onClick={() => void createBackup()} disabled={!selectionMatchesActive || busy !== null}>
                <Icon name={busy === 'backup' ? 'LoaderCircle' : 'Archive'} size={14} className={busy === 'backup' ? 'animate-spin' : ''} />
                Create backup
              </button>
            </div>
          </div>
          <div className="flex gap-2 mb-4" role="group" aria-label="Backup locations">
            <button type="button" className={backupView === 'local' ? 'btn-primary' : 'btn-secondary'} aria-pressed={backupView === 'local'} onClick={() => { setBackupView('local'); setBackupPage(0); setSelectedBackupPaths(new Set()) }}>Local ({localBackups.length})</button>
            <button type="button" className={backupView === 'archive' ? 'btn-primary' : 'btn-secondary'} aria-pressed={backupView === 'archive'} onClick={() => { setBackupView('archive'); setBackupPage(0); setSelectedBackupPaths(new Set()) }}>Archive ({archivedBackups.length})</button>
          </div>
          <div className="flex gap-3 flex-wrap mb-4">
            <input aria-label="Search backups" className="min-w-0 flex-1 rounded-lg border border-border bg-surface-2 px-3 py-2" placeholder="Find a backup by date or name…" value={backupSearch} onChange={event => { setBackupSearch(event.target.value); setBackupPage(0) }} />
            <select aria-label="Backup order" className="rounded-lg border border-border bg-surface-2 px-3 py-2" value={backupSort} onChange={event => { setBackupSort(event.target.value as typeof backupSort); setBackupPage(0) }}><option value="newest">Newest first</option><option value="oldest">Oldest first</option><option value="largest">Largest first</option><option value="smallest">Smallest first</option><option value="name">Name (A→Z)</option></select>
          </div>
          {backupsState.data?.archiveUnavailable && <p role="alert" className="text-sm text-warning mb-4">An archive folder is unavailable. Local backups are being preserved.</p>}
          {backupView === 'archive' && <p className="text-sm text-text-muted mb-4">Archived backups are preserved. Choose Restore to load an older save.</p>}

          {backupCount > 0 && <nav aria-label="Solo backup pages" className="flex items-center gap-3 flex-wrap mb-4 text-sm">
            <span className="text-text-muted">Showing {currentBackupPage * 25 + 1}–{Math.min((currentBackupPage + 1) * 25, backupCount)} of {backupCount}</span>
            <button type="button" className="btn-secondary" disabled={currentBackupPage === 0} onClick={() => setBackupPage(currentBackupPage - 1)}>Previous page</button>
            <span>Page {currentBackupPage + 1} of {backupPageCount}</span>
            <button type="button" className="btn-secondary" disabled={currentBackupPage + 1 >= backupPageCount} onClick={() => setBackupPage(currentBackupPage + 1)}>Next page</button>
          </nav>}
          {backupCount === 0 ? (
            <p className="text-sm text-text-muted">{backupView === 'archive' ? 'No archived backups are available. You can also browse for an older backup file.' : 'No Solo backups created by DST yet.'}</p>
          ) : (
            <div>
              {backupView === 'local' && <div className="flex items-center gap-3 pb-3 border-b border-border text-xs text-text-muted">
                <button
                  className="btn-secondary py-1 px-2"
                  disabled={!canMutateActiveProfile}
                  onClick={() => setSelectedBackupPaths(new Set(
                    [...selectedBackupPaths, ...visibleBackups.map(backup => backup.relativePath)],
                  ))}
                >
                  Select this page
                </button>
                <button
                  className="btn-secondary py-1 px-2"
                  disabled={!canMutateActiveProfile || selectedBackupPaths.size === 0}
                  onClick={() => setSelectedBackupPaths(new Set())}
                >
                  Clear
                </button>
                <span>{selectedBackupPaths.size} selected</span>
              </div>}
              <BackupTable selectAll={backupView === 'local' && (
                <input type="checkbox" aria-label="Select all shown" disabled={!canMutateActiveProfile}
                  checked={visibleBackups.every(backup => selectedBackupPaths.has(backup.relativePath))}
                  onChange={event => {
                    const checked = event.target.checked
                    setSelectedBackupPaths(current => {
                      const next = new Set(current)
                      for (const backup of visibleBackups) {
                        if (checked) next.add(backup.relativePath)
                        else next.delete(backup.relativePath)
                      }
                      return next
                    })
                  }} />
              )}>
                {visibleBackups.map(backup => (
                  <tr key={backup.relativePath} className="border-t border-border hover:bg-surface-2/50">
                    {backupView === 'local' && <td className="py-1 px-2">
                      <input type="checkbox" aria-label={'Select ' + backup.name}
                        checked={selectedBackupPaths.has(backup.relativePath)} disabled={!canMutateActiveProfile}
                        onChange={event => {
                          const checked = event.target.checked
                          setSelectedBackupPaths(current => {
                            const next = new Set(current)
                            if (checked) next.add(backup.relativePath)
                            else next.delete(backup.relativePath)
                            return next
                          })
                        }} />
                    </td>}
                    <BackupDateCell value={backup.modifiedAt} />
                    <td className="py-1 px-2 text-text-muted text-right whitespace-nowrap">{formatBytes(backup.bytes)}</td>
                    <td className="py-1 px-2 text-text-dim truncate" title={backup.relativePath}>
                      <div className="truncate text-text">{backup.name}</div>
                      <div className="truncate">{backup.characterName ? 'Character: ' + backup.characterName : 'Character name unavailable for this backup'}</div>
                    </td>
                    <td className="py-1 px-2"><div className="flex items-center justify-end gap-2">
                    <button type="button" className="text-info hover:text-info-bright disabled:opacity-40"
                      aria-label={'Download ' + backup.name} title="Download backup" disabled={!canMutateActiveProfile}
                      onClick={() => downloadBackup(backup)}>
                      <Icon name="Download" size={14} />
                    </button>
                    <button
                      className="btn-secondary"
                      disabled={!canMutateActiveProfile || gameRunning}
                      onClick={() => void restoreBackup(backup)}
                    >
                      <Icon name={busy === `restore:${backup.relativePath}` ? 'LoaderCircle' : 'RotateCcw'} size={14} className={busy === `restore:${backup.relativePath}` ? 'animate-spin' : ''} />
                      Restore
                    </button>
                    {backupView === 'local' && <button
                      className="btn-danger"
                      disabled={!canMutateActiveProfile}
                      onClick={() => void deleteBackup(backup)}
                    >
                      <Icon name={busy === `delete:${backup.relativePath}` ? 'LoaderCircle' : 'Trash2'} size={14} className={busy === `delete:${backup.relativePath}` ? 'animate-spin' : ''} />
                      Delete
                    </button>}
                    </div></td>
                  </tr>
                ))}
              </BackupTable>
            </div>
          )}
        </div>
        </div>
      )}




    </>
  )
}

function ProgressionActionCard({
  icon,
  title,
  description,
  status,
  busy,
  disabled,
  onRun,
}: {
  icon: string
  title: string
  description: string
  status: string
  busy: boolean
  disabled: boolean
  onRun: () => void
}) {
  return (
    <div className="card p-5 flex flex-col">
      <div className="w-9 h-9 rounded-lg bg-accent/10 border border-accent/25 flex items-center justify-center text-accent-bright mb-3">
        <Icon name={icon} size={17} />
      </div>
      <h2 className="font-semibold">{title}</h2>
      <p className="text-sm text-text-muted mt-1 flex-1">{description}</p>
      <div className="rounded border border-border bg-surface-2/50 px-3 py-2 text-xs text-text-muted mt-4">
        {status}
      </div>
      <button
        className={`btn-primary w-full justify-center mt-4 ${SOLO_DISABLED_PRIMARY_CLASS}`}
        disabled={disabled}
        onClick={onRun}
      >
        <Icon name={busy ? 'LoaderCircle' : 'Play'} size={14} className={busy ? 'animate-spin' : ''} />
        {busy ? 'Applying...' : title}
      </button>
    </div>
  )
}

function soloSpecializationTracks(legacyAdapter: boolean) {
  return [
    { name: 'Combat', id: legacyAdapter ? 0 : 4 },
    { name: 'Crafting', id: 1 },
    { name: 'Exploration', id: legacyAdapter ? 2 : 3 },
    { name: 'Gathering', id: legacyAdapter ? 3 : 2 },
    { name: 'Sabotage', id: legacyAdapter ? 4 : 5 },
  ]
}

export function countMaxSoloSpecializations(tracks: Array<{ trackType: number; level: number }>, legacyAdapter: boolean) {
  return soloSpecializationTracks(legacyAdapter).filter(({ id }) =>
    tracks.some(track => track.trackType === id && track.level >= 100),
  ).length
}

export function SoloSpecializationEditor({ tracks, legacyAdapter = false, disabled, onSet, onResetRewards }: {
  tracks: Array<{ trackType: number; level: number; xp?: number }>
  legacyAdapter?: boolean
  disabled: boolean
  onSet: (track: string, level: number) => void
  onResetRewards?: (track: string) => void
}) {
  const tracksByName = soloSpecializationTracks(legacyAdapter)
  return <section className="space-y-3">
    <h3 className="font-semibold">Specialization levels</h3>
    <p className="text-sm text-text-muted">Set a track from 0 to 100. Existing rewards and skill points are preserved.</p>
    <details className="text-sm text-text-muted">
      <summary className="cursor-pointer">Recover a journey reward</summary>
      <p className="mt-2">Reset rewards clears the track's reward claims and removes their unspent skill-point bonus. Respec first if those points were spent. Then set the level high enough to buy the required reward in-game. Max specializations grants the rewards again, so use Set during recovery.</p>
    </details>
    {tracksByName.map(({ name, id }) => (
      <SpecializationLevelRow key={name} name={name} track={tracks.find(track => track.trackType === id)}
        canWrite busy={disabled} onSetLevel={level => onSet(name, level)}
        onGrantMax={() => onSet(name, 100)} onReset={() => onSet(name, 0)}
        maxTitle="Set this track to level 100 and preserve its rewards" resetTitle="Set to 0"
        onResetRewards={onResetRewards ? () => onResetRewards(name) : undefined} />
    ))}
  </section>
}
