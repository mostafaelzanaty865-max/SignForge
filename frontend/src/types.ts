export type Lang = 'ar' | 'en'

export type NavTab =
  | 'workbench'
  | 'shield'
  | 'repos'
  | 'devices'
  | 'accounts'
  | 'zeropc'
  | 'doctor'

export interface DeviceInfo {
  udid: string
  connection_type: string
  name: string
  product_type: string
  model_name: string
  ios_version: string
  build_version: string
  battery_level: number | null
  battery_charging: boolean | null
  wifi_sync_enabled: boolean
  developer_mode_enabled: boolean | null
  paired: boolean
  error: string | null
}

export interface DeviceApp {
  bundle_id: string
  display_name: string
  version: string
  signer_identity: string
  is_sideloaded: boolean
  profile_name: string | null
  team_id: string | null
  team_name: string | null
  creation_date: string | null
  expiration_date: string | null
  remaining_seconds: number | null
  days_remaining: number | null
  is_free_7day: boolean | null
  is_expired: boolean | null
}

export interface DeviceAppsResponse {
  udid: string
  total_user_apps: number
  sideloaded_count: number
  profiles_count: number
  apps: DeviceApp[]
}

export interface IpaMetadata {
  file_path: string
  file_name: string
  file_size_bytes: number
  app_bundle_name: string
  display_name: string
  bundle_id: string
  version: string
  build_number: string
  minimum_os_version: string
  executable: string
  architectures: string[]
  device_family: number[]
  file_sharing_enabled: boolean
  supported_devices: string[]
  frameworks: string[]
  plugins: string[]
  app_extensions_count: number
  estimated_app_ids_needed: number
  has_watch_app: boolean
  icon_b64: string | null
}

export interface PatchOptions {
  display_name: string
  bundle_id: string
  version: string
  minimum_os_version: string
  enable_file_sharing: boolean
  remove_supported_devices: boolean
  strip_plugins: boolean
  strip_watch: boolean
  inject_dylibs?: string[]
}

export interface AppleAccount {
  id: string
  email: string
  team_id: string | null
  team_name: string | null
  account_type: string
  app_ids_used: number
  app_ids_max: number
  last_auth_at: string | null
  created_at: string
}

export interface CertificateRecord {
  id: string
  name: string
  team_id: string | null
  common_name: string | null
  p12_path: string
  profile_path: string
  bundle_id_pattern: string | null
  expires_at: string | null
  is_free_7day: boolean
  udids: string[]
  entitlements: Record<string, unknown>
  created_at: string
}

export interface JobLogEntry {
  ts: string
  msg: string
}

export interface SideloadJob {
  id: string
  kind: string
  status: 'queued' | 'running' | 'completed' | 'failed'
  stage: string
  progress: number
  payload: Record<string, unknown>
  logs: JobLogEntry[]
  result: Record<string, unknown>
  error: string | null
  created_at: string
  updated_at: string
}

export interface ShieldApp {
  id: string
  device_udid: string
  device_name: string | null
  bundle_id: string
  display_name: string
  version: string | null
  icon_b64: string | null
  signing_mode: string
  auto_refresh: boolean
  refresh_threshold_hours: number
  signed_at: string | null
  expires_at: string | null
  last_refresh_status: string
  last_error: string | null
  source: 'signforge' | 'device_live'
  device_online: boolean
  remaining_seconds: number | null
  remaining_hours: number | null
  percent_remaining: number
  health: 'healthy' | 'warning' | 'expired' | 'unknown'
  team_name?: string | null
  is_free_7day?: boolean | null
}

export interface ShieldSettings {
  auto_refresh_enabled: boolean
  refresh_threshold_hours: number
  check_interval_seconds: number
  notify_on_refresh: boolean
  notify_low_expiry_hours: number
  wifi_silent_refresh: boolean
  anisette_url: string
  anisette_servers: string[]
  language: Lang
}

export interface ShieldResponse {
  daemon_running: boolean
  last_scan_at: string | null
  last_scan_summary: string
  settings: ShieldSettings
  stats: {
    active_sideloaded: number
    expiring_soon: number
    next_expiry_seconds: number | null
    app_ids_used: number
    app_ids_max: number
  }
  apps: ShieldApp[]
}

export interface DoctorCheck {
  id: string
  title_en: string
  title_ar: string
  status: 'ok' | 'warning' | 'error'
  detail_en: string
  detail_ar: string
  action_url?: string
  action_label_en?: string
  action_label_ar?: string
}

export interface AnisetteProbe {
  url: string
  status: 'online' | 'degraded' | 'offline'
  latency_ms: number
  detail: string
}

export interface DoctorReport {
  overall: 'ok' | 'warning' | 'error'
  checks: DoctorCheck[]
  anisette_servers: AnisetteProbe[]
}

export interface ZeroPcEcosystemItem {
  id: string
  name: string
  repo: string
  summary_en: string
  summary_ar: string
  release_url: string
  latest_tag?: string
  ipa_name?: string
  ipa_download_url?: string
  ipa_size_bytes?: number
}

export interface ZeroPcStatus {
  exported_pairings: {
    file_name: string
    file_path: string
    size_bytes: number
  }[]
  ecosystem: ZeroPcEcosystemItem[]
}

export interface CompanionStatus {
  enabled: boolean
  running: boolean
  port: number
  pc_name: string
  lan_ip: string
  tailscale_ip: string | null
  all_ips: string[]
  token: string
  pairing_uri: string
  firewall_rule_present?: boolean | null
  firewall_command?: string
  last_error: string | null
}

export interface JitApp {
  bundle_id: string
  display_name: string
  version: string
  is_sideloaded: boolean
  signer_identity?: string | null
}

export interface CuratedRepo {
  id: string
  name: string
  url: string
  category: string
  summary_en: string
  summary_ar: string
}

export interface RepoAppEntry {
  name: string
  bundle_id: string
  developer: string
  subtitle: string
  icon_url: string | null
  version: string
  version_date: string | null
  download_url: string
  size_bytes: number
}

export interface RepoCatalog {
  name: string
  url: string
  app_count: number
  apps: RepoAppEntry[]
  error?: string | null
}

export interface RepoUpdateItem {
  bundle_id: string
  repo_bundle_id: string
  display_name: string
  installed_version: string
  latest_version: string
  download_url: string
  source_name: string
  icon_url?: string | null
  size_bytes: number
}

export interface AppUpdateInfo {
  ok: boolean
  current_version: string
  latest_version: string
  update_available: boolean
  release_url: string
  published_at: string | null
  error: string | null
}
