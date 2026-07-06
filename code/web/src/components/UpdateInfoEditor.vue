<script setup lang="ts">
import { computed, reactive, ref, watch } from 'vue'
import { api } from '@/api'
import { ApiError } from '@/api/client'
import { LANGUAGES, REQUIRED_LANGUAGES } from '@/api/types'
import type { UpdateInfoContent } from '@/api/types'
import {
  buildUpdateInfoPayload,
  emptyUpdateInfoContent,
  filledLanguages,
  missingRequiredLanguages,
  normalizeUpdateInfoFileName,
} from '@/api/validation'
import { useToast } from '@/composables/useToast'
import UpdateInfoPreview from './UpdateInfoPreview.vue'

const props = defineProps<{
  // Filename to load/save (e.g. "X9000V3.json"). Empty = new file.
  file: string
}>()
const emit = defineEmits<{ (e: 'saved', file: string): void; (e: 'close'): void }>()

const toast = useToast()

const emptyContent = emptyUpdateInfoContent

const fileName = ref(props.file)
const content = reactive<UpdateInfoContent>(emptyContent())
const activeLang = ref('zh_CN')
const loading = ref(false)
const saving = ref(false)

type Field = 'version' | 'date' | 'title' | 'content'
const fieldLabels: Record<Field, string> = {
  version: '版本（含前缀，如「版本：v2.0.0」）',
  date: '日期（含前缀，如「日期：2025-12-23」）',
  title: '标题',
  content: '正文内容',
}

function setField(field: Field, lang: string, value: string) {
  content[field][lang] = value
}

// Which languages have at least one non-empty field.
const filledLangs = computed<Set<string>>(() => new Set(filledLanguages(content)))

// Required languages must have all four fields filled.
const missingRequired = computed<string[]>(() => missingRequiredLanguages(content))

function langLabel(code: string): string {
  return LANGUAGES.find((l) => l.code === code)?.label ?? code
}

async function load() {
  if (!props.file) return
  loading.value = true
  try {
    const res = await api.getUpdateInfo(props.file)
    // normalize: ensure every language key exists (so inputs bind cleanly)
    const c = res.content
    for (const field of ['version', 'date', 'title', 'content'] as Field[]) {
      const map = c[field] || {}
      for (const { code } of LANGUAGES) {
        content[field][code] = map[code] ?? ''
      }
    }
    fileName.value = res.file
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '读取更新说明失败')
  } finally {
    loading.value = false
  }
}

// Build the content to send: drop empty languages so we don't persist blanks,
// but always keep required languages.
function buildPayload(): UpdateInfoContent {
  return buildUpdateInfoPayload(content)
}

function normalizeFileName(name: string): string {
  return normalizeUpdateInfoFileName(name)
}

async function save() {
  const name = normalizeFileName(fileName.value)
  if (!name) {
    toast.error('请填写更新说明文件名')
    return
  }
  if (missingRequired.value.length > 0) {
    toast.error(`以下必填语言尚未填写完整：${missingRequired.value.map(langLabel).join('、')}`)
    return
  }
  saving.value = true
  try {
    await api.putUpdateInfo({ file: name, content: buildPayload() })
    toast.success('更新说明已保存')
    emit('saved', name)
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '保存更新说明失败')
  } finally {
    saving.value = false
  }
}

watch(
  () => props.file,
  () => {
    Object.assign(content, emptyContent())
    fileName.value = props.file
    load()
  },
  { immediate: true },
)
</script>

