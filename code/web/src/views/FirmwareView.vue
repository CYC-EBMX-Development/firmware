<script setup lang="ts">
import { computed, onMounted, onUnmounted, ref } from 'vue'
import { useFirmwareStore } from '@/stores/firmware'
import { useToast } from '@/composables/useToast'
import { ApiError } from '@/api/client'
import { api } from '@/api'
import EntryEditorModal from '@/components/EntryEditorModal.vue'
import BaseModal from '@/components/BaseModal.vue'
import type { FirmwareEntry, StatusResult } from '@/api/types'

const store = useFirmwareStore()
const toast = useToast()

const search = ref('')
const editor = ref<{
  mode: 'create' | 'edit'
  device?: string
  variant?: string
  entry?: FirmwareEntry
} | null>(null)

const confirmDelete = ref<{ device: string; variant: string } | null>(null)
const deleting = ref(false)

const hasChanges = ref(false)
const publishStatus = ref<StatusResult | null>(null)
const publishStatusFailed = ref(false)
const checkingPublish = ref(false)
const confirmPublish = ref(false)
const publishing = ref(false)

onMounted(async () => {
  window.addEventListener('focus', refreshPublishStatusOnFocus)
  document.addEventListener('visibilitychange', refreshPublishStatusOnVisible)
  if (!store.loaded) await reload()
  await refreshPublishStatus()
})

onUnmounted(() => {
  window.removeEventListener('focus', refreshPublishStatusOnFocus)
  document.removeEventListener('visibilitychange', refreshPublishStatusOnVisible)
})

async function reload() {
  try {
    await store.load()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '加载固件列表失败')
  }
}

async function refreshAll() {
  await Promise.all([reload(), refreshPublishStatus()])
}

async function refreshPublishStatus() {
  checkingPublish.value = true
  try {
    const res = await api.status()
    publishStatus.value = res
    publishStatusFailed.value = false
    hasChanges.value = res.hasChanges
    return canPublishFromStatus(res)
  } catch {
    publishStatus.value = null
    publishStatusFailed.value = true
    hasChanges.value = false
    return false
  } finally {
    checkingPublish.value = false
  }
}

async function openPublish() {
  if (publishing.value || checkingPublish.value) return
  const canPublish = await refreshPublishStatus()
  if (!canPublish) {
    toast.info('没有可发布的改动')
    return
  }
  try {
    const res = await api.validate()
    if (!res.ok) {
      toast.error('固件检查未通过，暂不可发布')
      return
    }
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '发布检查失败')
    return
  }
  confirmPublish.value = true
}

function canPublishFromStatus(status: StatusResult | null) {
  return !!status && (status.hasChanges || status.ahead > 0)
}

const canPublish = computed(() => canPublishFromStatus(publishStatus.value))

const publishButtonText = computed(() => {
  if (publishing.value) return '发布中…'
  if (publishStatusFailed.value) return '状态异常'
  if (publishStatus.value?.ahead && !hasChanges.value) return '继续发布'
  if (hasChanges.value) return '发布'
  return '无改动'
})

const publishStatusText = computed(() => {
  if (publishStatusFailed.value) {
    return '无法获取发布状态，请检查后端服务后重试'
  }
  const status = publishStatus.value
  if (!status) return ''
  if (status.remoteStatusAvailable === false) {
    return status.hasChanges
      ? '已检测到本地改动，但暂时无法连接远端；发布时将重试'
      : '暂时无法连接远端，无法确认是否有待推送提交'
  }
  if (status.diverged) {
    return `远端已更新，本地有 ${status.ahead} 个待发布提交；发布时会先同步`
  }
  if (status.behind > 0 && status.hasChanges) {
    return `远端有 ${status.behind} 个新提交；发布时会先同步`
  }
  if (status.ahead > 0 && !status.hasChanges) {
    return `本地有 ${status.ahead} 个待推送发布提交`
  }
  return ''
})

