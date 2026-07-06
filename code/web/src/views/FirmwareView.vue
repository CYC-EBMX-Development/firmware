<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useFirmwareStore } from '@/stores/firmware'
import { useToast } from '@/composables/useToast'
import { ApiError } from '@/api/client'
import EntryEditorModal from '@/components/EntryEditorModal.vue'
import BaseModal from '@/components/BaseModal.vue'
import type { FirmwareEntry } from '@/api/types'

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

onMounted(async () => {
  if (!store.loaded) await reload()
})

async function reload() {
  try {
    await store.load()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '加载固件列表失败')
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
  toast.info('已更新本地列表；记得到「发布」页提交到分支')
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
      <button class="ghost" @click="reload">刷新</button>
      <button class="primary" @click="openCreate">+ 新增条目</button>
    </div>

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
  </div>
</template>

<style scoped>
.toolbar {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-bottom: 18px;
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
