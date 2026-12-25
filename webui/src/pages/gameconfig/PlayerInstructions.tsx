import { SettingsTools } from './SettingsTools'
import { useEffect, useRef, useState } from 'react'
import { getLandclaimTimer } from '../../api/gameconfig'
import { Icon } from '../../components/Icon'

type Entry = { file: 'game' | 'engine'; path: string; block: string }
const folder = '%LOCALAPPDATA%\\DuneSandbox\\Saved\\Config\\Windows'

function playerBlock(file: Entry['file'], entries: Entry[], timer: string) {
  const sections = new Map<string, string[]>()
  const blocks = entries.filter(e => e.file === file).map(e => e.block)
  if (file === 'game' && timer) blocks.push(timer)
  for (const block of blocks) {
    let lines: string[] | undefined
    for (const line of block.split(/\r?\n/)) {
      if (/^\[.+\]$/.test(line)) {
        lines = sections.get(line) ?? []
        sections.set(line, lines)
      } else if (line.trim() && lines) lines.push(line)
    }
  }
  return [...sections].map(([header, lines]) => [header, ...lines].join('\r\n')).join('\r\n\r\n')
}

function PlayerFile({ name, text }: { name: string, text: string }) {
  const field = useRef<HTMLTextAreaElement>(null)
  const [feedback, setFeedback] = useState('')
  useEffect(() => setFeedback(''), [text])
  async function copy() {
    try {
      await navigator.clipboard.writeText(text)
      setFeedback(name + ' settings copied.')
    } catch {
      field.current?.focus()
      field.current?.select()
      setFeedback('Text selected. Press Ctrl+C to copy.')
    }
  }
  return <>
    <code className="break-all">{folder}\{name}</code>
    {!text ? <p>No matching overrides needed.</p> : <>
      <div className="wr-actions">
        <button type="button" onClick={copy}><Icon name="Copy" size={14} /> Copy {name}</button>
        <span role="status">{feedback}</span>
      </div>
      <textarea ref={field} readOnly aria-label={name + ' player settings'} value={text}
        className="w-full font-mono text-sm bg-base text-text-muted p-3" rows={Math.min(18, Math.max(5, text.split('\n').length + 1))} />
      <p className="wr-hint">Close Dune and back up {name}. Update matching keys in existing sections and add missing sections. Keep your other settings.</p>
    </>}
  </>
}

export function buildPlayerInstructions(entries: Entry[], timerBlock = '') {
  const files = (['game', 'engine'] as const).flatMap(file => {
    const text = playerBlock(file, entries, timerBlock)
    return text ? [`${file === 'game' ? 'Game.ini' : 'Engine.ini'} - matching saved server values`, `${folder}\\${file === 'game' ? 'Game.ini' : 'Engine.ini'}`, text, ''] : []
  })
  return [
    'Dune player compatibility — manual instructions',
    'These changes are for each player’s Windows game files. DST manages the server files separately.',
    '',
    '1. Close Dune: Awakening.',
    `2. Press Win+R, enter ${folder}, and open that folder.`,
    '3. Back up the existing Game.ini and Engine.ini before editing.',
    '4. Open the indicated file in a text editor. Find each section and update only the listed keys. Keep unrelated settings. Create a missing file only if a block below requires it.',
    '5. Remove earlier DST compatibility overrides that are no longer listed, restoring their game defaults. Remove only entries you previously added for DST; keep unrelated settings.',
    '6. Save the files, then start the game. Each player makes these changes on their own PC.',
    'Engine.ini changes affect every server that player joins. To undo these edits, close the game and restore the backup.',
    '',
    ...files,
    ...(!entries.length && !timerBlock ? ['No additional advanced compatibility overrides are listed for the current saved server settings.'] : []),
  ].join('\n')
}

export function PlayerInstructions({ entries, ready, initialFile }: { initialFile?: 'Game.ini' | 'Engine.ini'; entries: Entry[]; ready: boolean }) {
  const [revision, setRevision] = useState(0)
  useEffect(() => {
    const refresh = () => setRevision(value => value + 1)
    window.addEventListener('dst:player-instructions', refresh)
    return () => window.removeEventListener('dst:player-instructions', refresh)
  }, [])
  const [loadingTimer, setLoadingTimer] = useState(true)
  const [timerBlock, setTimerBlock] = useState('')
  const [timerError, setTimerError] = useState('')
  const [message, setMessage] = useState('')
  useEffect(() => {
    let closed = false
    setLoadingTimer(true)
    if (ready) void getLandclaimTimer().then(state => {
      if (!state.server.available) throw new Error('Server timer unavailable')
      if (!closed) { setTimerBlock(state.server.available && state.server.enabled ? state.clientBlock ?? '' : ''); setTimerError('') }
    }).catch(() => { if (!closed) setTimerError('Land-claim timer instructions could not be read. Check the timer under Specialized controls before sharing these instructions.') }).finally(() => { if (!closed) setLoadingTimer(false) })
    return () => { closed = true }
  }, [ready, entries, revision])
  const instructions = buildPlayerInstructions(entries, timerBlock)
  const share = <>
    <p className="text-xs text-text-muted mb-3">Windows player folder: <code className="break-all">{folder}</code>. Copy each block to the matching local file.</p>
    {!ready ? <p role="status" className="text-sm text-text-muted">Load the saved server settings to see matching player instructions.</p> : <>
      {loadingTimer && <p role="status" className="text-sm text-text-muted mb-2">Loading the complete saved requirements…</p>}
      {timerError && <p role="alert" className="text-warning text-sm mb-3">{timerError}</p>}
      <div className="flex flex-wrap gap-2 mb-3">
        <button type="button" className="btn-secondary" disabled={loadingTimer || !!timerError} onClick={() => {
          void (navigator.clipboard ? navigator.clipboard.writeText(instructions) : Promise.reject(new Error('Clipboard unavailable'))).then(() => setMessage('Instructions copied.')).catch(() => setMessage('Copy was unavailable. Select and copy the text below.'))
        }}><Icon name="Copy" size={14} />Copy instructions</button>
        <button type="button" className="btn-secondary" disabled={loadingTimer || !!timerError} onClick={() => {
          const url = URL.createObjectURL(new Blob([instructions], { type: 'text/plain;charset=utf-8' }))
          const link = document.createElement('a'); link.href = url; link.download = 'DST-player-compatibility.txt'; link.click(); window.setTimeout(() => URL.revokeObjectURL(url), 1000)
        }}><Icon name="Download" size={14} />Download instructions</button>
      </div>
      {message && <p role="status" className="mb-2 text-sm text-text-muted">{message}</p>}
      <details><summary>Preview full instructions</summary><pre className="text-sm text-text-muted whitespace-pre-wrap break-words py-3">{instructions}</pre></details>
    </>}
  </>
  const files = (['game','engine'] as const).map(file => {
    const name = file === 'game' ? 'Game.ini' : 'Engine.ini'
    return { name, icon:'FileText', hint: file === 'game' ? 'Matching player settings for the saved server rules.' : 'Engine changes affect every server this player joins.',
      panel:!ready || loadingTimer || timerError ? <p>{timerError || 'Waiting for saved server settings…'}</p> :
        <PlayerFile name={name} text={playerBlock(file, entries, timerBlock)} /> }
  })
  return <SettingsTools initialTool={initialFile} label="Player compatibility instructions" items={[
    {name:'Share instructions', icon:'Copy', hint:'Each player updates their own files. Close Dune and back up both files first. Instructions use saved settings.', panel:share},
    ...files,
  ]}/>
}
