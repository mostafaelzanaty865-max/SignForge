import { useEffect, useMemo, useState } from 'react'
import {
  ArrowUpCircle,
  Download,
  Plus,
  RefreshCw,
  Search,
  Trash2,
  Zap,
} from 'lucide-react'
import { api } from '../api'
import { formatBytes } from '../i18n'
import type {
  CuratedRepo,
  DeviceInfo,
  IpaMetadata,
  JitApp,
  Lang,
  RepoCatalog,
  RepoUpdateItem,
} from '../types'

interface ReposJitViewProps {
  lang: Lang
  devices: DeviceInfo[]
  engineOnline: boolean
  onOpenIpaInWorkbench: (ipa: IpaMetadata) => void
}

export function ReposJitView({
  lang,
  devices,
  engineOnline,
  onOpenIpaInWorkbench,
}: ReposJitViewProps) {
  const isAr = lang === 'ar'
  const tr = (ar: string, en: string) => (isAr ? ar : en)

  const [catalogs, setCatalogs] = useState<RepoCatalog[]>([])
  const [curated, setCurated] = useState<CuratedRepo[]>([])
  const [updates, setUpdates] = useState<RepoUpdateItem[]>([])
  const [loadingRepos, setLoadingRepos] = useState(false)
  const [repoError, setRepoError] = useState<string | null>(null)
  const [customUrl, setCustomUrl] = useState('')
  const [subscribing, setSubscribing] = useState<string | null>(null)
  const [unsubscribingUrl, setUnsubscribingUrl] = useState<string | null>(null)
  const [downloadingKey, setDownloadingKey] = useState<string | null>(null)
  const [search, setSearch] = useState('')
  const [expandedCatalogs, setExpandedCatalogs] = useState<Set<string>>(() => new Set())

  // JIT Enabler state — strictly require paired devices
  const pairedDevices = useMemo(() => devices.filter((d) => d.paired), [devices])
  const [selectedJitUdid, setSelectedJitUdid] = useState<string>('')
  const pairedDevice =
    pairedDevices.find((d) => d.udid === selectedJitUdid) || pairedDevices[0] || null
  const [jitApps, setJitApps] = useState<JitApp[]>([])
  const [jitSearch, setJitSearch] = useState('')
  const [showAllJitApps, setShowAllJitApps] = useState(false)
  const [loadingJit, setLoadingJit] = useState(false)
  const [jitBusyBid, setJitBusyBid] = useState<string | null>(null)
  const [mountingDdi, setMountingDdi] = useState(false)
  const [jitBanner, setJitBanner] = useState<{ ok: boolean; text: string } | null>(null)

  async function loadCatalogs() {
    if (!engineOnline) return
    setLoadingRepos(true)
    setRepoError(null)
    try {
      const res = await api.repoCatalog()
      setCatalogs(res.catalogs || [])
      setCurated(res.curated || [])
      setUpdates(res.updates || [])
    } catch (err) {
      setRepoError(err instanceof Error ? err.message : String(err))
    } finally {
      setLoadingRepos(false)
    }
  }

  async function loadJitCandidates(udid: string) {
    if (!engineOnline || !udid) return
    setLoadingJit(true)
    try {
      const res = await api.jitApps(udid)
      setJitApps(res.apps || [])
    } catch (err) {
      setJitApps([])
      setJitBanner({
        ok: false,
        text: err instanceof Error ? err.message : String(err),
      })
    } finally {
      setLoadingJit(false)
    }
  }

  useEffect(() => {
    if (engineOnline) {
      loadCatalogs()
    }
  }, [engineOnline])

  useEffect(() => {
    if (!engineOnline || !pairedDevice?.udid) {
      setJitApps([])
      setJitBanner(null)
      return
    }
    setJitBanner(null)
    loadJitCandidates(pairedDevice.udid)
  }, [engineOnline, pairedDevice?.udid])

  const subscribedUrls = useMemo(
    () => new Set(catalogs.map((c) => c.url.replace(/\/$/, '').toLowerCase())),
    [catalogs],
  )

  async function handleSubscribe(url: string, name?: string) {
    const clean = url.trim()
    if (!clean || !engineOnline) return
    setSubscribing(clean)
    setRepoError(null)
    try {
      await api.subscribeRepo(clean, name)
      setCustomUrl('')
      await loadCatalogs()
    } catch (err) {
      setRepoError(err instanceof Error ? err.message : String(err))
    } finally {
      setSubscribing(null)
    }
  }

  async function handleUnsubscribe(url: string) {
    if (!engineOnline) return
    setUnsubscribingUrl(url)
    setRepoError(null)
    try {
      await api.unsubscribeRepo(url)
      await loadCatalogs()
    } catch (err) {
      setRepoError(err instanceof Error ? err.message : String(err))
    } finally {
      setUnsubscribingUrl(null)
    }
  }

  async function handleFetchIpa(downloadUrl: string, appName: string) {
    if (!engineOnline) return
    setDownloadingKey(downloadUrl)
    setRepoError(null)
    try {
      const res = await api.downloadRepoIpa(downloadUrl, appName)
      onOpenIpaInWorkbench(res.ipa)
    } catch (err) {
      setRepoError(err instanceof Error ? err.message : String(err))
    } finally {
      setDownloadingKey(null)
    }
  }

  async function handleEnableJit(bundleId: string) {
    if (!pairedDevice?.udid || !engineOnline) return
    setJitBusyBid(bundleId)
    setJitBanner(null)
    try {
      const res = await api.enableJit(pairedDevice.udid, bundleId)
      setJitBanner({
        ok: Boolean(res.ok),
        text: res.detail || tr(`تم تفعيل JIT بنجاح لتطبيق ${bundleId}`, `Hardware JIT armed for ${bundleId}`),
      })
    } catch (err) {
      setJitBanner({
        ok: false,
        text: err instanceof Error ? err.message : String(err),
      })
    } finally {
      setJitBusyBid(null)
    }
  }

  async function handleMountDdi() {
    if (!pairedDevice?.udid || !engineOnline) return
    setMountingDdi(true)
    setJitBanner(null)
    try {
      const res = await api.mountDdi(pairedDevice.udid)
      const ok = Boolean(res.ok)
      setJitBanner({
        ok,
        text:
          res.detail ||
          res.error ||
          (ok
            ? tr(
                `تم تحميل وتفعيل Developer Disk Image بنجاح لـ iOS ${pairedDevice.ios_version}`,
                `Developer Disk Image mounted for iOS ${pairedDevice.ios_version}`,
              )
            : tr('تعذّر تثبيت صورة المطور (DDI)', 'Failed to mount Developer Disk Image')),
      })
    } catch (err) {
      setJitBanner({
        ok: false,
        text: err instanceof Error ? err.message : String(err),
      })
    } finally {
      setMountingDdi(false)
    }
  }

  const query = search.trim().toLowerCase()
  const jitQuery = jitSearch.trim().toLowerCase()
  const filteredJitApps = useMemo(() => {
    if (!jitQuery) return jitApps
    return jitApps.filter(
      (a) =>
        a.display_name.toLowerCase().includes(jitQuery) ||
        a.bundle_id.toLowerCase().includes(jitQuery),
    )
  }, [jitApps, jitQuery])
  const visibleJitApps = showAllJitApps ? filteredJitApps : filteredJitApps.slice(0, 9)

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
            {tr('متجر السورسات وتفعيل JIT', 'Open-Source Repos & 1-Tap JIT')}
          </h1>
          <p className="text-[14px] text-[#a1a1a6] mt-1.5">
            {tr(
              'دليل سورسات مفتوحة المصدر مع فحص التحديثات الذكي وتفعيل تسريع JIT للمحاكيات بضغطة زر',
              'Verified open-source AltStore/SideStore repos, smart update tracker, and 1-tap hardware JIT',
            )}
          </p>
        </div>
        <button
          type="button"
          onClick={() => {
            loadCatalogs()
            if (pairedDevice?.udid) loadJitCandidates(pairedDevice.udid)
          }}
          disabled={!engineOnline || loadingRepos}
          className="sf-btn-secondary h-9 px-3.5 text-[13px] flex items-center gap-2 cursor-pointer"
        >
          <RefreshCw size={14} className={loadingRepos ? 'animate-spin' : ''} />
          <span>{tr('تحديث الكل', 'Refresh all')}</span>
        </button>
      </div>

      {/* Smart Updates Available Banner */}
      {updates.length > 0 && (
        <div className="sf-card p-5 border-[#3b82f6]/40">
          <div className="flex items-center gap-2.5 mb-3">
            <ArrowUpCircle size={18} className="text-[#3b82f6]" />
            <span className="text-[15px] font-medium text-[#ededed]">
              {tr(`تحديثات متوفرة (${updates.length})`, `Smart Updates Available (${updates.length})`)}
            </span>
          </div>
          <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
            {updates.map((u) => (
              <div
                key={u.bundle_id}
                className="p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-center justify-between gap-3"
              >
                <div className="min-w-0">
                  <div className="text-[14px] font-medium text-[#ededed] truncate" dir="ltr">
                    {u.display_name}
                  </div>
                  <div className="text-[12px] font-mono-tabular text-[#a1a1a6] mt-0.5" dir="ltr">
                    v{u.installed_version} → <span className="text-[#4cc38a]">v{u.latest_version}</span> · {u.source_name}
                  </div>
                </div>
                <button
                  type="button"
                  disabled={!engineOnline || downloadingKey !== null}
                  onClick={() => handleFetchIpa(u.download_url, u.display_name)}
                  className="sf-btn-primary h-8 px-3 text-[12px] shrink-0 flex items-center gap-1.5 cursor-pointer"
                >
                  <Download size={13} />
                  <span>
                    {downloadingKey === u.download_url
                      ? tr('جاري التحميل...', 'Fetching...')
                      : tr('تحديث', 'Update')}
                  </span>
                </button>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* 1-Tap Hardware JIT Enabler */}
      <div className="sf-card p-5 flex flex-col gap-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div className="flex items-center gap-2.5">
            <Zap size={17} className="text-[#4cc38a]" />
            <div>
              <div className="text-[15px] font-medium text-[#ededed]">
                {tr('تفعيل JIT بضغطة واحدة (للمحاكيات والأنظمة الافتراضية)', '1-Tap Hardware JIT Enabler')}
              </div>
              <div className="text-[12px] text-[#85858b] mt-0.5">
                {pairedDevice
                  ? tr(
                      `الجهاز المتصل: ${pairedDevice.name} (iOS ${pairedDevice.ios_version}) — يحمّل DDI تلقائياً ويفعّل CS_DEBUGGED عبر DVT`,
                      `Connected: ${pairedDevice.name} (iOS ${pairedDevice.ios_version}) — auto-mounts DDI & arms CS_DEBUGGED via DVT`,
                    )
                  : tr(
                      'وصّل الآيفون بالكمبيوتر لتفعيل JIT أو استخدم زر JIT الذاتي داخل SignForge Mobile بدون كمبيوتر',
                      'Connect an iPhone for PC JIT, or use Zero-PC On-Device JIT directly inside SignForge Mobile',
                    )}
              </div>
            </div>
          </div>
          {pairedDevice && (
            <div className="flex flex-wrap items-center gap-2 shrink-0">
              {pairedDevices.length > 1 && (
                <select
                  value={pairedDevice.udid}
                  onChange={(e) => setSelectedJitUdid(e.target.value)}
                  dir="ltr"
                  className="sf-input h-8 px-2.5 text-[12px]"
                >
                  {pairedDevices.map((d) => (
                    <option key={d.udid} value={d.udid}>
                      {d.name} (iOS {d.ios_version})
                    </option>
                  ))}
                </select>
              )}
              <button
                type="button"
                disabled={!engineOnline || mountingDdi || jitBusyBid !== null}
                onClick={handleMountDdi}
                className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer shrink-0"
              >
                <Download size={13} className={mountingDdi ? 'animate-pulse' : ''} />
                <span>
                  {mountingDdi
                    ? tr('جاري تحميل DDI...', 'Mounting DDI...')
                    : tr('تثبيت صورة المطور (DDI)', 'Auto-Mount DDI')}
                </span>
              </button>
            </div>
          )}
        </div>

        {jitBanner && (
          <div
            className="p-3 rounded-[9px] text-[13px] border"
            style={{
              backgroundColor: jitBanner.ok ? 'rgba(76,195,138,0.08)' : 'rgba(229,72,77,0.08)',
              borderColor: jitBanner.ok ? 'rgba(76,195,138,0.28)' : 'rgba(229,72,77,0.28)',
              color: jitBanner.ok ? '#4cc38a' : '#e5484d',
            }}
          >
            {jitBanner.text}
          </div>
        )}

        {pairedDevice && (
          <div className="flex flex-col gap-3">
            {jitApps.length > 6 && (
              <div className="relative max-w-sm">
                <Search size={14} className="absolute top-2.5 start-3 text-[#85858b]" />
                <input
                  type="text"
                  value={jitSearch}
                  onChange={(e) => setJitSearch(e.target.value)}
                  placeholder={tr('ابحث في تطبيقات الجهاز لـ JIT...', 'Filter device apps for JIT...')}
                  className="sf-input w-full h-8 ps-8 pe-3 text-[12.5px]"
                />
              </div>
            )}
            <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-2.5">
              {loadingJit && jitApps.length === 0 ? (
                <div className="text-[13px] text-[#85858b] py-2">{tr('جاري فحص التطبيقات...', 'Scanning device apps...')}</div>
              ) : (
                visibleJitApps.map((app) => (
                  <div
                    key={app.bundle_id}
                    className="p-3 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-center justify-between gap-2.5"
                  >
                    <div className="min-w-0">
                      <div className="flex items-center gap-1.5">
                        <span className="text-[13.5px] font-medium text-[#ededed] truncate" dir="ltr">
                          {app.display_name}
                        </span>
                        {app.is_sideloaded && (
                          <span className="sf-keycap text-[10px]" style={{ color: '#4cc38a' }}>
                            {tr('جانبي', 'Sideload')}
                          </span>
                        )}
                      </div>
                      <div className="text-[11px] font-mono-tabular text-[#85858b] truncate" dir="ltr">
                        {app.bundle_id}
                      </div>
                    </div>
                    <button
                      type="button"
                      disabled={!engineOnline || jitBusyBid !== null}
                      onClick={() => handleEnableJit(app.bundle_id)}
                      className="sf-btn-secondary h-8 px-2.5 text-[12px] shrink-0 flex items-center gap-1 cursor-pointer"
                    >
                      <Zap size={12} className="text-[#4cc38a]" />
                      <span>{jitBusyBid === app.bundle_id ? '...' : 'JIT'}</span>
                    </button>
                  </div>
                ))
              )}
            </div>
            {filteredJitApps.length > 9 && (
              <div>
                <button
                  type="button"
                  onClick={() => setShowAllJitApps((v) => !v)}
                  className="sf-btn-secondary h-8 px-3 text-[12px] cursor-pointer"
                >
                  {showAllJitApps
                    ? tr('عرض أقل (أول 9 تطبيقات)', 'Show fewer (first 9)')
                    : tr(`عرض الكل (${filteredJitApps.length})`, `Show all (${filteredJitApps.length})`)}
                </button>
              </div>
            )}
          </div>
        )}
      </div>

      {/* Curated Official Open-Source Repo Directory */}
      <div className="sf-card p-5 flex flex-col gap-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <div className="text-[15px] font-medium text-[#ededed]">
              {tr('دليل السورسات الموثوقة مفتوحة المصدر', 'Official Open-Source Repo Directory')}
            </div>
            <div className="text-[12px] text-[#85858b] mt-0.5">
              {tr(
                'سورسات رسمية ومفتوحة المصدر 100% — أضف أي سورس بضغطة زر أو الصق رابط سورس AltStore/SideStore HTTPS',
                '100% official & open-source repositories — subscribe in 1 click or add any custom HTTPS JSON source',
              )}
            </div>
          </div>
        </div>

        <div className="flex gap-2">
          <input
            type="url"
            dir="ltr"
            value={customUrl}
            onChange={(e) => setCustomUrl(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && customUrl.trim() && engineOnline && subscribing === null) {
                e.preventDefault()
                handleSubscribe(customUrl)
              }
            }}
            placeholder="https://apps.altstore.io"
            className="sf-input flex-1 h-9 px-3 text-[13px] font-mono-tabular"
          />
          <button
            type="button"
            disabled={!engineOnline || !customUrl.trim() || subscribing !== null}
            onClick={() => handleSubscribe(customUrl)}
            className="sf-btn-primary h-9 px-4 text-[13px] flex items-center gap-1.5 cursor-pointer"
          >
            <Plus size={14} />
            <span>{tr('إضافة سورس', 'Add repo')}</span>
          </button>
        </div>

        {repoError && (
          <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/30 text-[13px] text-[#e5484d]">
            {repoError}
          </div>
        )}

        <div className="grid grid-cols-1 md:grid-cols-2 gap-3">
          {curated.map((repo) => {
            const isSub = subscribedUrls.has(repo.url.replace(/\/$/, '').toLowerCase())
            return (
              <div
                key={repo.id}
                className="p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-start justify-between gap-3"
              >
                <div className="min-w-0">
                  <div className="flex items-center gap-2">
                    <span className="text-[14px] font-medium text-[#ededed]">{repo.name}</span>
                    <span className="sf-keycap text-[10px]">{repo.category}</span>
                  </div>
                  <p className="text-[12px] text-[#a1a1a6] mt-1">
                    {isAr ? repo.summary_ar : repo.summary_en}
                  </p>
                  <div className="text-[11px] font-mono-tabular text-[#85858b] mt-1 truncate" dir="ltr">
                    {repo.url}
                  </div>
                </div>
                {isSub ? (
                  <span className="sf-keycap shrink-0" style={{ color: '#4cc38a' }}>
                    {tr('مضاف', 'Added')}
                  </span>
                ) : (
                  <button
                    type="button"
                    disabled={!engineOnline || subscribing !== null}
                    onClick={() => handleSubscribe(repo.url, repo.name)}
                    className="sf-btn-secondary h-8 px-3 text-[12px] shrink-0 cursor-pointer"
                  >
                    {subscribing === repo.url ? '...' : tr('إضافة', 'Add')}
                  </button>
                )}
              </div>
            )
          })}
        </div>
      </div>

      {/* Subscribed Catalog Apps */}
      <div className="flex items-center gap-2">
        <div className="relative flex-1 max-w-md">
          <Search size={15} className="absolute top-2.5 start-3 text-[#85858b]" />
          <input
            type="text"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder={tr('ابحث في تطبيقات السورسات...', 'Search repo apps...')}
            className="sf-input w-full h-9 ps-9 pe-3 text-[13px]"
          />
        </div>
      </div>

      {catalogs.map((cat) => {
        const filtered = (cat.apps || []).filter(
          (a) =>
            !query ||
            a.name.toLowerCase().includes(query) ||
            a.bundle_id.toLowerCase().includes(query) ||
            a.subtitle.toLowerCase().includes(query),
        )
        return (
          <div key={cat.url} className="sf-card p-5 flex flex-col gap-3">
            <div className="flex items-center justify-between gap-3">
              <div>
                <div className="flex items-center gap-2">
                  <span className="text-[15px] font-medium text-[#ededed]">{cat.name}</span>
                  <span className="sf-keycap">{filtered.length}</span>
                </div>
                <div className="text-[11.5px] font-mono-tabular text-[#85858b]" dir="ltr">
                  {cat.url}
                </div>
              </div>
              <button
                type="button"
                disabled={!engineOnline || unsubscribingUrl === cat.url}
                onClick={() => handleUnsubscribe(cat.url)}
                className="sf-btn-secondary h-8 px-2.5 text-[12px] text-[#a1a1a6] hover:text-[#e5484d] cursor-pointer"
                title={tr('إزالة السورس', 'Remove source')}
              >
                <Trash2 size={14} />
              </button>
            </div>
            {cat.error ? (
              <div className="text-[12.5px] text-[#e0a243]">{cat.error}</div>
            ) : (
              <>
                <div className="grid grid-cols-1 md:grid-cols-2 xl:grid-cols-3 gap-3">
                  {(expandedCatalogs.has(cat.url) ? filtered : filtered.slice(0, 18)).map((app, idx) => (
                    <div
                      key={`${cat.url}:${app.bundle_id || app.name}:${idx}`}
                      className="p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.07)] flex flex-col justify-between gap-3"
                    >
                      <div className="flex items-start gap-3">
                        {app.icon_url ? (
                          <img
                            src={app.icon_url}
                            alt={app.name}
                            className="w-10 h-10 rounded-[9px] object-cover shrink-0 bg-[#232325]"
                          />
                        ) : (
                          <div className="w-10 h-10 rounded-[9px] bg-[#232325] shrink-0" />
                        )}
                        <div className="min-w-0 flex-1">
                          <div className="flex items-center gap-1.5">
                            <span className="text-[13.5px] font-medium text-[#ededed] truncate" dir="ltr">
                              {app.name}
                            </span>
                            <span className="sf-keycap text-[10px]" dir="ltr">
                              v{app.version}
                            </span>
                          </div>
                          {app.subtitle && (
                            <p className="text-[12px] text-[#85858b] mt-0.5 line-clamp-2">{app.subtitle}</p>
                          )}
                        </div>
                      </div>
                      <div className="flex items-center justify-between gap-2 pt-2 border-t border-[rgba(237,237,237,0.06)]">
                        <span className="text-[11px] font-mono-tabular text-[#85858b]" dir="ltr">
                          {app.size_bytes > 0 ? formatBytes(app.size_bytes) : app.developer || 'IPA'}
                        </span>
                        <button
                          type="button"
                          disabled={!engineOnline || downloadingKey !== null}
                          onClick={() => handleFetchIpa(app.download_url, app.name)}
                          className="sf-btn-secondary h-7 px-2.5 text-[12px] flex items-center gap-1.5 cursor-pointer"
                        >
                          <Download size={12} />
                          <span>
                            {downloadingKey === app.download_url
                              ? tr('جاري التحميل...', 'Fetching...')
                              : tr('فتح في المنصة', 'Open in Workbench')}
                          </span>
                        </button>
                      </div>
                    </div>
                  ))}
                </div>
                {filtered.length > 18 && (
                  <div>
                    <button
                      type="button"
                      onClick={() =>
                        setExpandedCatalogs((prev) => {
                          const next = new Set(prev)
                          if (next.has(cat.url)) next.delete(cat.url)
                          else next.add(cat.url)
                          return next
                        })
                      }
                      className="sf-btn-secondary h-8 px-3 text-[12px] cursor-pointer"
                    >
                      {expandedCatalogs.has(cat.url)
                        ? tr('عرض أقل (أول 18 تطبيق)', 'Show fewer (first 18)')
                        : tr(`عرض كل التطبيقات (${filtered.length})`, `Show all ${filtered.length} apps`)}
                    </button>
                  </div>
                )}
              </>
            )}
          </div>
        )
      })}
    </div>
  )
}
