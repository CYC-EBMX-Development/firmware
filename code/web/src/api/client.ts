import type { ApiEnvelope } from './types'

const TOKEN_KEY = 'fw_token'

export class ApiError extends Error {
  code: number
  constructor(code: number, message: string) {
    super(message)
    this.code = code
    this.name = 'ApiError'
  }
}

export function getToken(): string | null {
  return localStorage.getItem(TOKEN_KEY)
}

export function setToken(token: string | null): void {
  if (token) localStorage.setItem(TOKEN_KEY, token)
  else localStorage.removeItem(TOKEN_KEY)
}

// onUnauthorized is invoked whenever any request returns 401, so the app can
// redirect to login. Set by the auth store on init.
let onUnauthorized: (() => void) | null = null
export function setUnauthorizedHandler(fn: () => void): void {
  onUnauthorized = fn
}

function authHeaders(extra?: Record<string, string>): Record<string, string> {
  const headers: Record<string, string> = { ...(extra || {}) }
  const token = getToken()
  if (token) headers['Authorization'] = `Bearer ${token}`
  return headers
}

async function parseEnvelope<T>(res: Response): Promise<T> {
  if (res.status === 401) {
    setToken(null)
    if (onUnauthorized) onUnauthorized()
    throw new ApiError(401, '登录已失效，请重新登录')
  }
  let body: ApiEnvelope<T> | null = null
  try {
    body = (await res.json()) as ApiEnvelope<T>
  } catch {
    throw new ApiError(res.status, `服务器响应解析失败（HTTP ${res.status}）`)
  }
  if (!body || body.code !== 0) {
    throw new ApiError(body?.code ?? res.status, body?.message || `请求失败（HTTP ${res.status}）`)
  }
  return body.data
}

export async function apiGet<T>(path: string): Promise<T> {
  const res = await fetch(path, { headers: authHeaders() })
  return parseEnvelope<T>(res)
}

export async function apiSend<T>(
  method: 'POST' | 'PUT' | 'DELETE',
  path: string,
  body?: unknown,
): Promise<T> {
  const res = await fetch(path, {
    method,
    headers: authHeaders({ 'Content-Type': 'application/json' }),
    body: body === undefined ? undefined : JSON.stringify(body),
  })
  return parseEnvelope<T>(res)
}

// apiUpload posts multipart/form-data with progress via XHR (fetch lacks
// upload progress events).
export function apiUpload<T>(
  path: string,
  file: File,
  onProgress?: (pct: number) => void,
): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const form = new FormData()
    form.append('file', file)

    const xhr = new XMLHttpRequest()
    xhr.open('POST', path)
    const token = getToken()
    if (token) xhr.setRequestHeader('Authorization', `Bearer ${token}`)

    xhr.upload.onprogress = (e) => {
      if (onProgress && e.lengthComputable) {
        onProgress(Math.round((e.loaded / e.total) * 100))
      }
    }
    xhr.onload = () => {
      if (xhr.status === 401) {
        setToken(null)
        if (onUnauthorized) onUnauthorized()
        reject(new ApiError(401, '登录已失效，请重新登录'))
        return
      }
      let body: ApiEnvelope<T> | null = null
      try {
        body = JSON.parse(xhr.responseText) as ApiEnvelope<T>
      } catch {
        reject(new ApiError(xhr.status, `服务器响应解析失败（HTTP ${xhr.status}）`))
        return
      }
      if (!body || body.code !== 0) {
        reject(new ApiError(body?.code ?? xhr.status, body?.message || '上传失败'))
        return
      }
      resolve(body.data)
    }
    xhr.onerror = () => reject(new ApiError(0, '网络错误，上传失败'))
    xhr.send(form)
  })
}
