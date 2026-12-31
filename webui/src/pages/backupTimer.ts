import type { BackupSchedule } from '../api/types'

// Older guests report Ready when the selected backend is paused.
export function inactiveBackupTimer(schedule: Pick<BackupSchedule, 'preset' | 'enabled' | 'laneActive' | 'crondRunning'>) {
  return schedule.preset !== 'Off' &&
    (schedule.laneActive === false || !schedule.enabled || !schedule.crondRunning)
}
