import { describe, expect, it } from 'vitest'
import { mapLabel } from '../src/util/mapLabel'

describe('Retail map labels', () => {
  it.each([
    ['CB_Story_DestroyedZanovar', 'Zanovar'],
    ['CB_Story_OrbitalMonitor', 'Arrakeen Spaceport'],
    ['CB_Arrakis_Story_Paranoid_PrayerRoom', 'Place of Contemplation'],
    ['CB_Arrakis_Story_Glutton_DiningRoom', "The Glutton's Dining Room"],
    ['CB_Arrakis_Generic_Sietch_Room', 'Sietch Talab'],
    ['CB_Ecolab_Bronze_Green_024', 'Testing Station 24'],
    ['CB_Ecolab_Bronze_Green_089', 'Testing Station 89'],
    ['CB_Ecolab_Bronze_Green_136', 'Testing Station 136'],
    ['CB_Ecolab_Bronze_Green_152', 'Testing Station 152'],
    ['CB_Ecolab_Bronze_Green_195', 'Testing Station 195'],
  ])('labels %s as %s', (map, label) => {
    expect(mapLabel(map)).toBe(label)
  })
})
