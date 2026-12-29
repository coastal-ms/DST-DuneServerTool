import { Icon } from '../../components/Icon'
import type { Control } from './gameplayCatalog'
import { LANDCLAIM_MAPS } from './landclaimSegments'

export const BACKUP_MAPS_KEY = 'm_BaseBackupToolMapRestriction'
const maps = [...LANDCLAIM_MAPS].sort((a,b) => a.label.localeCompare(b.label))

// Only edit complete name tuples. Retain editor, test and future map entries.
export function parseBackupMapList(value: string) {
  const text = value.trim()
  if (!/^\(\s*(?:\(\s*Name\s*=\s*"[^"]+"\s*\)\s*(?:,\s*\(\s*Name\s*=\s*"[^"]+"\s*\)\s*)*)?\)$/i.test(text)) return null
  return Array.from(text.matchAll(/\(\s*Name\s*=\s*"([^"]+)"\s*\)/gi), match => ({
    id: match[1].toLowerCase(), raw: match[0],
  }))
}

type BackupMapsProps = {
  row: Pick<Control, 'value' | 'saved' | 'base' | 'disabled' | 'change'>
  undo: () => void
  solo?: boolean
}

export function BackupMaps({ row, undo, solo = false }: BackupMapsProps) {
  const entries = parseBackupMapList(row.value || row.base)
  const original = parseBackupMapList(row.saved || row.base)
  if (!entries) return <p role="alert">This list uses an unfamiliar format. Review {solo ? 'the list in Game.ini' : 'the INI value under Advanced backup settings'} before changing it.</p>
  const enabled = (id: string) => entries.some(entry => entry.id === id.toLowerCase())
  function setMap(id: string, on: boolean) {
    if (!entries || enabled(id) === on) return
    const next = on ? [...entries, {id:id.toLowerCase(), raw:'(Name="' + id + '")'}]
      : entries.filter(entry => entry.id !== id.toLowerCase())
    // Toggling back should also restore an inherited default without writing an override.
    const savedIds = original?.map(e => e.id).sort()
    if (savedIds && next.length === savedIds.length && next.map(e => e.id).sort().every((key,i) => key === savedIds[i])) {
      undo()
    } else {
      row.change('(' + next.map(entry => entry.raw).join(', ') + ')')
    }
  }
  return <>
    {maps.map(({id,label}) => <div className="wr-backup-map" key={id}>
      <span>{label}</span>
      <div className="wr-switch" role="group" aria-label={label}>
        {[false,true].map(on => <button key={String(on)} type="button" disabled={row.disabled}
          aria-pressed={enabled(id) === on} onClick={() => setMap(id,on)}>
          {enabled(id) === on && <Icon name="Check" size={15}/>}{on ? 'On' : 'Off'}
        </button>)}
      </div>
    </div>)}
    {!solo && enabled('DeepDesert') && <p className="wr-fine">Check Base protection in Specialized Controls before the next Deep Desert reset. Unprotected backups can be lost.</p>}
  </>
}