function refreshPublishStatusOnFocus() {
  void refreshPublishStatus()
}

function refreshPublishStatusOnVisible() {
  if (!document.hidden) {
    void refreshPublishStatus()
  }
}

async function doPublish() {
  if (publishing.value) return
  publishing.value = true
  try {
    await api.publish({})
    toast.success('发布成功')
    confirmPublish.value = false
    await refreshPublishStatus()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '发布失败')
  } finally {
    publishing.value = false
  }
}

// Group rows by device, honoring search filter.
const grouped = computed(() => {
  const q = search.value.trim().toLowerCase()
  const out: { device: string; variants: { variant: string; entry: FirmwareEntry }[] }[] = []
  for (const device of store.devices) {
    const variants = store.firmware[device]
    const rows = Object.keys(variants)
      .map((variant) => ({ variant, entry: variants[variant] }))
      .filter((r) => {
        if (!q) return true
        return (
          device.toLowerCase().includes(q) ||
          r.variant.toLowerCase().includes(q) ||
          r.entry.url.toLowerCase().includes(q)
        )
      })
    if (rows.length) out.push({ device, variants: rows })
  }
  return out
})

function openCreate() {
  editor.value = { mode: 'create' }
}

function openEdit(device: string, variant: string, entry: FirmwareEntry) {
  editor.value = { mode: 'edit', device, variant, entry }
}

function onSaved() {
  editor.value = null
  toast.info('已更新本地列表；可用工具栏「发布」按钮提交到线上')
  refreshPublishStatus()
}

async function doDelete() {
  if (!confirmDelete.value || deleting.value) return
  deleting.value = true
  try {
    const deleted = await store.remove(confirmDelete.value.device, confirmDelete.value.variant)
    if (deleted.length) {
      toast.success(`已删除条目，同时删除文件：${deleted.join('、')}`)
    } else {
      toast.success('已删除条目（无独占关联文件需删除）')
    }
    confirmDelete.value = null
    await refreshPublishStatus()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '删除失败')
  } finally {
    deleting.value = false
  }
}
</script>

