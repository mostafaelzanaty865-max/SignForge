import { useEffect, useRef, useState } from 'react'
import { RefreshCw, ShieldCheck, Smartphone, Trash2, Wifi } from 'lucide-react'
import { api } from '../api'
import { formatCountdown, getCopy } from '../i18n'
import type { Lang, ShieldResponse, ShieldSettings } from '../types'

interface ShieldViewProps {
  lang: Lang
  shield: ShieldResponse | null
  onReload: () => Promise<void>
}

export function ShieldView({ lang, shield, onReload }: ShieldViewProps) {
  const t = getCopy(lang)
  const [tick, setTick] = useState(0)
  const [refreshingAll, setRefreshingAll] = useState(false)
  const [busyIds, setBusyIds] = useState<Set<string>>(() => new Set())
  const busyIdsRef = useRef<Set<string>>(new Set())
  const [confirmRemoveId, setConfirmRemoveId] = useState<string | null>(null)
  const [actionError, setActionError] = useState<string | null>(null)
  const [scanNotice, setScanNotice] = useState<string | null>(null)
  const [policy, setPolicy] = useState<Partial<ShieldSettings>>({})
  const [thresholdInput, setThresholdInput] = useState<string>('48')
  const [policyDirty, setPolicyDirty] = useState(false)
  const [savingPolicy, setSavingPolicy] = useState(false)
  const [policySaved, setPolicySaved] = useState(false)

  function beginBusy(id: string): boolean {
    if (busyIdsRef.current.has(id)) return false
    busyIdsRef.current.add(id)
    setBusyIds(new Set(busyIdsRef.current))
    return true
  }

  function endBusy(id: string) {
    busyIdsRef.current.delete(id)
    setBusyIds(new Set(busyIdsRef.current))
  }

  useEffect(() => {
    const id = window.setInterval(() => setTick((n) => n + 1), 1000)
    return () => window.clearInterval(id)
  }, [])

  // Reset countdown offset whenever fresh shield telemetry arrives from backend
  useEffect(() => {
    setTick(0)
  }, [shield])

  useEffect(() => {
    if (shield?.settings && !policyDirty) {
      setPolicy(shield.settings)
      setThresholdInput(String(shield.settings.refresh_threshold_hours ?? 48))
    }
  }, [shield?.settings, policyDirty])

  async function handleRefreshAll() {
    setRefreshingAll(true)
    setActionError(null)
    setScanNotice(null)
    try {
      const res = await api.shieldRefreshAll()
      await onReload()
      const triggered = res.refreshed_jobs?.length ?? 0
      const unreachable = res.due_unreachable?.length ?? 0
      if (triggered > 0) {
        setScanNotice(`${t.scanTriggeredPrefix} (${triggered})`)
      } else if (unreachable > 0) {
        setScanNotice(t.scanNoDeviceDue)
      } else {
        setScanNotice(t.scanAllHealthy)
      }
      window.setTimeout(() => setScanNotice(null), 5000)
    } catch (err) {
      setActionError(err instanceof Error ? err.message : String(err))
    } finally {
      setRefreshingAll(false)
    }
  }

  async function handleRefreshOne(appId: string) {
    if (!beginBusy(appId)) return
    setActionError(null)
    try {
      await api.shieldRefreshOne(appId)
      await onReload()
    } catch (err) {
      setActionError(err instanceof Error ? err.message : String(err))
    } finally {
      endBusy(appId)
    }
  }

  async function handleToggleAuto(appId: string, nextVal: boolean) {
    if (!beginBusy(appId)) return
    setActionError(null)
    try {
      await api.shieldPatchApp(appId, { auto_refresh: nextVal })
      await onReload()
    } catch (err) {
      setActionError(err instanceof Error ? err.message : String(err))
    } finally {
      endBusy(appId)
    }
  }

  async function handleRemoveTracked(appId: string) {
    if (!beginBusy(appId)) return
    setActionError(null)
    try {
      await api.shieldDeleteApp(appId)
      setConfirmRemoveId(null)
      await onReload()
    } catch (err) {
      setActionError(err instanceof Error ? err.message : String(err))
    } finally {
      endBusy(appId)
    }
  }

  async function handleSavePolicy() {
    if (!shield) return
    setSavingPolicy(true)
    setPolicySaved(false)
    setActionError(null)
    const parsedNum = Number(thresholdInput)
    const clampedHours = Math.max(6, Math.min(144, Number.isFinite(parsedNum) && thresholdInput.trim() !== '' ? Math.round(parsedNum) : 48))
    try {
      const res = await api.updateSettings({
        auto_refresh_enabled: Boolean(policy.auto_refresh_enabled),
        refresh_threshold_hours: clampedHours,
        wifi_silent_refresh: Boolean(policy.wifi_silent_refresh),
        notify_on_refresh: Boolean(policy.notify_on_refresh),
      })
      if (res.settings) {
        setPolicy(res.settings)
        setThresholdInput(String(res.settings.refresh_threshold_hours ?? clampedHours))
      } else {
        setThresholdInput(String(clampedHours))
      }
      setPolicyDirty(false)
      await onReload()
      setPolicySaved(true)
      window.setTimeout(() => setPolicySaved(false), 2000)
    } catch (err) {
      setActionError(err instanceof Error ? err.message : String(err))
    } finally {
      setSavingPolicy(false)
    }
  }

  const stats = shield?.stats
  const apps = shield?.apps || []

  function liveSeconds(base: number | null | undefined): number | null {
    if (base === null || base === undefined) return null
    return Math.max(0, base - tick)
  }

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
            {t.shieldTitle}
          </h1>
          <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.shieldSubtitle}</p>
        </div>
        <button
          type="button"
          disabled={refreshingAll}
          onClick={handleRefreshAll}
          className="sf-btn-primary h-9 px-4 text-[13px] flex items-center gap-2 cursor-pointer"
        >
          <RefreshCw
            size={15}
            strokeWidth={1.5}
            className={refreshingAll ? 'animate-spin' : ''}
          />
          <span>{t.refreshAllNow}</span>
        </button>
      </div>

      {scanNotice && (
        <div className="p-3 rounded-[8px] bg-[#4cc38a]/10 border border-[#4cc38a]/25 text-[13px] text-[#4cc38a]">
          {scanNotice}
        </div>
      )}

      {actionError && (
        <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[13px] text-[#e5484d]" dir="ltr">
          {actionError}
        </div>
      )}

      {/* 4 compact stat cards — pure numbers & labels per unslop */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-4">
        <div className="sf-card p-5">
          <div className="text-[12px] text-[#85858b]">{t.statActiveApps}</div>
          <div className="text-[28px] leading-none font-medium text-[#ededed] font-mono-tabular mt-3">
            {stats?.active_sideloaded ?? 0}
          </div>
        </div>
        <div className="sf-card p-5">
          <div className="text-[12px] text-[#85858b]">{t.statNextExpiry}</div>
          <div className="text-[24px] leading-none font-medium text-[#ededed] font-mono-tabular mt-3.5 text-start">
            <span dir="ltr" className="inline-block">
              {formatCountdown(liveSeconds(stats?.next_expiry_seconds))}
            </span>
          </div>
        </div>
        <div className="sf-card p-5">
          <div className="text-[12px] text-[#85858b]">{t.statDaemon}</div>
          <div className="flex items-center gap-2 mt-3.5">
            <span
              className="w-2 h-2 rounded-full"
              style={{ backgroundColor: shield?.daemon_running ? '#4cc38a' : '#85858b' }}
            />
            <span className="text-[20px] leading-none font-medium text-[#ededed]">
              {shield?.daemon_running ? t.daemonRunning : t.daemonStopped}
            </span>
          </div>
        </div>
        <div className="sf-card p-5">
          <div className="text-[12px] text-[#85858b]">{t.statAppIds}</div>
          <div className="text-[28px] leading-none font-medium text-[#ededed] font-mono-tabular mt-3 text-start">
            <span dir="ltr" className="inline-block">
              {stats ? `${stats.app_ids_used}/${stats.app_ids_max}` : '—'}
            </span>
          </div>
        </div>
      </div>

      {/* Asymmetric split: 8 cols Live 7-Day Timeline + 4 cols Policy */}
      <div className="grid grid-cols-1 xl:grid-cols-12 gap-6 items-start">
        <div className="xl:col-span-8 sf-card p-5 flex flex-col gap-4">
          <div className="flex items-center justify-between">
            <div className="text-[15px] font-medium text-[#ededed]">{t.trackedAndLiveApps}</div>
            <span className="text-[12px] text-[#85858b] font-mono-tabular" dir="ltr">
              {apps.length}
            </span>
          </div>

          {apps.length === 0 ? (
            <div className="py-12 px-6 text-center border border-dashed border-[rgba(237,237,237,0.1)] rounded-[10px]">
              <ShieldCheck size={24} strokeWidth={1.5} className="text-[#85858b] mx-auto mb-3" />
              <div className="text-[14px] font-medium text-[#ededed]">{t.noSideloadedApps}</div>
              <div className="text-[13px] text-[#85858b] mt-1 max-w-md mx-auto">
                {t.noSideloadedHint}
              </div>
            </div>
          ) : (
            <div className="flex flex-col gap-3">
              {apps.map((app) => {
                const remSec = liveSeconds(app.remaining_seconds)
                const isBusy = busyIds.has(app.id)
                const isRefreshing = app.last_refresh_status === 'refreshing' || isBusy
                const clampedPct = Math.max(0, Math.min(100, Number(app.percent_remaining) || 0))
                const barColor =
                  app.health === 'expired'
                    ? '#e5484d'
                    : app.health === 'warning'
                      ? '#e0a243'
                      : '#3b82f6'

                return (
                  <div
                    key={app.id}
                    className="p-4 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex flex-col gap-3"
                  >
                    <div className="flex items-start justify-between gap-4">
                      <div className="flex items-center gap-3 min-w-0">
                        {app.icon_b64 ? (
                          <img
                            src={app.icon_b64}
                            alt={app.display_name}
                            className="w-10 h-10 rounded-[10px] border border-[rgba(237,237,237,0.1)] shrink-0"
                          />
                        ) : (
                          <div className="w-10 h-10 rounded-[10px] bg-[#232325] border border-[rgba(237,237,237,0.08)] flex items-center justify-center text-[#85858b] shrink-0">
                            <Smartphone size={18} strokeWidth={1.5} />
                          </div>
                        )}
                        <div className="min-w-0">
                          <div className="flex items-center gap-2">
                            <span className="text-[14px] font-medium text-[#ededed] truncate" dir="ltr">
                              {app.display_name}
                            </span>
                            {app.version && (
                              <span className="sf-keycap" dir="ltr">
                                v{app.version}
                              </span>
                            )}
                          </div>
                          <div className="text-[12px] text-[#85858b] font-mono-tabular truncate mt-0.5" dir="ltr">
                            {app.bundle_id}
                          </div>
                        </div>
                      </div>

                      <div className="text-end shrink-0">
                        <div
                          className={`text-[14px] font-medium ${app.health === 'expired' ? '' : 'font-mono-tabular'}`}
                          style={{
                            color:
                              app.health === 'expired'
                                ? '#e5484d'
                                : app.health === 'warning'
                                  ? '#e0a243'
                                  : '#ededed',
                          }}
                          dir={app.health === 'expired' ? undefined : 'ltr'}
                        >
                          {app.health === 'expired' ? t.expired : formatCountdown(remSec)}
                        </div>
                        <div className="text-[12px] text-[#85858b] mt-0.5">
                          {isRefreshing
                            ? t.refreshingStatus
                            : app.source === 'signforge'
                              ? t.sourceSignForge
                              : t.sourceDeviceLive}
                        </div>
                      </div>
                    </div>

                    {/* Precision horizontal lifetime bar */}
                    <div className="h-1.5 w-full rounded-full bg-[#232325] overflow-hidden" dir="ltr">
                      <div
                        className="h-full rounded-full"
                        style={{
                          width: `${clampedPct}%`,
                          backgroundColor: barColor,
                        }}
                      />
                    </div>

                    {app.last_error && (
                      <div
                        dir="ltr"
                        className="p-2.5 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d] break-all"
                      >
                        {app.last_error}
                      </div>
                    )}

                    <div className="flex flex-wrap items-center justify-between gap-2 text-[12px] text-[#85858b]">
                      <div className="flex items-center gap-3 flex-wrap">
                        <span className="flex items-center gap-1.5">
                          <span
                            className="w-1.5 h-1.5 rounded-full"
                            style={{ backgroundColor: app.device_online ? '#4cc38a' : '#85858b' }}
                          />
                          <span dir="ltr">{app.device_name || app.device_udid.slice(0, 12)}</span>
                          {!app.device_online && (
                            <span className="text-[#85858b]">({t.deviceOfflineLabel})</span>
                          )}
                        </span>
                        {app.source === 'signforge' ? (
                          <button
                            type="button"
                            disabled={isBusy}
                            onClick={() => handleToggleAuto(app.id, !app.auto_refresh)}
                            className="text-[#a1a1a6] hover:text-[#ededed] transition-colors cursor-pointer"
                          >
                            {app.auto_refresh ? t.autoRefreshOn : t.autoRefreshOff}
                          </button>
                        ) : (
                          <span className="text-[#85858b]" title={t.externalAppHint}>
                            {t.externalAppHint}
                          </span>
                        )}
                      </div>

                      {app.source === 'signforge' && (
                        <div className="flex items-center gap-2">
                          <button
                            type="button"
                            disabled={isRefreshing || !app.device_online}
                            title={!app.device_online ? t.offlineRefreshHint : undefined}
                            onClick={() => handleRefreshOne(app.id)}
                            className="sf-btn-secondary h-7 px-2.5 text-[12px] flex items-center gap-1.5 cursor-pointer"
                          >
                            <RefreshCw
                              size={12}
                              strokeWidth={1.5}
                              className={isRefreshing ? 'animate-spin' : ''}
                            />
                            <span>{t.refreshNow}</span>
                          </button>

                          {confirmRemoveId === app.id ? (
                            <div className="flex items-center gap-1.5">
                              <button
                                type="button"
                                disabled={isBusy}
                                onClick={() => handleRemoveTracked(app.id)}
                                className="h-7 px-2 rounded-[6px] bg-[#e5484d]/15 border border-[#e5484d]/35 text-[#e5484d] text-[12px] cursor-pointer"
                              >
                                {t.confirmDelete}
                              </button>
                              <button
                                type="button"
                                onClick={() => setConfirmRemoveId(null)}
                                className="text-[#85858b] hover:text-[#ededed] text-[12px] px-1 cursor-pointer"
                              >
                                {t.cancel}
                              </button>
                            </div>
                          ) : (
                            <button
                              type="button"
                              onClick={() => setConfirmRemoveId(app.id)}
                              className="text-[#85858b] hover:text-[#e5484d] transition-colors p-1 cursor-pointer"
                              title={t.removeTracked}
                            >
                              <Trash2 size={14} strokeWidth={1.5} />
                            </button>
                          )}
                        </div>
                      )}
                    </div>
                  </div>
                )
              })}
            </div>
          )}
        </div>

        {/* Right column: Auto-Refresh Policy */}
        <div className="xl:col-span-4 sf-card p-5 flex flex-col gap-4">
          <div className="flex items-center gap-2 text-[15px] font-medium text-[#ededed]">
            <Wifi size={16} strokeWidth={1.5} className="text-[#85858b]" />
            <span>{t.policyTitle}</span>
          </div>

          <label className="flex items-center justify-between gap-3 py-2 border-b border-[rgba(237,237,237,0.06)] cursor-pointer">
            <span className="text-[13px] text-[#a1a1a6]">{t.policyAutoEnabled}</span>
            <input
              type="checkbox"
              disabled={!shield || savingPolicy}
              checked={Boolean(policy.auto_refresh_enabled)}
              onChange={(e) => {
                setPolicyDirty(true)
                setPolicy({ ...policy, auto_refresh_enabled: e.target.checked })
              }}
              className="accent-[#3b82f6] w-4 h-4"
            />
          </label>

          <label className="flex items-center justify-between gap-3 py-2 border-b border-[rgba(237,237,237,0.06)] cursor-pointer">
            <span className="text-[13px] text-[#a1a1a6]">{t.policyWifi}</span>
            <input
              type="checkbox"
              disabled={!shield || savingPolicy}
              checked={Boolean(policy.wifi_silent_refresh)}
              onChange={(e) => {
                setPolicyDirty(true)
                setPolicy({ ...policy, wifi_silent_refresh: e.target.checked })
              }}
              className="accent-[#3b82f6] w-4 h-4"
            />
          </label>

          <label className="flex items-center justify-between gap-3 py-2 border-b border-[rgba(237,237,237,0.06)] cursor-pointer">
            <span className="text-[13px] text-[#a1a1a6]">{t.policyNotify}</span>
            <input
              type="checkbox"
              disabled={!shield || savingPolicy}
              checked={Boolean(policy.notify_on_refresh)}
              onChange={(e) => {
                setPolicyDirty(true)
                setPolicy({ ...policy, notify_on_refresh: e.target.checked })
              }}
              className="accent-[#3b82f6] w-4 h-4"
            />
          </label>

          <div>
            <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.policyThreshold}</label>
            <input
              type="number"
              disabled={!shield || savingPolicy}
              min={6}
              max={144}
              dir="ltr"
              value={thresholdInput}
              onChange={(e) => {
                setPolicyDirty(true)
                setThresholdInput(e.target.value)
              }}
              className="sf-input w-full h-9 px-3 text-[13px] font-mono-tabular"
            />
          </div>

          <button
            type="button"
            disabled={!shield || savingPolicy}
            onClick={handleSavePolicy}
            className="sf-btn-secondary h-9 px-4 text-[13px] cursor-pointer mt-1"
          >
            {policySaved ? t.saved : t.savePolicy}
          </button>
        </div>
      </div>
    </div>
  )
}
