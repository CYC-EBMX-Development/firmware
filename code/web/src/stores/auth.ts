import { defineStore } from 'pinia'
import { ref } from 'vue'
import { api } from '@/api'
import { getToken, setToken } from '@/api/client'

export const useAuthStore = defineStore('auth', () => {
  const username = ref<string>('')
  const initialized = ref(false)

  function isAuthenticated(): boolean {
    return !!getToken()
  }

  async function login(user: string, password: string): Promise<void> {
    const res = await api.login(user, password)
    setToken(res.token)
    username.value = res.username
    initialized.value = true
  }

  async function logout(): Promise<void> {
    try {
      await api.logout()
    } catch {
      // ignore network errors on logout; token is dropped regardless
    }
    setToken(null)
    username.value = ''
  }

  // restore re-validates an existing token against the backend on app start.
  async function restore(): Promise<boolean> {
    if (!getToken()) {
      initialized.value = true
      return false
    }
    try {
      const me = await api.me()
      username.value = me.username
      initialized.value = true
      return true
    } catch {
      setToken(null)
      username.value = ''
      initialized.value = true
      return false
    }
  }

  function clearLocal(): void {
    setToken(null)
    username.value = ''
  }

  return { username, initialized, isAuthenticated, login, logout, restore, clearLocal }
})