<template>
  <div class="firmware-view">
    <div class="toolbar">
      <h2>固件元数据</h2>
      <span class="muted count">{{ store.rows.length }} 条 · {{ store.devices.length }} 设备</span>
      <span class="spacer"></span>
      <input v-model="search" class="search" placeholder="搜索设备 / 变体 / 文件名" />
      <button class="ghost" @click="refreshAll">刷新</button>
      <button class="primary" @click="openCreate">+ 新增条目</button>
      <button
        class="primary publish-btn"
        :disabled="publishing || checkingPublish || !canPublish"
        @click="openPublish"
      >
        {{ publishButtonText }}
      </button>
    </div>
    <div v-if="publishStatusText" class="publish-status muted">{{ publishStatusText }}</div>

    <div v-if="store.loading" class="empty muted">加载中…</div>
    <div v-else-if="!grouped.length" class="empty muted">无匹配的固件条目</div>

    <div v-for="g in grouped" :key="g.device" class="device-group panel">
      <div class="device-head">
        <span class="device-name">{{ g.device }}</span>
        <span class="muted">{{ g.variants.length }} 个变体</span>
      </div>
      <table>
        <thead>
          <tr>
            <th>变体</th>
            <th>版本(latest)</th>
            <th>固件文件 (url)</th>
            <th>MD5</th>
            <th>更新说明</th>
            <th class="actions-col">操作</th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="r in g.variants" :key="r.variant">
            <td><span class="tag">{{ r.variant }}</span></td>
            <td class="mono">{{ r.entry.latest }}</td>
            <td class="mono ellipsis" :title="r.entry.url">{{ r.entry.url }}</td>
            <td class="mono ellipsis md5" :title="r.entry.md5">{{ r.entry.md5 }}</td>
            <td>
              <span v-if="r.entry.updateInfoFile" class="mono ellipsis" :title="r.entry.updateInfoFile">
                {{ r.entry.updateInfoFile }}
              </span>
              <span v-else class="muted">—</span>
            </td>
            <td class="actions-col">
              <button class="ghost" @click="openEdit(g.device, r.variant, r.entry)">编辑</button>
              <button
                class="ghost del"
                @click="confirmDelete = { device: g.device, variant: r.variant }"
              >
                删除
              </button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>

    <EntryEditorModal
      v-if="editor"
      :mode="editor.mode"
      :device="editor.device"
      :variant="editor.variant"
      :entry="editor.entry"
      @close="editor = null"
      @saved="onSaved"
      @firmware-uploaded="refreshPublishStatus"
    />

    <BaseModal v-if="confirmDelete" title="确认删除条目" @close="confirmDelete = null">
      <p>
        确定删除 <strong>{{ confirmDelete.device }}</strong> /
        <strong>{{ confirmDelete.variant }}</strong> 吗？
      </p>
      <p class="muted">
        将同时删除该条目独占的 <code>.bin</code> 与更新说明文件（仍被其它条目引用的文件会保留），并自动同步
        firmware.md5。
      </p>
      <template #footer>
        <button class="ghost" @click="confirmDelete = null">取消</button>
        <button class="danger" :disabled="deleting" @click="doDelete">
          {{ deleting ? '删除中…' : '确认删除' }}
        </button>
      </template>
    </BaseModal>

    <BaseModal
      v-if="confirmPublish"
      title="确认发布到线上"
      :close-on-overlay="false"
      @close="confirmPublish = false"
    >
      <p>确定要发布当前固件改动吗？</p>
      <p class="muted">发布后固件更新将同步到线上，请确认内容无误。</p>
      <template #footer>
        <button class="ghost" @click="confirmPublish = false">取消</button>
        <button class="primary" :disabled="publishing" @click="doPublish">
          {{ publishing ? '发布中…' : '确认发布' }}
        </button>
      </template>
    </BaseModal>
  </div>
</template>

<style scoped>
.toolbar {
  position: sticky;
  top: 56px;
  z-index: 5;
  display: flex;
  align-items: center;
  gap: 12px;
  padding: 16px 0;
  margin-bottom: 6px;
  background: var(--bg);
  box-shadow: 0 6px 8px -8px rgba(0, 0, 0, 0.25);
}

.toolbar h2 {
  margin: 0;
  font-size: 18px;
}

.count {
  font-size: 13px;
}

.search {
  width: 260px;
}

.publish-btn {
  background: var(--success, #16a34a);
}

.publish-btn:disabled {
  opacity: 0.5;
}

.publish-status {
  margin: -2px 0 12px;
  font-size: 13px;
}

.device-group {
  margin-bottom: 18px;
  overflow: hidden;
}

.device-head {
  display: flex;
  align-items: baseline;
  gap: 10px;
  padding: 12px 16px;
  border-bottom: 1px solid var(--border);
  background: #fafbfc;
}

.device-name {
  font-weight: 600;
}

table {
  width: 100%;
  border-collapse: collapse;
}

th,
td {
  text-align: left;
  padding: 10px 16px;
  border-bottom: 1px solid #f1f2f4;
  font-size: 13px;
}

th {
  font-size: 12px;
  color: var(--muted);
  font-weight: 500;
  background: #fff;
}

tbody tr:last-child td {
  border-bottom: none;
}

tbody tr:hover {
  background: #f9fafb;
}

.ellipsis {
  max-width: 220px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.md5 {
  max-width: 140px;
  color: var(--muted);
}

.actions-col {
  text-align: right;
  white-space: nowrap;
}

.del:hover {
  color: var(--danger);
}

.empty {
  padding: 48px;
  text-align: center;
}

code {
  background: #eef2ff;
  padding: 0 4px;
  border-radius: 4px;
}
</style>
