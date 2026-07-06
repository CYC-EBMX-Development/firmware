// Types mirroring the backend API contract (see files/api-contract.md).

export interface ApiEnvelope<T> {
  code: number
  data: T
  message: string
}

export interface LoginResult {
  token: string
  username: string
}

export interface MeResult {
  username: string
}

export interface FirmwareEntry {
  latest: string
  url: string
  md5: string
  updateInfoFile?: string
}

// firmware: device -> variant -> entry
export type FirmwareMap = Record<string, Record<string, FirmwareEntry>>

export interface FirmwareResult {
  firmware: FirmwareMap
}

export interface UpsertEntryRequest {
  device: string
  variant: string
  entry: FirmwareEntry
}

export interface DeleteEntryRequest {
  device: string
  variant: string
}

export interface DeleteEntryResult {
  firmware: FirmwareMap
  deletedFiles: string[]
}

export interface UploadResult {
  url: string
  md5: string
  size: number
}

// Multilingual update info: each field is langCode -> text.
export type LangMap = Record<string, string>

export interface UpdateInfoContent {
  version: LangMap
  date: LangMap
  title: LangMap
  content: LangMap
}

export interface UpdateInfoResult {
  file: string
  content: UpdateInfoContent
}

export interface PutUpdateInfoRequest {
  file: string
  content: UpdateInfoContent
}

export interface BranchesResult {
  branches: string[]
  default: string
}

export interface StatusResult {
  changes: string[]
}

export interface PublishRequest {
  branch: string
  message?: string
}

export interface PublishResult {
  branch: string
  commit: string
  pushed: boolean
}

export interface ValidateIssue {
  type: string
  target?: string
  file?: string
  device?: string
  variant?: string
  expected?: string
  actual?: string
}

export interface ValidateResult {
  ok: boolean
  issues: ValidateIssue[]
}

// Canonical language list (order matters), from the product spec.
export const LANGUAGES: { code: string; label: string }[] = [
  { code: 'en_US', label: '英语（美）' },
  { code: 'fr', label: '法语' },
  { code: 'zh_CN', label: '简体中文' },
  { code: 'zh_Hant', label: '繁体中文' },
  { code: 'de', label: '德语' },
  { code: 'es', label: '西班牙语' },
  { code: 'ja', label: '日语' },
  { code: 'ko', label: '韩语' },
  { code: 'it', label: '意大利语' },
  { code: 'ru', label: '俄语' },
  { code: 'ar', label: '阿拉伯语' },
]

export const REQUIRED_LANGUAGES = ['en_US', 'zh_CN']
