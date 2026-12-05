import { useEffect, useRef, useState } from 'react'
import {
  AlertTriangle,
  Battery,
  Check,
  Copy,
  FileKey2,
  Link2,
  RefreshCw,
  Smartphone,
  Trash2,
  Usb,
  Wifi,
} from 'lucide-react'
import { api } from '../api'
import { copyText } from '../clipboard'
import { formatCountdown, getCopy } from '../i18n'
import type { DeviceAppsResponse, DeviceInfo, Lang } from '../types'

interface DevicesViewProps {
  lang: Lang
  devices: DeviceInfo[]
  onRefreshDevices: () => Promise<void>
  onAppUninstalled?: () => Promise<void>
}

export function DevicesView({
  lang,
  devices,
  onRefreshDevices,
  onAppUninstalled,
}: DevicesViewProps) {
  const t = getCopy(lang)
  const isAr = lang === 'ar'
  const [selectedUdid, setSelectedUdid] = useState<string>('')
  const [appsData, setAppsData] = useState<DeviceAppsResponse | null>(null)
  const [loadingApps, setLoadingApps] = useState(false)
  const [appsError, setAppsError] = useState<string | null>(null)
  const [reloadSeq, setReloadSeq] = useState(0)
  const [refreshingAll, setRefreshingAll] = useState(false)
  const [filterSideloaded, setFilterSideloaded] = useState(true)
  const [copied, setCopied] = useState(false)
  const [pairingPath, setPairingPath] = useState<string | null>(null)
  const [pairingUsbWarn, setPairingUsbWarn] = useState(false)
  const [actionError, setActionError] = useState<string | null>(null)
  const [busyActions, setBusyActions] = useState<Set<string>>(() => new Set())
  const [confirmUninstall, setConfirmUninstall] = useState<string | null>(null)

  const activeDevice =
    devices.find((d) => d.udid === selectedUdid) || devices.find((d) => d.paired) || devices[0] || null
  const activeUdidRef = useRef<string>(activeDevice?.udid || '')
  activeUdidRef.current = activeDevice?.udid || ''

  function setActionBusy(key: string, busy: boolean) {
    setBusyActions((prev) => {
      const next = new Set(prev)
      if (busy) next.add(key)
      else next.delete(key)
      return next
    })
  }

  function isActionBusy(key: string): boolean {
    return busyActions.has(key)
  }

  // Reset per-device transient state when switching between connected iPhones
  useEffect(() => {
    setPairingPath(null)
    setPairingUsbWarn(false)
    setActionError(null)
    setConfirmUninstall(null)
  }, [activeDevice?.udid])

  useEffect(() => {
    if (!activeDevice?.paired) {
      setAppsData(null)
      setAppsError(null)
      setLoadingApps(false)
      return
    }
    let cancelled = false
    setLoadingApps(true)
    setAppsError(null)
    api
      .deviceApps(activeDevice.udid)
      .then((res) => {
        if (!cancelled) setAppsData(res)
      })
      .catch((err) => {
        if (!cancelled) {
          setAppsData(null)
          setAppsError(err instanceof Error ? err.message : String(err))
        }
      })
      .finally(() => {
        if (!cancelled) setLoadingApps(false)
      })
    return () => {
      cancelled = true
    }
  }, [activeDevice?.udid, activeDevice?.paired, reloadSeq])

  async function handleRefreshEverything() {
    setRefreshingAll(true)
    try {
      await onRefreshDevices()
      setReloadSeq((n) => n + 1)
    } finally {
      setRefreshingAll(false)
    }
  }

  async function handlePairDevice(udid: string) {
    const key = `pair:${udid}`
    setActionBusy(key, true)
    setActionError(null)
    try {
      await api.pairDevice(udid)
      await onRefreshDevices()
      setReloadSeq((n) => n + 1)
    } catch (err) {
      if (activeUdidRef.current === udid) {
        setActionError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      setActionBusy(key, false)
    }
  }

  async function handleExportPairing(udid: string) {
    const key = `pairing:${udid}`
    setActionBusy(key, true)
    setPairingPath(null)
    setPairingUsbWarn(false)
    setActionError(null)
    try {
      const res = await api.exportPairing(udid)
      if (activeUdidRef.current === udid) {
        setPairingPath(res.file_path)
        setPairingUsbWarn(Boolean(res.requires_usb_for_rppairing))
      }
    } catch (err) {
      if (activeUdidRef.current === udid) {
        setActionError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      setActionBusy(key, false)
    }
  }

  async function handleEnableWifi(udid: string) {
    const key = `wifi:${udid}`
    setActionBusy(key, true)
    setActionError(null)
    try {
      await api.enableWifiSync(udid, true)
      await onRefreshDevices()
    } catch (err) {
      if (activeUdidRef.current === udid) {
        setActionError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      setActionBusy(key, false)
    }
  }

  async function handleUninstall(udid: string, bundleId: string) {
    const busyKey = `${udid}:${bundleId}`
    setActionBusy(busyKey, true)
    setActionError(null)
    try {
      await api.uninstallApp(udid, bundleId)
      if (activeUdidRef.current === udid) {
        setConfirmUninstall(null)
      }
      const res = await api.deviceApps(udid)
      if (activeUdidRef.current === udid) {
        setAppsData(res)
      }
      onAppUninstalled?.().catch(() => {})
    } catch (err) {
      if (activeUdidRef.current === udid) {
        setActionError(err instanceof Error ? err.message : String(err))
      }
    } finally {
      setActionBusy(busyKey, false)
    }
  }

  async function handleCopyUdid(udid: string) {
    const ok = await copyText(udid)
    if (ok) {
      setCopied(true)
      window.setTimeout(() => setCopied(false), 1800)
    }
  }

  const visibleApps = (appsData?.apps || []).filter((a) =>
    filterSideloaded ? a.is_sideloaded : true,
  )

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
            {t.devicesTitle}
          </h1>
          <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.devicesSubtitle}</p>
        </div>
        <button
          type="button"
          disabled={refreshingAll}
          onClick={handleRefreshEverything}
          className="sf-btn-secondary h-9 px-4 text-[13px] flex items-center gap-2 cursor-pointer"
        >
          <RefreshCw size={15} strokeWidth={1.5} className={refreshingAll ? 'animate-spin' : ''} />
          <span>{t.refreshDevices}</span>
        </button>
      </div>

      {!activeDevice ? (
        <div className="sf-card p-12 text-center">
          <Smartphone size={28} strokeWidth={1.5} className="text-[#85858b] mx-auto mb-3" />
          <div className="text-[15px] font-medium text-[#ededed]">{t.noDeviceConnected}</div>
        </div>
      ) : (
        <>
          {/* Device selector strip when >1 device */}
          {devices.length > 1 && (
            <div className="flex gap-2">
              {devices.map((d) => (
                <button
                  key={d.udid}
                  type="button"
                  onClick={() => setSelectedUdid(d.udid)}
                  className="sf-btn-secondary h-9 px-3 text-[13px] cursor-pointer"
                  style={{
                    borderColor:
                      d.udid === activeDevice.udid ? '#3b82f6' : 'rgba(237,237,237,0.08)',
                  }}
                >
                  {d.name}
                </button>
              ))}
            </div>
          )}

          {/* Hardware Telemetry Moment Card */}
          <div className="sf-card p-6">
            <div className="flex flex-wrap items-start justify-between gap-4">
              <div className="flex items-center gap-4">
                <div className="w-12 h-12 rounded-[12px] bg-[#232325] border border-[rgba(237,237,237,0.08)] flex items-center justify-center text-[#ededed] shrink-0">
                  <Smartphone size={22} strokeWidth={1.5} />
                </div>
                <div>
                  <div className="flex items-center gap-2.5 flex-wrap">
                    <span className="text-[20px] font-medium text-[#ededed]" dir="ltr">
                      {activeDevice.name}
                    </span>
                    <span className="sf-keycap" dir="ltr">
                      {activeDevice.model_name}
                    </span>
                    {activeDevice.ios_version && (
                      <span className="sf-keycap" dir="ltr">
                        iOS {activeDevice.ios_version}
                        {activeDevice.build_version ? ` (${activeDevice.build_version})` : ''}
                      </span>
                    )}
                  </div>
                  <div className="flex items-center gap-2 mt-2">
                    <span className="text-[12px] text-[#85858b] font-mono-tabular" dir="ltr">
                      {activeDevice.udid}
                    </span>
                    <button
                      type="button"
                      onClick={() => handleCopyUdid(activeDevice.udid)}
                      className="text-[#85858b] hover:text-[#ededed] transition-colors cursor-pointer"
                      title={t.copyUdid}
                    >
                      {copied ? (
                        <Check size={14} strokeWidth={1.5} className="text-[#4cc38a]" />
                      ) : (
                        <Copy size={14} strokeWidth={1.5} />
                      )}
                    </button>
                  </div>
                </div>
              </div>

              <div className="flex flex-wrap gap-2">
                {!activeDevice.paired ? (
                  <button
                    type="button"
                    disabled={isActionBusy(`pair:${activeDevice.udid}`)}
                    onClick={() => handlePairDevice(activeDevice.udid)}
                    className="sf-btn-primary h-9 px-4 text-[13px] flex items-center gap-2 cursor-pointer"
                  >
                    <Link2 size={15} strokeWidth={1.5} />
                    <span>{isActionBusy(`pair:${activeDevice.udid}`) ? '...' : t.pairDeviceBtn}</span>
                  </button>
                ) : (
                  <>
                    {!activeDevice.wifi_sync_enabled && (
                      <button
                        type="button"
                        disabled={isActionBusy(`wifi:${activeDevice.udid}`)}
                        onClick={() => handleEnableWifi(activeDevice.udid)}
                        className="sf-btn-secondary h-9 px-3.5 text-[13px] flex items-center gap-2 cursor-pointer"
                      >
                        <Wifi size={15} strokeWidth={1.5} />
                        <span>{isActionBusy(`wifi:${activeDevice.udid}`) ? '...' : t.enableWifiSync}</span>
                      </button>
                    )}
                    <button
                      type="button"
                      disabled={isActionBusy(`pairing:${activeDevice.udid}`)}
                      onClick={() => handleExportPairing(activeDevice.udid)}
                      className="sf-btn-primary h-9 px-3.5 text-[13px] flex items-center gap-2 cursor-pointer"
                    >
                      <FileKey2 size={15} strokeWidth={1.5} />
                      <span>{isActionBusy(`pairing:${activeDevice.udid}`) ? '...' : t.exportPairing}</span>
                    </button>
                  </>
                )}
              </div>
            </div>

            {!activeDevice.paired && (
              <div className="mt-4 p-3.5 rounded-[8px] bg-[#e0a243]/10 border border-[#e0a243]/30 flex items-start gap-2.5 text-[13px] text-[#e0a243]">
                <AlertTriangle size={16} strokeWidth={1.5} className="shrink-0 mt-0.5" />
                <div>
                  <div className="font-medium">{t.deviceUntrustedTitle}</div>
                  <div className="text-[12px] text-[#a1a1a6] mt-0.5">{t.deviceUntrustedDesc}</div>
                  {activeDevice.error && (
                    <div className="text-[11px] font-mono-tabular text-[#e0a243]/80 mt-1 break-all" dir="ltr">
                      {activeDevice.error}
                    </div>
                  )}
                </div>
              </div>
            )}

            {/* Hardware key metrics row */}
            <div className="grid grid-cols-2 sm:grid-cols-4 gap-3 mt-5 pt-5 border-t border-[rgba(237,237,237,0.08)]">
              <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                <div className="text-[12px] text-[#85858b]">{t.connection}</div>
                <div className="flex items-center gap-2 mt-1.5 text-[14px] font-medium text-[#ededed]" dir="ltr">
                  {activeDevice.connection_type === 'Network' ? (
                    <Wifi size={15} strokeWidth={1.5} className="text-[#4cc38a]" />
                  ) : (
                    <Usb size={15} strokeWidth={1.5} className="text-[#4cc38a]" />
                  )}
                  <span>{activeDevice.connection_type}</span>
                </div>
              </div>

              <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                <div className="text-[12px] text-[#85858b]">{t.battery}</div>
                <div className="flex items-center gap-2 mt-1.5 text-[14px] font-medium text-[#ededed] font-mono-tabular" dir="ltr">
                  <Battery size={15} strokeWidth={1.5} className="text-[#a1a1a6]" />
                  <span>
                    {activeDevice.battery_level !== null ? `${activeDevice.battery_level}%` : '—'}
                  </span>
                </div>
              </div>

              <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                <div className="text-[12px] text-[#85858b]">{t.devModeLabel}</div>
                <div className="flex items-center gap-2 mt-1.5 text-[13px] font-medium text-[#ededed]">
                  <span
                    className="w-2 h-2 rounded-full"
                    style={{
                      backgroundColor:
                        activeDevice.developer_mode_enabled === true
                          ? '#4cc38a'
                          : activeDevice.developer_mode_enabled === false
                            ? '#e0a243'
                            : '#85858b',
                    }}
                  />
                  <span>
                    {activeDevice.developer_mode_enabled === true
                      ? t.devModeOn
                      : activeDevice.developer_mode_enabled === false
                        ? t.devModeOff
                        : '—'}
                  </span>
                </div>
              </div>

              <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                <div className="text-[12px] text-[#85858b]">{t.wifiSyncLabel}</div>
                <div className="flex items-center gap-2 mt-1.5 text-[13px] font-medium text-[#ededed]">
                  <span
                    className="w-2 h-2 rounded-full"
                    style={{
                      backgroundColor: activeDevice.wifi_sync_enabled ? '#4cc38a' : '#85858b',
                    }}
                  />
                  <span>{activeDevice.wifi_sync_enabled ? t.wifiSyncOn : t.usbOnly}</span>
                </div>
              </div>
            </div>

            {pairingPath && (
              <div
                dir="ltr"
                className="mt-4 p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.1)] text-[12px] font-mono-tabular text-[#4cc38a] break-all"
              >
                {pairingPath}
              </div>
            )}

            {pairingUsbWarn && (
              <div className="mt-2 p-3 rounded-[8px] bg-[#e0a243]/10 border border-[#e0a243]/30 text-[12px] text-[#e0a243]">
                {isAr
                  ? 'ملاحظة iOS 17.4–27: تم التصدير عبر Wi-Fi بدون مفاتيح RemotePairing. وصّل الآيفون بكابل USB مرة واحدة وأعد التصدير لدعم LocalDevVPN وJIT بالكامل.'
                  : 'iOS 17.4–27 note: exported over Wi-Fi without RemotePairing keys. Connect via USB once and re-export for full LocalDevVPN & JIT support.'}
              </div>
            )}

            {actionError && (
              <div
                dir="ltr"
                className="mt-4 p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d] break-all"
              >
                {actionError}
              </div>
            )}
          </div>

          {/* Installed User Apps Table */}
          <div className="sf-card overflow-hidden">
            <div className="p-5 flex flex-wrap items-center justify-between gap-3 border-b border-[rgba(237,237,237,0.08)]">
              <div className="flex items-center gap-2.5">
                <span className="text-[15px] font-medium text-[#ededed]">{t.installedApps}</span>
                {appsData && (
                  <span className="sf-keycap" dir="ltr">
                    {visibleApps.length} / {appsData.total_user_apps}
                  </span>
                )}
              </div>
              <div className="flex gap-1.5 p-1 bg-[#141415] border border-[rgba(237,237,237,0.08)] rounded-[8px]">
                <button
                  type="button"
                  onClick={() => setFilterSideloaded(true)}
                  className="h-7 px-3 rounded-[6px] text-[12px] font-medium transition-colors cursor-pointer"
                  style={{
                    backgroundColor: filterSideloaded ? '#232325' : 'transparent',
                    color: filterSideloaded ? '#ededed' : '#85858b',
                  }}
                >
                  {t.sideloadedOnly}
                </button>
                <button
                  type="button"
                  onClick={() => setFilterSideloaded(false)}
                  className="h-7 px-3 rounded-[6px] text-[12px] font-medium transition-colors cursor-pointer"
                  style={{
                    backgroundColor: !filterSideloaded ? '#232325' : 'transparent',
                    color: !filterSideloaded ? '#ededed' : '#85858b',
                  }}
                >
                  {t.allApps}
                </button>
              </div>
            </div>

            <div className="overflow-x-auto">
              <table className="w-full text-start border-collapse">
                <thead>
                  <tr className="border-b border-[rgba(237,237,237,0.08)] bg-[#141415] text-[12px] text-[#85858b]">
                    <th className="py-3 px-5 font-normal text-start">{t.colApp}</th>
                    <th className="py-3 px-4 font-normal text-start">{t.colVersion}</th>
                    <th className="py-3 px-4 font-normal text-start">{t.colType}</th>
                    <th className="py-3 px-4 font-normal text-start">{t.colExpiry}</th>
                    <th className="py-3 px-5 font-normal text-end">{t.colActions}</th>
                  </tr>
                </thead>
                <tbody>
                  {loadingApps ? (
                    <tr>
                      <td colSpan={5} className="py-8 text-center text-[13px] text-[#85858b]">
                        {t.loadingApps}
                      </td>
                    </tr>
                  ) : !activeDevice.paired ? (
                    <tr>
                      <td colSpan={5} className="py-8 text-center text-[13px] text-[#e0a243]">
                        {t.deviceUntrustedDesc}
                      </td>
                    </tr>
                  ) : appsError ? (
                    <tr>
                      <td colSpan={5} className="py-8 px-5 text-center text-[13px] text-[#e5484d]">
                        <div dir="ltr" className="break-all mb-2">{appsError}</div>
                        <button
                          type="button"
                          onClick={() => setReloadSeq((n) => n + 1)}
                          className="sf-btn-secondary h-7 px-3 text-[12px] text-[#ededed] cursor-pointer"
                        >
                          {t.retryBtn}
                        </button>
                      </td>
                    </tr>
                  ) : visibleApps.length === 0 ? (
                    <tr>
                      <td colSpan={5} className="py-8 text-center text-[13px] text-[#85858b]">
                        {filterSideloaded ? t.noSideloadedApps : t.noUserApps}
                      </td>
                    </tr>
                  ) : (
                    visibleApps.map((app) => (
                      <tr
                        key={app.bundle_id}
                        className="border-b border-[rgba(237,237,237,0.06)] hover:bg-[#1f1f22] transition-colors"
                      >
                        <td className="py-3 px-5 text-start">
                          <div className="text-[14px] font-medium text-[#ededed]">
                            <span dir="ltr" className="inline-block">
                              {app.display_name}
                            </span>
                          </div>
                          <div className="text-[12px] text-[#85858b] font-mono-tabular">
                            <span dir="ltr" className="inline-block">
                              {app.bundle_id}
                            </span>
                          </div>
                        </td>
                        <td className="py-3 px-4 text-[13px] font-mono-tabular text-[#a1a1a6] text-start">
                          <span dir="ltr" className="inline-block">
                            {app.version || '—'}
                          </span>
                        </td>
                        <td className="py-3 px-4 text-[13px] text-start">
                          <span
                            className="sf-keycap"
                            style={{
                              color: app.is_sideloaded ? '#ededed' : '#85858b',
                            }}
                          >
                            {app.is_sideloaded ? t.typeSideloaded : t.typeAppStore}
                          </span>
                        </td>
                        <td className="py-3 px-4 text-[13px] font-mono-tabular text-start">
                          {app.remaining_seconds !== null ? (
                            <span
                              dir="ltr"
                              className="inline-block"
                              style={{
                                color: app.is_expired
                                  ? '#e5484d'
                                  : (app.days_remaining ?? 7) <= 2
                                    ? '#e0a243'
                                    : '#4cc38a',
                              }}
                            >
                              {formatCountdown(app.remaining_seconds)}
                            </span>
                          ) : (
                            <span className="text-[#85858b]">—</span>
                          )}
                        </td>
                        <td className="py-3 px-5 text-end">
                          {confirmUninstall === app.bundle_id ? (
                            <div className="inline-flex items-center gap-2">
                              <button
                                type="button"
                                disabled={isActionBusy(`${activeDevice.udid}:${app.bundle_id}`)}
                                onClick={() => handleUninstall(activeDevice.udid, app.bundle_id)}
                                className="h-7 px-2.5 rounded-[6px] bg-[#e5484d]/15 border border-[#e5484d]/35 text-[12px] text-[#e5484d] cursor-pointer"
                              >
                                {isActionBusy(`${activeDevice.udid}:${app.bundle_id}`) ? '...' : t.confirmDelete}
                              </button>
                              <button
                                type="button"
                                onClick={() => setConfirmUninstall(null)}
                                className="text-[12px] text-[#85858b] hover:text-[#ededed] cursor-pointer"
                              >
                                {t.cancel}
                              </button>
                            </div>
                          ) : (
                            <button
                              type="button"
                              disabled={isActionBusy(`${activeDevice.udid}:${app.bundle_id}`)}
                              onClick={() => setConfirmUninstall(app.bundle_id)}
                              className="inline-flex items-center gap-1.5 text-[12px] text-[#85858b] hover:text-[#e5484d] transition-colors cursor-pointer"
                            >
                              <Trash2 size={14} strokeWidth={1.5} />
                              <span>{t.uninstall}</span>
                            </button>
                          )}
                        </td>
                      </tr>
                    ))
                  )}
                </tbody>
              </table>
            </div>
          </div>
        </>
      )}
    </div>
  )
}
