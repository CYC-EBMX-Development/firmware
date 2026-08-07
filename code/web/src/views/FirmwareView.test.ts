import { ref } from 'vue'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import FirmwareView from './FirmwareView.vue'
import EntryEditorModal from '@/components/EntryEditorModal.vue'
import { ApiError } from '@/api/client'

const mockRemove = vi.fn()
const mockLoad = vi.fn()
const mockToast = {
  success: vi.fn(),
  error: vi.fn(),
  info: vi.fn(),
}

const mockStatus = vi.fn()
const mockValidate = vi.fn()
const mockPublish = vi.fn()

vi.mock('@/api', () => ({
  api: {
    status: (...args: unknown[]) => mockStatus(...args),
    validate: (...args: unknown[]) => mockValidate(...args),
    publish: (...args: unknown[]) => mockPublish(...args),
  },
}))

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
    mockStatus.mockReset()
    mockValidate.mockReset()
    mockPublish.mockReset()
    mockStatus.mockResolvedValue({ hasChanges: false })
    mockValidate.mockResolvedValue({ ok: true })
    mockPublish.mockResolvedValue({ success: true })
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

describe('FirmwareView publish flow', () => {
  beforeEach(() => {
    mockToast.success.mockReset()
    mockToast.error.mockReset()
    mockToast.info.mockReset()
    mockStatus.mockReset()
    mockValidate.mockReset()
    mockPublish.mockReset()
    mockLoad.mockReset()
    mockValidate.mockResolvedValue({ ok: true })
    mockPublish.mockResolvedValue({ success: true })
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

  function publishButton(wrapper: ReturnType<typeof mountView>) {
    return wrapper
      .findAll('button')
      .find((b) => ['发布', '继续发布', '无改动', '状态异常', '发布中…'].includes(b.text()))
  }

  it('disables the publish button when there are no changes', async () => {
    mockStatus.mockResolvedValue({ hasChanges: false })

    const wrapper = mountView()
    await flushPromises()

    const btn = publishButton(wrapper)
    expect(btn).toBeTruthy()
    expect(btn!.text()).toBe('无改动')
    expect(btn!.attributes('disabled')).toBeDefined()
  })

  it('does not show firmware filename or MD5 columns in the list', async () => {
    mockStatus.mockResolvedValue({ hasChanges: false })

    const wrapper = mountView()
    await flushPromises()

    const headers = wrapper.findAll('th').map((header) => header.text())
    expect(headers).toEqual(['变体', '版本(latest)', '更新说明', '操作'])
  })

  it('refreshes both firmware data and publish status from the toolbar', async () => {
    mockStatus.mockResolvedValue({ hasChanges: false })

    const wrapper = mountView()
    await flushPromises()
    mockLoad.mockClear()
    mockStatus.mockClear()

    const refreshButton = wrapper.findAll('button').find((b) => b.text() === '刷新')
    await refreshButton!.trigger('click')
    await flushPromises()

    expect(mockLoad).toHaveBeenCalledTimes(1)
    expect(mockStatus).toHaveBeenCalledTimes(1)
  })

  it('refreshes publish status after firmware upload in the editor', async () => {
    mockStatus
      .mockResolvedValueOnce({ hasChanges: false })
      .mockResolvedValueOnce({ hasChanges: true })

    const wrapper = mountView()
    await flushPromises()

    expect(publishButton(wrapper)!.text()).toBe('无改动')

    const editButton = wrapper.findAll('button').find((b) => b.text() === '编辑')
    await editButton!.trigger('click')
    await wrapper.findComponent(EntryEditorModal).vm.$emit('firmware-uploaded')
    await flushPromises()

    expect(mockStatus).toHaveBeenCalledTimes(2)
    expect(publishButton(wrapper)!.text()).toBe('发布')
    expect(publishButton(wrapper)!.attributes('disabled')).toBeUndefined()
  })

  it('keeps local changes publishable when remote status is unavailable', async () => {
    mockStatus.mockResolvedValue({
      hasChanges: true,
      changedPaths: ['cyc/new-firmware.bin'],
      ahead: 0,
      behind: 0,
      diverged: false,
      needsSync: false,
      remoteStatusAvailable: false,
    })

    const wrapper = mountView()
    await flushPromises()

    expect(publishButton(wrapper)!.text()).toBe('发布')
    expect(publishButton(wrapper)!.attributes('disabled')).toBeUndefined()
    expect(wrapper.text()).toContain('已检测到本地改动，但暂时无法连接远端')
  })

  it('shows a status error instead of no changes when status loading fails', async () => {
    mockStatus.mockRejectedValue(new ApiError(500, '获取发布状态失败'))

    const wrapper = mountView()
    await flushPromises()

    expect(publishButton(wrapper)!.text()).toBe('状态异常')
    expect(publishButton(wrapper)!.attributes('disabled')).toBeDefined()
    expect(wrapper.text()).toContain('无法获取发布状态')
  })

  it('enables continuing publish when local commits are waiting to push', async () => {
    mockStatus
      .mockResolvedValueOnce({
        hasChanges: false,
        changedPaths: [],
        ahead: 1,
        behind: 2,
        diverged: true,
        needsSync: true,
      })
      .mockResolvedValueOnce({
        hasChanges: false,
        changedPaths: [],
        ahead: 1,
        behind: 2,
        diverged: true,
        needsSync: true,
      })
    mockPublish.mockResolvedValue({ success: true })

    const wrapper = mountView()
    await flushPromises()

    const btn = publishButton(wrapper)
    expect(btn).toBeTruthy()
    expect(btn!.text()).toBe('继续发布')
    expect(btn!.attributes('disabled')).toBeUndefined()
    expect(wrapper.text()).toContain('远端已更新，本地有 1 个待发布提交')

    await btn!.trigger('click')
    await flushPromises()

    expect(mockValidate).toHaveBeenCalledTimes(1)
    expect(wrapper.text()).toContain('确认发布到线上')
  })

  it('validates then opens the confirm dialog and publishes successfully', async () => {
    mockStatus
      .mockResolvedValueOnce({ hasChanges: true })
      .mockResolvedValueOnce({ hasChanges: true })
      .mockResolvedValue({ hasChanges: false })

    const wrapper = mountView()
    await flushPromises()

    const btn = publishButton(wrapper)
    expect(btn!.text()).toBe('发布')
    await btn!.trigger('click')
    await flushPromises()

    expect(mockValidate).toHaveBeenCalledTimes(1)
    expect(wrapper.text()).toContain('确认发布到线上')

    const confirmBtn = wrapper.findAll('button').find((b) => b.text() === '确认发布')
    await confirmBtn!.trigger('click')
    await flushPromises()

    expect(mockPublish).toHaveBeenCalledTimes(1)
    expect(mockToast.success).toHaveBeenCalledWith('发布成功')
    expect(wrapper.text()).not.toContain('确认发布到线上')
  })

  it('rechecks changes before publishing and blocks a stale clean state', async () => {
    mockStatus.mockResolvedValueOnce({ hasChanges: true }).mockResolvedValueOnce({ hasChanges: false })

    const wrapper = mountView()
    await flushPromises()

    const btn = publishButton(wrapper)
    expect(btn!.text()).toBe('发布')
    await btn!.trigger('click')
    await flushPromises()

    expect(mockStatus).toHaveBeenCalledTimes(2)
    expect(mockValidate).not.toHaveBeenCalled()
    expect(mockPublish).not.toHaveBeenCalled()
    expect(mockToast.info).toHaveBeenCalledWith('没有可发布的改动')
    expect(publishButton(wrapper)!.text()).toBe('无改动')
  })

  it('blocks publishing when the consistency check fails', async () => {
    mockStatus.mockResolvedValue({ hasChanges: true })
    mockValidate.mockResolvedValue({ ok: false })

    const wrapper = mountView()
    await flushPromises()

    await publishButton(wrapper)!.trigger('click')
    await flushPromises()

    expect(mockValidate).toHaveBeenCalledTimes(1)
    expect(mockPublish).not.toHaveBeenCalled()
    expect(mockToast.error).toHaveBeenCalledWith('固件检查未通过，暂不可发布')
    expect(wrapper.text()).not.toContain('确认发布到线上')
  })

  it('shows a failure toast and keeps the dialog when publish fails', async () => {
    mockStatus.mockResolvedValue({ hasChanges: true })
    mockPublish.mockRejectedValue(new ApiError(400, '发布失败'))

    const wrapper = mountView()
    await flushPromises()

    await publishButton(wrapper)!.trigger('click')
    await flushPromises()

    const confirmBtn = wrapper.findAll('button').find((b) => b.text() === '确认发布')
    await confirmBtn!.trigger('click')
    await flushPromises()

    expect(mockToast.error).toHaveBeenCalledWith('发布失败')
    expect(wrapper.text()).toContain('确认发布到线上')
  })
})
