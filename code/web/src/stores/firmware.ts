import { defineStore } from 'pinia'
import { computed, ref } from 'vue'
import { api } from '@/api'
import type { FirmwareEntry, FirmwareMap } from '@/api/types'

export interface FlatRow {
  device: string
  variant: string
  entry: FirmwareEntry
}

export const useFirmwareStore = defineStore('firmware', () => {
  const firmware = ref<FirmwareMap>({})
  const loaded = ref(false)
  const loading = ref(false)

  const devices = computed(() => Object.keys(firmware.value))

  const rows = computed<FlatRow[]>(() => {
    const out: FlatRow[] = []
    for (const device of Object.keys(firmware.value)) {
      const variants = firmware.value[device]
      for (const variant of Object.keys(variants)) {
        out.push({ device, variant, entry: variants[variant] })
      }
    }
    return out
  })

  // Set of updateInfoFile names referenced anywhere (for cleanup awareness).
  const referencedUpdateInfo = computed<Set<string>>(() => {
    const s = new Set<string>()
    for (const r of rows.value) {
      if (r.entry.updateInfoFile) s.add(r.entry.updateInfoFile)
    }
    return s
  })

  async function load() {
    loading.value = true
    try {
      const res = await api.getFirmware()
      firmware.value = res.firmware
      loaded.value = true
    } finally {
      loading.value = false
    }
  }

  async function upsert(device: string, variant: string, entry: FirmwareEntry) {
    const res = await api.upsertEntry({ device, variant, entry })
    firmware.value = res.firmware
  }

  async function remove(device: string, variant: string): Promise<string[]> {
    const res = await api.deleteEntry({ device, variant })
    firmware.value = res.firmware
    return Array.isArray(res.deletedFiles) ? res.deletedFiles : []
  }

  function entryExists(device: string, variant: string): boolean {
    return !!firmware.value[device]?.[variant]
  }

  return {
    firmware,
    loaded,
    loading,
    devices,
    rows,
    referencedUpdateInfo,
    load,
    upsert,
    remove,
    entryExists,
  }
})
