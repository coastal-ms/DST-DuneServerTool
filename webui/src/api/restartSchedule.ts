// Scheduled BG restart API — DST-driven daily restart with an optional
// pre-restart in-game broadcast and a Funcom server-update check.
import { api } from './client'

export interface RestartSchedule {
  backend?: 'nextgen'
  timeZone?: string
  enabled: boolean
  time: string                 // 24h HH:mm in the DST host's local time
  broadcastLeadMinutes: number // 0 = no broadcast
  applyFuncomUpdates: boolean  // opt-in: apply available Funcom updates during daily maintenance
  discordEnabled: boolean
  discordNotifyOnline: boolean
  discordNotifyOffline: boolean
  discordNotifyRestarting: boolean
  discordNotifyUpdate: boolean
  discordWebhookSet: boolean   // whether a webhook URL is stored (URL is write-only)
  discordMentionId: string     // role id or 'everyone'/'here' to ping; '' = no ping
  lastRestartDate: string
  lastResult: string
  updateFailure?: {
    occurredAt: string
    source: 'steamcmd' | 'server-update'
    code: string
    installedBuild: string
    latestBuild: string
    action: string
    exitCode: number
  } | null
  updateAvailable: boolean
  installedBuild: string
  latestBuild: string
  updateCheckedAt: string
  automationMessage?: string
}

export interface FuncomUpdateResult {
  ok: boolean
  available: boolean
  installedBuild: string
  latestBuild: string
  checkedAt: string
  message: string
}

export function getRestartSchedule() {
  return api<RestartSchedule>('/api/restart-schedule')
}

export function saveRestartSchedule(body: {
  enabled: boolean
  time: string
  broadcastLeadMinutes: number
  applyFuncomUpdates: boolean
  discordEnabled: boolean
  discordNotifyOnline: boolean
  discordNotifyOffline: boolean
  discordNotifyRestarting: boolean
  discordNotifyUpdate: boolean
  discordWebhookUrl?: string   // omit to leave the stored URL unchanged
  discordMentionId?: string    // omit to leave the stored mention unchanged
  timeZone?: string
}) {
  return api<RestartSchedule>('/api/restart-schedule', {
    method: 'PUT',
    body: JSON.stringify(body),
  })
}

export function checkFuncomUpdate() {
  return api<FuncomUpdateResult>('/api/restart-schedule/check-update', {
    method: 'POST',
  })
}

export function testDiscordWebhook() {
  return api<{ ok: boolean; message: string }>('/api/restart-schedule/test-discord', {
    method: 'POST',
  })
}
