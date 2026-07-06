import { ref } from 'vue'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import FirmwareView from './FirmwareView.vue'
import { ApiError } from '@/api/client'

const mockRemove = vi.fn()
const mockLoad = vi.fn()
const mockToast = {
  success: vi.fn(),
  error: vi.fn(),
  info: vi.fn(),
}

const firmwareRef = ref({
  DEV: {
    Normal: {
      latest: '20240101',
      url: 'fw.bin',
      md5: 'd41d8cd98f00b204e9800998ecf8427e',
      updateInfoFile: 'fw.json',
    },
  },
})
const loadingRef = ref(false)
const loadedRef = ref(true)

vi.mock('@/stores/firmware', () => ({
  useFirmwareStore: () => {
    const store = {
      load: mockLoad,
      remove: mockRemove,
    }
    Object.defineProperties(store, {
      firmware: {
        get: () => firmwareRef.value,
      },
      loaded: {
        get: () => loadedRef.value,
      },
      loading: {
        get: () => loadingRef.value,
      },
      devices: {
        get: () => Object.keys(firmwareRef.value),
      },
      rows: {
        get: () =>
          Object.entries(firmwareRef.value).flatMap(([device, variants]) =>
            Object.entries(variants).map(([variant, entry]) => ({ device, variant, entry })),
          ),
      },
    })
    return store
  },
}))

vi.mock('@/composables/useToast', () => ({
  useToast: () => mockToast,
}))

describe('FirmwareView delete flow', () => {
  beforeEach(() => {
    mockRemove.mockReset()
    mockLoad.mockReset()
    mockToast.success.mockReset()
    mockToast.error.mockReset()
    mockToast.info.mockReset()
    firmwareRef.value = {
      DEV: {
        Normal: {
          latest: '20240101',
          url: 'fw.bin',
          md5: 'd41d8cd98f00b204e9800998ecf8427e',
          updateInfoFile: 'fw.json',
        },
      },
    }
    loadingRef.value = false
    loadedRef.value = true
  })

  function mountView() {
    return mount(FirmwareView, {
      global: {
        stubs: {
          EntryEditorModal: true,
        },
      },
    })
  }

  async function openDeleteModal(wrapper: ReturnType<typeof mountView>) {
    const buttons = wrapper.findAll('button')
    const deleteButton = buttons.find((b) => b.text() === '删除')
    expect(deleteButton).toBeTruthy()
    await deleteButton!.trigger('click')
    await flushPromises()
  }

  it('closes the modal and shows deleted file names on success', async () => {
    mockRemove.mockResolvedValue(['fw.bin', 'fw.json'])

    const wrapper = mountView()
    await openDeleteModal(wrapper)
    expect(wrapper.text()).toContain('确认删除条目')

    const confirmButton = wrapper.findAll('button').find((b) => b.text() === '确认删除')
    expect(confirmButton).toBeTruthy()
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockRemove).toHaveBeenCalledWith('DEV', 'Normal')
    expect(mockToast.success).toHaveBeenCalledWith('已删除条目，同时删除文件：fw.bin、fw.json')
    expect(mockToast.error).not.toHaveBeenCalled()
    expect(wrapper.text()).not.toContain('确认删除条目')
  })

  it('closes the modal and shows generic success when no files were removed', async () => {
    mockRemove.mockResolvedValue([])

    const wrapper = mountView()
    await openDeleteModal(wrapper)

    const confirmButton = wrapper.findAll('button').find((b) => b.text() === '确认删除')
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockToast.success).toHaveBeenCalledWith('已删除条目（无独占关联文件需删除）')
    expect(wrapper.text()).not.toContain('确认删除条目')
  })

  it('keeps the modal open and shows backend error when delete fails', async () => {
    mockRemove.mockRejectedValue(new ApiError(500, '删除失败：entry not found'))

    const wrapper = mountView()
    await openDeleteModal(wrapper)

    const confirmButton = wrapper.findAll('button').find((b) => b.text() === '确认删除')
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockToast.error).toHaveBeenCalledWith('删除失败：entry not found')
    expect(mockToast.success).not.toHaveBeenCalled()
    expect(wrapper.text()).toContain('确认删除条目')
  })

  it('shows fallback error text for non-ApiError failures', async () => {
    mockRemove.mockRejectedValue(new Error('boom'))

    const wrapper = mountView()
    await openDeleteModal(wrapper)

    const confirmButton = wrapper.findAll('button').find((b) => b.text() === '确认删除')
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockToast.error).toHaveBeenCalledWith('删除失败')
    expect(wrapper.text()).toContain('确认删除条目')
  })

  it('prevents duplicate delete requests while one is already in flight', async () => {
    let resolveDelete: ((value: string[]) => void) | null = null
    mockRemove.mockImplementation(
      () =>
        new Promise<string[]>((resolve) => {
          resolveDelete = resolve
        }),
    )

    const wrapper = mountView()
    await openDeleteModal(wrapper)

    const confirmButton = wrapper.findAll('button').find((b) => b.text() === '确认删除')
    expect(confirmButton).toBeTruthy()

    await Promise.all([confirmButton!.trigger('click'), confirmButton!.trigger('click')])
    await flushPromises()

    expect(mockRemove).toHaveBeenCalledTimes(1)
    expect(wrapper.text()).toContain('删除中…')

    resolveDelete!([])
    await flushPromises()

    expect(wrapper.text()).not.toContain('确认删除条目')
  })
})
