import { useEffect, useRef, useState } from 'react'
import { KeyRound, RefreshCw, Shield, ShieldCheck, Trash2, Upload } from 'lucide-react'
import { api } from '../api'
import { getCopy } from '../i18n'
import type { AppleAccount, CertificateRecord, Lang } from '../types'

interface AccountsCertsViewProps {
  lang: Lang
  engineOnline: boolean
  accounts: AppleAccount[]
  certificates: CertificateRecord[]
  onReload: () => Promise<void>
}

function normalizeSixDigitCode(raw: string): string {
  // Normalize Arabic-Indic (٠-٩) and Extended Persian (۰-۹) digits to ASCII 0-9, strip spaces/dashes, cap at 6
  const ascii = raw
    .replace(/[\u0660-\u0669]/g, (c) => String(c.charCodeAt(0) - 0x0660))
    .replace(/[\u06f0-\u06f9]/g, (c) => String(c.charCodeAt(0) - 0x06f0))
  return ascii.replace(/\D/g, '').slice(0, 6)
}

export function AccountsCertsView({
  lang,
  engineOnline,
  accounts,
  certificates,
  onReload,
}: AccountsCertsViewProps) {
  const t = getCopy(lang)
  const p12InputRef = useRef<HTMLInputElement | null>(null)
  const profInputRef = useRef<HTMLInputElement | null>(null)

  // Apple ID form
  const [email, setEmail] = useState('')
  const [password, setPassword] = useState('')
  const [savePassword, setSavePassword] = useState(true)
  const [loggingIn, setLoggingIn] = useState(false)
  const [loginError, setLoginError] = useState<string | null>(null)

  // 2FA Modal state
  const [challengeId, setChallengeId] = useState<string | null>(null)
  const [twoFaMode, setTwoFaMode] = useState<'trusted_device' | 'sms'>('trusted_device')
  const [trustedPhones, setTrustedPhones] = useState<{ id: number; numberWithDialCode: string }[]>([])
  const [selectedPhoneId, setSelectedPhoneId] = useState<number | null>(null)
  const [twoFaCode, setTwoFaCode] = useState('')
  const [verifying2fa, setVerifying2fa] = useState(false)
  const [resending2fa, setResending2fa] = useState(false)
  const [twoFaInfo, setTwoFaInfo] = useState<string | null>(null)
  const [twoFaError, setTwoFaError] = useState<string | null>(null)

  // Saved account/cert inline action state
  const [syncingId, setSyncingId] = useState<string | null>(null)
  const [deletingIds, setDeletingIds] = useState<Set<string>>(() => new Set())
  const [confirmDeleteAccountId, setConfirmDeleteAccountId] = useState<string | null>(null)
  const [confirmDeleteCertId, setConfirmDeleteCertId] = useState<string | null>(null)
  const [vaultError, setVaultError] = useState<string | null>(null)
  const [certVaultError, setCertVaultError] = useState<string | null>(null)

  // Private Anisette v3 identity state
  const [identity, setIdentity] = useState<{
    provisioned: boolean
    device_id: string | null
    server_url: string
  } | null>(null)
  const [loadingIdentity, setLoadingIdentity] = useState(false)
  const [provisioningV3, setProvisioningV3] = useState(false)

  useEffect(() => {
    if (!engineOnline) return
    setLoadingIdentity(true)
    api
      .anisetteIdentity()
      .then(setIdentity)
      .catch(() => {})
      .finally(() => setLoadingIdentity(false))
  }, [engineOnline])

  // Allow Escape key to dismiss 2FA modal when not actively submitting
  useEffect(() => {
    if (!challengeId) return
    function onKeyDown(ev: KeyboardEvent) {
      if (ev.key === 'Escape' && !verifying2fa) {
        setChallengeId(null)
        setTwoFaCode('')
        setTwoFaError(null)
        setTwoFaInfo(null)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [challengeId, verifying2fa])

  async function handleProvisionV3() {
    setProvisioningV3(true)
    setLoginError(null)
    try {
      const res = await api.provisionAnisette(false)
      setIdentity(res)
    } catch (err) {
      setLoginError(err instanceof Error ? err.message : String(err))
    } finally {
      setProvisioningV3(false)
    }
  }

  // P12 cert form
  const [certName, setCertName] = useState('')
  const [p12Password, setP12Password] = useState('')
  const [p12File, setP12File] = useState<File | null>(null)
  const [profileFile, setProfileFile] = useState<File | null>(null)
  const [importingCert, setImportingCert] = useState(false)
  const [certError, setCertError] = useState<string | null>(null)

  async function handleAppleLogin(e: React.FormEvent) {
    e.preventDefault()
    if (!email.trim() || !password) return
    setLoginError(null)
    setVaultError(null)
    setLoggingIn(true)
    try {
      const res = await api.loginApple(email.trim(), password, savePassword)
      if (res.status === '2fa_required') {
        setTwoFaCode('')
        setTwoFaError(null)
        setTwoFaInfo(null)
        setTwoFaMode(res.auth_mode === 'sms' ? 'sms' : 'trusted_device')
        setTrustedPhones(res.trusted_phones || [])
        setSelectedPhoneId(res.phone_id ?? res.trusted_phones?.[0]?.id ?? null)
        setChallengeId(res.challenge_id)
      } else {
        setEmail('')
        setPassword('')
        if (res.warning) {
          setVaultError(res.warning)
        }
        await onReload()
        api.anisetteIdentity().then(setIdentity).catch(() => {})
      }
    } catch (err) {
      setLoginError(err instanceof Error ? err.message : String(err))
    } finally {
      setLoggingIn(false)
    }
  }

  function handle2faError(err: unknown) {
    const msg = err instanceof Error ? err.message : String(err)
    if (/expired or not found|404/i.test(msg)) {
      setChallengeId(null)
      setTwoFaCode('')
      setTwoFaError(null)
      setTwoFaInfo(null)
      setLoginError(msg)
      return
    }
    setTwoFaError(msg)
  }

  async function handleResend2fa() {
    if (!challengeId) return
    setResending2fa(true)
    setTwoFaError(null)
    setTwoFaInfo(null)
    try {
      await api.resend2fa(challengeId, twoFaMode === 'sms' ? selectedPhoneId : null)
      setTwoFaInfo(twoFaMode === 'sms' ? t.smsSent : t.codeResent)
    } catch (err) {
      handle2faError(err)
    } finally {
      setResending2fa(false)
    }
  }

  async function handleSwitchToSms(phoneId?: number | null) {
    if (!challengeId) return
    setResending2fa(true)
    setTwoFaError(null)
    setTwoFaInfo(null)
    try {
      const res = await api.sendSms2fa(challengeId, phoneId ?? selectedPhoneId)
      setTwoFaMode('sms')
      setTrustedPhones(res.trusted_phones || [])
      setSelectedPhoneId(res.phone_id)
      setTwoFaInfo(t.smsSent)
    } catch (err) {
      handle2faError(err)
    } finally {
      setResending2fa(false)
    }
  }

  async function handleVerify2fa(e: React.FormEvent) {
    e.preventDefault()
    if (!challengeId || !twoFaCode.trim()) return
    setVerifying2fa(true)
    setTwoFaError(null)
    setVaultError(null)
    try {
      const res = await api.verify2fa(challengeId, twoFaCode.trim(), twoFaMode, selectedPhoneId)
      setChallengeId(null)
      setTwoFaCode('')
      setEmail('')
      setPassword('')
      if (res.warning) {
        setVaultError(res.warning)
      }
      await onReload()
      api.anisetteIdentity().then(setIdentity).catch(() => {})
    } catch (err) {
      handle2faError(err)
    } finally {
      setVerifying2fa(false)
    }
  }

  async function handleImportCert(e: React.FormEvent) {
    e.preventDefault()
    if (!p12File || !profileFile) return
    setCertError(null)
    setImportingCert(true)
    try {
      await api.importCertificate(
        certName.trim() || p12File.name.replace(/\.(p12|pfx)$/i, ''),
        p12Password,
        p12File,
        profileFile,
      )
      setCertName('')
      setP12Password('')
      setP12File(null)
      setProfileFile(null)
      if (p12InputRef.current) p12InputRef.current.value = ''
      if (profInputRef.current) profInputRef.current.value = ''
      await onReload()
    } catch (err) {
      setCertError(err instanceof Error ? err.message : String(err))
    } finally {
      setImportingCert(false)
    }
  }

  async function handleSyncAccount(id: string) {
    setSyncingId(id)
    setVaultError(null)
    try {
      const res = await api.syncAccount(id)
      if (res.warning) {
        setVaultError(res.warning)
      }
      await onReload()
    } catch (err) {
      setVaultError(err instanceof Error ? err.message : String(err))
    } finally {
      setSyncingId(null)
    }
  }

  async function handleDeleteAccount(id: string) {
    setDeletingIds((prev) => new Set(prev).add(id))
    setVaultError(null)
    try {
      await api.deleteAccount(id)
      setConfirmDeleteAccountId(null)
      await onReload()
    } catch (err) {
      setVaultError(err instanceof Error ? err.message : String(err))
    } finally {
      setDeletingIds((prev) => {
        const next = new Set(prev)
        next.delete(id)
        return next
      })
    }
  }

  async function handleDeleteCert(id: string) {
    setDeletingIds((prev) => new Set(prev).add(id))
    setCertVaultError(null)
    try {
      await api.deleteCertificate(id)
      setConfirmDeleteCertId(null)
      await onReload()
    } catch (err) {
      setCertVaultError(err instanceof Error ? err.message : String(err))
    } finally {
      setDeletingIds((prev) => {
        const next = new Set(prev)
        next.delete(id)
        return next
      })
    }
  }

  return (
    <div className="sf-enter flex flex-col gap-6">
      <div>
        <h1 className="text-[28px] leading-[1.15] font-medium text-[#ededed]">
          {t.accountsTitle}
        </h1>
        <p className="text-[14px] text-[#a1a1a6] mt-1.5">{t.accountsSubtitle}</p>
      </div>

      <div className="grid grid-cols-1 xl:grid-cols-12 gap-6 items-start">
        {/* Left: Apple ID GrandSlam + Saved Accounts */}
        <div className="xl:col-span-6 flex flex-col gap-4">
          <form onSubmit={handleAppleLogin} className="sf-card p-5 flex flex-col gap-4">
            <div className="flex items-center gap-2 text-[15px] font-medium text-[#ededed]">
              <KeyRound size={16} strokeWidth={1.5} className="text-[#85858b]" />
              <span>{t.addAppleId}</span>
            </div>

            {/* Private Anisette v3 per-PC hardware identity status */}
            <div className="p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-center justify-between gap-3">
              <div className="flex items-start gap-2.5 min-w-0">
                <ShieldCheck
                  size={16}
                  strokeWidth={1.5}
                  className="shrink-0 mt-0.5"
                  style={{ color: identity?.provisioned ? '#4cc38a' : '#e0a243' }}
                />
                <div className="min-w-0">
                  <div className="text-[12px] font-medium text-[#ededed]">
                    {loadingIdentity && !identity
                      ? t.loadingStatus
                      : identity?.provisioned
                        ? t.privateV3Ready
                        : t.privateV3Pending}
                  </div>
                  {identity?.device_id ? (
                    <div className="text-[11px] text-[#85858b] mt-0.5 truncate">
                      <span className="font-mono-tabular inline-block" dir="ltr">
                        ID: {identity.device_id.slice(0, 18)}... · {identity.server_url}
                      </span>
                    </div>
                  ) : identity?.server_url ? (
                    <div className="text-[11px] text-[#85858b] mt-0.5 truncate">
                      <span className="font-mono-tabular inline-block" dir="ltr">
                        {identity.server_url}
                      </span>
                    </div>
                  ) : null}
                </div>
              </div>
              {!loadingIdentity && !identity?.provisioned && (
                <button
                  type="button"
                  disabled={!engineOnline || provisioningV3}
                  onClick={handleProvisionV3}
                  className="sf-btn-secondary h-7 px-2.5 text-[11px] shrink-0 cursor-pointer"
                >
                  {provisioningV3 ? '...' : t.provisionNow}
                </button>
              )}
            </div>

            <div className="text-[12px] text-[#85858b]">{t.secondaryAppleTip}</div>

            <div>
              <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.appleEmail}</label>
              <input
                type="email"
                dir="ltr"
                required
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="name@icloud.com"
                className="sf-input w-full h-9 px-3 text-[13px] font-mono-tabular"
              />
            </div>

            <div>
              <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.applePassword}</label>
              <input
                type="password"
                dir="ltr"
                required
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                placeholder="••••••••••••"
                className="sf-input w-full h-9 px-3 text-[13px]"
              />
            </div>

            <label className="flex items-center gap-2.5 text-[12px] text-[#a1a1a6] cursor-pointer">
              <input
                type="checkbox"
                checked={savePassword}
                onChange={(e) => setSavePassword(e.target.checked)}
                className="accent-[#3b82f6] w-4 h-4"
              />
              <span>{t.saveForRefresh}</span>
            </label>

            {loginError && (
              <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
                {loginError}
              </div>
            )}

            <button
              type="submit"
              disabled={loggingIn}
              className="sf-btn-primary h-9 px-4 text-[13px] cursor-pointer"
            >
              {loggingIn ? '...' : t.signInApple}
            </button>
          </form>

          {/* Saved Accounts list */}
          <div className="sf-card p-5 flex flex-col gap-3">
            <div className="flex items-center justify-between">
              <span className="text-[14px] font-medium text-[#ededed]">{t.savedAccounts}</span>
              <span className="font-mono-tabular text-[12px] text-[#85858b]">{accounts.length}</span>
            </div>

            {vaultError && (
              <div className="p-2.5 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
                {vaultError}
              </div>
            )}

            {accounts.length === 0 ? (
              <div className="text-[13px] text-[#85858b] py-4">{t.noAccountsHint}</div>
            ) : (
              accounts.map((acc) => {
                const pct = Math.min(100, Math.round((acc.app_ids_used / Math.max(1, acc.app_ids_max)) * 100))
                return (
                  <div
                    key={acc.id}
                    className="p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex flex-col gap-2.5"
                  >
                    <div className="flex items-center justify-between gap-2">
                      <div className="min-w-0 text-start">
                        <div className="text-[14px] font-medium text-[#ededed] truncate">
                          <span dir="ltr" className="inline-block">
                            {acc.email}
                          </span>
                        </div>
                        <div className="text-[12px] text-[#85858b] mt-0.5">
                          {acc.account_type === 'developer' ? t.devAccount : t.freeAccount}
                          {acc.team_id ? ` · ${acc.team_id}` : ''}
                        </div>
                      </div>
                      <div className="flex items-center gap-1.5 shrink-0">
                        <button
                          type="button"
                          disabled={syncingId === acc.id || deletingIds.has(acc.id)}
                          onClick={() => handleSyncAccount(acc.id)}
                          className="text-[#85858b] hover:text-[#ededed] transition-colors p-1.5 cursor-pointer"
                          title={t.syncAccount}
                        >
                          <RefreshCw
                            size={14}
                            strokeWidth={1.5}
                            className={syncingId === acc.id ? 'animate-spin' : ''}
                          />
                        </button>
                        {confirmDeleteAccountId === acc.id ? (
                          <div className="flex items-center gap-1">
                            <button
                              type="button"
                              disabled={deletingIds.has(acc.id) || syncingId === acc.id}
                              onClick={() => handleDeleteAccount(acc.id)}
                              className="h-6 px-2 rounded-[6px] bg-[#e5484d]/15 border border-[#e5484d]/35 text-[#e5484d] text-[11px] cursor-pointer"
                            >
                              {deletingIds.has(acc.id) ? '...' : t.confirmDelete}
                            </button>
                            <button
                              type="button"
                              onClick={() => setConfirmDeleteAccountId(null)}
                              className="text-[11px] text-[#85858b] hover:text-[#ededed] px-1 cursor-pointer"
                            >
                              {t.cancel}
                            </button>
                          </div>
                        ) : (
                          <button
                            type="button"
                            disabled={syncingId === acc.id || deletingIds.has(acc.id)}
                            onClick={() => setConfirmDeleteAccountId(acc.id)}
                            className="text-[#85858b] hover:text-[#e5484d] transition-colors p-1.5 cursor-pointer"
                            title={t.deleteBtn}
                          >
                            <Trash2 size={15} strokeWidth={1.5} />
                          </button>
                        )}
                      </div>
                    </div>

                    <div className="flex items-center justify-between text-[12px] text-[#85858b] font-mono-tabular" dir="ltr">
                      <span>App IDs</span>
                      <span>
                        {acc.app_ids_used} / {acc.app_ids_max}
                      </span>
                    </div>
                    <div className="h-1 rounded-full bg-[#232325] overflow-hidden" dir="ltr">
                      <div
                        className="h-full rounded-full"
                        style={{
                          width: `${pct}%`,
                          backgroundColor: pct >= 90 ? '#e5484d' : '#3b82f6',
                        }}
                      />
                    </div>
                  </div>
                )
              })
            )}
          </div>
        </div>

        {/* Right: 1-Year Certificate Vault (.p12 + .mobileprovision) */}
        <div className="xl:col-span-6 flex flex-col gap-4">
          <form onSubmit={handleImportCert} className="sf-card p-5 flex flex-col gap-4">
            <div className="flex items-center gap-2 text-[15px] font-medium text-[#ededed]">
              <Shield size={16} strokeWidth={1.5} className="text-[#85858b]" />
              <span>{t.importCertTitle}</span>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <div>
                <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.certLabel}</label>
                <input
                  type="text"
                  value={certName}
                  onChange={(e) => setCertName(e.target.value)}
                  placeholder="Personal Dev 2026"
                  className="sf-input w-full h-9 px-3 text-[13px]"
                />
              </div>
              <div>
                <label className="block text-[12px] text-[#a1a1a6] mb-1.5">{t.p12Password}</label>
                <input
                  type="password"
                  dir="ltr"
                  value={p12Password}
                  onChange={(e) => setP12Password(e.target.value)}
                  placeholder={t.optionalPlaceholder}
                  className="sf-input w-full h-9 px-3 text-[13px]"
                />
              </div>
            </div>

            <div className="grid grid-cols-1 sm:grid-cols-2 gap-3">
              <label className="p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] hover:border-[rgba(237,237,237,0.16)] focus-within:border-[#3b82f6] transition-colors cursor-pointer flex items-center gap-2.5 text-[13px] text-[#a1a1a6]">
                <Upload size={15} strokeWidth={1.5} className="shrink-0" />
                <span className="truncate" dir={p12File ? 'ltr' : undefined}>
                  {p12File ? p12File.name : t.p12File}
                </span>
                <input
                  ref={p12InputRef}
                  type="file"
                  accept=".p12,.pfx"
                  className="sr-only"
                  onChange={(e) => setP12File(e.target.files?.[0] || null)}
                />
              </label>

              <label className="p-3 rounded-[8px] bg-[#141415] border border-[rgba(237,237,237,0.08)] hover:border-[rgba(237,237,237,0.16)] focus-within:border-[#3b82f6] transition-colors cursor-pointer flex items-center gap-2.5 text-[13px] text-[#a1a1a6]">
                <Upload size={15} strokeWidth={1.5} className="shrink-0" />
                <span className="truncate" dir={profileFile ? 'ltr' : undefined}>
                  {profileFile ? profileFile.name : t.profileFile}
                </span>
                <input
                  ref={profInputRef}
                  type="file"
                  accept=".mobileprovision"
                  className="sr-only"
                  onChange={(e) => setProfileFile(e.target.files?.[0] || null)}
                />
              </label>
            </div>

            {certError && (
              <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
                {certError}
              </div>
            )}

            <button
              type="submit"
              disabled={importingCert || !p12File || !profileFile}
              className="sf-btn-secondary h-9 px-4 text-[13px] cursor-pointer"
            >
              {importingCert ? '...' : t.importCertBtn}
            </button>
          </form>

          {/* Saved Certificates list */}
          <div className="sf-card p-5 flex flex-col gap-3">
            <div className="flex items-center justify-between">
              <span className="text-[14px] font-medium text-[#ededed]">{t.savedCerts}</span>
              <span className="font-mono-tabular text-[12px] text-[#85858b]">
                {certificates.length}
              </span>
            </div>

            {certVaultError && (
              <div className="p-2.5 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
                {certVaultError}
              </div>
            )}

            {certificates.length === 0 ? (
              <div className="text-[13px] text-[#85858b] py-4">{t.noCertsHint}</div>
            ) : (
              certificates.map((c) => (
                <div
                  key={c.id}
                  className="p-3.5 rounded-[10px] bg-[#141415] border border-[rgba(237,237,237,0.08)] flex items-start justify-between gap-3"
                >
                  <div className="min-w-0 text-start">
                    <div className="text-[14px] font-medium text-[#ededed] truncate">{c.name}</div>
                    <div className="text-[12px] text-[#85858b] font-mono-tabular truncate mt-0.5">
                      <span dir="ltr" className="inline-block">
                        {c.common_name || '—'} · {c.team_id || '—'}
                      </span>
                    </div>
                    <div className="flex flex-wrap gap-1.5 mt-2">
                      <span className="sf-keycap" dir="ltr">{c.bundle_id_pattern || '*'}</span>
                      <span className="sf-keycap" dir="ltr">{c.udids.length} UDIDs</span>
                      {c.expires_at && (
                        <span className="sf-keycap" dir="ltr">{c.expires_at.slice(0, 10)}</span>
                      )}
                    </div>
                  </div>
                  {confirmDeleteCertId === c.id ? (
                    <div className="flex items-center gap-1 shrink-0">
                      <button
                        type="button"
                        disabled={deletingIds.has(c.id)}
                        onClick={() => handleDeleteCert(c.id)}
                        className="h-6 px-2 rounded-[6px] bg-[#e5484d]/15 border border-[#e5484d]/35 text-[#e5484d] text-[11px] cursor-pointer"
                      >
                        {deletingIds.has(c.id) ? '...' : t.confirmDelete}
                      </button>
                      <button
                        type="button"
                        onClick={() => setConfirmDeleteCertId(null)}
                        className="text-[11px] text-[#85858b] hover:text-[#ededed] px-1 cursor-pointer"
                      >
                        {t.cancel}
                      </button>
                    </div>
                  ) : (
                    <button
                      type="button"
                      onClick={() => setConfirmDeleteCertId(c.id)}
                      className="text-[#85858b] hover:text-[#e5484d] transition-colors p-1.5 cursor-pointer"
                      title={t.deleteBtn}
                    >
                      <Trash2 size={15} strokeWidth={1.5} />
                    </button>
                  )}
                </div>
              ))
            )}
          </div>
        </div>
      </div>

      {/* 2FA Verification Modal */}
      {challengeId && (
        <div className="fixed inset-0 z-50 bg-black/70 flex items-center justify-center p-4">
          <form
            onSubmit={handleVerify2fa}
            className="sf-card w-full max-w-sm p-6 flex flex-col gap-4"
          >
            <div>
              <div className="text-[16px] font-medium text-[#ededed]">{t.twoFaTitle}</div>
              <div className="text-[13px] text-[#a1a1a6] mt-1">
                {twoFaMode === 'sms' ? t.twoFaSmsDesc : t.twoFaDesc}
              </div>
            </div>
            {twoFaMode === 'sms' && trustedPhones.length > 1 && (
              <select
                value={selectedPhoneId ?? trustedPhones[0].id}
                disabled={resending2fa || verifying2fa}
                onChange={(e) => handleSwitchToSms(Number(e.target.value))}
                dir="ltr"
                className="sf-input h-9 px-3 text-[13px] font-mono-tabular"
              >
                {trustedPhones.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.numberWithDialCode}
                  </option>
                ))}
              </select>
            )}
            <input
              type="text"
              inputMode="numeric"
              autoComplete="one-time-code"
              dir="ltr"
              autoFocus
              disabled={verifying2fa}
              value={twoFaCode}
              onChange={(e) => setTwoFaCode(normalizeSixDigitCode(e.target.value))}
              placeholder={t.twoFaPlaceholder}
              className="sf-input h-11 px-4 text-center text-[20px] tracking-[0.3em] font-mono-tabular"
            />
            {twoFaInfo && (
              <div className="p-2.5 rounded-[8px] bg-[#4cc38a]/10 border border-[#4cc38a]/25 text-[12px] text-[#4cc38a]">
                {twoFaInfo}
              </div>
            )}
            {twoFaError && (
              <div className="p-3 rounded-[8px] bg-[#e5484d]/10 border border-[#e5484d]/25 text-[12px] text-[#e5484d]" dir="ltr">
                {twoFaError}
              </div>
            )}
            <div className="flex flex-wrap items-center justify-between gap-2">
              <div className="flex items-center gap-3">
                <button
                  type="button"
                  disabled={resending2fa || verifying2fa}
                  onClick={handleResend2fa}
                  className="text-[12px] text-[#a1a1a6] hover:text-[#ededed] transition-colors cursor-pointer"
                >
                  {resending2fa ? '...' : t.resendCode}
                </button>
                {twoFaMode !== 'sms' && (
                  <button
                    type="button"
                    disabled={resending2fa || verifying2fa}
                    onClick={() => handleSwitchToSms(null)}
                    className="text-[12px] text-[#3b82f6] hover:underline transition-colors cursor-pointer"
                  >
                    {t.sendSmsCode}
                  </button>
                )}
              </div>
              <div className="flex gap-2">
                <button
                  type="button"
                  disabled={verifying2fa}
                  onClick={() => {
                    setChallengeId(null)
                    setTwoFaCode('')
                    setTwoFaError(null)
                    setTwoFaInfo(null)
                  }}
                  className="sf-btn-secondary h-9 px-4 text-[13px] cursor-pointer"
                >
                  {t.cancel}
                </button>
                <button
                  type="submit"
                  disabled={verifying2fa || twoFaCode.length < 6}
                  className="sf-btn-primary h-9 px-4 text-[13px] cursor-pointer"
                >
                  {verifying2fa ? '...' : t.verifyCode}
                </button>
              </div>
            </div>
          </form>
        </div>
      )}
    </div>
  )
}
