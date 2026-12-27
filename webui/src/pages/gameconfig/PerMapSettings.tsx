type Field = { globalValue?: string; mapOverride?: boolean; id: string; key: string; label: string; group: string; type: string; value: string; editable: boolean; inverted?: boolean; default?: string; help?: string; min?: number; max?: number; clientApply?: boolean; options?: (string | { value: string; label: string })[] }
export type RuleFilter = 'all' | 'edited' | 'different'
export type MapEditor = {
  ruleFilter?: RuleFilter
  setRuleFilter?: (filter: RuleFilter) => void
  label: string
  fields: Field[]
  values: Record<string, string>
  overridden: boolean
  busy: boolean
  change: (key: string, value: string) => void
}
