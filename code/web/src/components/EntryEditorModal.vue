<script setup lang="ts">
import { computed, reactive, ref } from 'vue'
import BaseModal from './BaseModal.vue'
import FirmwareUploader from './FirmwareUploader.vue'
import UpdateInfoEditor from './UpdateInfoEditor.vue'
import { api } from '@/api'
import { useFirmwareStore } from '@/stores/firmware'
import { useToast } from '@/composables/useToast'
import { ApiError } from '@/api/client'
import {
  isYyyymmdd,
  suggestUpdateInfoName as deriveUpdateInfoName,
  validateEntry,
} from '@/api/validation'
import type { FirmwareEntry, UploadResult } from '@/api/types'

const props = defineProps<{
  // When editing, device/variant are fixed (read-only). When creating, empty.
  mode: 'create' | 'edit'
  device?: string
  variant?: string
  entry?: FirmwareEntry
}>()
const emit = defineEmits<{
  (e: 'close'): void
  (e: 'saved'): void
  (e: 'firmware-uploaded'): void
  (e: 'firmware-deleted'): void
}>()

const store = useFirmwareStore()
const toast = useToast()

const device = ref(props.device ?? '')
const variant = ref(props.variant ?? '')
const form = reactive<FirmwareEntry>({
  latest: props.entry?.latest ?? '',
  url: props.entry?.url ?? '',
  md5: props.entry?.md5 ?? '',
  updateInfoFile: props.entry?.updateInfoFile ?? '',
})

const saving = ref(false)
const showUpdateInfo = ref(false)
const uploadedFirmware = ref<UploadResult | null>(null)
const showDeleteUploadedConfirm = ref(false)
const deletingUploaded = ref(false)

const isDateValid = computed(() => isYyyymmdd(form.latest))

function onUploaded(res: UploadResult) {
  form.url = res.url
  form.md5 = res.md5
  uploadedFirmware.value = res
  toast.success(`上传成功，已回填 MD5（${(res.size / 1024).toFixed(0)} KB）`)
  emit('firmware-uploaded')
}

async function deleteUploadedFirmware() {
  const uploaded = uploadedFirmware.value
  if (!uploaded || deletingUploaded.value) return

  deletingUploaded.value = true
  try {
    await api.deleteUploadedFirmware({ file: uploaded.url })
    if (form.url === uploaded.url) {
      form.url = ''
      form.md5 = ''
    }
    uploadedFirmware.value = null
    showDeleteUploadedConfirm.value = false
    toast.success('已删除上传的固件')
    emit('firmware-deleted')
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '删除已上传固件失败')
  } finally {
    deletingUploaded.value = false
  }
}

function validate(): string | null {
  return validateEntry({
    mode: props.mode,
    device: device.value,
    variant: variant.value,
    entry: form,
    exists: (d, v) => store.entryExists(d, v),
  })
}

async function save() {
  const err = validate()
  if (err) {
    toast.error(err)
    return
  }
  saving.value = true
  try {
    const entry: FirmwareEntry = {
      latest: form.latest.trim(),
      url: form.url.trim(),
      md5: form.md5.trim(),
    }
    if (form.updateInfoFile && form.updateInfoFile.trim()) {
      entry.updateInfoFile = form.updateInfoFile.trim()
    }
    await store.upsert(device.value.trim(), variant.value.trim(), entry)
    toast.success('已保存条目，firmware.md5 已同步')
    emit('saved')
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '保存失败')
  } finally {
    saving.value = false
  }
}

function onUpdateInfoSaved(file: string) {
  form.updateInfoFile = file
  showUpdateInfo.value = false
}

// Suggest updateInfoFile name from the bin (replace .bin -> .json).
function suggestUpdateInfoName() {
  if (form.url) form.updateInfoFile = deriveUpdateInfoName(form.url)
}
</script>

<template>
  <BaseModal
    :title="mode === 'create' ? '新增固件条目' : '编辑固件条目'"
    :close-on-overlay="false"
    @close="emit('close')"
  >
    <div class="row">
      <div class="field" style="flex: 1">
        <label>设备 (device)</label>
        <input v-model="device" :disabled="mode === 'edit'" placeholder="如 X-9000 V3" />
      </div>
      <div class="field" style="flex: 1">
        <label>变体 (variant)</label>
        <input v-model="variant" :disabled="mode === 'edit'" placeholder="如 Normal" />
      </div>
    </div>

    <div class="field">
      <label>固件上传</label>
      <FirmwareUploader
        v-if="mode === 'edit' || !uploadedFirmware"
        @uploaded="onUploaded"
      />
      <div v-if="form.url" class="firmware-name">
        <div>
          <span class="muted">文件名：</span>
          <span class="mono">{{ form.url }}</span>
        </div>
        <button
          v-if="mode === 'create' && uploadedFirmware"
          class="danger"
          type="button"
          @click="showDeleteUploadedConfirm = true"
        >
          删除已上传固件
        </button>
      </div>
    </div>

    <div class="field">
      <label>
        版本日期 (latest)
        <span v-if="form.latest && !isDateValid" class="bad">YYYYMMDD</span>
      </label>
      <input v-model="form.latest" class="mono" placeholder="20260630" maxlength="8" />
    </div>

    <div class="field">
      <label>更新说明文件 (updateInfoFile，可选)</label>
      <div class="row">
        <input v-model="form.updateInfoFile" class="mono" placeholder="xxx.json（可留空）" />
        <button class="ghost" type="button" @click="suggestUpdateInfoName">按固件名建议</button>
      </div>
      <div class="ui-actions">
        <button class="ghost" type="button" @click="showUpdateInfo = true">
          {{ form.updateInfoFile ? '编辑多语言更新说明' : '创建多语言更新说明' }}
        </button>
      </div>
    </div>

    <template #footer>
      <button class="ghost" @click="emit('close')">取消</button>
      <button class="primary" :disabled="saving" @click="save">
        {{ saving ? '保存中…' : '保存条目' }}
      </button>
    </template>
  </BaseModal>

  <BaseModal
    v-if="showUpdateInfo"
    title="多语言更新说明编辑器"
    wide
    :close-on-overlay="false"
    @close="showUpdateInfo = false"
  >
    <UpdateInfoEditor
      :file="form.updateInfoFile || ''"
      @saved="onUpdateInfoSaved"
      @close="showUpdateInfo = false"
    />
  </BaseModal>

  <BaseModal
    v-if="showDeleteUploadedConfirm"
    title="确认删除已上传固件"
    :close-on-overlay="false"
    @close="showDeleteUploadedConfirm = false"
  >
    <p>
      确定删除尚未保存到固件条目的
      <strong class="mono">{{ uploadedFirmware?.url }}</strong> 吗？
    </p>
    <p class="muted">该操作只删除本次上传的固件文件，不会删除已提交的固件条目。</p>
    <template #footer>
      <button class="ghost" :disabled="deletingUploaded" @click="showDeleteUploadedConfirm = false">
        取消
      </button>
      <button class="danger" :disabled="deletingUploaded" @click="deleteUploadedFirmware">
        {{ deletingUploaded ? '删除中…' : '确认删除' }}
      </button>
    </template>
  </BaseModal>
</template>

<style scoped>
.bad {
  color: var(--danger);
  font-size: 12px;
  margin-left: 6px;
}

.ui-actions {
  margin-top: 8px;
}

.firmware-name {
  margin-top: 8px;
  font-size: 13px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
}
</style>
