<script setup lang="ts">
import { computed, reactive, ref } from 'vue'
import BaseModal from './BaseModal.vue'
import FirmwareUploader from './FirmwareUploader.vue'
import UpdateInfoEditor from './UpdateInfoEditor.vue'
import { useFirmwareStore } from '@/stores/firmware'
import { useToast } from '@/composables/useToast'
import { ApiError } from '@/api/client'
import {
  isBinName,
  isLowerHexMd5,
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

const isMd5Valid = computed(() => isLowerHexMd5(form.md5))
const isDateValid = computed(() => isYyyymmdd(form.latest))

function onUploaded(res: UploadResult) {
  form.url = res.url
  form.md5 = res.md5
  toast.success(`上传成功，已回填 MD5（${(res.size / 1024).toFixed(0)} KB）`)
  emit('firmware-uploaded')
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
      <FirmwareUploader @uploaded="onUploaded" />
    </div>

    <div class="row">
      <div class="field" style="flex: 1">
        <label>
          固件文件名 (url)
          <span v-if="form.url && !isBinName(form.url)" class="bad">需 .bin</span>
        </label>
        <input v-model="form.url" class="mono" placeholder="xxx.bin" />
      </div>
      <div class="field" style="width: 140px">
        <label>
          版本日期 (latest)
          <span v-if="form.latest && !isDateValid" class="bad">YYYYMMDD</span>
        </label>
        <input v-model="form.latest" class="mono" placeholder="20260630" maxlength="8" />
      </div>
    </div>

    <div class="field">
      <label>
        MD5
        <span v-if="form.md5 && !isMd5Valid" class="bad">须为32位小写十六进制</span>
        <span v-else-if="isMd5Valid" class="ok">✓</span>
      </label>
      <input v-model="form.md5" class="mono" placeholder="上传后自动回填，或手动填写" />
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
</template>

<style scoped>
.bad {
  color: var(--danger);
  font-size: 12px;
  margin-left: 6px;
}

.ok {
  color: var(--success);
  margin-left: 6px;
}

.ui-actions {
  margin-top: 8px;
}
</style>
