import { useCallback, useEffect, useRef, useState } from 'react'
import {
  AlertTriangle,
  ArrowUpCircle,
  CheckCircle2,
  Download,
  ExternalLink,
  Lock,
  RefreshCw,
  Upload,
  XCircle,
} from 'lucide-react'
import { api } from '../api'
import { getCopy } from '../i18n'
import type { AppUpdateInfo, DoctorReport, Lang, ShieldResponse } from '../types'

interface DoctorViewProps {
  lang: Lang
  engineOnline: boolean
  engineVersion: string
  shield: ShieldResponse | null
  currentAnisetteUrl: string
  onAnisetteChanged: () => Promise<void>
  onLangChange: (lang: Lang) => void
}

export function DoctorView({
  lang,
  engineOnline,
  engineVersion,
  shield,
  currentAnisetteUrl,
  onAnisetteChanged,
  onLangChange,
}: DoctorViewProps) {
  const t = getCopy(lang)
  const isAr = lang === 'ar'
  const tr = (ar: string, en: string) => (isAr ? ar : en)

  const [report, setReport] = useState<DoctorReport | null>(null)
  const [running, setRunning] = useState(false)
  const [selectingUrl, setSelectingUrl] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

  // v1.5.0: In-App Release Update Checker
  const [appUpdate, setAppUpdate] = useState<AppUpdateInfo | null>(null)
  const [checkingUpdate, setCheckingUpdate] = useState(false)

  // v1.5.0: Encrypted .sfbak Backup & Restore
  const [backupPass, setBackupPass] = useState('')
  const [backupBusy, setBackupBusy] = useState(false)
  const [backupMsg, setBackupMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const restoreInputRef = useRef<HTMLInputElement | null>(null)

  const runCheck = useCallback(async () => {
    setRunning(true)
    setError(null)
    try {
      const res = await api.runDoctor()
      setReport(res)
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      setRunning(false)
    }
  }, [])

  const checkReleaseUpdate = useCallback(async (force = false) => {
    setCheckingUpdate(true)
    try {
      const res = await api.checkAppUpdate(force)
      setAppUpdate(res)
    } catch {
      // Non-fatal offline check
    } finally {
      setCheckingUpdate(false)
    }
  }, [])

  useEffect(() => {
    if (!engineOnline) return
    runCheck()
    checkReleaseUpdate(false)
  }, [runCheck, checkReleaseUpdate, engineOnline])

  async function handleExportBackup() {
    if (backupPass.trim().length < 6) {
      setBackupMsg({
        ok: false,
        text: tr('كلمة مرور النسخة الاحتياطية يجب ألا تقل عن 6 أحرف', 'Passphrase must be at least 6 characters'),
      })
      return
    }
    setBackupBusy(true)
    setBackupMsg(null)
    try {
      const res = await api.exportBackup(backupPass.trim())
      const blob = new Blob([JSON.stringify(res.envelope, null, 2)], { type: 'application/json' })
      const url = URL.createObjectURL(blob)
      const a = document.createElement('a')
      a.href = url
      a.download = res.filename || 'SignForge-Backup.sfbak'
      document.body.appendChild(a)
      a.click()
      a.remove()
      window.setTimeout(() => URL.revokeObjectURL(url), 5000)
      setBackupMsg({
        ok: true,
        text: tr(
          `تم تصدير النسخة المشفّرة (${res.filename}) بنجاح — بدون كلمات مرور Apple ID`,
          `Encrypted backup exported (${res.filename}) — Apple ID passwords excluded`,
        ),
      })
    } catch (err) {
      setBackupMsg({ ok: false, text: err instanceof Error ? err.message : String(err) })
    } finally {
      setBackupBusy(false)
    }
  }

  async function handleImportBackup(file: File) {
    if (!backupPass.trim()) {
      setBackupMsg({
        ok: false,
        text: tr('أدخل كلمة مرور النسخة الاحتياطية أولاً قبل الاستيراد', 'Enter the backup passphrase before importing'),
      })
      return
    }
    setBackupBusy(true)
    setBackupMsg(null)
    try {
      const text = await file.text()
      const envelope = JSON.parse(text)
      const res = await api.importBackup(backupPass.trim(), envelope)
      if (res.settings?.language === 'ar' || res.settings?.language === 'en') {
        onLangChange(res.settings.language)
      }
      await onAnisetteChanged()
      setBackupMsg({
        ok: true,
        text: tr(
          `تمت استعادة الإعدادات والسورسات بنجاح (${res.restored_keys.length} عنصر)`,
          `Restored settings and repos successfully (${res.restored_keys.length} fields)`,
        ),
      })
    } catch (err) {
      setBackupMsg({ ok: false, text: err instanceof Error ? err.message : String(err) })
    } finally {
      setBackupBusy(false)
    }
  }

  async function handleSelectAnisette(url: string) {
    setSelectingUrl(url)
    setError(null)
    try {
      await api.updateSettings({ anisette_url: url })
      await onAnisetteChanged()
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err))
    } finally {
      setSelectingUrl(null)
    }
  }

  function statusIcon(st: 'ok' | 'warning' | 'error') {
    if (st === 'ok') return <CheckCircle2 size={16} strokeWidth={1.5} className="text-[#4cc38a]" />
    if (st === 'warning')
      return <AlertTriangle size={16} strokeWidth={1.5} className="text-[#e0a243]" />
    return <XCircle size={16} strokeWidth={1.5} className="text-[#e5484d]" />
  }

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div className="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
            {t.doctorTitle}
          </h1>
          <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.doctorSubtitle}</p>
        </div>
        <button
          type="button"
          disabled={running}
          onClick={runCheck}
          className="sf-btn-secondary h-9 px-4 text-[13px] flex items-center gap-2 cursor-pointer"
        >
          <RefreshCw size={15} strokeWidth={1.5} className={running ? 'animate-spin' : ''} />
          <span>{t.runDoctor}</span>
        </button>
      </div>

      {error && (
        <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[13px] text-[#e5484d]" dir="ltr">
          {error}
        </div>
      )}

      {/* Hardware & Driver Checks */}
      <div className="sf-card divide-y divide-[rgba(237,237,237,0.06)]">
        {running && !report ? (
          <div className="p-6 text-center text-[13px] text-[#85858b]">{t.runningDiagnostics}</div>
        ) : (report?.checks || []).length === 0 ? (
          <div className="p-6 text-center text-[13px] text-[#85858b]">{t.offlineRetryBanner}</div>
        ) : (
          (report?.checks || []).map((chk) => (
          <div key={chk.id} className="p-4 px-5 flex items-start justify-between gap-4">
            <div className="flex items-start gap-3 min-w-0">
              <span className="mt-0.5 shrink-0">{statusIcon(chk.status)}</span>
              <div className="min-w-0">
                <div className="text-[14px] font-medium text-[#ededed]">
                  {lang === 'ar' ? chk.title_ar : chk.title_en}
                </div>
                <div className="text-[13px] text-[#a1a1a6] mt-0.5 break-words">
                  {lang === 'ar' ? chk.detail_ar : chk.detail_en}
                </div>
                {chk.action_url && (
                  <a
                    href={chk.action_url}
                    target="_blank"
                    rel="noreferrer"
                    className="inline-flex items-center gap-1.5 mt-2 text-[12px] text-[#3b82f6] hover:underline"
                  >
                    <ExternalLink size={12} strokeWidth={1.5} />
                    <span>{lang === 'ar' ? chk.action_label_ar : chk.action_label_en}</span>
                  </a>
                )}
              </div>
            </div>
            <span
              className="sf-keycap shrink-0"
              style={{
                color:
                  chk.status === 'ok'
                    ? '#4cc38a'
                    : chk.status === 'warning'
                      ? '#e0a243'
                      : '#e5484d',
              }}
            >
              {chk.status === 'ok'
                ? t.statusOk
                : chk.status === 'warning'
                  ? t.statusWarning
                  : t.statusError}
            </span>
          </div>
        ))
        )}
      </div>

      {/* Anisette v3 Latency Table */}
      <div className="sf-card overflow-hidden">
        <div className="p-5 border-b border-[rgba(237,237,237,0.08)] text-[15px] font-medium text-[#ededed]">
          {t.anisetteTableTitle}
        </div>
        <div className="overflow-x-auto">
          <table className="w-full text-start border-collapse">
            <thead>
              <tr className="border-b border-[rgba(237,237,237,0.08)] bg-[#141415] text-[12px] text-[#85858b]">
                <th className="py-3 px-5 font-normal text-start">{t.colServer}</th>
                <th className="py-3 px-4 font-normal text-start">{t.colStatus}</th>
                <th className="py-3 px-4 font-normal text-start">{t.colLatency}</th>
                <th className="py-3 px-4 font-normal text-start">{t.colDetail}</th>
                <th className="py-3 px-5 font-normal text-end"></th>
              </tr>
            </thead>
            <tbody>
              {(report?.anisette_servers || []).map((srv) => {
                const isDefault = srv.url.replace(/\/$/, '') === currentAnisetteUrl.replace(/\/$/, '')
                return (
                  <tr
                    key={srv.url}
                    className="border-b border-[rgba(237,237,237,0.06)] hover:bg-[#1f1f22] transition-colors"
                  >
                    <td className="py-3 px-5 font-mono-tabular text-[13px] text-[#ededed] text-start">
                      <span dir="ltr" className="inline-block">
                        {srv.url}
                      </span>
                    </td>
                    <td className="py-3 px-4 text-[13px] text-start">
                      <span className="inline-flex items-center gap-1.5">
                        <span
                          className="w-1.5 h-1.5 rounded-full"
                          style={{
                            backgroundColor:
                              srv.status === 'online'
                                ? '#4cc38a'
                                : srv.status === 'degraded'
                                  ? '#e0a243'
                                  : '#e5484d',
                          }}
                        />
                        <span className="text-[#a1a1a6]">
                          {srv.status === 'online'
                            ? t.statusOnline
                            : srv.status === 'degraded'
                              ? t.statusDegraded
                              : t.statusOffline}
                        </span>
                      </span>
                    </td>
                    <td className="py-3 px-4 font-mono-tabular text-[13px] text-[#ededed] text-start">
                      <span dir="ltr" className="inline-block">
                        {srv.status === 'offline' || !srv.latency_ms ? '—' : `${srv.latency_ms} ms`}
                      </span>
                    </td>
                    <td className="py-3 px-4 text-[12px] text-[#85858b] text-start">
                      <span dir="ltr" className="inline-block">
                        {srv.detail}
                      </span>
                    </td>
                    <td className="py-3 px-5 text-end">
                      {isDefault ? (
                        <span className="sf-keycap" style={{ color: '#4cc38a' }}>
                          {t.activeDefault}
                        </span>
                      ) : (
                        <button
                          type="button"
                          disabled={srv.status === 'offline' || selectingUrl !== null}
                          onClick={() => handleSelectAnisette(srv.url)}
                          className="sf-btn-secondary h-7 px-2.5 text-[12px] cursor-pointer"
                        >
                          {selectingUrl === srv.url ? '...' : t.useServer}
                        </button>
                      )}
                    </td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
      </div>

      {/* v1.5.0: 60-Second Onboarding Checklist + In-App Release Update Checker */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-4">
        <div className="sf-card p-5 flex flex-col gap-3">
          <div className="text-[15px] font-medium text-[#ededed]">
            {tr('معالج الإعداد السريع (60 ثانية)', '60-Second Quick-Start Checklist')}
          </div>
          <div className="flex flex-col gap-2 text-[13px] text-[#a1a1a6]">
            {[
              {
                ok:
                  Boolean(report?.checks.some((c) => c.id === 'signer' && c.status === 'ok')) &&
                  Boolean(report?.checks.some((c) => c.id === 'apple_certs' && c.status === 'ok')),
                text: tr('1. محرك التوقيع الأصلي rcodesign + شهادات Apple WWDR G3', '1. Native rcodesign signer & Apple WWDR G3 certs'),
              },
              {
                ok: Boolean(report?.checks.some((c) => c.id === 'private_v3' && c.status === 'ok')),
                text: tr('2. هوية Private Anisette v3 الخاصة بالجهاز', '2. Per-PC Private Anisette v3 identity'),
              },
              {
                ok:
                  Boolean(report?.checks.some((c) => c.id === 'usbmuxd' && c.status === 'ok')) &&
                  Boolean(report?.checks.some((c) => c.id === 'itunes' && c.status === 'ok')),
                text: tr('3. تعريفات Apple Mobile Device واقتران الآيفون', '3. Apple Mobile Device drivers & iPhone pairing'),
              },
              {
                ok: Boolean(
                  shield?.apps.some(
                    (a) =>
                      /signforge|livecontainer/i.test(a.bundle_id) ||
                      /signforge/i.test(a.display_name),
                  ),
                ),
                text: tr('4. تثبيت SignForge-AllInOne لتفعيل الحاوية + Multi-App + Zero-PC', '4. Install SignForge-AllInOne for Multi-App Container & Zero-PC'),
              },
            ].map((step, i) => (
              <div key={i} className="flex items-center gap-2.5 p-2 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.06)]">
                <CheckCircle2 size={15} className={step.ok ? 'text-[#4cc38a] shrink-0' : 'text-[#85858b] shrink-0'} />
                <span>{step.text}</span>
              </div>
            ))}
          </div>
        </div>

        {/* In-App Release Update Checker + Encrypted Backup */}
        <div className="flex flex-col gap-4">
          <div className="sf-card p-5 flex items-center justify-between gap-4">
            <div className="min-w-0">
              <div className="flex items-center gap-2">
                <ArrowUpCircle
                  size={16}
                  className={
                    appUpdate?.ok && appUpdate.update_available
                      ? 'text-[#3b82f6]'
                      : appUpdate && !appUpdate.ok
                        ? 'text-[#e0a243]'
                        : appUpdate?.ok
                          ? 'text-[#4cc38a]'
                          : 'text-[#85858b]'
                  }
                />
                <span className="text-[14.5px] font-medium text-[#ededed]">
                  {tr('تحديثات SignForge', 'SignForge Release Updates')}
                </span>
              </div>
              <div className="text-[12.5px] text-[#a1a1a6] mt-1">
                {checkingUpdate && !appUpdate
                  ? tr('جاري فحص التحديثات على GitHub...', 'Checking GitHub releases...')
                  : !appUpdate
                    ? tr(`الإصدار المثبّت v${engineVersion || '2.1.0'}`, `Installed v${engineVersion || '2.1.0'}`)
                    : !appUpdate.ok
                      ? tr(
                          `تعذر فحص التحديثات: ${appUpdate.error || 'غير متصل'}`,
                          `Update check unavailable: ${appUpdate.error || 'offline'}`,
                        )
                      : appUpdate.update_available
                        ? tr(
                            `يتوفر إصدار جديد v${appUpdate.latest_version} (الحالي v${appUpdate.current_version})`,
                            `New release v${appUpdate.latest_version} available (current v${appUpdate.current_version})`,
                          )
                        : tr(
                            `أنت على أحدث إصدار (v${appUpdate.current_version || engineVersion || '2.1.0'})`,
                            `You are up to date (v${appUpdate.current_version || engineVersion || '2.1.0'})`,
                          )}
              </div>
            </div>
            <div className="flex items-center gap-2 shrink-0">
              {appUpdate?.ok && appUpdate.update_available && (
                <a
                  href={appUpdate.release_url}
                  target="_blank"
                  rel="noreferrer"
                  className="sf-btn-primary h-8 px-3 text-[12px] inline-flex items-center gap-1.5"
                >
                  <ExternalLink size={12} />
                  <span>{tr('تحميل', 'Download')}</span>
                </a>
              )}
              <button
                type="button"
                disabled={!engineOnline || checkingUpdate}
                onClick={() => checkReleaseUpdate(true)}
                className="sf-btn-secondary h-8 px-3 text-[12px] cursor-pointer"
              >
                {checkingUpdate ? '...' : tr('فحص', 'Check')}
              </button>
            </div>
          </div>

          <div className="sf-card p-5 flex flex-col gap-3">
            <div className="flex items-center gap-2">
              <Lock size={15} className="text-[#3b82f6]" />
              <span className="text-[14.5px] font-medium text-[#ededed]">
                {tr('نسخ احتياطي مشفّر للإعدادات (.sfbak)', 'Encrypted Profile Backup (.sfbak)')}
              </span>
            </div>
            <p className="text-[12px] text-[#85858b]">
              {tr(
                'تشفير AES-256-GCM لحفظ واستعادة السورسات وسياسة الدرع وسيرفرات Anisette بأمان (لا يتضمن كلمات المرور)',
                'AES-256-GCM + PBKDF2-SHA256 encrypted export/import for repos, Shield policy & Anisette mirrors (passwords excluded)',
              )}
            </p>
            <div className="flex flex-wrap gap-2">
              <input
                type="password"
                value={backupPass}
                onChange={(e) => setBackupPass(e.target.value)}
                placeholder={tr('كلمة مرور التشفير (6+ أحرف)', 'Backup passphrase (6+ chars)')}
                className="sf-input flex-1 min-w-[180px] h-9 px-3 text-[13px]"
              />
              <button
                type="button"
                disabled={!engineOnline || backupBusy}
                onClick={handleExportBackup}
                className="sf-btn-secondary h-9 px-3 text-[12.5px] flex items-center gap-1.5 cursor-pointer"
              >
                <Download size={13} />
                <span>{tr('تصدير', 'Export')}</span>
              </button>
              <input
                ref={restoreInputRef}
                type="file"
                accept=".sfbak,.json"
                className="sr-only"
                onChange={(e) => {
                  const f = e.target.files?.[0]
                  e.target.value = ''
                  if (f) handleImportBackup(f)
                }}
              />
              <button
                type="button"
                disabled={!engineOnline || backupBusy}
                onClick={() => {
                  if (!backupPass.trim()) {
                    setBackupMsg({
                      ok: false,
                      text: tr(
                        'أدخل كلمة مرور النسخة الاحتياطية أولاً قبل الاستيراد',
                        'Enter the backup passphrase before importing',
                      ),
                    })
                    return
                  }
                  restoreInputRef.current?.click()
                }}
                className="sf-btn-secondary h-9 px-3 text-[12.5px] flex items-center gap-1.5 cursor-pointer"
              >
                <Upload size={13} />
                <span>{tr('استعادة', 'Restore')}</span>
              </button>
            </div>
            {backupMsg && (
              <div
                className="text-[12px]"
                style={{ color: backupMsg.ok ? '#4cc38a' : '#e5484d' }}
              >
                {backupMsg.text}
              </div>
            )}
          </div>
        </div>
      </div>
    </div>
  )
}
