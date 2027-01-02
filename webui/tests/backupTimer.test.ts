import { expect, it } from 'vitest'
import { inactiveBackupTimer } from '../src/pages/backupTimer'

it('distinguishes paused, stopped and disabled timers from a running schedule', () => {
  const hourly = { preset: 'Hourly', enabled: true, crondRunning: true }
  expect(inactiveBackupTimer(hourly)).toBe(false)
  expect(inactiveBackupTimer({ ...hourly, laneActive: false, enabled: false })).toBe(true)
  expect(inactiveBackupTimer({ ...hourly, enabled: false })).toBe(true)
  expect(inactiveBackupTimer({ ...hourly, crondRunning: false })).toBe(true)
  expect(inactiveBackupTimer({ preset: 'Off', enabled: false, crondRunning: false })).toBe(false)
})
