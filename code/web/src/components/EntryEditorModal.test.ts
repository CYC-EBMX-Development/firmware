import { beforeEach, describe, expect, it, vi } from 'vitest'
import { flushPromises, mount } from '@vue/test-utils'
import EntryEditorModal from './EntryEditorModal.vue'
import FirmwareUploader from './FirmwareUploader.vue'
import { ApiError } from '@/api/client'

const mockDeleteUploadedFirmware = vi.fn()
const mockToast = {
  success: vi.fn(),
  error: vi.fn(),
  info: vi.fn(),
}

vi.mock('@/api', () => ({
  api: {
    deleteUploadedFirmware: (...args: unknown[]) => mockDeleteUploadedFirmware(...args),
  },
}))

vi.mock('@/stores/firmware', () => ({
  useFirmwareStore: () => ({
    entryExists: () => false,
    upsert: vi.fn(),
  }),
}))

vi.mock('@/composables/useToast', () => ({
  useToast: () => mockToast,
}))

function mountModal(mode: 'create' | 'edit' = 'create') {
  return mount(EntryEditorModal, {
    props: {
      mode,
      ...(mode === 'edit'
        ? {
            device: 'DEV',
            variant: 'Normal',
            entry: {
              latest: '20260630',
              url: 'released.bin',
              md5: '445004340558eb8b81a12daf7d12b1c8',
            },
          }
        : {}),
    },
    global: {
      stubs: {
        FirmwareUploader: true,
        UpdateInfoEditor: true,
      },
    },
  })
}

async function uploadFirmware(wrapper: ReturnType<typeof mountModal>) {
  await wrapper.findComponent(FirmwareUploader).vm.$emit('uploaded', {
    url: 'pending.bin',
    md5: '445004340558eb8b81a12daf7d12b1c8',
    size: 1024,
  })
  await flushPromises()
}

describe('EntryEditorModal uploaded firmware deletion', () => {
  beforeEach(() => {
    mockDeleteUploadedFirmware.mockReset()
    mockToast.success.mockReset()
    mockToast.error.mockReset()
  })

  it('asks for confirmation and clears an uncommitted upload after deletion', async () => {
    mockDeleteUploadedFirmware.mockResolvedValue({ file: 'pending.bin' })
    const wrapper = mountModal()
    await uploadFirmware(wrapper)

    expect(wrapper.text()).toContain('pending.bin')
    const deleteButton = wrapper.findAll('button').find((button) => button.text() === '删除已上传固件')
    await deleteButton!.trigger('click')

    expect(wrapper.text()).toContain('确认删除已上传固件')
    const confirmButton = wrapper.findAll('button').find((button) => button.text() === '确认删除')
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockDeleteUploadedFirmware).toHaveBeenCalledWith({ file: 'pending.bin' })
    expect(mockToast.success).toHaveBeenCalledWith('已删除上传的固件')
    expect(wrapper.emitted('firmware-deleted')).toHaveLength(1)
    expect(wrapper.text()).not.toContain('pending.bin')
  })

  it('keeps the uploaded file when confirmation is cancelled', async () => {
    const wrapper = mountModal()
    await uploadFirmware(wrapper)

    const deleteButton = wrapper.findAll('button').find((button) => button.text() === '删除已上传固件')
    await deleteButton!.trigger('click')
    const cancelButtons = wrapper.findAll('button').filter((button) => button.text() === '取消')
    await cancelButtons.at(-1)!.trigger('click')

    expect(mockDeleteUploadedFirmware).not.toHaveBeenCalled()
    expect(wrapper.text()).toContain('pending.bin')
  })

  it('does not delete the upload when the entry modal is cancelled', async () => {
    const wrapper = mountModal()
    await uploadFirmware(wrapper)

    const cancelButton = wrapper.findAll('button').find((button) => button.text() === '取消')
    await cancelButton!.trigger('click')

    expect(wrapper.emitted('close')).toHaveLength(1)
    expect(mockDeleteUploadedFirmware).not.toHaveBeenCalled()
  })

  it('keeps the confirmation open and reports deletion failures', async () => {
    mockDeleteUploadedFirmware.mockRejectedValue(new ApiError(409, '固件已被条目引用'))
    const wrapper = mountModal()
    await uploadFirmware(wrapper)

    const deleteButton = wrapper.findAll('button').find((button) => button.text() === '删除已上传固件')
    await deleteButton!.trigger('click')
    const confirmButton = wrapper.findAll('button').find((button) => button.text() === '确认删除')
    await confirmButton!.trigger('click')
    await flushPromises()

    expect(mockToast.error).toHaveBeenCalledWith('固件已被条目引用')
    expect(wrapper.text()).toContain('确认删除已上传固件')
    expect(wrapper.text()).toContain('pending.bin')
  })

  it('does not offer deletion for an existing edit entry', () => {
    const wrapper = mountModal('edit')

    expect(wrapper.text()).toContain('released.bin')
    expect(wrapper.text()).not.toContain('删除已上传固件')
  })
})
