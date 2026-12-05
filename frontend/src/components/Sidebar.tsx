import {
  Activity,
  Cpu,
  KeyRound,
  Layers,
  ShieldCheck,
  Smartphone,
  Wifi,
  Usb,
  Zap,
} from 'lucide-react'
import { getCopy } from '../i18n'
import type { DeviceInfo, Lang, NavTab } from '../types'

interface SidebarProps {
  lang: Lang
  activeTab: NavTab
  onSelectTab: (tab: NavTab) => void
  devices: DeviceInfo[]
  engineOnline: boolean
  engineVersion?: string
  expiringCount: number
}

export function Sidebar({
  lang,
  activeTab,
  onSelectTab,
  devices,
  engineOnline,
  engineVersion,
  expiringCount,
}: SidebarProps) {
  const t = getCopy(lang)
  const primaryDevice = devices.find((d) => d.paired) || devices[0] || null

  const workspaceItems: { id: NavTab; label: string; icon: typeof Layers; meta?: string }[] = [
    { id: 'workbench', label: t.navWorkbench, icon: Layers },
    {
      id: 'shield',
      label: t.navShield,
      icon: ShieldCheck,
      meta: expiringCount > 0 ? String(expiringCount) : undefined,
    },
    {
      id: 'repos',
      label: lang === 'ar' ? 'المتجر و JIT' : 'Repos & JIT',
      icon: Zap,
    },
    {
      id: 'devices',
      label: t.navDevices,
      icon: Smartphone,
      meta: devices.length > 0 ? String(devices.length) : undefined,
    },
    { id: 'zeropc', label: t.navZeroPc, icon: Cpu },
  ]

  const systemItems: { id: NavTab; label: string; icon: typeof KeyRound }[] = [
    { id: 'accounts', label: t.navAccounts, icon: KeyRound },
    { id: 'doctor', label: t.navDoctor, icon: Activity },
  ]

  return (
    <aside className="w-64 shrink-0 bg-[#0f0f10] border-e border-[rgba(237,237,237,0.08)] flex flex-col justify-between select-none">
      <div className="p-4">
        {/* Flat geometric brand mark + wordmark */}
        <div className="flex items-center gap-3 px-2 h-10 mb-6">
          <div className="w-7 h-7 rounded-[7px] bg-[#ededed] text-[#0f0f10] flex items-center justify-center shrink-0">
            <svg width="16" height="16" viewBox="0 0 16 16" fill="none" aria-hidden="true">
              <path
                d="M3 4.5L8 2L13 4.5V11.5L8 14L3 11.5V4.5Z"
                stroke="currentColor"
                strokeWidth="1.5"
                strokeLinejoin="round"
              />
              <path d="M8 2V14" stroke="currentColor" strokeWidth="1.5" />
              <path d="M8 8L13 4.5" stroke="currentColor" strokeWidth="1.5" />
            </svg>
          </div>
          <div className="min-w-0">
            <div className="text-[16px] leading-none font-semibold text-[#ededed] tracking-normal">
              SignForge
            </div>
            <div className="text-[12px] leading-4 text-[#85858b] mt-1 truncate">
              {t.brandSubtitle}
            </div>
          </div>
        </div>

        {/* Workspace group */}
        <div className="px-2 mb-2 text-[12px] leading-4 text-[#85858b] font-normal">
          {t.sectionWorkspace}
        </div>
        <nav className="flex flex-col gap-1">
          {workspaceItems.map((item) => {
            const Icon = item.icon
            const isActive = activeTab === item.id
            return (
              <button
                key={item.id}
                type="button"
                data-active={isActive}
                onClick={() => onSelectTab(item.id)}
                className="sf-nav-item w-full flex items-center justify-between px-2.5 text-[14px] text-[#a1a1a6] hover:text-[#ededed] hover:bg-[#19191b] cursor-pointer"
              >
                <span className="flex items-center gap-2.5 min-w-0">
                  <span className="w-5 flex items-center justify-center shrink-0">
                    <Icon
                      size={16}
                      strokeWidth={1.5}
                      className={isActive ? 'text-[#ededed]' : 'text-[#85858b]'}
                    />
                  </span>
                  <span className="truncate font-medium">{item.label}</span>
                </span>
                {item.meta && (
                  <span className="font-mono-tabular text-[12px] text-[#85858b] px-1.5">
                    {item.meta}
                  </span>
                )}
              </button>
            )
          })}
        </nav>

        {/* System group (24px above, 8px below) */}
        <div className="px-2 mt-6 mb-2 text-[12px] leading-4 text-[#85858b] font-normal">
          {t.sectionSystem}
        </div>
        <nav className="flex flex-col gap-1">
          {systemItems.map((item) => {
            const Icon = item.icon
            const isActive = activeTab === item.id
            return (
              <button
                key={item.id}
                type="button"
                data-active={isActive}
                onClick={() => onSelectTab(item.id)}
                className="sf-nav-item w-full flex items-center gap-2.5 px-2.5 text-[14px] text-[#a1a1a6] hover:text-[#ededed] hover:bg-[#19191b] cursor-pointer"
              >
                <span className="w-5 flex items-center justify-center shrink-0">
                  <Icon
                    size={16}
                    strokeWidth={1.5}
                    className={isActive ? 'text-[#ededed]' : 'text-[#85858b]'}
                  />
                </span>
                <span className="truncate font-medium">{item.label}</span>
              </button>
            )
          })}
        </nav>
      </div>

      {/* Bottom hardware & engine telemetry strip */}
      <div className="p-4 border-t border-[rgba(237,237,237,0.08)] flex flex-col gap-3">
        <div className="bg-[#19191b] border border-[rgba(237,237,237,0.08)] rounded-[10px] p-3">
          {primaryDevice ? (
            <div className="flex flex-col gap-1.5">
              <div className="flex items-center justify-between gap-2">
                <div className="flex items-center gap-2 min-w-0">
                  <span
                    className="w-2 h-2 rounded-full shrink-0"
                    style={{ backgroundColor: primaryDevice.paired ? '#4cc38a' : '#e0a243' }}
                  />
                  <span className="text-[13px] font-medium text-[#ededed] truncate" dir="ltr">
                    {primaryDevice.name}
                  </span>
                </div>
                <span className="text-[#85858b] shrink-0">
                  {primaryDevice.connection_type === 'Network' ? (
                    <Wifi size={14} strokeWidth={1.5} />
                  ) : (
                    <Usb size={14} strokeWidth={1.5} />
                  )}
                </span>
              </div>
              <div className="flex items-center justify-between text-[12px] text-[#85858b] font-mono-tabular" dir="ltr">
                <span>
                  {primaryDevice.paired
                    ? `iOS ${primaryDevice.ios_version || '—'}`
                    : t.untrustedLabel}
                </span>
                <span>
                  {primaryDevice.battery_level !== null ? `${primaryDevice.battery_level}%` : primaryDevice.connection_type}
                </span>
              </div>
            </div>
          ) : (
            <div className="flex items-center gap-2 text-[13px] text-[#85858b]">
              <span className="w-2 h-2 rounded-full bg-[#85858b]/40 shrink-0" />
              <span className="truncate">{t.noDeviceConnected}</span>
            </div>
          )}
        </div>

        <div className="flex items-center justify-between px-1 text-[12px] text-[#85858b]">
          <span className="flex items-center gap-2">
            <span
              className="w-1.5 h-1.5 rounded-full"
              style={{ backgroundColor: engineOnline ? '#4cc38a' : '#e5484d' }}
            />
            <span>{engineOnline ? t.engineOnline : t.engineOffline}</span>
          </span>
          <span className="font-mono-tabular" dir="ltr">
            v{engineVersion || '2.1.0'}
          </span>
        </div>
      </div>
    </aside>
  )
}
