import { useCallback, useEffect, useState } from 'react'
import QRCode from 'qrcode'
import {
  Check,
  Copy,
  Download,
  ExternalLink,
  FileKey2,
  Power,
  RefreshCw,
  ShieldCheck,
  Smartphone,
} from 'lucide-react'
import { api } from '../api'
import { formatBytes, getCopy } from '../i18n'
import type { CompanionStatus, DeviceInfo, IpaMetadata, Lang, ZeroPcStatus } from '../types'

interface ZeroPcViewProps {
  lang: Lang
  engineOnline: boolean
  devices: DeviceInfo[]
  onLoadIpaIntoWorkbench: (ipa: IpaMetadata) => void
}

export function ZeroPcView({ lang, engineOnline, devices, onLoadIpaIntoWorkbench }: ZeroPcViewProps) {
  const t = getCopy(lang)
  const [status, setStatus] = useState<ZeroPcStatus | null>(null)
  const [companion, setCompanion] = useState<CompanionStatus | null>(null)
  const [qrDataUrl, setQrDataUrl] = useState<string | null>(null)
  const [companionBusy, setCompanionBusy] = useState(false)
  const [companionError, setCompanionError] = useState<string | null>(null)
  const [copiedUri, setCopiedUri] = useState(false)
  const [copiedFw, setCopiedFw] = useState(false)
  const [loadingStatus, setLoadingStatus] = useState(true)
  const [statusError, setStatusError] = useState<string | null>(null)
  const [busyId, setBusyId] = useState<string | null>(null)
  const [message, setMessage] = useState<string | null>(null)
  const [pairingError, setPairingError] = useState<string | null>(null)
  const [downloadError, setDownloadError] = useState<string | null>(null)
  const [copiedPath, setCopiedPath] = useState<string | null>(null)

  const pairedDevice = devices.find((d) => d.paired) || null

  const loadCompanion = useCallback(async () => {
    setCompanionError(null)
    try {
      const res = await api.companionStatus()
      setCompanion(res.companion)
    } catch (err) {
      setCompanionError(err instanceof Error ? err.message : String(err))
    }
  }, [])

  useEffect(() => {
    let active = true
    if (companion?.running && companion.pairing_uri) {
      QRCode.toDataURL(companion.pairing_uri, {
        width: 192,
        margin: 2,
        color: { dark: '#0b0b0c', light: '#ededed' },
      })
        .then((url) => {
          if (active) setQrDataUrl(url)
        })
        .catch(() => {
          if (active) setQrDataUrl(null)
        })
    } else {
      setQrDataUrl(null)
    }
    return () => {
      active = false
    }
  }, [companion?.running, companion?.pairing_uri])

  const loadStatus = useCallback(async () => {
    setLoadingStatus(true)
    setStatusError(null)
    try {
      const res = await api.zeroPcStatus()
      setStatus(res)
    } catch (err) {
      setStatusError(err instanceof Error ? err.message : String(err))
    } finally {
      setLoadingStatus(false)
    }
  }, [])

  useEffect(() => {
    if (!engineOnline) return
    loadStatus()
    loadCompanion()
  }, [loadStatus, loadCompanion, engineOnline])

  async function handleToggleCompanion() {
    setCompanionBusy(true)
    setCompanionError(null)
    try {
      const res = companion?.running ? await api.companionDisable() : await api.companionEnable()
      setCompanion(res.companion)
    } catch (err) {
      setCompanionError(err instanceof Error ? err.message : String(err))
    } finally {
      setCompanionBusy(false)
    }
  }

  async function handleRotateCompanionToken() {
    setCompanionBusy(true)
    setCompanionError(null)
    try {
      const res = await api.companionRotateToken()
      setCompanion(res.companion)
    } catch (err) {
      setCompanionError(err instanceof Error ? err.message : String(err))
    } finally {
      setCompanionBusy(false)
    }
  }

  async function handleCopyPairingUri() {
    if (!companion?.pairing_uri) return
    try {
      await navigator.clipboard.writeText(companion.pairing_uri)
      setCopiedUri(true)
      window.setTimeout(() => setCopiedUri(false), 1800)
    } catch {
      // Fallback ignored
    }
  }

  async function handleExportPairing() {
    if (!pairedDevice) return
    setBusyId('pairing')
    setPairingError(null)
    setMessage(null)
    try {
      const res = await api.exportPairing(pairedDevice.udid)
      setMessage(res.file_path)
      await loadStatus()
    } catch (err) {
      setPairingError(err instanceof Error ? err.message : String(err))
    } finally {
      setBusyId(null)
    }
  }

  async function handleDownloadEcosystem(url: string, filename: string, id: string) {
    setBusyId(id)
    setDownloadError(null)
    try {
      const res = await api.downloadEcosystemIpa(url, filename)
      onLoadIpaIntoWorkbench(res.ipa)
    } catch (err) {
      setDownloadError(err instanceof Error ? err.message : String(err))
    } finally {
      setBusyId(null)
    }
  }

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div>
        <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
          {t.zeroPcTitle}
        </h1>
        <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.zeroPcSubtitle}</p>
      </div>

      {/* SignForge Mobile Companion Bridge (Opt-In LAN / Tailscale) */}
      <div className="sf-card p-6 flex flex-col gap-4">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex items-start gap-3 max-w-2xl">
            <Smartphone size={20} strokeWidth={1.5} className="text-[#ededed] shrink-0 mt-0.5" />
            <div>
              <div className="flex flex-wrap items-center gap-2.5">
                <span className="text-[16px] font-medium text-[#ededed]">{t.companionTitle}</span>
                <span
                  className={`inline-flex items-center gap-1.5 px-2.5 py-0.5 rounded-full text-[11px] font-medium border ${
                    companion?.running
                      ? 'bg-[#4cc38a]/12 text-[#4cc38a] border-[#4cc38a]/30'
                      : 'bg-[#1a1a1c] text-[#85858b] border-[rgba(237,237,237,0.1)]'
                  }`}
                >
                  <span
                    className={`w-1.5 h-1.5 rounded-full ${
                      companion?.running ? 'bg-[#4cc38a]' : 'bg-[#85858b]'
                    }`}
                  />
                  {companion?.running ? t.companionActiveBadge : t.companionOffBadge}
                </span>
              </div>
              <p className="text-[13px] text-[#a1a1a6] mt-1">{t.companionSubtitle}</p>
            </div>
          </div>

          <div className="flex items-center gap-2 shrink-0">
            <button
              type="button"
              disabled={companionBusy || !engineOnline}
              onClick={handleToggleCompanion}
              className={`${
                companion?.running ? 'sf-btn-secondary' : 'sf-btn-primary'
              } h-9 px-4 text-[13px] flex items-center gap-2 cursor-pointer`}
            >
              <Power size={14} strokeWidth={1.5} />
              <span>
                {companionBusy
                  ? '...'
                  : companion?.running
                    ? t.companionDisableBtn
                    : t.companionEnableBtn}
              </span>
            </button>
          </div>
        </div>

        {companionError && (
          <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
            {companionError}
          </div>
        )}

        {companion?.running && (
          <div className="pt-4 border-t border-[rgba(237,237,237,0.08)] flex flex-col sm:flex-row items-start sm:items-center gap-5">
            {qrDataUrl && (
              <div className="p-2 rounded-[12px] bg-[#ededed] shrink-0 shadow-sm">
                <img
                  src={qrDataUrl}
                  alt="SignForge Mobile Pairing QR"
                  className="w-[152px] h-[152px] block rounded-[6px]"
                />
              </div>
            )}
            <div className="flex-1 min-w-0 flex flex-col gap-2.5">
              <div className="text-[13px] text-[#ededed]">{t.companionScanHint}</div>
              <div className="flex flex-wrap items-center gap-2 text-[12px] font-mono-tabular" dir="ltr">
                <span className="sf-keycap">
                  LAN: {companion.lan_ip}:{companion.port}
                </span>
                {companion.tailscale_ip && (
                  <span className="sf-keycap text-[#4cc38a]">
                    Tailscale: {companion.tailscale_ip}:{companion.port}
                  </span>
                )}
                <span className="sf-keycap">{companion.pc_name}</span>
              </div>
              <div className="flex flex-wrap items-center gap-2 pt-1">
                <button
                  type="button"
                  onClick={handleCopyPairingUri}
                  className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
                >
                  {copiedUri ? <Check size={13} className="text-[#4cc38a]" /> : <Copy size={13} />}
                  <span>{copiedUri ? t.companionCopied : t.companionCopyUri}</span>
                </button>
                <button
                  type="button"
                  disabled={companionBusy}
                  onClick={handleRotateCompanionToken}
                  className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
                >
                  <RefreshCw size={13} />
                  <span>{t.companionRotateBtn}</span>
                </button>
                {companion.firewall_rule_present === false && companion.firewall_command && (
                  <button
                    type="button"
                    onClick={async () => {
                      try {
                        await navigator.clipboard.writeText(companion.firewall_command!)
                        setCopiedFw(true)
                        window.setTimeout(() => setCopiedFw(false), 1800)
                      } catch {
                        // ignore clipboard failure
                      }
                    }}
                    className="sf-btn-secondary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
                  >
                    {copiedFw ? <Check size={13} className="text-[#4cc38a]" /> : <Copy size={13} />}
                    <span>{copiedFw ? t.companionCopied : t.companionFirewallCopyCmd}</span>
                  </button>
                )}
              </div>
              <div className="text-[11px] text-[#85858b]">
                {companion.firewall_rule_present ? t.companionFirewallReady : t.companionFirewallTip}
              </div>
            </div>
          </div>
        )}
      </div>

      {/* Step 1: Export Pairing File */}
      <div className="sf-card p-6 flex flex-col gap-4">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="max-w-2xl">
            <div className="text-[16px] font-medium text-[#ededed]">{t.step1Title}</div>
            <p className="text-[13px] text-[#a1a1a6] mt-1">{t.step1Desc}</p>
          </div>
          <button
            type="button"
            disabled={!pairedDevice || busyId !== null}
            title={!pairedDevice ? t.missingDeviceHint : undefined}
            onClick={handleExportPairing}
            className="sf-btn-primary h-9 px-4 text-[13px] flex items-center gap-2 shrink-0 cursor-pointer"
          >
            <FileKey2 size={15} strokeWidth={1.5} />
            <span>{busyId === 'pairing' ? '...' : t.exportPairing}</span>
          </button>
        </div>

        {!pairedDevice && (
          <div className="text-[12px] text-[#85858b]">{t.missingDeviceHint}</div>
        )}

        {message && (
          <div
            dir="ltr"
            className="p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.1)] text-[12px] font-mono-tabular text-[#4cc38a] break-all"
          >
            {message}
          </div>
        )}
        {pairingError && (
          <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
            {pairingError}
          </div>
        )}

        {/* Exported pairing history */}
        <div className="pt-3 border-t border-[rgba(237,237,237,0.08)]">
          <div className="text-[12px] text-[#85858b] mb-2">{t.exportedPairings}</div>
          {loadingStatus && !status ? (
            <div className="text-[13px] text-[#85858b]">{t.loadingStatus}</div>
          ) : !status || status.exported_pairings.length === 0 ? (
            <div className="text-[13px] text-[#85858b]">{t.noPairingsYet}</div>
          ) : (
            <div className="flex flex-col gap-1.5">
              {status.exported_pairings.map((p) => (
                <div
                  key={p.file_path}
                  dir="ltr"
                  className="flex items-center justify-between gap-3 px-3 py-2 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.06)] text-[12px] font-mono-tabular"
                >
                  <span className="text-[#ededed] truncate">{p.file_name}</span>
                  <div className="flex items-center gap-2.5 shrink-0">
                    <span className="text-[#85858b]">{formatBytes(p.size_bytes)}</span>
                    <button
                      type="button"
                      onClick={async () => {
                        let ok = false
                        try {
                          if (navigator.clipboard?.writeText) {
                            await navigator.clipboard.writeText(p.file_path)
                            ok = true
                          }
                        } catch {
                          ok = false
                        }
                        if (!ok) {
                          try {
                            const ta = document.createElement('textarea')
                            ta.value = p.file_path
                            ta.style.position = 'fixed'
                            ta.style.opacity = '0'
                            document.body.appendChild(ta)
                            ta.select()
                            ok = document.execCommand('copy')
                            document.body.removeChild(ta)
                          } catch {
                            ok = false
                          }
                        }
                        if (ok) {
                          setCopiedPath(p.file_path)
                          window.setTimeout(() => setCopiedPath(null), 1600)
                        }
                      }}
                      className="text-[#85858b] hover:text-[#ededed] transition-colors cursor-pointer"
                      title={t.copyPath}
                    >
                      {copiedPath === p.file_path ? (
                        <Check size={13} strokeWidth={1.5} className="text-[#4cc38a]" />
                      ) : (
                        <Copy size={13} strokeWidth={1.5} />
                      )}
                    </button>
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>

      {/* Step 2: SideStore & LiveContainer Official Releases */}
      <div className="sf-card p-6 flex flex-col gap-4">
        <div>
          <div className="text-[16px] font-medium text-[#ededed]">{t.step2Title}</div>
          <p className="text-[13px] text-[#a1a1a6] mt-1">{t.step2Desc}</p>
        </div>

        {downloadError && (
          <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
            {downloadError}
          </div>
        )}

        {statusError && !status ? (
          <div className="p-4 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-center justify-between gap-3 text-[13px] text-[#a1a1a6]">
            <span dir="ltr" className="truncate">{statusError}</span>
            <button
              type="button"
              onClick={loadStatus}
              className="sf-btn-secondary h-8 px-3 text-[12px] shrink-0 cursor-pointer"
            >
              {t.retryBtn}
            </button>
          </div>
        ) : loadingStatus && !status ? (
          <div className="text-[13px] text-[#85858b] py-4">{t.loadingStatus}</div>
        ) : (
          <div className="grid grid-cols-1 md:grid-cols-2 gap-4">
            {(status?.ecosystem || []).map((item) => (
              <div
                key={item.id}
                className="p-4 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex flex-col justify-between gap-4"
              >
                <div>
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[15px] font-medium text-[#ededed]" dir="ltr">
                      {item.name}
                    </span>
                    {item.latest_tag && (
                      <span className="sf-keycap" dir="ltr">
                        {item.latest_tag}
                      </span>
                    )}
                  </div>
                  <p className="text-[13px] text-[#a1a1a6] mt-2">
                    {lang === 'ar' ? item.summary_ar : item.summary_en}
                  </p>
                  {item.ipa_name && (
                    <div className="flex items-center gap-2 mt-2.5 text-[11px] font-mono-tabular text-[#85858b]" dir="ltr">
                      <span className="sf-keycap">{item.ipa_name}</span>
                      {item.ipa_size_bytes ? <span>{formatBytes(item.ipa_size_bytes)}</span> : null}
                    </div>
                  )}
                </div>

                <div className="flex flex-wrap items-center gap-2">
                  {item.ipa_download_url && item.ipa_name && (
                    <button
                      type="button"
                      disabled={busyId !== null}
                      onClick={() =>
                        handleDownloadEcosystem(item.ipa_download_url!, item.ipa_name!, item.id)
                      }
                      className="sf-btn-primary h-8 px-3 text-[12px] flex items-center gap-1.5 cursor-pointer"
                    >
                      <Download size={14} strokeWidth={1.5} />
                      <span>{busyId === item.id ? '...' : t.downloadToWorkbench}</span>
                    </button>
                  )}
                  <a
                    href={item.release_url}
                    target="_blank"
                    rel="noreferrer"
                    className="sf-btn-secondary h-8 px-3 text-[12px] inline-flex items-center gap-1.5"
                  >
                    <ExternalLink size={13} strokeWidth={1.5} />
                    <span>{t.openGithub}</span>
                  </a>
                </div>
              </div>
            ))}
          </div>
        )}
      </div>

      {/* Step 3: On-device renewal summary */}
      <div className="sf-card p-6 flex items-start gap-3">
        <ShieldCheck size={18} strokeWidth={1.5} className="text-[#4cc38a] shrink-0 mt-0.5" />
        <div>
          <div className="text-[15px] font-medium text-[#ededed]">{t.step3Title}</div>
          <p className="text-[13px] text-[#a1a1a6] mt-1">{t.step3Desc}</p>
        </div>
      </div>
    </div>
  )
}
