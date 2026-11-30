import { useCallback, useEffect, useRef, useState } from 'react'
import { Globe, RefreshCw } from 'lucide-react'
import { api, WS_URL } from './api'
import { AccountsCertsView } from './components/AccountsCertsView'
import { DevicesView } from './components/DevicesView'
import { DoctorView } from './components/DoctorView'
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
  ShieldResponse,
  SideloadJob,
} from './types'

export default function App() {
  const [lang, setLang] = useState<Lang>(() => {
    const saved = window.localStorage.getItem('signforge_lang')
    return saved === 'en' ? 'en' : 'ar'
  })
  const [activeTab, setActiveTab] = useState<NavTab>('workbench')
  const [engineOnline, setEngineOnline] = useState(false)
  const [devices, setDevices] = useState<DeviceInfo[]>([])
  const [accounts, setAccounts] = useState<AppleAccount[]>([])
  const [certificates, setCertificates] = useState<CertificateRecord[]>([])
  const [shield, setShield] = useState<ShieldResponse | null>(null)
  const [activeIpa, setActiveIpa] = useState<IpaMetadata | null>(null)
  const [activeJob, setActiveJob] = useState<SideloadJob | null>(null)
  const [refreshingDevices, setRefreshingDevices] = useState(false)

  const activeJobRef = useRef<SideloadJob | null>(null)
  activeJobRef.current = activeJob

  useEffect(() => {
    document.documentElement.lang = lang
    document.documentElement.dir = lang === 'ar' ? 'rtl' : 'ltr'
    window.localStorage.setItem('signforge_lang', lang)
  }, [lang])

  const loadDevices = useCallback(async () => {
    setRefreshingDevices(true)
    try {
      const res = await api.listDevices()
      setDevices(res.devices)
    } catch {
      // Backend might be warming up
    } finally {
      setRefreshingDevices(false)
    }
  }, [])

  const loadCoreState = useCallback(async () => {
    try {
      await api.health()
      setEngineOnline(true)
      const [accRes, certRes, shieldRes, jobsRes] = await Promise.all([
        api.listAccounts(),
        api.listCertificates(),
        api.shieldStatus(),
        api.listJobs(),
      ])
      setAccounts(accRes.accounts)
      setCertificates(certRes.certificates)
      setShield(shieldRes)
      if (jobsRes.jobs.length > 0 && !activeJobRef.current) {
        const latest = jobsRes.jobs[0]
        if (latest.status === 'running') {
          setActiveJob(latest)
        }
      }
    } catch {
      setEngineOnline(false)
    }
  }, [])

  useEffect(() => {
    loadDevices()
    loadCoreState()
    const timer = window.setInterval(() => {
      // Do not poll usbmuxd/misagent while an active USB/Wi-Fi IPA installation is running
      if (activeJobRef.current?.status === 'running') return
      loadDevices()
      loadCoreState()
    }, 15000)
    return () => window.clearInterval(timer)
  }, [loadDevices, loadCoreState])

  // WebSocket real-time updates
  useEffect(() => {
    let ws: WebSocket | null = null
    let reconnectTimer: number | null = null
    let closed = false

    function connect() {
      if (closed) return
      try {
        ws = new WebSocket(WS_URL)
        ws.onopen = () => setEngineOnline(true)
        ws.onmessage = (ev) => {
          try {
            const msg = JSON.parse(ev.data)
            if (msg.type === 'job_update' && msg.data) {
              const job = msg.data as SideloadJob
              setActiveJob(job)
              if (job.status === 'completed' || job.status === 'failed') {
                loadCoreState()
              }
            } else if (msg.type === 'shield_updated' || msg.type === 'shield_scan') {
              api.shieldStatus().then(setShield).catch(() => {})
            }
          } catch {
            // ignore malformed event
          }
        }
        ws.onclose = () => {
          if (!closed) {
            reconnectTimer = window.setTimeout(connect, 3000)
          }
        }
      } catch {
        reconnectTimer = window.setTimeout(connect, 3000)
      }
    }

    connect()
    return () => {
      closed = true
      if (reconnectTimer) window.clearTimeout(reconnectTimer)
      ws?.close()
    }
  }, [loadCoreState])

  function handleToggleLang() {
    const next: Lang = lang === 'ar' ? 'en' : 'ar'
    setLang(next)
    api.updateSettings({ language: next }).catch(() => {})
  }

  const t = getCopy(lang)

  return (
    <div className="h-screen w-screen overflow-hidden flex bg-[#141415] text-[#ededed]">
      <Sidebar
        lang={lang}
        activeTab={activeTab}
        onSelectTab={setActiveTab}
        devices={devices}
        engineOnline={engineOnline}
        expiringCount={shield?.stats.expiring_soon ?? 0}
      />

      <div className="flex-1 min-w-0 flex flex-col">
        {/* Quiet 56px top bar */}
        <header className="h-14 shrink-0 border-b border-[rgba(237,237,237,0.08)] px-6 flex items-center justify-between bg-[#141415]">
          <div className="flex items-center gap-3 text-[13px] text-[#a1a1a6]">
            <span>
              {devices.length > 0
                ? `${devices.length} ${t.deviceConnected}`
                : t.noDeviceConnected}
            </span>
            {devices[0] && (
              <span className="sf-keycap hidden sm:inline-block" dir="ltr">
                {devices[0].model_name} · iOS {devices[0].ios_version}
              </span>
            )}
          </div>

          <div className="flex items-center gap-2">
            <button
              type="button"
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
            {activeTab === 'workbench' && (
              <WorkbenchView
                lang={lang}
                devices={devices}
                accounts={accounts}
                certificates={certificates}
                activeIpa={activeIpa}
                onSetActiveIpa={setActiveIpa}
                activeJob={activeJob}
                onJobStarted={(job) => setActiveJob(job)}
                onClearJob={() => setActiveJob(null)}
                onNavigateTab={(tab) => setActiveTab(tab)}
              />
            )}

            {activeTab === 'shield' && (
              <ShieldView lang={lang} shield={shield} onReload={loadCoreState} />
            )}

            {activeTab === 'devices' && (
              <DevicesView lang={lang} devices={devices} onRefreshDevices={loadDevices} />
            )}

            {activeTab === 'accounts' && (
              <AccountsCertsView
                lang={lang}
                accounts={accounts}
                certificates={certificates}
                onReload={loadCoreState}
              />
            )}

            {activeTab === 'zeropc' && (
              <ZeroPcView
                lang={lang}
                devices={devices}
                onLoadIpaIntoWorkbench={(ipa) => {
                  setActiveIpa(ipa)
                  setActiveTab('workbench')
                }}
              />
            )}

            {activeTab === 'doctor' && (
              <DoctorView
                lang={lang}
                currentAnisetteUrl={shield?.settings.anisette_url || 'https://ani.jkcoxson.com'}
                onAnisetteChanged={loadCoreState}
              />
            )}
          </div>
        </main>
      </div>
    </div>
  )
}
