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
                        // Language Card
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.languageLabel)
                                .font(.headline)
                                .foregroundColor(SFTheme.textPrimary)

                            Picker("", selection: $store.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.label).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .sfCard()

                        // Hybrid Routing Preference
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.t("أولوية الاتصال الهجين", "Hybrid Connection Priority"))
                                .font(.headline)
                                .foregroundColor(SFTheme.textPrimary)

                            ForEach(HybridModePreference.allCases) { pref in
                                Button {
                                    store.modePreference = pref
                                    Task { await store.refreshHybridState() }
                                } label: {
                                    HStack {
                                        Image(systemName: store.modePreference == pref ? "checkmark.circle.fill" : "circle")
                                            .foregroundColor(store.modePreference == pref ? SFTheme.cyan : SFTheme.textSecondary)
                                        Text(prefTitle(pref, l10n: l10n))
                                            .font(.subheadline)
                                            .foregroundColor(SFTheme.textPrimary)
                                        Spacer()
                                    }
                                    .padding(11)
                                    .background(SFTheme.surfaceRaised)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .sfCard()

                        // Notifications Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text(l10n.notificationsHeader)
                                .font(.headline)
                                .foregroundColor(SFTheme.textPrimary)

                            Toggle(isOn: $store.notificationsEnabled) {
                                Text(l10n.enableAlertsLabel)
                                    .font(.subheadline)
                                    .foregroundColor(SFTheme.textPrimary)
                            }
                            .tint(SFTheme.cyan)

                            Text(
                                l10n.t(
                                    "يرسل تنبيهاً محلياً قبل انتهاء أي تطبيق مجاني بـ 48 ساعة، 24 ساعة، و 6 ساعات.",
                                    "Schedules local iOS reminders at 48h, 24h, and 6h before any 7-day app expires."
                                )
                            )
                            .font(.caption)
                            .foregroundColor(SFTheme.textSecondary)
                        }
                        .sfCard()

                        // Embedded Rust Engine Diagnostics
                        VStack(alignment: .leading, spacing: 10) {
                            Text(l10n.diagnosticsHeader)
                                .font(.headline)
                                .foregroundColor(SFTheme.textPrimary)

                            diagRow("App Version", "SignForge Mobile v1.1.0")
                            diagRow(
                                "Container Mode",
                                ContainerBridge.isRunningInsideContainer ? "All-in-One Container Active" : "Standalone App"
                            )
                            if ContainerBridge.isRunningInsideContainer {
                                diagRow(
                                    "JIT-less ZSign Cert",
                                    ContainerBridge.hasJitlessCertificate ? "Armed (100% Native Speed)" : "Pending SignForge PC Install"
                                )
                            }
                            diagRow("Rust Core", "\(store.rustVersion?.name ?? "signforge-core") v\(store.rustVersion?.version ?? "1.1.0")")
                            diagRow("TLS / Signer", store.rustVersion?.engine ?? "isideload+idevice-rustls-ring")
                            diagRow("Cached IPAs", "\(store.vaultItems.count)")
                            diagRow("Author", "Mostafa Elzanaty (GPL-3.0)")
                        }
                        .sfCard()

                        // Zero-PC Daily Automation Guide (iOS Shortcuts)
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.2.circlepath")
                                    .foregroundColor(SFTheme.emerald)
                                Text(l10n.t("التجديد التلقائي اليومي بدون كمبيوتر", "Hands-Free Daily Zero-PC Renewal"))
                                    .font(.headline)
                                    .foregroundColor(SFTheme.textPrimary)
                            }
                            Text(
                                l10n.t(
                                    "لتجديد التطبيقات تلقائياً كل يوم بدون تدخل: افتح تطبيق الاختصارات (Shortcuts) -> التحكم التلقائي (Automation) -> وقت محدد يومياً أو عند الشحن -> شغّل اختصار «Renew All SignForge Apps» (أو افتح الرابط signforge://auto-renew).",
                                    "For 100% hands-free daily renewal: Open Apple Shortcuts -> Automation -> Time of Day or Charger -> Run 'Renew All SignForge Apps' (or open signforge://auto-renew)."
                                )
                            )
                            .font(.caption)
                            .foregroundColor(SFTheme.textSecondary)

                            Button {
                                store.addHomeScreenQuickRenewIcon()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "plus.app.fill")
                                    Text(l10n.t("إضافة أيقونة التجديد السريع للشاشة الرئيسية", "Add 1-Tap Renew Icon to Home Screen"))
                                        .font(.caption.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(SFTheme.surfaceRaised)
                                .foregroundColor(SFTheme.cyan)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        .sfCard()
                    }
                    .padding()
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
                .font(.caption)
                .foregroundColor(SFTheme.textSecondary)
            Spacer()
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(SFTheme.textPrimary)
        }
        .padding(.vertical, 3)
    }
}
