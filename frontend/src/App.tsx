import { useCallback, useEffect, useRef, useState } from 'react'
import { AlertTriangle, Globe, RefreshCw } from 'lucide-react'
import { api, WS_URL } from './api'
import { AccountsCertsView } from './components/AccountsCertsView'
import { DevicesView } from './components/DevicesView'
import { DoctorView } from './components/DoctorView'
import { ReposJitView } from './components/ReposJitView'
import { ShieldView } from './components/ShieldView'
import { Sidebar } from './components/Sidebar'
import { WorkbenchView } from './components/WorkbenchView'
import { ZeroPcView } from './components/ZeroPcView'
import { getCopy } from './i18n'
import type {
  AppleAccount,
  CertificateRecord,
  DeviceInfo,
  IpaMetadata,
  Lang,
  NavTab,
  PatchOptions,
  ShieldResponse,
  SideloadJob,
} from './types'

export const DEFAULT_PATCH: PatchOptions = {
  display_name: '',
  bundle_id: '',
  version: '',
  minimum_os_version: '',
  enable_file_sharing: false,
  remove_supported_devices: false,
  strip_plugins: false,
  strip_watch: false,
}

export default function App() {
  const [lang, setLang] = useState<Lang>(() => {
    const saved = window.localStorage.getItem('signforge_lang')
    return saved === 'en' ? 'en' : 'ar'
  })
  const [activeTab, setActiveTab] = useState<NavTab>('workbench')
  const [engineOnline, setEngineOnline] = useState(false)
  const [engineVersion, setEngineVersion] = useState('2.1.0')
  const [bootChecked, setBootChecked] = useState(false)
  const [devices, setDevices] = useState<DeviceInfo[]>([])
  const [accounts, setAccounts] = useState<AppleAccount[]>([])
  const [certificates, setCertificates] = useState<CertificateRecord[]>([])
  const [shield, setShield] = useState<ShieldResponse | null>(null)
  const [activeIpa, setActiveIpa] = useState<IpaMetadata | null>(null)
  const [signingMode, setSigningMode] = useState<'apple_id' | 'certificate'>('apple_id')
  const [patch, setPatch] = useState<PatchOptions>(DEFAULT_PATCH)
  const [selectedDevice, setSelectedDevice] = useState<string>('')
  const [selectedAccount, setSelectedAccount] = useState<string>('')
  const [selectedCert, setSelectedCert] = useState<string>('')
  const [autoRefresh, setAutoRefresh] = useState<boolean>(true)
  const [activeJob, setActiveJob] = useState<SideloadJob | null>(null)
  const [refreshingDevices, setRefreshingDevices] = useState(false)

  const activeJobRef = useRef<SideloadJob | null>(null)
  const wsOpenRef = useRef(false)
  const lastCoreLoadAtRef = useRef(0)
  const shieldInFlightRef = useRef<Promise<void> | null>(null)

  useEffect(() => {
    activeJobRef.current = activeJob
  }, [activeJob])

  const isJobActive =
    activeJob?.status === 'running' || activeJob?.status === 'queued'

  useEffect(() => {
    document.documentElement.lang = lang
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr'
    window.localStorage.setItem('signforge_lang', lang)
  }, [lang])

  const applyIpaWithDefaults = useCallback(
    (meta: IpaMetadata | null, modeOverride?: 'apple_id' | 'certificate') => {
      setActiveIpa(meta)
      if (!meta) {
        setPatch(DEFAULT_PATCH)
        return
      }
      const mode = modeOverride ?? signingMode
      const hasNonLiveProcessPlugins = (meta.plugins || []).some(
        (p) => !p.toLowerCase().includes('liveprocess'),
      )
      setPatch({
        ...DEFAULT_PATCH,
        strip_plugins: mode === 'apple_id' && hasNonLiveProcessPlugins,
        strip_watch: mode === 'apple_id' && meta.has_watch_app,
      })
    },
    [signingMode],
  )

  const handleSetSigningMode = useCallback(
    (nextMode: 'apple_id' | 'certificate') => {
      setSigningMode(nextMode)
      if (activeIpa) {
        const hasNonLiveProcessPlugins = (activeIpa.plugins || []).some(
          (p) => !p.toLowerCase().includes('liveprocess'),
        )
        setPatch((prev) => ({
          ...prev,
          strip_plugins: nextMode === 'apple_id' ? hasNonLiveProcessPlugins : false,
          strip_watch: nextMode === 'apple_id' ? activeIpa.has_watch_app : false,
        }))
      }
    },
    [activeIpa],
  )

  // Prevent accidental file drops outside Workbench dropzone from navigating the WebView to file:///
  useEffect(() => {
    const preventNav = (e: DragEvent) => {
      e.preventDefault()
    }
    window.addEventListener('dragover', preventNav)
    window.addEventListener('drop', preventNav)
    return () => {
      window.removeEventListener('dragover', preventNav)
      window.removeEventListener('drop', preventNav)
    }
  }, [])

  const reloadShield = useCallback(async () => {
    if (shieldInFlightRef.current) {
      return shieldInFlightRef.current
    }
    const p = api
      .shieldStatus()
      .then((res) => {
        setShield(res)
      })
      .catch(() => {
        // ignore transient shield polling errors
      })
      .finally(() => {
        shieldInFlightRef.current = null
      })
    shieldInFlightRef.current = p
    return p
  }, [])

  const loadDevices = useCallback(async () => {
    setRefreshingDevices(true)
    try {
      const res = await api.listDevices()
      setDevices(res.devices)
    } catch {
      // If engine is offline, clear stale device cards
      setDevices([])
    } finally {
      setRefreshingDevices(false)
    }
  }, [])

  const loadCoreState = useCallback(async () => {
    try {
      const health = await api.health()
      lastCoreLoadAtRef.current = Date.now()
      setEngineOnline(true)
      if (health.version) setEngineVersion(health.version)
    } catch {
      setEngineOnline(false)
      setDevices([])
      setBootChecked(true)
      return
    }
    setBootChecked(true)

    // Fetch lightweight DB endpoints independently from slower USB/Wi-Fi shieldStatus()
    const [accRes, certRes, jobsRes] = await Promise.allSettled([
      api.listAccounts(),
      api.listCertificates(),
      api.listJobs(),
    ])
    if (accRes.status === 'fulfilled') setAccounts(accRes.value.accounts)
    if (certRes.status === 'fulfilled') setCertificates(certRes.value.certificates)
    if (jobsRes.status === 'fulfilled') {
      const jobs = jobsRes.value.jobs
      const cur = activeJobRef.current
      if (cur) {
        const reconciled = jobs.find((j) => j.id === cur.id)
        if (reconciled) {
          setActiveJob(reconciled)
        }
      } else if (jobs.length > 0 && (jobs[0].status === 'running' || jobs[0].status === 'queued')) {
        setActiveJob(jobs[0])
      }
    }

    const busy =
      activeJobRef.current?.status === 'running' ||
      activeJobRef.current?.status === 'queued'
    if (!busy) {
      reloadShield()
    }
  }, [reloadShield])

  useEffect(() => {
    loadDevices()
    loadCoreState()
    const timer = window.setInterval(() => {
      const busy =
        activeJobRef.current?.status === 'running' ||
        activeJobRef.current?.status === 'queued'
      if (busy) {
        // Reconcile active job if WS dropped so UI can never permanently freeze in "Running"
        if (!wsOpenRef.current) {
          api
            .listJobs()
            .then((r) => {
              const cur = activeJobRef.current
              if (!cur) return
              const found = r.jobs.find((j) => j.id === cur.id)
              if (found) setActiveJob(found)
            })
            .catch(() => {})
        }
        return
      }
      loadDevices()
      loadCoreState()
    }, 15000)
    return () => window.clearInterval(timer)
  }, [loadDevices, loadCoreState])

  // WebSocket real-time updates
  useEffect(() => {
    let ws: WebSocket | null = null
    let reconnectTimer: number | null = null
    let reconnectDelayMs = 3000
    let closed = false

    function scheduleReconnect() {
      if (closed) return
      if (reconnectTimer !== null) {
        window.clearTimeout(reconnectTimer)
      }
      const delay = reconnectDelayMs
      reconnectDelayMs = Math.min(15000, Math.round(reconnectDelayMs * 1.6))
      reconnectTimer = window.setTimeout(() => {
        reconnectTimer = null
        connect()
      }, delay)
    }

    function connect() {
      if (closed) return
      try {
        ws = new WebSocket(WS_URL)
        ws.onopen = () => {
          wsOpenRef.current = true
          reconnectDelayMs = 3000
          setEngineOnline(true)
          // Avoid duplicate cold-start scan when initial boot fetch just ran
          if (Date.now() - lastCoreLoadAtRef.current > 2000) {
            loadCoreState()
            const busy =
              activeJobRef.current?.status === 'running' ||
              activeJobRef.current?.status === 'queued'
            if (!busy) loadDevices()
          }
        }
        ws.onmessage = (ev) => {
          try {
            const msg = JSON.parse(ev.data)
            if (msg.type === 'ping') {
              if (ws && ws.readyState === WebSocket.OPEN) {
                ws.send('ping')
              }
              return
            }
            if (msg.type === 'job_update' && msg.data) {
              const job = msg.data as SideloadJob
              setActiveJob((prev) => {
                if (
                  prev &&
                  prev.id !== job.id &&
                  (prev.status === 'running' || prev.status === 'queued')
                ) {
                  return prev
                }
                return job
              })
              if (job.status === 'completed' || job.status === 'failed') {
                loadCoreState()
              }
            } else if (msg.type === 'shield_updated' || msg.type === 'shield_scan') {
              const busy =
                activeJobRef.current?.status === 'running' ||
                activeJobRef.current?.status === 'queued'
              if (!busy) {
                reloadShield()
              }
            }
          } catch {
            // ignore malformed event
          }
        }
        ws.onclose = () => {
          wsOpenRef.current = false
          if (!closed) {
            setEngineOnline(false)
            scheduleReconnect()
          }
        }
      } catch {
        wsOpenRef.current = false
        scheduleReconnect()
      }
    }

    connect()
    return () => {
      closed = true
      wsOpenRef.current = false
      if (reconnectTimer !== null) window.clearTimeout(reconnectTimer)
      ws?.close()
    }
  }, [loadCoreState, loadDevices, reloadShield])

  function handleToggleLang() {
    const next: Lang = lang === 'ar' ? 'en' : 'ar'
    setLang(next)
    api.updateSettings({ language: next }).catch(() => {})
  }

  const t = getCopy(lang)
  const primaryDevice = devices.find((d) => d.paired) || devices[0] || null

  return (
    <div className="h-screen w-screen overflow-hidden flex bg-[#141415] text-[#ededed]">
      <Sidebar
        lang={lang}
        activeTab={activeTab}
        onSelectTab={setActiveTab}
        devices={devices}
        engineOnline={engineOnline}
        engineVersion={engineVersion}
        expiringCount={shield?.stats.expiring_soon ?? 0}
      />

      <div className="flex-1 min-w-0 flex flex-col">
        {/* Quiet 56px top bar */}
        <header className="h-14 shrink-0 border-b border-[rgba(237,237,237,0.08)] px-6 flex items-center justify-between bg-[#141415]">
          <div className="flex items-center gap-3 text-[13px] text-[#a1a1a6]">
            <span>
              {devices.length > 0
                ? `${devices.length} ${devices.length === 1 ? t.deviceConnected : t.devicesConnected}`
                : t.noDeviceConnected}
            </span>
            {primaryDevice && (
              <span className="sf-keycap hidden sm:inline-block" dir="ltr">
                {primaryDevice.model_name}
                {primaryDevice.ios_version ? ` · iOS ${primaryDevice.ios_version}` : ''}
                {!primaryDevice.paired ? ` · ${t.untrustedLabel}` : ''}
              </span>
            )}
          </div>

          <div className="flex items-center gap-2">
            <button
              type="button"
              disabled={refreshingDevices || isJobActive}
              onClick={loadDevices}
              className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
            >
              <RefreshCw
                size={13}
                strokeWidth={1.5}
                className={refreshingDevices ? 'animate-spin' : ''}
              />
              <span>{t.refreshDevices}</span>
            </button>
            <button
              type="button"
              onClick={handleToggleLang}
              className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
            >
              <Globe size={13} strokeWidth={1.5} />
              <span className="font-mono-tabular">{lang === 'ar' ? 'EN' : 'AR'}</span>
            </button>
          </div>
        </header>

        {/* Fluid workspace canvas capped at 1440px */}
        <main className="flex-1 overflow-y-auto px-6 py-6 lg:px-8">
          <div className="max-w-[1440px] mx-auto pb-8">
            {bootChecked && !engineOnline && (
              <div className="mb-5 p-3.5 rounded-[10px] bg-[#e0a243]/10 border border-[#e0a243]/30 flex flex-wrap items-center justify-between gap-3 text-[13px] text-[#e0a243]">
                <span className="flex items-center gap-2">
                  <AlertTriangle size={16} strokeWidth={1.5} className="shrink-0" />
                  <span>{t.offlineRetryBanner}</span>
                </span>
                <button
                  type="button"
                  onClick={() => {
                    loadCoreState()
                    loadDevices()
                  }}
                  className="sf-btn-secondary h-7 px-3 text-[12px] text-[#ededed] cursor-pointer"
                >
                  {t.retryBtn}
                </button>
              </div>
            )}

            {activeTab === 'workbench' && (
              <WorkbenchView
                lang={lang}
                devices={devices}
                accounts={accounts}
                certificates={certificates}
                activeIpa={activeIpa}
                onSetActiveIpa={(ipa) => applyIpaWithDefaults(ipa)}
                signingMode={signingMode}
                onSetSigningMode={handleSetSigningMode}
                patch={patch}
                onSetPatch={setPatch}
                selectedDevice={selectedDevice}
                onSelectDevice={setSelectedDevice}
                selectedAccount={selectedAccount}
                onSelectAccount={setSelectedAccount}
                selectedCert={selectedCert}
                onSelectCert={setSelectedCert}
                autoRefresh={autoRefresh}
                onSetAutoRefresh={setAutoRefresh}
                activeJob={activeJob}
                onJobStarted={(job) => setActiveJob(job)}
                onClearJob={() => setActiveJob(null)}
                onNavigateTab={(tab) => setActiveTab(tab)}
              />
            )}

            {activeTab === 'shield' && (
              <ShieldView lang={lang} shield={shield} onReload={reloadShield} />
            )}

            {activeTab === 'repos' && (
              <ReposJitView
                lang={lang}
                devices={devices}
                engineOnline={engineOnline}
                onOpenIpaInWorkbench={(ipa) => {
                  applyIpaWithDefaults(ipa)
                  setActiveTab('workbench')
                }}
              />
            )}

            {activeTab === 'devices' && (
              <DevicesView
                lang={lang}
                devices={devices}
                onRefreshDevices={loadDevices}
                onAppUninstalled={reloadShield}
              />
            )}

            {activeTab === 'accounts' && (
              <AccountsCertsView
                lang={lang}
                engineOnline={engineOnline}
                accounts={accounts}
                certificates={certificates}
                onReload={loadCoreState}
              />
            )}

            {activeTab === 'zeropc' && (
              <ZeroPcView
                lang={lang}
                engineOnline={engineOnline}
                devices={devices}
                onLoadIpaIntoWorkbench={(ipa) => {
                  applyIpaWithDefaults(ipa)
                  setActiveTab('workbench')
                }}
              />
            )}

            {activeTab === 'doctor' && (
              <DoctorView
                lang={lang}
                engineOnline={engineOnline}
                engineVersion={engineVersion}
                shield={shield}
                currentAnisetteUrl={shield?.settings.anisette_url || 'https://ani.jkcoxson.com'}
                onAnisetteChanged={reloadShield}
                onLangChange={setLang}
              />
            )}
          </div>
        </main>
      </div>
    </div>
  )
}
