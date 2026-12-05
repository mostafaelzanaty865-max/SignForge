import type {
  AppUpdateInfo,
  AppleAccount,
  CertificateRecord,
  CompanionStatus,
  CuratedRepo,
  DeviceAppsResponse,
  DeviceInfo,
  DoctorReport,
  IpaMetadata,
  JitApp,
  RepoCatalog,
  RepoUpdateItem,
  ShieldResponse,
  ShieldSettings,
  SideloadJob,
  ZeroPcStatus,
} from './types'

const API_BASE =
  window.location.port === '5173' ? 'http://127.0.0.1:18420' : window.location.origin

export const WS_URL = API_BASE.replace(/^http/, 'ws') + '/ws/events'

async function req<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(`${API_BASE}${path}`, init)
  const data = await res.json().catch(() => ({}))
  if (!res.ok) {
    let detailMsg = ''
    if (Array.isArray(data.detail)) {
      detailMsg = data.detail
        .map((d: { msg?: string; loc?: unknown[] }) => d?.msg || JSON.stringify(d))
        .filter(Boolean)
        .join('; ')
    } else if (typeof data.detail === 'string') {
      detailMsg = data.detail
    } else if (typeof data.message === 'string') {
      detailMsg = data.message
    }
    throw new Error(detailMsg || `HTTP ${res.status}`)
  }
  return data as T
}

