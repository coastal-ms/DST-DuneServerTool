import { useId, useRef, useState } from 'react'
import { isShellHost, pickShellBlueprint } from '../util/shellBridge'
import { Icon } from './Icon'

type Props = {
  id?: string
  disabled?: boolean
  maxBytes?: number
  buttonLabel?: string
  fileName?: string
  onFile: (file: File) => void | Promise<void>
  onError: (message: string) => void
}

export function BlueprintFileInput({ id, disabled, maxBytes, buttonLabel, fileName, onFile, onError }: Props) {
  const fallbackId = useId()
  const inputId = id ?? fallbackId
  const input = useRef<HTMLInputElement>(null)
  const [picking, setPicking] = useState(false)
  const desktop = isShellHost()

  async function pick() {
    if (!desktop) {
      input.current?.click()
      return
    }
    setPicking(true)
    try {
      const file = await pickShellBlueprint(maxBytes)
      if (file) await onFile(file)
    } catch (error) {
      onError(error instanceof Error ? error.message : String(error))
    } finally {
      setPicking(false)
    }
  }

  return <>
    {(desktop || buttonLabel) && (
      <div className="flex flex-wrap items-center gap-3">
        <button id={desktop ? inputId : undefined} type="button"
          className="btn-secondary hover:border-ibad/60 active:bg-surface-2 disabled:opacity-50"
          disabled={disabled || picking} onClick={() => { void pick() }}>
          <Icon name={picking ? "Loader2" : "FolderOpen"} size={17} className={picking ? "animate-spin" : undefined} />
          {picking ? "Opening file picker…" : (buttonLabel ?? "Choose File")}
        </button>
        {desktop && fileName !== undefined && <span className="text-sm text-text-muted break-all">{fileName || "No file chosen"}</span>}
      </div>
    )}
    {!desktop && (
      <input id={inputId} ref={input} type="file" accept="application/json,.json" disabled={disabled}
        onChange={event => { const file = event.target.files?.[0]; if (file) void onFile(file) }}
        className={buttonLabel ? "sr-only" : "w-full text-sm text-text-muted file:mr-3 file:py-1.5 file:px-3 file:rounded-lg file:border-0 file:bg-surface-2 file:text-text file:text-sm mb-1 disabled:opacity-50"} />
    )}
  </>
}
