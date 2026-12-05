import { useEffect, useRef, useState } from 'react'
import type { Dispatch, SetStateAction } from 'react'
import {
  AlertTriangle,
  Check,
  ChevronDown,
  ChevronUp,
  FileArchive,
  FolderOpen,
  Play,
  RefreshCw,
  SlidersHorizontal,
  Terminal,
  Upload,
  X,
} from 'lucide-react'
import { api } from '../api'
import { formatBytes, getCopy } from '../i18n'
import type {
  AppleAccount,
  CertificateRecord,
  DeviceInfo,
  IpaMetadata,
  Lang,
  PatchOptions,
  SideloadJob,
} from '../types'

interface WorkbenchViewProps {
  lang: Lang
  devices: DeviceInfo[]
  accounts: AppleAccount[]
  certificates: CertificateRecord[]
  activeIpa: IpaMetadata | null
  onSetActiveIpa: (ipa: IpaMetadata | null) => void
  signingMode: 'apple_id' | 'certificate'
  onSetSigningMode: (mode: 'apple_id' | 'certificate') => void
  patch: PatchOptions
  onSetPatch: Dispatch<SetStateAction<PatchOptions>>
  selectedDevice: string
  onSelectDevice: (udid: string) => void
  selectedAccount: string
  onSelectAccount: (id: string) => void
  selectedCert: string
  onSelectCert: (id: string) => void
  autoRefresh: boolean
  onSetAutoRefresh: (v: boolean) => void
  activeJob: SideloadJob | null
  onJobStarted: (job: SideloadJob) => void
  onClearJob: () => void
  onNavigateTab: (tab: 'accounts' | 'shield' | 'devices') => void
}

