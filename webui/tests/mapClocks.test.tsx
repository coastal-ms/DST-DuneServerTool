import React from 'react'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { MapClockPanel } from '../src/pages/gameconfig/MapClockPanel'
import { SettingsApplyContext, type SettingsDraft } from '../src/pages/gameconfig/settingsApplyContext'

const api = vi.hoisted(() => ({ getMapClocks: vi.fn(), saveMapClocks: vi.fn() }))
vi.mock('../src/api/gameconfig', () => api)
afterEach(() => { cleanup(); vi.resetAllMocks() })
const data = {
  revision:'first', clocks:{global:240, Survival:null, DeepDesert:null},
  status:{Survival:'loaded',DeepDesert:'stopped',PolarCap:'loaded'},
}
function mount() {
  let current: SettingsDraft
  api.getMapClocks.mockResolvedValue(data)
  render(<SettingsApplyContext.Provider value={{locked:false, review:vi.fn(), register:(_, d) => { if (d) current = d }}}>
    <MapClockPanel active />
  </SettingsApplyContext.Provider>)
  return () => current
}
const set = (label:string, value:string) => fireEvent.change(screen.getByLabelText(label), {target:{value}})

it('previews inheritance, overrides and saves all clock choices together',async () => {
  const draft = mount()
  await screen.findByLabelText("Hagga Basin clock")
  expect(screen.getAllByText('Locked · 04:00')).toHaveLength(3)
  expect(screen.queryByLabelText('Polar Sink clock')).toBeNull()
  expect(screen.getByText(/Funcom’s map settings/)).toBeInTheDocument()
  set('Hagga Basin clock','-1')
  expect(screen.queryByText(/Polar Sink can miss/)).toBeNull()
  set('Global clock','1080')
  expect(screen.getAllByText('Locked · 18:00')).toHaveLength(2)
  expect(screen.getByText('Cycling')).toBeInTheDocument()
  set('Deep Desert clock','custom')
  set('Deep Desert time','23:59')
  expect(screen.getByLabelText('Deep Desert time slider')).toHaveValue('1439')
  set('Deep Desert time slider','0')
  expect(screen.getByLabelText('Deep Desert time')).toHaveValue('00:00')
  const clocks = {global:1080, Survival:-1, DeepDesert:0}
  const result = {...data, clocks, status:{...data.status,Survival:'pending',PolarCap:'pending'}}
  api.saveMapClocks.mockResolvedValue(result)
  api.getMapClocks.mockResolvedValue(result)
  expect(draft().changes).toHaveLength(3)
  await draft().apply()
  expect(api.saveMapClocks).toHaveBeenCalledWith(clocks,'first')
  await screen.findByText('Restart needed')
  expect(screen.queryByText(/Restart Polar Sink/)).toBeNull()
  await waitFor(() => expect(draft().changes).toHaveLength(0))
})
it('blocks incomplete times, restores inheritance and supports undo',async () => {
  const draft = mount()
  await screen.findByLabelText('Global clock')
  set('Hagga Basin clock','custom')
  set('Hagga Basin time','')
  expect(draft().ready).toBe(false)
  set('Hagga Basin clock','inherit')
  await waitFor(() => expect(screen.getByLabelText('Hagga Basin clock')).toBeEnabled())
  expect(draft().changes).toHaveLength(0)
  set('Hagga Basin clock','-1')
  fireEvent.click(screen.getByText('Undo clock edits'))
  expect(screen.getByLabelText('Hagga Basin clock')).toHaveValue('inherit')
})
