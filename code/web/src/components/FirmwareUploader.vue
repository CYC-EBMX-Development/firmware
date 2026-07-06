<script setup lang="ts">
import { ref } from 'vue'
import { api } from '@/api'
import { ApiError } from '@/api/client'
import type { UploadResult } from '@/api/types'

const emit = defineEmits<{ (e: 'uploaded', result: UploadResult): void }>()

const fileInput = ref<HTMLInputElement | null>(null)
const uploading = ref(false)
const progress = ref(0)
const error = ref('')
const lastResult = ref<UploadResult | null>(null)

function pick() {
  fileInput.value?.click()
}

async function onChange(e: Event) {
  const input = e.target as HTMLInputElement
  const file = input.files?.[0]
  if (!file) return
  await doUpload(file)
  input.value = ''
}

async function onDrop(e: DragEvent) {
  const file = e.dataTransfer?.files?.[0]
  if (file) await doUpload(file)
}

async function doUpload(file: File) {
  error.value = ''
  if (!file.name.toLowerCase().endsWith('.bin')) {
    error.value = '仅支持 .bin 固件文件'
    return
  }
  uploading.value = true
  progress.value = 0
  try {
    const res = await api.upload(file, (p) => (progress.value = p))
    lastResult.value = res
    emit('uploaded', res)
  } catch (err) {
    error.value = err instanceof ApiError ? err.message : '上传失败'
  } finally {
    uploading.value = false
  }
}
</script>

<template>
  <div
    class="uploader"
    :class="{ busy: uploading }"
    @click="pick"
    @dragover.prevent
    @drop.prevent="onDrop"
  >
    <input ref="fileInput" type="file" accept=".bin" hidden @change="onChange" />
    <template v-if="uploading">
      <div class="progress-wrap">
        <div class="progress-bar" :style="{ width: progress + '%' }"></div>
      </div>
      <span class="muted">上传中… {{ progress }}%</span>
    </template>
    <template v-else>
      <span class="hint">点击选择或拖入 <strong>.bin</strong> 固件文件上传</span>
      <span v-if="lastResult" class="done">
        ✓ 已上传 <span class="mono">{{ lastResult.url }}</span>
      </span>
    </template>
  </div>
  <p v-if="error" class="err">{{ error }}</p>
</template>

<style scoped>
.uploader {
  border: 1.5px dashed var(--border);
  border-radius: var(--radius);
  padding: 18px;
  text-align: center;
  cursor: pointer;
  background: #fafbfc;
  transition: border-color 0.15s, background 0.15s;
  display: flex;
  flex-direction: column;
  gap: 8px;
  align-items: center;
}

.uploader:hover {
  border-color: var(--primary);
  background: #f5f8ff;
}

.uploader.busy {
  cursor: default;
}

.hint {
  font-size: 13px;
  color: var(--muted);
}

.done {
  font-size: 12px;
  color: var(--success);
}

.progress-wrap {
  width: 100%;
  height: 8px;
  background: #e5e7eb;
  border-radius: 999px;
  overflow: hidden;
}

.progress-bar {
  height: 100%;
  background: var(--primary);
  transition: width 0.2s;
}

.err {
  color: var(--danger);
  font-size: 12px;
  margin: 6px 0 0;
}
</style>