export function WorkbenchView({
  lang,
  devices,
  accounts,
  certificates,
  activeIpa,
  onSetActiveIpa,
  signingMode,
  onSetSigningMode,
  patch,
  onSetPatch,
  selectedDevice,
  onSelectDevice,
  selectedAccount,
  onSelectAccount,
  selectedCert,
  onSelectCert,
  autoRefresh,
  onSetAutoRefresh,
  activeJob,
  onJobStarted,
  onClearJob,
  onNavigateTab,
}: WorkbenchViewProps) {
  const t = getCopy(lang)
  const isAr = lang === 'ar'
  const fileInputRef = useRef<HTMLInputElement | null>(null)
  const tweakInputRef = useRef<HTMLInputElement | null>(null)
  const logsEndRef = useRef<HTMLDivElement | null>(null)
  const dragDepthRef = useRef(0)
  const activeIpaPathRef = useRef<string | null>(activeIpa?.file_path ?? null)
  activeIpaPathRef.current = activeIpa?.file_path ?? null

  const [dragging, setDragging] = useState(false)
  const [localPath, setLocalPath] = useState('')
  const [inspecting, setInspecting] = useState(false)
  const [inspectError, setInspectError] = useState<string | null>(null)
  const [uploadingTweak, setUploadingTweak] = useState(false)
  const [tweakError, setTweakError] = useState<string | null>(null)
  const [localTweakPath, setLocalTweakPath] = useState('')

  const [showPatch, setShowPatch] = useState(false)

  const [submitting, setSubmitting] = useState(false)
  const [submitError, setSubmitError] = useState<string | null>(null)
  const [showLogs, setShowLogs] = useState(true)

  const defaultDevice = devices.find((d) => d.paired) || devices[0] || null
  const resolvedDeviceObj = devices.find((d) => d.udid === selectedDevice) || defaultDevice
  const resolvedDevice = resolvedDeviceObj?.udid || ''
  const resolvedDevicePaired = Boolean(resolvedDeviceObj?.paired)
  const resolvedAccount = accounts.some((a) => a.id === selectedAccount)
    ? selectedAccount
    : accounts[0]?.id || ''
  const resolvedCertObj = certificates.find((c) => c.id === selectedCert) || certificates[0] || null
  const resolvedCert = resolvedCertObj?.id || ''
  const isStaticLongTermCert = signingMode === 'certificate' && Boolean(resolvedCertObj) && !resolvedCertObj?.is_free_7day

  // Reconcile stale selection state whenever devices/accounts/certificates change
  useEffect(() => {
    if (selectedDevice && !devices.some((d) => d.udid === selectedDevice)) {
      onSelectDevice(defaultDevice?.udid || '')
    }
  }, [devices, selectedDevice, defaultDevice, onSelectDevice])

  useEffect(() => {
    if (selectedAccount && !accounts.some((a) => a.id === selectedAccount)) {
      onSelectAccount(accounts[0]?.id || '')
    }
  }, [accounts, selectedAccount, onSelectAccount])

  useEffect(() => {
    if (selectedCert && !certificates.some((c) => c.id === selectedCert)) {
      onSelectCert(certificates[0]?.id || '')
    }
  }, [certificates, selectedCert, onSelectCert])

  useEffect(() => {
    setTweakError(null)
    setLocalTweakPath('')
  }, [activeIpa?.file_path])

  useEffect(() => {
    if (showLogs && logsEndRef.current) {
      logsEndRef.current.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
    }
  }, [activeJob?.logs.length, showLogs])

  function setPatch(next: PatchOptions | ((prev: PatchOptions) => PatchOptions)) {
    onSetPatch(next)
  }

  function applyIpaDefaults(meta: IpaMetadata) {
    onSetActiveIpa(meta)
  }

  async function handleFileSelect(file: File) {
    setInspectError(null)
    if (!file.name.toLowerCase().endsWith('.ipa')) {
      setInspectError(t.onlyIpaAllowed)
      return
    }
    setInspecting(true)
    try {
      const meta = await api.inspectIpaUpload(file)
      applyIpaDefaults(meta)
    } catch (err) {
      setInspectError(err instanceof Error ? err.message : String(err))
    } finally {
      setInspecting(false)
    }
  }

  async function handleInspectPath() {
    if (!localPath.trim()) return
    setInspectError(null)
    setInspecting(true)
    try {
      const meta = await api.inspectIpaPath(localPath.trim().replace(/^"|"$/g, ''))
      applyIpaDefaults(meta)
    } catch (err) {
      setInspectError(err instanceof Error ? err.message : String(err))
    } finally {
      setInspecting(false)
    }
  }

  async function handleStartSideload() {
    if (!activeIpa || !resolvedDevice) return
    setSubmitError(null)
    setSubmitting(true)
    try {
      const dev = devices.find((d) => d.udid === resolvedDevice)
      const res = await api.startSideload({
        ipa_path: activeIpa.file_path,
        device_udid: resolvedDevice,
        device_name: dev?.name || 'iPhone',
        signing_mode: signingMode,
        account_id: signingMode === 'apple_id' ? resolvedAccount : null,
        cert_id: signingMode === 'certificate' ? resolvedCert : null,
        auto_refresh: isStaticLongTermCert ? false : autoRefresh,
        patch_options: patch as unknown as Record<string, unknown>,
      })
      onJobStarted(res.job)
      setShowLogs(true)
    } catch (err) {
      setSubmitError(err instanceof Error ? err.message : String(err))
    } finally {
      setSubmitting(false)
    }
  }

  const isJobActive = activeJob?.status === 'running' || activeJob?.status === 'queued'

  const canStart =
    Boolean(activeIpa) &&
    Boolean(resolvedDevice) &&
    resolvedDevicePaired &&
    ((signingMode === 'apple_id' && Boolean(resolvedAccount)) ||
      (signingMode === 'certificate' && Boolean(resolvedCert))) &&
    !uploadingTweak &&
    !submitting &&
    !isJobActive

  const missingPrereqHint = !activeIpa
    ? t.missingIpaHint
    : !resolvedDevice || !resolvedDevicePaired
      ? t.missingDeviceHint
      : (signingMode === 'apple_id' && !resolvedAccount) || (signingMode === 'certificate' && !resolvedCert)
        ? t.missingAccountHint
        : null

  const stages = [
    { key: 'inspect', label: t.stageInspect },
    { key: 'provision', label: t.stageProvision },
    { key: 'sign', label: t.stageSign },
    { key: 'install', label: t.stageInstall },
    { key: 'done', label: t.stageDone },
  ]

  const stageOrder = ['queued', 'inspect', 'provision', 'sign', 'install', 'done']
  const rawStageIdx = activeJob ? stageOrder.indexOf(activeJob.stage) : -1
  // Infer failed stage index from progress percentage when backend sets stage='error'
  const failedStageIdx =
    activeJob?.status === 'failed'
      ? activeJob.progress >= 75
        ? 4
        : activeJob.progress >= 55
          ? 3
          : activeJob.progress >= 25
            ? 2
            : 1
      : -1
  const activeStageIdx = activeJob?.status === 'failed' ? failedStageIdx : rawStageIdx

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div>
        <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
          {t.workbenchTitle}
        </h1>
        <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.workbenchSubtitle}</p>
      </div>

      {/* Main asymmetric 2-column grid (3fr Inspector + Patching, 2fr Target & Sign) */}
      <div className="grid grid-cols-1 xl:grid-cols-12 gap-6 items-start">
        <div className="xl:col-span-7 flex flex-col gap-4">
          {!activeIpa ? (
            <div
              onDragEnter={(e) => {
                e.preventDefault()
                dragDepthRef.current += 1
                setDragging(true)
              }}
              onDragOver={(e) => {
                e.preventDefault()
              }}
              onDragLeave={(e) => {
                e.preventDefault()
                dragDepthRef.current = Math.max(0, dragDepthRef.current - 1)
                if (dragDepthRef.current === 0) setDragging(false)
              }}
              onDrop={(e) => {
                e.preventDefault()
                dragDepthRef.current = 0
                setDragging(false)
                const f = e.dataTransfer.files?.[0]
                if (f) handleFileSelect(f)
              }}
              className="sf-card p-6 transition-colors"
              style={{
                borderColor: dragging ? '#3b82f6' : 'rgba(237, 237, 237, 0.08)',
              }}
            >
              <div className="border border-dashed border-[rgba(237,237,237,0.14)] rounded-[10px] p-8 flex flex-col items-center text-center gap-4">
                <div className="w-12 h-12 rounded-[10px] bg-[#232325] border border-[rgba(237,237,237,0.08)] flex items-center justify-center text-[#a1a1a6]">
                  <Upload size={20} strokeWidth={1.5} />
                </div>
                <div>
                  <div className="text-[15px] font-medium text-[#ededed]">{t.dropzoneTitle}</div>
                  <div className="text-[13px] text-[#85858b] mt-1">{t.dropzoneHint}</div>
                </div>
                <input
                  ref={fileInputRef}
                  type="file"
                  accept=".ipa"
                  className="sr-only"
                  onChange={(e) => {
                    const f = e.target.files?.[0]
                    if (f) handleFileSelect(f)
                    e.target.value = ''
                  }}
                />
                <button
                  type="button"
                  disabled={inspecting}
                  onClick={() => fileInputRef.current?.click()}
                  className="sf-btn-primary h-9 px-4 text-[14px] flex items-center gap-2 cursor-pointer"
                >
                  {inspecting ? (
                    <RefreshCw size={16} strokeWidth={1.5} className="animate-spin" />
                  ) : (
                    <FileArchive size={16} strokeWidth={1.5} />
                  )}
                  <span>{inspecting ? t.inspectingIpa : t.browseIpa}</span>
                </button>
              </div>

              {/* Local path quick inspection */}
              <div className="mt-5 pt-5 border-t border-[rgba(237,237,237,0.08)]">
                <label className="block text-[13px] text-[#a1a1a6] mb-2">{t.orLocalPath}</label>
                <div className="flex gap-2">
                  <input
                    type="text"
                    dir="ltr"
                    value={localPath}
                    onChange={(e) => setLocalPath(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter') handleInspectPath()
                    }}
                    placeholder="C:\Users\You\Downloads\Example.ipa"
                    className="sf-input flex-1 h-9 px-3 text-[13px] font-mono-tabular"
                  />
                  <button
                    type="button"
                    disabled={inspecting || !localPath.trim()}
                    onClick={handleInspectPath}
                    className="sf-btn-secondary h-9 px-4 text-[13px] flex items-center gap-2 shrink-0 cursor-pointer"
                  >
                    <FolderOpen size={15} strokeWidth={1.5} />
                    <span>{inspecting ? '...' : t.loadPath}</span>
                  </button>
                </div>
              </div>

              {inspectError && (
                <div className="mt-4 p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[13px] text-[#e5484d]">
                  {inspectError}
                </div>
              )}
            </div>
          ) : (
            <>
              {/* Loaded IPA Inspector Moment Card */}
              <div className="sf-card p-5">
                <div className="flex items-start justify-between gap-4">
                  <div className="flex items-center gap-4 min-w-0">
                    {activeIpa.icon_b64 ? (
                      <img
                        src={activeIpa.icon_b64}
                        alt={activeIpa.display_name}
                        className="w-16 h-16 rounded-[14px] border border-[rgba(237,237,237,0.12)] shrink-0 object-cover bg-[#0f0f10]"
                      />
                    ) : (
                      <div className="w-16 h-16 rounded-[14px] bg-[#232325] border border-[rgba(237,237,237,0.08)] flex items-center justify-center text-[#85858b] shrink-0">
                        <FileArchive size={24} strokeWidth={1.5} />
                      </div>
                    )}
                    <div className="min-w-0 text-start">
                      <div className="text-[18px] font-medium text-[#ededed] truncate">
                        <span dir="ltr" className="inline-block">
                          {activeIpa.display_name}
                        </span>
                      </div>
                      <div className="text-[13px] text-[#a1a1a6] font-mono-tabular truncate mt-0.5">
                        <span dir="ltr" className="inline-block">
                          {activeIpa.bundle_id}
                        </span>
                      </div>
                      <div className="flex flex-wrap items-center gap-2 mt-2.5">
                        <span className="sf-keycap" dir="ltr">v{activeIpa.version}</span>
                        <span className="sf-keycap" dir="ltr">iOS {activeIpa.minimum_os_version}+</span>
                        {activeIpa.architectures.map((arch) => (
                          <span key={arch} className="sf-keycap" dir="ltr">
                            {arch}
                          </span>
                        ))}
                        <span className="sf-keycap" dir="ltr">{formatBytes(activeIpa.file_size_bytes)}</span>
                      </div>
                    </div>
                  </div>
                  <button
                    type="button"
                    onClick={() => {
                      setSubmitError(null)
                      setInspectError(null)
                      setTweakError(null)
                      setLocalTweakPath('')
                      onSetActiveIpa(null)
                    }}
                    className="sf-btn-secondary h-8 px-2.5 text-[12px] flex items-center gap-1.5 shrink-0 cursor-pointer"
                  >
                    <X size={14} strokeWidth={1.5} />
                    <span>{t.clearIpa}</span>
                  </button>
                </div>

                {/* Bundle telemetry grid */}
                <div className="grid grid-cols-3 gap-3 mt-5 pt-4 border-t border-[rgba(237,237,237,0.08)]">
                  <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                    <div className="text-[12px] text-[#85858b]">{t.appIdsNeeded}</div>
                    <div className="text-[18px] font-medium text-[#ededed] font-mono-tabular mt-1">
                      {Math.max(
                        1,
                        activeIpa.estimated_app_ids_needed -
                          (patch.strip_plugins ? activeIpa.app_extensions_count : 0) -
                          (patch.strip_watch && activeIpa.has_watch_app ? 1 : 0),
                      )}
                    </div>
                  </div>
                  <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                    <div className="text-[12px] text-[#85858b]">{t.extensions}</div>
                    <div className="text-[18px] font-medium text-[#ededed] font-mono-tabular mt-1">
                      {activeIpa.app_extensions_count}
                    </div>
                  </div>
                  <div className="bg-[#141415] border border-[rgba(237,237,237,0.06)] rounded-[8px] p-3">
                    <div className="text-[12px] text-[#85858b]">{t.frameworks}</div>
                    <div className="text-[18px] font-medium text-[#ededed] font-mono-tabular mt-1">
                      {activeIpa.frameworks.length}
                    </div>
                  </div>
                </div>

                {signingMode === 'apple_id' && activeIpa.app_extensions_count > 0 && patch.strip_plugins && (
                  <div className="mt-3 p-2.5 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] text-[12px] text-[#a1a1a6]">
                    {t.extensionsAutoStripHint}
                  </div>
                )}
              </div>

              {/* Pre-sign Patching & Modding Accordion */}
              <div className="sf-card overflow-hidden">
                <button
                  type="button"
                  onClick={() => setShowPatch((v) => !v)}
                  className="w-full px-5 h-12 flex items-center justify-between text-[14px] font-medium text-[#ededed] hover:bg-[#1f1f22] transition-colors cursor-pointer"
                >
                  <span className="flex items-center gap-2.5">
                    <SlidersHorizontal size={16} strokeWidth={1.5} className="text-[#85858b]" />
                    <span>{t.patchingTitle}</span>
                  </span>
                  {showPatch ? (
                    <ChevronUp size={16} strokeWidth={1.5} className="text-[#85858b]" />
                  ) : (
                    <ChevronDown size={16} strokeWidth={1.5} className="text-[#85858b]" />
                  )}
                </button>

                {showPatch && (
                  <div className="px-5 pb-5 pt-2 border-t border-[rgba(237,237,237,0.08)] flex flex-col gap-4">
                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
                      <div>
                        <label className="block text-[12px] text-[#a1a1a6] mb-1.5">
                          {t.patchName}
                        </label>
                        <input
                          type="text"
                          value={patch.display_name}
                          onChange={(e) => setPatch({ ...patch, display_name: e.target.value })}
                          placeholder={activeIpa.display_name}
                          className="sf-input w-full h-9 px-3 text-[13px]"
                        />
                      </div>
                      <div>
                        <label className="block text-[12px] text-[#a1a1a6] mb-1.5">
                          {t.patchBundleId}
                        </label>
                        <input
                          type="text"
                          dir="ltr"
                          value={patch.bundle_id}
                          onChange={(e) => setPatch({ ...patch, bundle_id: e.target.value })}
                          placeholder={activeIpa.bundle_id}
                          className="sf-input w-full h-9 px-3 text-[13px] font-mono-tabular"
                        />
                      </div>
                      <div>
                        <label className="block text-[12px] text-[#a1a1a6] mb-1.5">
                          {t.patchVersion}
                        </label>
                        <input
                          type="text"
                          dir="ltr"
                          value={patch.version}
                          onChange={(e) => setPatch({ ...patch, version: e.target.value })}
                          placeholder={activeIpa.version}
                          className="sf-input w-full h-9 px-3 text-[13px] font-mono-tabular"
                        />
                      </div>
                      <div>
                        <label className="block text-[12px] text-[#a1a1a6] mb-1.5">
                          {t.patchMinOs}
                        </label>
                        <input
                          type="text"
                          dir="ltr"
                          value={patch.minimum_os_version}
                          onChange={(e) =>
                            setPatch({ ...patch, minimum_os_version: e.target.value })
                          }
                          placeholder={activeIpa.minimum_os_version}
                          className="sf-input w-full h-9 px-3 text-[13px] font-mono-tabular"
                        />
                      </div>
                    </div>

                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-2.5 pt-1">
                      {[
                        { key: 'enable_file_sharing', label: t.patchFileSharing },
                        { key: 'remove_supported_devices', label: t.patchRemoveDevices },
                        { key: 'strip_plugins', label: t.patchStripPlugins },
                        { key: 'strip_watch', label: t.patchStripWatch },
                      ].map((opt) => (
                        <label
                          key={opt.key}
                          className="flex items-center gap-2.5 p-2.5 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.06)] text-[13px] text-[#a1a1a6] hover:text-[#ededed] cursor-pointer"
                        >
                          <input
                            type="checkbox"
                            checked={Boolean(patch[opt.key as keyof PatchOptions])}
                            onChange={(e) =>
                              setPatch({ ...patch, [opt.key]: e.target.checked })
                            }
                            className="accent-[#3b82f6] w-4 h-4 rounded"
                          />
                          <span>{opt.label}</span>
                        </label>
                      ))}
                    </div>

                    {/* v1.5.0: Mach-O Tweak Injector (.dylib / .deb) */}
                    <div className="pt-2 border-t border-[rgba(237,237,237,0.06)] flex flex-col gap-2.5">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <div>
                          <div className="text-[13px] font-medium text-[#ededed]">
                            {isAr
                              ? 'حقن تويكات Mach-O (.dylib / .deb)'
                              : 'Mach-O Tweak Injector (.dylib / .deb)'}
                          </div>
                          <div className="text-[11.5px] text-[#85858b]">
                            {isAr
                              ? 'يفك ملفات .deb ويحقن LC_LOAD_DYLIB تلقائياً داخل التطبيق ويعيد توقيعه'
                              : 'Unpacks .deb archives, injects LC_LOAD_DYLIB directly into ARM64 Mach-O, and re-signs'}
                          </div>
                        </div>
                        <input
                          ref={tweakInputRef}
                          type="file"
                          multiple
                          accept=".dylib,.deb"
                          className="sr-only"
                          onChange={async (e) => {
                            const files = Array.from(e.target.files || [])
                            e.target.value = ''
                            if (files.length === 0) return
                            const ipaPathAtStart = activeIpaPathRef.current
                            setUploadingTweak(true)
                            setTweakError(null)
                            try {
                              const uploaded: string[] = []
                              for (const f of files) {
                                const res = await api.uploadTweak(f)
                                if (activeIpaPathRef.current !== ipaPathAtStart) return
                                uploaded.push(res.file_path)
                              }
                              if (activeIpaPathRef.current !== ipaPathAtStart) return
                              setPatch((prev) => {
                                const cur = prev.inject_dylibs || []
                                const merged = [...cur]
                                for (const p of uploaded) {
                                  if (!merged.includes(p)) merged.push(p)
                                }
                                return { ...prev, inject_dylibs: merged }
                              })
                            } catch (err) {
                              if (activeIpaPathRef.current === ipaPathAtStart) {
                                setTweakError(err instanceof Error ? err.message : String(err))
                              }
                            } finally {
                              setUploadingTweak(false)
                            }
                          }}
                        />
                        <button
                          type="button"
                          disabled={uploadingTweak}
                          onClick={() => tweakInputRef.current?.click()}
                          className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
                        >
                          <Upload size={13} />
                          <span>
                            {uploadingTweak
                              ? isAr
                                ? 'جاري الرفع...'
                                : 'Uploading...'
                              : isAr
                                ? 'إضافة .dylib / .deb'
                                : 'Add .dylib / .deb'}
                          </span>
                        </button>
                      </div>
                      <div className="flex gap-2">
                        <input
                          type="text"
                          dir="ltr"
                          value={localTweakPath}
                          onChange={(e) => setLocalTweakPath(e.target.value)}
                          onKeyDown={(e) => {
                            if (e.key === 'Enter') {
                              e.preventDefault()
                              const clean = localTweakPath.trim().replace(/^"|"$/g, '')
                              if (!clean) return
                              if (!/\.(dylib|deb|framework|bundle)$/i.test(clean)) {
                                setTweakError(
                                  isAr
                                    ? 'يدعم المسار المحلي .dylib أو .deb أو .framework أو .bundle فقط'
                                    : 'Local path must end with .dylib, .deb, .framework, or .bundle',
                                )
                                return
                              }
                              setTweakError(null)
                              setPatch((prev) => {
                                const cur = prev.inject_dylibs || []
                                if (cur.includes(clean)) return prev
                                return { ...prev, inject_dylibs: [...cur, clean] }
                              })
                              setLocalTweakPath('')
                            }
                          }}
                          placeholder={
                            isAr
                              ? 'أو مسار محلي لـ .framework / .bundle / .dylib'
                              : 'Or local .framework / .bundle / .dylib path'
                          }
                          className="sf-input flex-1 h-8 px-2.5 text-[12px] font-mono-tabular"
                        />
                        <button
                          type="button"
                          disabled={!localTweakPath.trim()}
                          onClick={() => {
                            const clean = localTweakPath.trim().replace(/^"|"$/g, '')
                            if (!clean) return
                            if (!/\.(dylib|deb|framework|bundle)$/i.test(clean)) {
                              setTweakError(
                                isAr
                                  ? 'يدعم المسار المحلي .dylib أو .deb أو .framework أو .bundle فقط'
                                  : 'Local path must end with .dylib, .deb, .framework, or .bundle',
                              )
                              return
                            }
                            setTweakError(null)
                            setPatch((prev) => {
                              const cur = prev.inject_dylibs || []
                              if (cur.includes(clean)) return prev
                              return { ...prev, inject_dylibs: [...cur, clean] }
                            })
                            setLocalTweakPath('')
                          }}
                          className="sf-btn-secondary h-8 px-3 text-[12px] shrink-0 cursor-pointer"
                        >
                          {isAr ? 'إدراج' : 'Add path'}
                        </button>
                      </div>
                      {tweakError && <div className="text-[12px] text-[#e5484d]">{tweakError}</div>}
                      {(patch.inject_dylibs || []).length > 0 && (
                        <div className="flex flex-wrap gap-2">
                          {(patch.inject_dylibs || []).map((tp) => {
                            const rawName = tp.split(/[\\/]/).pop() || tp
                            const fname = rawName.replace(/^[0-9a-f]{8}_/i, '')
                            return (
                              <span
                                key={tp}
                                title={tp}
                                className="inline-flex items-center gap-1.5 px-2.5 py-1 rounded-[7px] bg-[#141415] border border-[#3b82f6]/40 text-[12px] font-mono-tabular text-[#ededed]"
                              >
                                <span dir="ltr">{fname}</span>
                                <button
                                  type="button"
                                  onClick={() =>
                                    setPatch((prev) => ({
                                      ...prev,
                                      inject_dylibs: (prev.inject_dylibs || []).filter((x) => x !== tp),
                                    }))
                                  }
                                  className="text-[#85858b] hover:text-[#e5484d] cursor-pointer"
                                >
                                  <X size={12} />
                                </button>
                              </span>
                            )
                          })}
                        </div>
                      )}
                    </div>
                  </div>
                )}
              </div>
            </>
          )}

          {/* Live Signing Pipeline & Streaming Log Drawer */}
          {activeJob && (
            <div className="sf-card p-5">
              <div className="flex items-center justify-between gap-4 mb-4">
                <div className="flex items-center gap-2.5">
                  <span
                    className="w-2 h-2 rounded-full"
                    style={{
                      backgroundColor:
                        activeJob.status === 'completed'
                          ? '#4cc38a'
                          : activeJob.status === 'failed'
                            ? '#e5484d'
                            : '#3b82f6',
                    }}
                  />
                  <span className="text-[14px] font-medium text-[#ededed]">{t.pipelineTitle}</span>
                </div>
                <div className="flex items-center gap-3">
                  <span className="font-mono-tabular text-[13px] text-[#a1a1a6]" dir="ltr">
                    {Math.max(0, Math.min(100, Number(activeJob.progress) || 0))}%
                  </span>
                  {!isJobActive && (
                    <button
                      type="button"
                      onClick={onClearJob}
                      className="text-[12px] text-[#85858b] hover:text-[#ededed] transition-colors cursor-pointer"
                    >
                      {t.dismiss}
                    </button>
                  )}
                </div>
              </div>

              {/* 5-Stage Progress Stepper */}
              <div className="grid grid-cols-5 gap-2 mb-4">
                {stages.map((st, idx) => {
                  const sIdx = idx + 1
                  const isFailedHere = activeJob.status === 'failed' && activeStageIdx === sIdx
                  const done =
                    activeJob.status === 'completed' ||
                    (activeStageIdx > sIdx && activeJob.status !== 'failed') ||
                    (activeJob.status === 'failed' && activeStageIdx > sIdx)
                  const current = isJobActive && activeStageIdx === sIdx
                  return (
                    <div key={st.key} className="flex flex-col gap-1.5">
                      <div
                        className="h-1.5 rounded-full transition-colors"
                        style={{
                          backgroundColor: isFailedHere
                            ? '#e5484d'
                            : done
                              ? '#4cc38a'
                              : current
                                ? '#3b82f6'
                                : '#232325',
                        }}
                      />
                      <span
                        className="text-[12px] truncate"
                        style={{
                          color: isFailedHere
                            ? '#e5484d'
                            : done || current
                              ? '#ededed'
                              : '#85858b',
                        }}
                      >
                        {st.label}
                      </span>
                    </div>
                  )
                })}
              </div>

              {activeJob.error && (
                <div className="mb-3 p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[13px] text-[#e5484d] font-mono-tabular" dir="ltr">
                  {activeJob.error}
                </div>
              )}

              <button
                type="button"
                onClick={() => setShowLogs((v) => !v)}
                className="flex items-center gap-2 text-[12px] text-[#a1a1a6] hover:text-[#ededed] cursor-pointer"
              >
                <Terminal size={14} strokeWidth={1.5} />
                <span>
                  {t.liveLogs} ({activeJob.logs.length})
                </span>
              </button>

              {showLogs && (
                <div
                  dir="ltr"
                  className="mt-2.5 bg-[#0f0f10] border border-[rgba(237,237,237,0.08)] rounded-[8px] p-3 max-h-48 overflow-y-auto font-mono-tabular text-[12px] leading-5 text-[#a1a1a6]"
                >
                  {activeJob.logs.map((entry, idx) => (
                    <div key={idx} className="flex gap-2">
                      <span className="text-[#85858b] shrink-0">
                        {entry.ts.slice(11, 19)}
                      </span>
                      <span className="text-[#ededed] break-all">{entry.msg}</span>
                    </div>
                  ))}
                  <div ref={logsEndRef} />
                </div>
              )}
            </div>
          )}
        </div>

        {/* Right column: Signing Target & Launch */}
        <div className="xl:col-span-5 sf-card p-5 flex flex-col gap-5">
          <div className="text-[15px] font-medium text-[#ededed]">{t.signingConfig}</div>

          {/* Device selector */}
          <div>
            <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.targetDevice}</label>
            <select
              value={resolvedDevice}
              onChange={(e) => onSelectDevice(e.target.value)}
              className="sf-input w-full h-10 px-3 text-[13px]"
              dir={devices.length > 0 ? 'ltr' : undefined}
            >
              {devices.length === 0 ? (
                <option value="">{t.noDeviceConnected}</option>
              ) : (
                devices.map((d) => (
                  <option key={d.udid} value={d.udid}>
                    {d.name}
                    {d.ios_version ? ` (iOS ${d.ios_version})` : ''} — {d.connection_type}
                    {!d.paired ? ` [${t.untrustedLabel}]` : ''}
                  </option>
                ))
              )}
            </select>
            {resolvedDeviceObj && !resolvedDevicePaired && (
              <button
                type="button"
                onClick={() => onNavigateTab('devices')}
                className="mt-2 w-full p-2.5 rounded-[8px] bg-[#e0a243]/10 border border-[#e0a243]/30 text-[12px] text-[#e0a243] flex items-center gap-2 text-start cursor-pointer"
              >
                <AlertTriangle size={14} strokeWidth={1.5} className="shrink-0" />
                <span>{t.deviceUntrustedTitle} — {t.deviceUntrustedDesc}</span>
              </button>
            )}
          </div>

          {/* Signing Mode segmented switcher */}
          <div>
            <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.signingMode}</label>
            <div className="grid grid-cols-2 gap-1.5 p-1 bg-[#141415] border border-[rgba(237,237,237,0.08)] rounded-[10px]">
              <button
                type="button"
                onClick={() => onSetSigningMode('apple_id')}
                className="min-h-9 py-1.5 rounded-[6px] text-[13px] font-medium transition-colors cursor-pointer"
                style={{
                  backgroundColor: signingMode === 'apple_id' ? '#232325' : 'transparent',
                  color: signingMode === 'apple_id' ? '#ededed' : '#85858b',
                }}
              >
                {t.modeAppleId}
              </button>
              <button
                type="button"
                onClick={() => onSetSigningMode('certificate')}
                className="min-h-9 py-1.5 rounded-[6px] text-[13px] font-medium transition-colors cursor-pointer"
                style={{
                  backgroundColor: signingMode === 'certificate' ? '#232325' : 'transparent',
                  color: signingMode === 'certificate' ? '#ededed' : '#85858b',
                }}
              >
                {t.modeCert}
              </button>
            </div>
          </div>

          {/* Account or Certificate picker */}
          {signingMode === 'apple_id' ? (
            <div>
              <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.selectAccount}</label>
              {accounts.length > 0 ? (
                <select
                  value={resolvedAccount}
                  onChange={(e) => onSelectAccount(e.target.value)}
                  className="sf-input w-full h-10 px-3 text-[13px]"
                  dir="ltr"
                >
                  {accounts.map((a) => (
                    <option key={a.id} value={a.id}>
                      {a.email} ({a.app_ids_used}/{a.app_ids_max} App IDs)
                    </option>
                  ))}
                </select>
              ) : (
                <button
                  type="button"
                  onClick={() => onNavigateTab('accounts')}
                  className="w-full p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] text-[13px] text-[#a1a1a6] hover:text-[#ededed] hover:border-[rgba(237,237,237,0.16)] text-start transition-colors cursor-pointer"
                >
                  {t.noAccountsHint}
                </button>
              )}
            </div>
          ) : (
            <div>
              <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.selectCert}</label>
              {certificates.length > 0 ? (
                <select
                  value={resolvedCert}
                  onChange={(e) => onSelectCert(e.target.value)}
                  className="sf-input w-full h-10 px-3 text-[13px]"
                >
                  {certificates.map((c) => (
                    <option key={c.id} value={c.id}>
                      {c.name} ({c.team_id || 'P12'})
                    </option>
                  ))}
                </select>
              ) : (
                <button
                  type="button"
                  onClick={() => onNavigateTab('accounts')}
                  className="w-full p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] text-[13px] text-[#a1a1a6] hover:text-[#ededed] hover:border-[rgba(237,237,237,0.16)] text-start transition-colors cursor-pointer"
                >
                  {t.noCertsHint}
                </button>
              )}
            </div>
          )}

          {/* 7-Day Shield Enrollment Toggle */}
          <label
            className={`flex items-start gap-3 p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] ${
              isStaticLongTermCert ? 'opacity-55 cursor-not-allowed' : 'cursor-pointer'
            }`}
          >
            <input
              type="checkbox"
              disabled={isStaticLongTermCert}
              checked={isStaticLongTermCert ? false : autoRefresh}
              onChange={(e) => onSetAutoRefresh(e.target.checked)}
              className="accent-[#3b82f6] w-4 h-4 mt-0.5 shrink-0"
            />
            <div>
              <div className="text-[13px] font-medium text-[#ededed]">{t.enableAutoRefresh}</div>
              <div className="text-[12px] text-[#85858b] mt-0.5">
                {isStaticLongTermCert
                  ? isAr
                    ? 'شهادات P12 السنوية لا تحتاج للتجديد الأسبوعي (صالحة حتى تاريخ انتهاء الشهادة)'
                    : 'Long-term .p12 certificates do not need 7-day auto-refresh'
                  : t.enableAutoRefreshDesc}
              </div>
            </div>
          </label>

          {submitError && (
            <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[13px] text-[#e5484d]">
              {submitError}
            </div>
          )}

          <button
            type="button"
            disabled={!canStart}
            onClick={handleStartSideload}
            className="sf-btn-primary h-11 px-5 text-[14px] flex items-center justify-center gap-2 cursor-pointer"
          >
            {isJobActive ? (
              <span>{t.signingInProgress}</span>
            ) : activeJob?.status === 'completed' ? (
              <>
                <Check size={16} strokeWidth={1.75} />
                <span>{t.startSignInstall}</span>
              </>
            ) : (
              <>
                <Play size={16} strokeWidth={1.75} />
                <span>{t.startSignInstall}</span>
              </>
            )}
          </button>

          {!canStart && !isJobActive && missingPrereqHint && (
            <div className="text-[12px] text-[#85858b] text-center -mt-2">
              {missingPrereqHint}
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
