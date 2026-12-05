// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

struct SettingsTabView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let l10n = store.l10n
        let inContainer = ContainerBridge.isRunningInsideContainer
        let pcOnline: String? = {
            if case .pcCompanion(_, let host) = store.activeMode { return host }
            return nil
        }()
        let vpnOnline: Bool = {
            if case .zeroPcLocalVpn = store.activeMode { return true }
            return store.localVpnStatus?.ok == true
        }()
        let appleSaved = !store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        SFPageHeader(
                            title: l10n.settingsTitle,
                            subtitle: l10n.t(
                                "فحص صحة النظام وسرعة خوادم Anisette وتخصيص اللغة والتجديد التلقائي",
                                "System Doctor diagnostics, Anisette speed benchmarker, language & automation"
                            )
                        )

                        // 1. On-Device System Doctor (matches Windows DoctorView)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(l10n.t("فحص صحة النظام (System Doctor)", "System Doctor"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                                Spacer()
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    Task {
                                        await store.refreshPairingValidation()
                                        await store.refreshHybridState()
                                    }
                                } label: {
                                    Text(l10n.t("فحص الآن", "Run check"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                        .padding(.horizontal, 12)
                                        .frame(height: 34)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(SFTheme.borderStrong, lineWidth: 1)
                                        )
                                }
                            }

                            VStack(spacing: 12) {
                                doctorRow(
                                    ok: inContainer,
                                    label: l10n.t("حاوية التطبيقات (100% Native)", "Container runtime"),
                                    value: inContainer
                                        ? l10n.t("\(store.containerApps.count) تطبيق", "\(store.containerApps.count) app(s)")
                                        : l10n.t("مستقل", "Standalone")
                                )
                                if inContainer {
                                    SFDivider()
                                    doctorRow(
                                        ok: ContainerBridge.hasJitlessCertificate,
                                        label: l10n.t("شهادة JIT-less ZSign", "JIT-less ZSign cert"),
                                        value: ContainerBridge.hasJitlessCertificate ? l10n.t("مفعّلة", "Armed") : l10n.t("بانتظار التفعيل", "Pending")
                                    )
                                    SFDivider()
                                    doctorRow(
                                        ok: ContainerBridge.isLiveProcessInstalled,
                                        label: l10n.t("تعدد التطبيقات (LiveProcess)", "Multi-App LiveProcess"),
                                        value: ContainerBridge.isLiveProcessInstalled ? l10n.t("جاهز", "Ready") : l10n.t("غير مثبت", "Missing")
                                    )
                                    SFDivider()
                                    doctorRow(
                                        ok: store.activeRelayStreamCount > 0,
                                        label: l10n.t("بث الإشعارات الفوري (SSE)", "Live SSE Relays"),
                                        value: "\(store.activeRelayStreamCount)"
                                    )
                                }
                                SFDivider()
                                doctorRow(
                                    ok: store.pairingValidation?.ok == true,
                                    label: l10n.t("ملف الاقتران", "Pairing file"),
                                    value: store.pairingValidation?.ok == true ? l10n.t("موثّق", "Verified") : l10n.t("غير موجود", "Missing")
                                )
                                SFDivider()
                                doctorRow(
                                    ok: vpnOnline,
                                    label: "LocalDevVPN (\(store.localVpnIp))",
                                    value: vpnOnline ? l10n.t("متصل", "Online") : l10n.t("خامل", "Idle")
                                )
                                SFDivider()
                                doctorRow(
                                    ok: pcOnline != nil,
                                    label: l10n.t("جسر كمبيوتر SignForge", "SignForge PC Bridge"),
                                    value: pcOnline ?? l10n.t("غير متصل", "Offline")
                                )
                                SFDivider()
                                doctorRow(
                                    ok: appleSaved,
                                    label: l10n.t("حساب Apple ID (Keychain)", "Apple ID (Keychain)"),
                                    value: appleSaved ? l10n.t("محفوظ", "Saved") : l10n.t("غير مدخل", "Not set")
                                )
                            }
                        }
                        .sfCard()

                        // 2. Live Anisette v3 Speed Benchmarker
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(l10n.t("قياس سرعة خوادم Anisette v3", "Anisette v3 speed benchmark"))
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Text(URL(string: store.anisetteUrl)?.host ?? store.anisetteUrl)
                                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                                        .foregroundColor(SFTheme.textMuted)
                                }
                                Spacer()
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    Task { await store.benchmarkAnisetteServers() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if store.isBenchmarkingAnisette {
                                            ProgressView().tint(SFTheme.textPrimary)
                                        }
                                        Text(l10n.t("قياس السرعة", "Benchmark"))
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundColor(SFTheme.textPrimary)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .background(SFTheme.surfaceRaised)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(SFTheme.borderStrong, lineWidth: 1)
                                    )
                                }
                                .disabled(store.isBenchmarkingAnisette)
                            }

                            if !store.anisetteProbes.isEmpty {
                                VStack(spacing: 10) {
                                    ForEach(store.anisetteProbes) { probe in
                                        let active = store.anisetteUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                                            .caseInsensitiveCompare(probe.url) == .orderedSame
                                        Button {
                                            store.anisetteUrl = probe.url
                                            store.saveZeroPcSettings()
                                        } label: {
                                            HStack(spacing: 10) {
                                                SFStatusDot(color: probe.online ? SFTheme.positive : SFTheme.negative)
                                                Text(URL(string: probe.url)?.host ?? probe.url)
                                                    .font(.system(size: 13, weight: active ? .medium : .regular, design: .monospaced))
                                                    .foregroundColor(active ? SFTheme.textPrimary : SFTheme.textSecondary)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(probe.online ? "\(probe.latencyMs) ms" : l10n.t("متوقف", "Offline"))
                                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                                    .foregroundColor(probe.online ? SFTheme.positive : SFTheme.negative)
                                            }
                                            .padding(.horizontal, 14)
                                            .frame(height: 46)
                                            .background(active ? SFTheme.surfaceRaised : SFTheme.deepest)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .stroke(active ? SFTheme.cobalt.opacity(0.55) : SFTheme.border, lineWidth: 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                Button {
                                    store.selectFastestAnisetteServer()
                                } label: {
                                    Text(l10n.t("اختيار أسرع خادم تلقائياً", "Use fastest server"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))
                            }
                        }
                        .sfCard()

                        // 3. Language
                        VStack(alignment: .leading, spacing: 14) {
                            Text(l10n.languageLabel)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)

                            Picker("", selection: $store.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.label).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                        }
                        .sfCard()

                        // 4. Hybrid Routing Priority
                        VStack(alignment: .leading, spacing: 14) {
                            Text(l10n.t("أولوية الاتصال الهجين", "Hybrid connection priority"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)

                            VStack(spacing: 10) {
                                ForEach(HybridModePreference.allCases) { pref in
                                    let selected = store.modePreference == pref
                                    Button {
                                        store.modePreference = pref
                                        Task { await store.refreshHybridState() }
                                    } label: {
                                        HStack(spacing: 12) {
                                            SFStatusDot(color: selected ? SFTheme.cobalt : SFTheme.textMuted.opacity(0.4))
                                            Text(prefTitle(pref, l10n: l10n))
                                                .font(.system(size: 14.5, weight: selected ? .medium : .regular))
                                                .foregroundColor(selected ? SFTheme.textPrimary : SFTheme.textSecondary)
                                            Spacer()
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundColor(SFTheme.cobalt)
                                            }
                                        }
                                        .padding(.horizontal, 14)
                                        .frame(height: 46)
                                        .background(selected ? SFTheme.surfaceRaised : SFTheme.deepest)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(selected ? SFTheme.cobalt.opacity(0.5) : SFTheme.border, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .sfCard()

                        // 5. Notifications
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle(isOn: $store.notificationsEnabled) {
                                Text(l10n.enableAlertsLabel)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                            }
                            .tint(SFTheme.cobalt)

                            Text(
                                l10n.t(
                                    "يرسل تنبيهاً محلياً قبل انتهاء أي تطبيق مجاني بـ 48 ساعة و24 ساعة و6 ساعات",
                                    "Schedules local alerts at 48h, 24h, and 6h before any 7-day app expires"
                                )
                            )
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(4)
                        }
                        .sfCard()

                        // 6. Shortcuts Daily Zero-PC Renewal Guide
                        VStack(alignment: .leading, spacing: 14) {
                            Text(l10n.t("التجديد التلقائي اليومي (Shortcuts)", "Daily hands-free renewal (Shortcuts)"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)

                            Text(
                                l10n.t(
                                    "افتح تطبيق الاختصارات (Shortcuts) ← التحكم التلقائي ← وقت محدد يومياً أو عند الشحن ← شغّل LocalDevVPN ثم اختصار «Renew All SignForge Apps» ليتجدّد كل شيء تلقائياً بدون كمبيوتر",
                                    "Open Apple Shortcuts -> Automation -> Time of Day or Charger -> Connect LocalDevVPN then run 'Renew All SignForge Apps'"
                                )
                            )
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(4)

                            Button {
                                store.addHomeScreenQuickRenewIcon()
                            } label: {
                                Text(l10n.t("إضافة أيقونة التجديد للشاشة الرئيسية", "Add quick-renew Home Screen icon"))
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 44))
                        }
                        .sfCard()

                        // 7. Embedded Engine Diagnostics
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.diagnosticsHeader)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)

                            VStack(spacing: 10) {
                                diagRow(l10n.t("الإصدار", "Version"), "SignForge Mobile v\(AppMetadata.appVersion) (\(AppMetadata.buildNumber))")
                                SFDivider()
                                diagRow(
                                    l10n.t("الوضع", "Mode"),
                                    inContainer ? l10n.t("حاوية شاملة (All-in-One)", "All-in-One Container") : l10n.t("مستقل", "Standalone")
                                )
                                if inContainer {
                                    SFDivider()
                                    diagRow(
                                        l10n.t("شهادة JIT-less", "JIT-less ZSign"),
                                        ContainerBridge.hasJitlessCertificate ? l10n.t("مفعّلة", "Armed") : l10n.t("بانتظار التفعيل", "Pending")
                                    )
                                    SFDivider()
                                    diagRow(
                                        l10n.t("تعدد التطبيقات", "LiveProcess Multitask"),
                                        ContainerBridge.isLiveProcessInstalled ? l10n.t("مفعّل", "Armed") : l10n.t("غير متاح", "Unavailable")
                                    )
                                }
                                SFDivider()
                                diagRow(l10n.t("محرك Rust", "Rust Core"), "\(store.rustVersion?.name ?? "signforge-core") v\(store.rustVersion?.version ?? AppMetadata.appVersion)")
                                SFDivider()
                                diagRow(l10n.t("ملفات الخزنة", "Vault IPAs"), "\(store.vaultItems.count)")
                                SFDivider()
                                diagRow(l10n.t("المطوّر", "Author"), "Mostafa Elzanaty (GPL-3.0)")
                            }

                            if store.hasNewerReleaseAvailable, let tag = store.latestReleaseTag {
                                HStack(spacing: 10) {
                                    SFStatusDot(color: SFTheme.positive)
                                    Text(l10n.t("يتوفر إصدار جديد: v\(tag)", "New release available: v\(tag)"))
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(SFTheme.positive)
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    if let urlStr = store.latestReleaseUrl, let url = URL(string: urlStr) {
                                        Button {
                                            UIApplication.shared.open(url)
                                        } label: {
                                            Text(l10n.t("عرض", "View"))
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(SFTheme.deepest)
                                                .padding(.horizontal, 12)
                                                .frame(height: 30)
                                                .background(SFTheme.positive)
                                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        }
                                    }
                                }
                                .padding(12)
                                .background(SFTheme.positive.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.positive.opacity(0.35), lineWidth: 1)
                                )
                            }

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task { await store.checkForSignForgeUpdate() }
                            } label: {
                                HStack(spacing: 8) {
                                    if store.isCheckingUpdate {
                                        ProgressView().tint(SFTheme.textPrimary)
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                            .font(.system(size: 14, weight: .medium))
                                    }
                                    Text(l10n.t("فحص تحديثات SignForge على GitHub", "Check for SignForge updates"))
                                }
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 44))
                            .disabled(store.isCheckingUpdate)
                        }
                        .sfCard()
                    }
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                }
                .sfTopSafeAreaMask()
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
    }

    private func doctorRow(ok: Bool, label: String, value: String) -> some View {
        HStack(spacing: 10) {
            SFStatusDot(color: ok ? SFTheme.positive : SFTheme.textMuted)
            Text(label)
                .font(.system(size: 14, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundColor(ok ? SFTheme.positive : SFTheme.textMuted)
                .lineLimit(1)
        }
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
                .font(.system(size: 13.5, weight: .regular))
                .foregroundColor(SFTheme.textMuted)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .regular, design: .monospaced))
                .foregroundColor(SFTheme.textSecondary)
        }
    }
}
