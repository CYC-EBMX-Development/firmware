import { reactive } from 'vue'

export type ToastKind = 'success' | 'error' | 'info'

export interface Toast {
  id: number
  kind: ToastKind
  message: string
}

const state = reactive<{ toasts: Toast[] }>({ toasts: [] })
let seq = 0

function push(kind: ToastKind, message: string, ttl = 4000): void {
  const id = ++seq
  state.toasts.push({ id, kind, message })
  window.setTimeout(() => dismiss(id), ttl)
}

function dismiss(id: number): void {
  const i = state.toasts.findIndex((t) => t.id === id)
  if (i >= 0) state.toasts.splice(i, 1)
}

export function useToast() {
  return {
    toasts: state.toasts,
    success: (m: string) => push('success', m),
    error: (m: string) => push('error', m, 6000),
    info: (m: string) => push('info', m),
    dismiss,
  }
}
