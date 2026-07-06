import { beforeEach, describe, expect, it, vi } from 'vitest'
import { createPinia, setActivePinia } from 'pinia'
import { useFirmwareStore } from './firmware'
import { api } from '@/api'

vi.mock('@/api', () => ({
  api: {
    deleteEntry: vi.fn(),
  },
}))

describe('firmware store remove', () => {
  beforeEach(() => {
    setActivePinia(createPinia())
    vi.clearAllMocks()
  })

  it('normalizes missing deletedFiles to an empty array', async () => {
    vi.mocked(api.deleteEntry).mockResolvedValue({
      firmware: {},
      deletedFiles: null,
    } as never)

    const store = useFirmwareStore()
    const deleted = await store.remove('DEV', 'Normal')

    expect(deleted).toEqual([])
    expect(store.firmware).toEqual({})
  })
})
