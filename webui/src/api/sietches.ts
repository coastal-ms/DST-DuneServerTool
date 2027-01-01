// Sietches API — configure the number of Survival_1 (Hagga) shards + per-sietch names
import { api, withOnlinePlayerGuard } from './client'

export interface Sietch {
  setIndex: number
  sietchNumber?: number
  map: string
  partitionId?: number
  partitions: number[]
  replicas: number | null
  memoryLimit: string | null
  name?: string | null
}

export interface SietchOverview {
  ok: boolean
  ns: string
  name: string
  desertCount?: number
  desertInstances?: { partitionId: number; name: string; enabled?: boolean; canDisable?: boolean }[]
  sietchCount: number
  named?: boolean
  sietches: Sietch[]
  vmRamGB: number
  hostRamGB: number
  ramPerSietchGB: number
  baseInfraGB: number
  estimatedAfterAddGB: number
  willExceedHostRam: boolean
  maxPartitionId: number
}

export interface SietchMutation {
  ok: boolean
  message?: string
  partitionId?: number
  sietchNumber?: number
  removedPartition?: number
  count?: number
  named?: boolean
  sietches?: { dimension: number; partitionId: number; name: string | null }[]
  raw?: string
}

export function getSietches() {
  return api<SietchOverview>('/api/sietches')
}

export function setDeepDesertEnabled(partition: number, enabled: boolean) {
  return withOnlinePlayerGuard(force =>
    api<SietchMutation>(`/api/sietches/config${force ? '?force=true' : ''}`, {
      method: 'POST',
      body: JSON.stringify({ desertEnabled: { [partition]: enabled } }),
    }),
  )
}

// Bulk configure: set the number of Hagga sietches (1-6), optionally naming each,
// then clean-restart the battlegroup.
export function setSietchConfig(count: number, names: string[], applyNames: boolean, desertCount?: number,
  desertNames?: Record<number, string>, desertNamesOnly?: true) {
  return withOnlinePlayerGuard(force =>
    api<SietchMutation>(`/api/sietches/config${force ? '?force=true' : ''}`, {
      method: 'POST',
      body: JSON.stringify({ count, names, applyNames, desertCount, desertNames, desertNamesOnly }),
    }),
  )
}
