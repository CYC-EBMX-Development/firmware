<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { api } from '@/api'
import { ApiError } from '@/api/client'
import { useToast } from '@/composables/useToast'
import BaseModal from '@/components/BaseModal.vue'
import type { PublishResult, ValidateIssue } from '@/api/types'

const toast = useToast()

const branches = ref<string[]>([])
const selectedBranch = ref('')
const defaultBranch = ref('')

const changes = ref<string[]>([])
const loadingStatus = ref(false)

const issues = ref<ValidateIssue[]>([])
const validated = ref(false)
const validating = ref(false)

const publishing = ref(false)
const message = ref('')
const lastResult = ref<PublishResult | null>(null)
const confirmMain = ref(false)

const issueLabels: Record<string, string> = {
  missing_bin: '固件文件缺失',
  md5_mismatch: 'MD5 不匹配',
  md5_error: 'MD5 计算失败',
  missing_updateinfo: '更新说明文件缺失',
  md5_file_out_of_sync: 'firmware.md5 未同步',
  md5_file_error: 'firmware.md5 读取失败',
}

function issueText(i: ValidateIssue): string {
  const label = issueLabels[i.type] || i.type
  const where = [i.device, i.variant].filter(Boolean).join(' / ')
  const target = i.target || i.file || ''
  let detail = ''
  if (i.type === 'md5_mismatch') detail = `期望 ${i.expected}，实际 ${i.actual}`
  return [label, where, target, detail].filter(Boolean).join(' · ')
}

onMounted(async () => {
  await loadBranches()
  await Promise.all([refreshStatus(), runValidate()])
})

async function loadBranches() {
  try {
    const res = await api.branches()
    branches.value = res.branches
    defaultBranch.value = res.default
    selectedBranch.value = res.default
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '获取分支失败')
  }
}

async function refreshStatus() {
  loadingStatus.value = true
  try {
    const res = await api.status()
    changes.value = res.changes
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '获取改动状态失败')
  } finally {
    loadingStatus.value = false
  }
}

async function runValidate() {
  validating.value = true
  try {
    const res = await api.validate()
    issues.value = res.issues
    validated.value = true
    if (res.ok) toast.success('一致性体检通过')
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '体检失败')
  } finally {
    validating.value = false
  }
}

function onPublishClick() {
  if (!changes.value.length) {
    toast.info('没有可发布的改动')
    return
  }
  if (issues.value.length > 0) {
    toast.error('存在一致性问题，请先修复后再发布')
    return
  }
  if (selectedBranch.value === 'main') {
    confirmMain.value = true
    return
  }
  doPublish()
}

async function doPublish() {
  confirmMain.value = false
  publishing.value = true
  try {
    const res = await api.publish({
      branch: selectedBranch.value,
      message: message.value.trim() || undefined,
    })
    lastResult.value = res
    toast.success(`已发布到 ${res.branch}（${res.commit.slice(0, 8)}）`)
    message.value = ''
    await refreshStatus()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '发布失败')
  } finally {
    publishing.value = false
  }
}
</script>

