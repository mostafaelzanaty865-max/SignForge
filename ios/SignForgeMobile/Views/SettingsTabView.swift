// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SettingsTabView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Language
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.languageLabel)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            Picker("", selection: $store.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.label).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .sfCard()

                        // Hybrid Routing Priority
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.t("أولوية الاتصال الهجين", "Hybrid connection priority"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            VStack(spacing: 8) {
                                ForEach(HybridModePreference.allCases) { pref in
                                    let selected = store.modePreference == pref
                                    Button {
                                        store.modePreference = pref
                                        Task { await store.refreshHybridState() }
                                    } label: {
                                        HStack(spacing: 10) {
                                            SFStatusDot(color: selected ? SFTheme.positive : SFTheme.textMuted.opacity(0.4))
                                            Text(prefTitle(pref, l10n: l10n))
                                                .font(.system(size: 14, weight: .regular))
                                                .foregroundColor(selected ? SFTheme.textPrimary : SFTheme.textSecondary)
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundColor(SFTheme.textPrimary)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 40)
                                        .background(selected ? SFTheme.surfaceRaised : SFTheme.deepest)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(selected ? SFTheme.borderStrong : SFTheme.border, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .sfCard()

                        // Notifications
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(isOn: $store.notificationsEnabled) {
                                Text(l10n.enableAlertsLabel)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                            }
                            .tint(SFTheme.positive)

                            Text(
                                l10n.t(
                                    "يرسل تنبيهاً محلياً قبل انتهاء أي تطبيق مجاني بـ 48 ساعة و24 ساعة و6 ساعات",
                                    "Schedules local alerts at 48h, 24h, and 6h before any 7-day app expires"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                        }
                        .sfCard()

                        // Shortcuts Daily Zero-PC Renewal Guide
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.t("التجديد التلقائي اليومي (Shortcuts)", "Daily hands-free renewal (Shortcuts)"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            Text(
                                l10n.t(
                                    "افتح تطبيق الاختصارات (Shortcuts) ← التحكم التلقائي ← وقت محدد يومياً أو عند الشحن ← أضف اختصار «Renew All SignForge Apps» أو الرابط signforge://auto-renew",
                                    "Open Apple Shortcuts -> Automation -> Time of Day or Charger -> Run 'Renew All SignForge Apps' or open signforge://auto-renew"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)

                            Button {
                                store.addHomeScreenQuickRenewIcon()
                            } label: {
                                Text(l10n.t("إضافة أيقونة التجديد للشاشة الرئيسية", "Add quick-renew Home Screen icon"))
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 40))
                        }
                        .sfCard()

                        // Embedded Engine Diagnostics
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l10n.diagnosticsHeader)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.bottom, 4)

                            diagRow("Version", "SignForge Mobile v1.1.1")
                            diagRow("Mode", ContainerBridge.isRunningInsideContainer ? "All-in-One Container" : "Standalone")
                            if ContainerBridge.isRunningInsideContainer {
                                diagRow("JIT-less ZSign", ContainerBridge.hasJitlessCertificate ? "Armed" : "Pending")
                            }
                            diagRow("Rust Core", "\(store.rustVersion?.name ?? "signforge-core") v\(store.rustVersion?.version ?? "1.1.0")")
                            diagRow("TLS / Signer", store.rustVersion?.engine ?? "isideload+idevice-rustls-ring")
                            diagRow("Vault IPAs", "\(store.vaultItems.count)")
                            diagRow("Author", "Mostafa Elzanaty (GPL-3.0)")
                        }
                        .sfCard()
                    }
                    .padding(16)
                }
            }
            .navigationTitle(l10n.settingsTitle)
        }
        .navigationViewStyle(.stack)
    }

    private func prefTitle(_ pref: HybridModePreference, l10n: L10n) -> String {
        switch pref {
        case .hybridAuto: return l10n.modeHybridAuto
        case .pcOnly: return l10n.modePcOnly
        case .zeroPcOnly: return l10n.modeZeroPcOnly
        }
    }

    private func diagRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(SFTheme.textMuted)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundColor(SFTheme.textSecondary)
        }
        .padding(.vertical, 3)
    }
}
