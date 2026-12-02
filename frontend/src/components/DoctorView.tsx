import { useCallback, useEffect, useState } from 'react'
import { AlertTriangle, CheckCircle2, ExternalLink, RefreshCw, XCircle } from 'lucide-react'
import { api } from '../api'
import { getCopy } from '../i18n'
import type { DoctorReport, Lang } from '../types'

interface DoctorViewProps {
  lang: Lang
  engineOnline: boolean
  currentAnisetteUrl: string
  onAnisetteChanged: () => Promise<void>
}

export function DoctorView({ lang, engineOnline, currentAnisetteUrl, onAnisetteChanged }: DoctorViewProps) {
  const t = getCopy(lang)
  const [report, setReport] = useState<DoctorReport | null>(null)
  const [running, setRunning] = useState(false)
  const [selectingUrl, setSelectingUrl] = useState<string | null>(null)
  const [error, setError] = useState<string | null>(null)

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

  useEffect(() => {
    if (!engineOnline) return
    runCheck()
  }, [runCheck, engineOnline])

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
    </div>
  )
}