<template>
  <div class="publish-view">
    <h2>发布到分支</h2>
    <p class="muted intro">
      将 <code>test/cyc</code> 的改动提交并推送到所选分支。<strong>dev</strong> 用于内部体验，<strong>main</strong>
      表示正式上线。
    </p>

    <div class="grid">
      <!-- Left: changes + validation -->
      <div class="panel section">
        <div class="section-head">
          <h3>待发布改动</h3>
          <button class="ghost" :disabled="loadingStatus" @click="refreshStatus">刷新</button>
        </div>
        <div v-if="loadingStatus" class="muted pad">检测中…</div>
        <ul v-else-if="changes.length" class="changes">
          <li v-for="c in changes" :key="c" class="mono">{{ c }}</li>
        </ul>
        <div v-else class="muted pad">工作区干净，没有待发布的改动。</div>
      </div>

      <div class="panel section">
        <div class="section-head">
          <h3>一致性体检</h3>
          <button class="ghost" :disabled="validating" @click="runValidate">重新体检</button>
        </div>
        <div v-if="validating" class="muted pad">体检中…</div>
        <template v-else-if="validated">
          <div v-if="!issues.length" class="ok-line">✓ 全部通过，可安全发布</div>
          <ul v-else class="issues">
            <li v-for="(i, idx) in issues" :key="idx" class="issue">
              <span class="tag danger">{{ issueLabels[i.type] || i.type }}</span>
              {{ issueText(i) }}
            </li>
          </ul>
        </template>
      </div>
    </div>

    <!-- Publish controls -->
    <div class="panel publish-box">
      <div class="row controls">
        <div class="field branch-field">
          <label>目标分支</label>
          <select v-model="selectedBranch">
            <option v-for="b in branches" :key="b" :value="b">
              {{ b }}{{ b === defaultBranch ? '（默认）' : '' }}
            </option>
          </select>
        </div>
        <div class="field msg-field">
          <label>提交说明（可选）</label>
          <input v-model="message" placeholder="缺省由后端生成" />
        </div>
      </div>

      <div class="row publish-actions">
        <span
          v-if="selectedBranch === 'main'"
          class="tag warn"
        >发布到 main 为正式上线，需二次确认</span>
        <span class="spacer"></span>
        <button
          class="primary"
          :disabled="publishing || !changes.length || issues.length > 0"
          @click="onPublishClick"
        >
          {{ publishing ? '发布中…' : `发布到 ${selectedBranch}` }}
        </button>
      </div>

      <div v-if="lastResult" class="result">
        ✓ 已发布到 <strong>{{ lastResult.branch }}</strong> · commit
        <span class="mono">{{ lastResult.commit.slice(0, 12) }}</span> ·
        {{ lastResult.pushed ? '已推送' : '未推送' }}
      </div>
    </div>

    <BaseModal v-if="confirmMain" title="确认发布到 main（正式上线）" @close="confirmMain = false">
      <p>
        你即将把改动发布到 <strong>main</strong> 分支，这表示<strong>正式上线</strong>，会影响线上 App 的固件更新。
      </p>
      <p class="muted">请确认已完成 dev 分支的内部验证，且一致性体检通过。</p>
      <template #footer>
        <button class="ghost" @click="confirmMain = false">取消</button>
        <button class="danger" :disabled="publishing" @click="doPublish">确认正式发布</button>
      </template>
    </BaseModal>
  </div>
</template>

<style scoped>
.publish-view h2 {
  margin: 0 0 4px;
  font-size: 18px;
}

.intro {
  margin: 0 0 20px;
  font-size: 13px;
}

.grid {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 16px;
  margin-bottom: 16px;
}

.section {
  padding: 0;
}

.section-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 12px 16px;
  border-bottom: 1px solid var(--border);
}

.section-head h3 {
  margin: 0;
  font-size: 14px;
}

.pad {
  padding: 16px;
}

.changes,
.issues {
  list-style: none;
  margin: 0;
  padding: 12px 16px;
}

.changes li {
  padding: 3px 0;
  font-size: 12px;
}

.issues .issue {
  padding: 6px 0;
  font-size: 13px;
  display: flex;
  align-items: center;
  gap: 8px;
}

.ok-line {
  padding: 16px;
  color: var(--success);
  font-weight: 500;
}

.publish-box {
  padding: 18px;
}

.controls {
  align-items: flex-end;
}

.branch-field {
  width: 220px;
  margin-bottom: 0;
}

.msg-field {
  flex: 1;
  margin-bottom: 0;
}

.publish-actions {
  align-items: center;
  margin-top: 16px;
}

.result {
  margin-top: 14px;
  padding: 10px 14px;
  background: #dcfce7;
  border-radius: var(--radius);
  font-size: 13px;
  color: #166534;
}

code {
  background: #eef2ff;
  padding: 0 4px;
  border-radius: 4px;
}

@media (max-width: 720px) {
  .grid {
    grid-template-columns: 1fr;
  }
}
</style>