<template>
  <div class="editor">
    <div class="field">
      <label>更新说明文件名</label>
      <input v-model="fileName" placeholder="例如 X9000V3.json" :disabled="!!props.file" />
      <p class="muted hint">建议与固件文件同名（扩展名 .json）。</p>
    </div>

    <div class="lang-tabs">
      <button
        v-for="l in LANGUAGES"
        :key="l.code"
        class="lang-tab"
        :class="{
          active: activeLang === l.code,
          filled: filledLangs.has(l.code),
          required: REQUIRED_LANGUAGES.includes(l.code),
        }"
        @click="activeLang = l.code"
      >
        {{ l.label }}
        <span v-if="REQUIRED_LANGUAGES.includes(l.code)" class="req">*</span>
      </button>
    </div>

    <p v-if="missingRequired.length" class="warn-line">
      必填语言未填写完整：{{ missingRequired.map(langLabel).join('、') }}
    </p>

    <div class="grid">
      <div class="col">
        <div class="field">
          <label>{{ fieldLabels.version }}</label>
          <input
            :value="content.version[activeLang]"
            @input="setField('version', activeLang, ($event.target as HTMLInputElement).value)"
          />
        </div>
        <div class="field">
          <label>{{ fieldLabels.date }}</label>
          <input
            :value="content.date[activeLang]"
            @input="setField('date', activeLang, ($event.target as HTMLInputElement).value)"
          />
        </div>
        <div class="field">
          <label>{{ fieldLabels.title }}</label>
          <input
            :value="content.title[activeLang]"
            @input="setField('title', activeLang, ($event.target as HTMLInputElement).value)"
          />
        </div>
        <div class="field">
          <label>
            {{ fieldLabels.content }}
            <span class="muted">— 以 <code>## </code> 开头的行是小标题</span>
          </label>
          <textarea
            rows="10"
            :value="content.content[activeLang]"
            placeholder="## 新增功能&#10;· 描述一行普通文本"
            @input="setField('content', activeLang, ($event.target as HTMLTextAreaElement).value)"
          ></textarea>
        </div>
      </div>

      <div class="col">
        <label>实时预览（{{ langLabel(activeLang) }}）</label>
        <div class="preview-card">
          <div class="pv-title">{{ content.title[activeLang] || '（标题）' }}</div>
          <div class="pv-meta muted">
            <span>{{ content.version[activeLang] }}</span>
            <span v-if="content.date[activeLang]"> · {{ content.date[activeLang] }}</span>
          </div>
          <UpdateInfoPreview :content="content.content[activeLang] || ''" />
        </div>
      </div>
    </div>

    <div class="actions">
      <button class="ghost" @click="emit('close')">取消</button>
      <span class="spacer"></span>
      <button class="primary" :disabled="saving || loading" @click="save">
        {{ saving ? '保存中…' : '保存更新说明' }}
      </button>
    </div>
  </div>
</template>

<style scoped>
.lang-tabs {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  margin-bottom: 12px;
}

.lang-tab {
  padding: 4px 10px;
  font-size: 12px;
  border-radius: 999px;
  position: relative;
}

.lang-tab.active {
  background: var(--primary);
  border-color: var(--primary);
  color: #fff;
}

.lang-tab.filled:not(.active) {
  border-color: var(--success);
  color: var(--success);
}

.lang-tab .req {
  color: var(--danger);
  margin-left: 2px;
}

.lang-tab.active .req {
  color: #fee2e2;
}

.warn-line {
  color: var(--warn);
  font-size: 12px;
  margin: 0 0 12px;
}

.grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 20px;
}

textarea {
  font-family: 'SF Mono', 'Menlo', monospace;
  font-size: 12px;
  resize: vertical;
}

.hint {
  font-size: 12px;
  margin: 4px 0 0;
}

.preview-card {
  border: 1px solid var(--border);
  border-radius: var(--radius);
  padding: 14px;
  background: #fafbfc;
}

.pv-title {
  font-weight: 600;
  font-size: 15px;
}

.pv-meta {
  font-size: 12px;
  margin: 2px 0 10px;
}

code {
  background: #eef2ff;
  padding: 0 4px;
  border-radius: 4px;
  font-size: 12px;
}

.actions {
  display: flex;
  align-items: center;
  margin-top: 18px;
}

@media (max-width: 720px) {
  .grid {
    grid-template-columns: 1fr;
  }
}
</style>
