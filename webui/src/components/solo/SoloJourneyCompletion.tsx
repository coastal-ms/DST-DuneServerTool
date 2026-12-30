import { JourneyCompletionChoices, type JourneyCompletionChoice } from '../JourneyCompletionChoices'

const story: readonly JourneyCompletionChoice[] = [
  { kind: 'quest', id: 'DA_MQ_FindTheFremen', label: 'Complete Act 1 — Find the Fremen',
    description: 'Complete the Find the Fremen journey and unlock its Prescience and ability rewards.' },
  { kind: 'quest', id: 'act2_complete', label: 'Complete Act 2' },
  { kind: 'quest', id: 'DA_MQ_TheGreatConventionPt2', label: 'Complete Act 3' },
  { kind: 'quest', id: 'DA_MQ_TheGreatConventionPt3', label: 'Complete Act 4 — The Great Convention, Part III' },
  { kind: 'quest', id: 'DA_DLC_LostHarvest', label: 'Complete Lost Harvest' },
  { kind: 'quest', id: 'blood_and_ice_complete', label: 'Complete Blood and Ice' },
  { kind: 'quest', id: 'scourge_complete', label: 'Complete Scourge' },
]
const tutorial: readonly JourneyCompletionChoice[] = [
  { kind: 'quest', id: 'npe', label: 'Complete Full Tutorial',
    description: 'Complete A New Beginning and the extra tutorial objectives, including the Base Backup Tool steps.' },
]

export function SoloJourneyCompletion({ disabled, busy, progression, onRun, category }: {
  category: 'story' | 'tutorial'
  disabled: boolean
  busy: boolean
  progression?: { npeNodesComplete: number; npeNodesTotal: number; npeTagPresent: boolean; fremenNodesComplete: number; fremenNodesTotal: number; spiceSystemStatus: string }
  onRun: (quest: string) => void
}) {
  return <JourneyCompletionChoices category={category} busy={busy} disabled={disabled}
    providedChoices={category === 'tutorial' ? tutorial : story} onPreset={onRun} onQuest={onRun}
    requirement="Close Dune before applying. DST keeps a recovery copy of your save."
    detail={quest => {
      if (!progression) return null
      const result = quest === 'npe'
        ? progression.npeNodesComplete + '/' + progression.npeNodesTotal + ' nodes · completion tag ' + (progression.npeTagPresent ? 'present' : 'missing')
        : quest === 'DA_MQ_FindTheFremen'
          ? progression.fremenNodesComplete + '/' + progression.fremenNodesTotal + ' nodes · Prescience ' + (progression.spiceSystemStatus === 'FullyEnabled' ? 'enabled' : 'locked')
          : ''
      return result ? <p className="text-xs text-text-muted">{result}</p> : null
    }} />
}
