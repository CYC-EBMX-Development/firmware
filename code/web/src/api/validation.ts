// Pure validation & parsing helpers shared by components and unit tests.
// Keeping these framework-free makes them easy to test in isolation.

import { LANGUAGES, REQUIRED_LANGUAGES } from './types'
import type { FirmwareEntry, UpdateInfoContent } from './types'

export function isLowerHexMd5(s: string): boolean {
  return /^[0-9a-f]{32}$/.test(s)
}

export function isYyyymmdd(s: string): boolean {
  return /^\d{8}$/.test(s)
}

export function isBinName(s: string): boolean {
  return s.toLowerCase().endsWith('.bin')
}

export function isJsonName(s: string): boolean {
  return s.toLowerCase().endsWith('.json')
}

export interface EntryValidationInput {
  mode: 'create' | 'edit'
  device: string
  variant: string
  entry: FirmwareEntry
  exists: (device: string, variant: string) => boolean
}

// validateEntry mirrors the backend entry rules; returns an error message or
// null when valid.
export function validateEntry(input: EntryValidationInput): string | null {
  const { mode, device, variant, entry, exists } = input
  if (mode === 'create') {
    if (!device.trim()) return '请填写设备名'
    if (!variant.trim()) return '请填写变体名'
    if (exists(device.trim(), variant.trim())) return '该 设备/变体 已存在，请勿重复创建'
  }
  if (!isYyyymmdd(entry.latest)) return 'latest 必须是 YYYYMMDD 格式（8位数字）'
  if (!entry.url.trim()) return '请上传或填写固件文件名（url）'
  if (!isBinName(entry.url)) return '固件文件名必须以 .bin 结尾'
  if (!isLowerHexMd5(entry.md5)) return 'md5 必须是 32 位小写十六进制'
  if (entry.updateInfoFile && !isJsonName(entry.updateInfoFile))
    return 'updateInfoFile 必须以 .json 结尾'
  return null
}

// normalizeUpdateInfoFileName ensures a .json suffix (empty stays empty).
export function normalizeUpdateInfoFileName(name: string): string {
  const n = name.trim()
  if (n && !isJsonName(n)) return n + '.json'
  return n
}

// suggestUpdateInfoName derives "xxx.json" from "xxx.bin".
export function suggestUpdateInfoName(binUrl: string): string {
  return binUrl.replace(/\.bin$/i, '.json')
}

// --- Update info content helpers ---

export function emptyUpdateInfoContent(): UpdateInfoContent {
  return { version: {}, date: {}, title: {}, content: {} }
}

const FIELDS = ['version', 'date', 'title', 'content'] as const

// langHasAnyField reports whether a language has at least one non-empty field.
export function langHasAnyField(c: UpdateInfoContent, lang: string): boolean {
  return FIELDS.some((f) => (c[f][lang] || '').trim() !== '')
}

// langIsComplete reports whether ALL four fields are filled for a language.
export function langIsComplete(c: UpdateInfoContent, lang: string): boolean {
  return FIELDS.every((f) => (c[f][lang] || '').trim() !== '')
}

// missingRequiredLanguages returns required langs that are not fully filled.
export function missingRequiredLanguages(c: UpdateInfoContent): string[] {
  return REQUIRED_LANGUAGES.filter((code) => !langIsComplete(c, code))
}

// filledLanguages returns the set of langs with any content.
export function filledLanguages(c: UpdateInfoContent): string[] {
  return LANGUAGES.map((l) => l.code).filter((code) => langHasAnyField(c, code))
}

// buildUpdateInfoPayload keeps only filled or required languages, dropping
// empty ones so we never persist blank language entries.
export function buildUpdateInfoPayload(c: UpdateInfoContent): UpdateInfoContent {
  const out = emptyUpdateInfoContent()
  const filled = new Set(filledLanguages(c))
  for (const { code } of LANGUAGES) {
    if (!filled.has(code) && !REQUIRED_LANGUAGES.includes(code)) continue
    for (const f of FIELDS) out[f][code] = c[f][code] || ''
  }
  return out
}

// --- content (## heading) parsing ---

export interface ContentBlock {
  heading: boolean
  text: string
}

// parseContentBlocks splits a content string into blocks per the product spec:
// lines starting with "## " are sub-headings (prefix stripped); others are
// normal text.
export function parseContentBlocks(content: string): ContentBlock[] {
  return content.split('\n').map((line) =>
    line.startsWith('## ')
      ? { heading: true, text: line.slice(3) }
      : { heading: false, text: line },
  )
}
