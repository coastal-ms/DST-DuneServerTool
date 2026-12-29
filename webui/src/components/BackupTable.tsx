import type { ReactNode } from 'react'

export function BackupTimestamp({ value }: { value: string }) {
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return <span title={value}>{value || '—'}</span>

  return <time dateTime={value} title={value}>{date.toLocaleString()}</time>
}

export function BackupDateCell({ value }: { value: string }) {
  return <td className="truncate px-2 py-1 text-text"><BackupTimestamp value={value} /></td>
}

export function BackupTable({ selectAll, children }: { selectAll?: ReactNode; children: ReactNode }) {
  return <div className="border border-border rounded max-h-72 overflow-auto">
    <table className="w-full min-w-[32rem] table-fixed text-xs font-mono">
      <thead className="sticky top-0 bg-surface-2 text-text-muted">
        <tr>
          {selectAll && <th className="w-8 py-1 px-2 text-left">{selectAll}</th>}
          <th className="w-48 py-1 px-2 text-left font-semibold">Date</th>
          <th className="w-20 py-1 px-2 text-right font-semibold">Size</th>
          <th className="py-1 px-2 text-left font-semibold">File</th>
          <th className="w-24 py-1 px-2 text-right font-semibold">Actions</th>
        </tr>
      </thead>
      <tbody>{children}</tbody>
    </table>
  </div>
}
