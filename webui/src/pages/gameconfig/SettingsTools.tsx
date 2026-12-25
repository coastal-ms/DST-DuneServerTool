import { useState, type ReactNode } from 'react'
import { Icon } from '../../components/Icon'

type Tool = { name: string; hint: string; icon: string; panel: ReactNode }

export function SettingsTools({ items, label, initialTool = '' }: { initialTool?: string; items: Tool[]; label: string }) {
  const [selected, select] = useState(initialTool)
  const [query, search] = useState('')
  const shown = items.filter(item => (item.name + ' ' + item.hint).toLowerCase().includes(query.trim().toLowerCase()))
  const active = shown.find(item => item.name === selected) ?? shown[0]
  return <section className="wr-shell wr wr-tools" aria-label={label}>
    <div className="wr-top">
      <h2>{label}</h2>
      <label><Icon name="Search" size={16}/><input type="search" aria-label={'Search ' + label}
        placeholder="Find a tool" value={query} onChange={e => search(e.target.value)} /></label>
    </div>
    {!active && <p role="status">No matching tools.</p>}
    <div className="wr-tool-grid">
      <nav aria-label={label + ' options'}>
        {shown.map(item => <button type="button" key={item.name} aria-pressed={item === active} onClick={() => select(item.name)}>
          <span><Icon name={item.icon} size={16} /></span>{item.name}
        </button>)}
      </nav>
      <div className="min-w-0">
        {items.map(item => <div hidden={item !== active} key={item.name}>
          <h3>{item.name}</h3>
          <p className="wr-hint">{item.hint}</p>
          {item.panel}
        </div>)}
      </div>
    </div>
  </section>
}
