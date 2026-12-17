import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { BlueprintFileInput } from '../../src/components/BlueprintFileInput'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

function desktopBridge() {
  const webview = Object.assign(new EventTarget(), { postMessage: vi.fn(), releaseBuffer: vi.fn() })
  vi.stubGlobal('chrome', { webview })
  const reply = (type: string, result: object = {}) => webview.dispatchEvent(new MessageEvent('message', {
    data: { ...webview.postMessage.mock.lastCall?.[0], type, ok: true, ...result },
  }))
  const file = (name: string, buffer: ArrayBuffer) => webview.dispatchEvent(Object.assign(
    new Event('sharedbufferreceived'), {
      additionalData: { ...webview.postMessage.mock.lastCall?.[0], type: 'blueprint.pick.result', name, length: buffer.byteLength },
      getBuffer: () => buffer,
    },
  ))
  return { webview, reply, file }
}

it.for([
  { buttonLabel: undefined, maxBytes: 20 * 1024 * 1024, label: 'Choose File' },
  { buttonLabel: 'Choose blueprint file', maxBytes: undefined, label: 'Choose blueprint file' },
])('opens the desktop picker and forwards the selected JSON for $label', async ({ label, buttonLabel, maxBytes }) => {
  const { webview, reply, file } = desktopBridge()
  const onFile = vi.fn()
  render(<BlueprintFileInput buttonLabel={buttonLabel} maxBytes={maxBytes} onFile={onFile} onError={vi.fn()} />)
  fireEvent.click(screen.getByRole('button', { name: label }))
  expect(webview.postMessage).toHaveBeenCalledWith(expect.objectContaining({ type: 'blueprint.pick', maxBytes }))
  expect(screen.getByRole('button', { name: 'Opening file picker…' })).toBeDisabled()
  reply('blueprint.pick.started')
  const buffer = new ArrayBuffer(3)
  new Uint8Array(buffer).set([123, 125, 10])
  file('castle.json', buffer)
  await waitFor(() => expect(onFile).toHaveBeenCalledOnce())
  const selected = onFile.mock.calls[0][0] as File
  expect(selected.name).toBe('castle.json')
  const contents = await new Promise<string | ArrayBuffer | null>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result)
    reader.onerror = () => reject(reader.error)
    reader.readAsText(selected)
  })
  expect(contents).toBe('{}\n')
  expect(webview.releaseBuffer).toHaveBeenCalledWith(buffer)
  expect(screen.getByRole('button', { name: label })).toBeEnabled()
})

it('allows another pick after cancellation or a desktop error', async () => {
  const { reply } = desktopBridge()
  const onFile = vi.fn()
  const onError = vi.fn()
  render(<BlueprintFileInput onFile={onFile} onError={onError} />)
  const button = screen.getByRole('button', { name: 'Choose File' })
  fireEvent.click(button)
  reply('blueprint.pick.result')
  await waitFor(() => expect(button).toBeEnabled())
  expect(onFile).not.toHaveBeenCalled()
  expect(onError).not.toHaveBeenCalled()
  fireEvent.click(button)
  reply('blueprint.pick.result', { ok: false, error: 'Cannot read this file.' })
  await waitFor(() => expect(onError).toHaveBeenCalledWith('Cannot read this file.'))
  expect(button).toBeEnabled()
})
