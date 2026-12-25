import React from 'react'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { getAtlasEmbedUrl, getLocalAtlasPreviewUrl, LocalAtlasPreview } from '../src/pages/workspaces/LocalAtlasPreview'

beforeEach(() => { vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} }) })
afterEach(() => { cleanup(); vi.unstubAllGlobals() })

describe('local atlas development bridge', () => {
  it('reserves the workspace tabs and toolbar above the map when resizing', async () => {
    vi.stubGlobal('innerHeight', 900)
    const bounds = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.hasAttribute('data-app-scroll-container')) return new DOMRect(0, 80, 1200, 820)
      return new DOMRect(0, 184 - (this.closest('main')?.scrollTop ?? 0), 1200, 0)
    })
    try {
      render(<main data-app-scroll-container=""><nav>Live state</nav><LocalAtlasPreview url="/api/v1/maps/atlas/view?embedded=1" /></main>)
      const frame = screen.getByTitle('Own-server live atlas')
      expect(frame).toHaveStyle({ height: '696px' })
      frame.closest('main')!.scrollTop = 40
      vi.stubGlobal('innerHeight', 700)
      fireEvent.resize(window)
      await waitFor(() => expect(frame).toHaveStyle({ height: '496px' }))
    } finally {
      bounds.mockRestore()
    }
  })

  it('fits the scroll viewport from first render and resizes only with the viewport', async () => {
    vi.stubGlobal('innerHeight', 1000)
    let scrollTop = 0
    let viewportHeight = 750
    const bounds = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      if (this.hasAttribute('data-app-scroll-container')) return new DOMRect(0, 40, 1000, viewportHeight)
      if (this.hasAttribute('data-atlas-viewport-start')) return new DOMRect(0, 520 - scrollTop, 1000, 100)
      return new DOMRect(0, 600 - scrollTop, 1000, 0)
    })
    try {
      render(<main data-app-scroll-container="">
        <div data-atlas-viewport-start=""><LocalAtlasPreview url="/api/v1/maps/atlas/view?embedded=1" /></div>
      </main>)
      const frame = screen.getByTitle('Own-server live atlas')
      expect(frame).toHaveStyle({ height: '650px' })
      scrollTop = 500
      fireEvent.scroll(frame.closest('main')!)
      fireEvent.focus(window)
      await new Promise(resolve => requestAnimationFrame(resolve))
      expect(frame).toHaveStyle({ height: '650px' })
      viewportHeight = 550
      fireEvent.resize(window)
      await waitFor(() => expect(frame).toHaveStyle({ height: '450px' }))
    } finally {
      bounds.mockRestore()
    }
  })

  it('expands the existing frame, restores it and rejects messages from other pages', () => {
    const url='/api/v1/maps/atlas/view?embedded=1'
    render(<LocalAtlasPreview url={url} />)
    const frame=screen.getByTitle('Own-server live atlas') as HTMLIFrameElement
    const send=(origin:string,source:Window|null,type='dst-atlas-toggle-expand')=>fireEvent(window,new MessageEvent('message',{origin,source,data:{type}}))
    send('https://other.example.test',frame.contentWindow)
    expect(screen.queryByRole('button',{name:'Restore map'})).not.toBeInTheDocument()
    send(window.location.origin,window)
    expect(screen.queryByRole('button',{name:'Restore map'})).not.toBeInTheDocument()
    send(window.location.origin,frame.contentWindow)
    expect(screen.getByTitle('Own-server live atlas')).toBe(frame)
    expect(frame.parentElement).toHaveAttribute('data-map-expanded','true')
    expect(frame).toHaveStyle({height:'100dvh'})
    expect(document.body.style.overflow).toBe('hidden')
    fireEvent.click(screen.getByRole('button',{name:'Restore map'}))
    expect(frame.parentElement).toHaveAttribute('data-map-expanded','false')
    expect(document.body.style.overflow).toBe('')
    send(window.location.origin,frame.contentWindow)
    fireEvent.keyDown(window,{key:'Escape'})
    expect(frame.parentElement).toHaveAttribute('data-map-expanded','false')
    send(window.location.origin,frame.contentWindow)
    send(window.location.origin,frame.contentWindow,'dst-atlas-collapse')
    expect(frame.parentElement).toHaveAttribute('data-map-expanded','false')
  })
  it.each(['/api/v1/maps/atlas/view/other', '/api/v1/maps/atlas/view?path=http://example.com', '//example.com/api/v1/maps/atlas/view'])('rejects an unsuitable proxy view: %s', value => {
    expect(getAtlasEmbedUrl(value)).toBeNull()
  })
  it('never enables the private collector in a release build', () => {
    expect(getLocalAtlasPreviewUrl(false, 'http://127.0.0.1:18747/?key=private')).toBeNull()
  })
  it.each([
    'https://example.com/?key=private', 'http://127.0.0.1.evil.test/?key=private',
    'http://localhost@evil.test/?key=private', 'http://localhost/other?key=private',
    'http://localhost/', 'file:///preview', 'invalid',
  ])('rejects an unsuitable endpoint: %s', value => {
    expect(getLocalAtlasPreviewUrl(true, value)).toBeNull()
  })
  it('loads the main selection view and permits a full-screen map', () => {
    const url = getLocalAtlasPreviewUrl(true, 'http://127.0.0.1:18747/?key=private&view=map')!
    expect(new URL(url).searchParams.has('view')).toBe(false)
    expect(new URL(url).searchParams.get('embedded')).toBe('1')
    render(<LocalAtlasPreview url={url} />)
    expect(screen.getByTitle('Own-server live atlas')).toHaveAttribute('allow', 'fullscreen')
    expect(screen.getByTitle('Own-server live atlas')).toHaveAttribute('referrerpolicy', 'no-referrer')
  })
})
