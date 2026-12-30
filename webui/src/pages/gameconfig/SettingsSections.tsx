const labels = {
  official: 'World Rules',
  advanced: 'Additional Rules',
  client: 'Player Compatibility',
  tools: 'Specialized Controls',
  maintenance: 'Management & Recovery',
  files: 'File Tools',
} as const

export type SettingsSection = keyof typeof labels

export function SettingsSections({ sections, active, disabled, onChange }: {
  sections: readonly SettingsSection[]
  active: SettingsSection
  disabled?: boolean
  onChange: (section: SettingsSection) => void
}) {
  return <div className="wr-sections" aria-label="Settings sections">
    {sections.map(section => (
      <button key={section} type="button" aria-pressed={active === section} disabled={disabled}
        onClick={() => onChange(section)}>{labels[section]}</button>
    ))}
  </div>
}
