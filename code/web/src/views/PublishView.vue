<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { api } from '@/api'
import { ApiError } from '@/api/client'
import { useToast } from '@/composables/useToast'

const toast = useToast()

const hasChanges = ref(false)
const loadingStatus = ref(false)

const valid = ref(false)
const validating = ref(false)

const publishing = ref(false)
const message = ref('')
const publishSucceeded = ref(false)

onMounted(async () => {
  await Promise.all([refreshStatus(), runValidate()])
})

async function refreshStatus() {
  loadingStatus.value = true
  try {
    const res = await api.status()
    hasChanges.value = res.hasChanges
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
    valid.value = res.ok
  } catch (e) {
    valid.value = false
    toast.error(e instanceof ApiError ? e.message : '体检失败')
  } finally {
    validating.value = false
  }
}

function onPublishClick() {
  if (!hasChanges.value) {
    toast.info('没有可发布的改动')
    return
  }
  if (!valid.value) {
    toast.error('存在一致性问题，请先修复后再发布')
    return
  }
  doPublish()
}

async function doPublish() {
  publishing.value = true
  publishSucceeded.value = false
  try {
    await api.publish({
      message: message.value.trim() || undefined,
    })
    publishSucceeded.value = true
    toast.success('发布成功')
    message.value = ''
    await refreshStatus()
    await runValidate()
  } catch (e) {
    toast.error(e instanceof ApiError ? e.message : '发布失败')
  } finally {
    publishing.value = false
  }
}
</script>

<template>
  <div class="publish-view">
    <h2>发布固件</h2>
    <p class="muted intro">发布后固件更新将同步到线上，请确认内容无误。</p>

    <div class="grid">
      <div class="panel section">
        <div class="section-head">
          <h3>发布状态</h3>
          <button class="ghost" :disabled="loadingStatus" @click="refreshStatus">刷新</button>
        </div>
        <div v-if="loadingStatus" class="muted pad">检查中…</div>
        <div v-else-if="hasChanges" class="ok-line">有内容待发布</div>
        <div v-else class="muted pad">当前没有待发布内容。</div>
      </div>

      <div class="panel section">
        <div class="section-head">
          <h3>发布检查</h3>
          <button class="ghost" :disabled="validating" @click="runValidate">重新体检</button>
        </div>
        <div v-if="validating" class="muted pad">检查中…</div>
        <div v-else-if="valid" class="ok-line">✓ 可以发布</div>
        <div v-else class="muted pad">暂不可发布，请检查固件信息后重试。</div>
      </div>
    </div>

    <div class="panel publish-box">
      <div class="field msg-field">
        <label>发布说明（可选）</label>
        <input v-model="message" placeholder="可填写本次发布说明" />
      </div>

      <div class="row publish-actions">
        <span class="spacer"></span>
        <button class="primary" :disabled="publishing || !hasChanges || !valid" @click="onPublishClick">
          {{ publishing ? '发布中…' : '发布' }}
        </button>
      </div>

      <div v-if="publishSucceeded" class="result">✓ 发布成功</div>
    </div>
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

.ok-line {
  padding: 16px;
  color: var(--success);
  font-weight: 500;
}

.publish-box {
  padding: 18px;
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
