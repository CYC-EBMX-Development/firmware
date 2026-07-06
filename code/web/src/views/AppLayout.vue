<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { RouterLink, RouterView, useRouter } from 'vue-router'
import { useAuthStore } from '@/stores/auth'

const auth = useAuthStore()
const router = useRouter()
const ready = ref(false)

onMounted(async () => {
  await auth.restore()
  ready.value = true
})

async function logout() {
  await auth.logout()
  router.replace({ name: 'login' })
}
</script>

<template>
  <div class="layout">
    <header class="topbar">
      <div class="brand">固件管理平台</div>
      <nav class="nav">
        <RouterLink :to="{ name: 'firmware' }">固件管理</RouterLink>
        <RouterLink :to="{ name: 'publish' }">发布</RouterLink>
      </nav>
      <div class="spacer"></div>
      <span class="muted user">{{ auth.username }}</span>
      <button class="ghost" @click="logout">退出登录</button>
    </header>
    <main class="content">
      <RouterView v-if="ready" />
      <div v-else class="loading muted">加载中…</div>
    </main>
  </div>
</template>

<style scoped>
.layout {
  min-height: 100vh;
  display: flex;
  flex-direction: column;
}

.topbar {
  display: flex;
  align-items: center;
  gap: 20px;
  padding: 0 20px;
  height: 56px;
  background: #fff;
  border-bottom: 1px solid var(--border);
  position: sticky;
  top: 0;
  z-index: 10;
}

.brand {
  font-weight: 600;
  font-size: 15px;
}

.nav {
  display: flex;
  gap: 4px;
}

.nav a {
  padding: 6px 12px;
  border-radius: 6px;
  color: var(--muted);
  font-weight: 500;
}

.nav a.router-link-exact-active {
  background: #eef2ff;
  color: var(--primary);
}

.user {
  font-size: 13px;
}

.content {
  flex: 1;
  padding: 24px;
  max-width: 1280px;
  width: 100%;
  margin: 0 auto;
}

.loading {
  padding: 60px;
  text-align: center;
}
</style>