export const api = {
  health: () =>
    req<{
      status: string
      app: string
      version: string
      signer: string | null
      signer_ready: boolean
      shield_daemon_running: boolean
    }>('/api/health'),

  listDevices: () => req<{ devices: DeviceInfo[] }>('/api/devices'),

  pairDevice: (udid: string) =>
    req<{ ok: boolean; paired: boolean; udid: string; name: string }>(
      `/api/devices/${encodeURIComponent(udid)}/pair`,
      { method: 'POST' },
    ),

  deviceApps: (udid: string) => req<DeviceAppsResponse>(`/api/devices/${encodeURIComponent(udid)}/apps`),

  uninstallApp: (udid: string, bundleId: string) =>
    req<{ ok: boolean }>(`/api/devices/${encodeURIComponent(udid)}/uninstall`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ bundle_id: bundleId }),
    }),

  enableWifiSync: (udid: string, enabled: boolean) =>
    req<{ ok: boolean; wifi_sync_enabled: boolean }>(
      `/api/devices/${encodeURIComponent(udid)}/wifi-sync`,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ enabled }),
      },
    ),

  exportPairing: (udid: string) =>
    req<{
      udid: string
      device_name: string
      file_name: string
      file_path: string
      size_bytes: number
      has_rppairing?: boolean
      requires_usb_for_rppairing?: boolean
    }>(`/api/devices/${encodeURIComponent(udid)}/pairing-file`, { method: 'POST' }),

  inspectIpaPath: (ipaPath: string) =>
    req<IpaMetadata>('/api/ipa/inspect-path', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ ipa_path: ipaPath }),
    }),

  inspectIpaUpload: (file: File) => {
    const form = new FormData()
    form.append('file', file)
    return req<IpaMetadata>('/api/ipa/inspect-upload', { method: 'POST', body: form })
  },

  startSideload: (payload: {
    ipa_path: string
    device_udid: string
    device_name?: string
    signing_mode: 'apple_id' | 'certificate'
    account_id?: string | null
    cert_id?: string | null
    auto_refresh: boolean
    patch_options: Record<string, unknown>
  }) =>
    req<{ job: SideloadJob }>('/api/jobs/sideload', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    }),

  listJobs: () => req<{ jobs: SideloadJob[] }>('/api/jobs'),

  listAccounts: () => req<{ accounts: AppleAccount[] }>('/api/accounts'),

  loginApple: (email: string, password: string, savePassword: boolean) =>
    req<
      | { status: 'authenticated'; account: AppleAccount; warning?: string }
      | {
          status: '2fa_required'
          challenge_id: string
          auth_mode?: 'trusted_device' | 'sms'
          trusted_phones?: { id: number; numberWithDialCode: string }[]
          phone_id?: number | null
          message: string
        }
    >('/api/accounts/login', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        email,
        password,
        save_password_for_auto_refresh: savePassword,
      }),
    }),

  verify2fa: (challengeId: string, code: string, mode?: 'trusted_device' | 'sms', phoneId?: number | null) =>
    req<{ status: 'authenticated'; account: AppleAccount; warning?: string }>('/api/accounts/2fa', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({
        challenge_id: challengeId,
        code,
        mode: mode || undefined,
        phone_id: phoneId ?? undefined,
      }),
    }),

  resend2fa: (challengeId: string, phoneId?: number | null) =>
    req<{ ok: boolean }>('/api/accounts/2fa/resend', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ challenge_id: challengeId, phone_id: phoneId ?? undefined }),
    }),

  sendSms2fa: (challengeId: string, phoneId?: number | null) =>
    req<{
      ok: boolean
      auth_mode: 'sms'
      phone_id: number
      trusted_phones: { id: number; numberWithDialCode: string }[]
    }>('/api/accounts/2fa/sms-send', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ challenge_id: challengeId, phone_id: phoneId ?? undefined }),
    }),

  syncAccount: (id: string) =>
    req<{ status: 'authenticated'; account: AppleAccount; warning?: string }>(
      `/api/accounts/${encodeURIComponent(id)}/sync`,
      { method: 'POST' },
    ),

  deleteAccount: (id: string) =>
    req<{ ok: boolean }>(`/api/accounts/${encodeURIComponent(id)}`, { method: 'DELETE' }),

  listCertificates: () => req<{ certificates: CertificateRecord[] }>('/api/certificates'),

  importCertificate: (name: string, password: string, p12: File, profile: File) => {
    const form = new FormData()
    form.append('name', name)
    form.append('p12_password', password)
    form.append('p12_file', p12)
    form.append('profile_file', profile)
    return req<{ certificate: CertificateRecord }>('/api/certificates/import', {
      method: 'POST',
      body: form,
    })
  },

  deleteCertificate: (id: string) =>
    req<{ ok: boolean }>(`/api/certificates/${encodeURIComponent(id)}`, { method: 'DELETE' }),

  shieldStatus: () => req<ShieldResponse>('/api/shield/apps'),

  shieldRefreshAll: () =>
    req<{
      last_scan_at: string | null
      connected_devices: number
      refreshed_jobs: string[]
      due_unreachable: string[]
    }>('/api/shield/refresh-all', { method: 'POST' }),

  shieldRefreshOne: (appId: string) =>
    req<{ job: SideloadJob }>(`/api/shield/refresh/${encodeURIComponent(appId)}`, {
      method: 'POST',
    }),

  shieldPatchApp: (appId: string, patch: { auto_refresh?: boolean; refresh_threshold_hours?: number }) =>
    req<{ app: unknown }>(`/api/shield/apps/${encodeURIComponent(appId)}`, {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(patch),
    }),

  shieldDeleteApp: (appId: string) =>
    req<{ ok: boolean }>(`/api/shield/apps/${encodeURIComponent(appId)}`, {
      method: 'DELETE',
    }),

  updateSettings: (patch: Partial<ShieldSettings>) =>
    req<{ settings: ShieldSettings }>('/api/shield/settings', {
      method: 'PATCH',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(patch),
    }),

  zeroPcStatus: () => req<ZeroPcStatus>('/api/zeropc/status'),

  companionStatus: () => req<{ companion: CompanionStatus }>('/api/companion/status'),

  companionEnable: (port?: number) =>
    req<{ companion: CompanionStatus }>('/api/companion/enable', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(port ? { port } : {}),
    }),

  companionDisable: () =>
    req<{ companion: CompanionStatus }>('/api/companion/disable', { method: 'POST' }),

  companionRotateToken: () =>
    req<{ companion: CompanionStatus }>('/api/companion/rotate-token', { method: 'POST' }),

  downloadEcosystemIpa: (url: string, filename: string) =>
    req<{ download: { file_path: string; file_name: string }; ipa: IpaMetadata }>(
      '/api/zeropc/download-ipa',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ url, filename }),
      },
    ),

  runDoctor: () => req<DoctorReport>('/api/doctor/run'),

  anisetteIdentity: () =>
    req<{
      provisioned: boolean
      mode: string
      device_id: string | null
      server_url: string
      provisioned_at: string | null
    }>('/api/anisette/identity'),

  provisionAnisette: (force = false) =>
    req<{
      provisioned: boolean
      mode: string
      device_id: string | null
      server_url: string
      provisioned_at: string | null
    }>(`/api/anisette/provision?force=${force ? 'true' : 'false'}`, { method: 'POST' }),

  // v1.5.0: Tweak injector upload (.dylib / .deb)
  uploadTweak: (file: File) => {
    const fd = new FormData()
    fd.append('file', file)
    return req<{ ok: boolean; file_path: string; file_name: string; file_size_bytes: number }>(
      '/api/ipa/upload-tweak',
      { method: 'POST', body: fd },
    )
  },

  // v1.5.0: 1-Tap JIT Enabler
  jitApps: (udid: string) =>
    req<{ ok: boolean; udid: string; device_name?: string; ios_version?: string; apps: JitApp[] }>(
      `/api/jit/apps/${encodeURIComponent(udid)}`,
    ),

  enableJit: (device_udid: string, bundle_id: string) =>
    req<{ ok: boolean; bundle_id: string; pid?: number; method?: string; detail?: string }>(
      '/api/jit/enable',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ device_udid, bundle_id }),
      },
    ),

  mountDdi: (udid: string) =>
    req<{
      ok: boolean
      udid: string
      device_name?: string
      ios_version?: string
      detail?: string
      error?: string
    }>(`/api/jit/mount-ddi/${encodeURIComponent(udid)}`, { method: 'POST' }),

  // v1.5.0: Open-Source Repo Directory & Smart Updates
  repoCatalog: () =>
    req<{ catalogs: RepoCatalog[]; updates: RepoUpdateItem[]; curated: CuratedRepo[] }>(
      '/api/repos/catalog',
    ),

  subscribeRepo: (url: string, name?: string) =>
    req<{ ok: boolean; catalog: RepoCatalog; subscribed: { id: string; name: string; url: string }[] }>(
      '/api/repos/subscribe',
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ url, name }),
      },
    ),

  unsubscribeRepo: (url: string) =>
    req<{ ok: boolean }>(`/api/repos/subscribe?url=${encodeURIComponent(url)}`, {
      method: 'DELETE',
    }),

  downloadRepoIpa: (download_url: string, app_name: string) =>
    req<{ ok: boolean; file_path: string; ipa: IpaMetadata }>('/api/repos/download-ipa', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ download_url, app_name }),
    }),

  // v1.5.0: Encrypted Profile Backup & Restore (.sfbak)
  exportBackup: (passphrase: string) =>
    req<{ ok: boolean; filename: string; envelope: Record<string, unknown> }>('/api/backup/export', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ passphrase }),
    }),

  importBackup: (passphrase: string, envelope: Record<string, unknown>) =>
    req<{ ok: boolean; restored_keys: string[]; settings: ShieldSettings }>('/api/backup/import', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ passphrase, envelope }),
    }),

  // v1.5.0: In-App Release Update Checker
  checkAppUpdate: (force = false) =>
    req<AppUpdateInfo>(`/api/app/check-update?force=${force ? 'true' : 'false'}`),
}
