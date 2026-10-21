import { apiGet, apiSend, apiUpload } from './client'
import type {
  DeleteEntryRequest,
  DeleteEntryResult,
  DeleteUploadedFirmwareRequest,
  DeleteUploadedFirmwareResult,
  FirmwareResult,
  LoginResult,
  MeResult,
  PublishRequest,
  PublishResult,
  PutUpdateInfoRequest,
  StatusResult,
  UpdateInfoResult,
  UploadResult,
  UpsertEntryRequest,
  ValidateResult,
} from './types'

export const api = {
  // Auth
  login: (username: string, password: string) =>
    apiSend<LoginResult>('POST', '/api/login', { username, password }),
  logout: () => apiSend<null>('POST', '/api/logout'),
  me: () => apiGet<MeResult>('/api/me'),

  // Firmware metadata
  getFirmware: () => apiGet<FirmwareResult>('/api/firmware'),
  upsertEntry: (req: UpsertEntryRequest) =>
    apiSend<FirmwareResult>('PUT', '/api/firmware/entry', req),
  deleteEntry: (req: DeleteEntryRequest) =>
    apiSend<DeleteEntryResult>('DELETE', '/api/firmware/entry', req),

  // Upload
  upload: (file: File, onProgress?: (pct: number) => void) =>
    apiUpload<UploadResult>('/api/firmware/upload', file, onProgress),
  deleteUploadedFirmware: (req: DeleteUploadedFirmwareRequest) =>
    apiSend<DeleteUploadedFirmwareResult>('DELETE', '/api/firmware/upload', req),

  // Update info
  getUpdateInfo: (file: string) =>
    apiGet<UpdateInfoResult>(`/api/updateinfo?file=${encodeURIComponent(file)}`),
  putUpdateInfo: (req: PutUpdateInfoRequest) =>
    apiSend<{ file: string }>('PUT', '/api/updateinfo', req),

  // Publish
  status: () => apiGet<StatusResult>('/api/status'),
  publish: (req: PublishRequest) => apiSend<PublishResult>('POST', '/api/publish', req),
  validate: () => apiSend<ValidateResult>('POST', '/api/validate'),
}
