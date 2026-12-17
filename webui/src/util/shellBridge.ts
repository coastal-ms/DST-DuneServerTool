export type ShellPreferences = {
  softwareRendering: boolean
}

export type ShellPreferencesState = {
  preferences: ShellPreferences
  active: ShellPreferences
  restartRequired: boolean
}

type SharedBufferEvent = Event & {
  additionalData: Partial<ShellResponse> & { name?: string; length?: number }
  getBuffer: () => ArrayBuffer
}

type WebView2Host = {
  addEventListener: {
    (type: 'message', handler: (event: MessageEvent) => void): void
    (type: 'sharedbufferreceived', handler: (event: SharedBufferEvent) => void): void
  }
  removeEventListener: {
    (type: 'message', handler: (event: MessageEvent) => void): void
    (type: 'sharedbufferreceived', handler: (event: SharedBufferEvent) => void): void
  }
  releaseBuffer: (buffer: ArrayBuffer) => void
  postMessage: (data: unknown) => void
}

type ShellResponse = {
  channel: 'dune-shell'
  type: string
  requestId: string
  ok: boolean
  error?: string | null
  preferences?: ShellPreferences
  active?: ShellPreferences
  restartRequired?: boolean
}

function getWebView2(): WebView2Host | null {
  const host = window as unknown as { chrome?: { webview?: WebView2Host } }
  return host.chrome?.webview ?? null
}

export function onShellWindowActivated(callback: () => void): () => void {
  const webview = getWebView2()
  const receive = ({ data }: MessageEvent) => {
    if (data?.channel === 'dune-shell' && data.type === 'window.activated') callback()
  }
  webview?.addEventListener('message', receive)
  return () => webview?.removeEventListener('message', receive)
}

export function isShellHost(): boolean {
  return getWebView2() !== null
}

// The Windows shell uses the OS default browser and keeps the DST window open.
export function openShellExternal(url: string): boolean {
  const webview = getWebView2()
  if (!webview) return false
  webview.postMessage({ action: 'open', url })
  return true
}

async function requestShell<T extends ShellResponse>(
  type: string,
  payload: Record<string, unknown> = {},
): Promise<T> {
  const webview = getWebView2()
  if (!webview) throw new Error('Desktop shell bridge is not available.')

  const requestId = `shell-${Date.now()}-${Math.random().toString(16).slice(2)}`
  return new Promise<T>((resolve, reject) => {
    const timeout = window.setTimeout(() => finish(new Error('Desktop shell did not respond.')), 10_000)
    const finish = (error: Error | null, response?: T) => {
      window.clearTimeout(timeout)
      webview.removeEventListener('message', handler)
      if (error) reject(error)
      else resolve(response!)
    }
    const handler = (event: MessageEvent) => {
      let data: unknown = event.data
      if (typeof data === 'string') {
        try { data = JSON.parse(data) } catch { return }
      }
      const response = data as Partial<ShellResponse>
      if (response.channel !== 'dune-shell' || response.requestId !== requestId) return
      if (!response.ok) {
        finish(new Error(response.error || 'Desktop shell request failed.'))
        return
      }
      finish(null, response as T)
    }

    webview.addEventListener('message', handler)
    webview.postMessage({ channel: 'dune-shell', type, requestId, ...payload })
  })
}

export async function getShellPreferences(): Promise<ShellPreferencesState> {
  const response = await requestShell<ShellResponse>('preferences.get')
  if (!response.preferences || !response.active) {
    throw new Error('Desktop shell returned an incomplete preferences response.')
  }
  return {
    preferences: response.preferences,
    active: response.active,
    restartRequired: response.restartRequired === true,
  }
}

export async function setShellPreferences(
  changes: Partial<ShellPreferences>,
): Promise<ShellPreferencesState> {
  const response = await requestShell<ShellResponse>('preferences.set', { changes })
  if (!response.preferences || !response.active) {
    throw new Error('Desktop shell returned an incomplete preferences response.')
  }
  return {
    preferences: response.preferences,
    active: response.active,
    restartRequired: response.restartRequired === true,
  }
}

export async function restartShell(): Promise<void> {
  await requestShell<ShellResponse>('shell.restart')
}

export async function setShellWidget(enabled: boolean, layout?: 'solo-map'): Promise<void> {
  await requestShell<ShellResponse>('widget.set', { enabled, ...(layout ? { layout } : {}) })
}

export async function openShellFolder(path: string): Promise<void> {
  await requestShell<ShellResponse>('folder.open', { path })
}

export async function pickShellBlueprint(maxBytes?: number): Promise<File | null> {
  const webview = getWebView2()
  if (!webview) throw new Error('Desktop shell bridge is not available.')
  const requestId = `blueprint-${Date.now()}-${Math.random().toString(16).slice(2)}`
  const resultType = 'blueprint.pick.result'

  return new Promise((resolve, reject) => {
    const timeout = window.setTimeout(() => finish(null, new Error('Desktop shell did not open the file dialog.')), 10_000)
    const finish = (file: File | null, error?: Error) => {
      window.clearTimeout(timeout)
      webview.removeEventListener('message', onMessage)
      webview.removeEventListener('sharedbufferreceived', onFile)
      if (error) reject(error)
      else resolve(file)
    }
    const onMessage = ({ data }: MessageEvent) => {
      if (data?.channel !== 'dune-shell' || data.requestId !== requestId) return
      if (data.type === 'blueprint.pick.started') window.clearTimeout(timeout)
      if (data.type === resultType) {
        finish(null, data.ok ? undefined : new Error(data.error || 'Could not open the blueprint file.'))
      }
    }
    const onFile = (event: SharedBufferEvent) => {
      const data = event.additionalData
      if (data?.channel !== 'dune-shell' || data.type !== resultType || data.requestId !== requestId) return
      let buffer: ArrayBuffer | undefined
      try {
        buffer = event.getBuffer()
        if (typeof data.name !== 'string' || typeof data.length !== 'number' ||
            !Number.isSafeInteger(data.length) || data.length < 0 || data.length > buffer.byteLength) {
          throw new Error('Desktop shell returned an invalid blueprint file.')
        }
        finish(new File([new Uint8Array(buffer, 0, data.length)], data.name, { type: 'application/json' }))
      } catch (error) {
        finish(null, error instanceof Error ? error : new Error('Could not read the blueprint file.'))
      } finally {
        if (buffer) webview.releaseBuffer(buffer)
      }
    }
    webview.addEventListener('message', onMessage)
    webview.addEventListener('sharedbufferreceived', onFile)
    try {
      webview.postMessage({ channel: 'dune-shell', type: 'blueprint.pick', requestId, maxBytes })
    } catch (error) {
      finish(null, error instanceof Error ? error : new Error('Could not open the blueprint file.'))
    }
  })
}
