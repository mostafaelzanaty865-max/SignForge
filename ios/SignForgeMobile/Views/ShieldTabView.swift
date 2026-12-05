// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

struct ShieldTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var appPendingDelete: ContainerAppItem?
    @State private var appForNotifications: ContainerAppItem?

    var body: some View {
        let l10n = store.l10n
        let inContainer = ContainerBridge.isRunningInsideContainer

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        SFPageHeader(
                            title: l10n.shieldTitle,
                            subtitle: l10n.t(
                                "إدارة تطبيقات الحاوية وتجديد التطبيقات الجانبية قبل انتهاء الـ 7 أيام",
                                "Launch native Container apps and renew 7-day sideloaded apps automatically"
                            )
                        )

                        connectionBanner(l10n: l10n)

                        kpiGrid(l10n: l10n, inContainer: inContainer)

                        if inContainer {
                            containerLaunchpadSection(l10n: l10n)
                        }

                        shieldTrackedSection(l10n: l10n)
                    }
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await store.refreshHybridState()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if inContainer {
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            ContainerBridge.returnToContainerLauncher()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "square.grid.2x2")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(l10n.t("الحاوية", "Container"))
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .foregroundColor(SFTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(SFTheme.surfaceRaised)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(SFTheme.borderStrong, lineWidth: 1)
                            )
                        }
                    } else {
                        Text("SignForge")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(SFTheme.textPrimary)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.refreshHybridState() }
                    } label: {
                        if store.isRefreshingShield {
                            ProgressView().tint(SFTheme.textSecondary)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                                .frame(width: 34, height: 34)
                        }
                    }
                }
            }
            .alert(
                l10n.t("حذف التطبيق من الحاوية؟", "Remove app from Container?"),
                isPresented: Binding(
                    get: { appPendingDelete != nil },
                    set: { if !$0 { appPendingDelete = nil } }
                ),
                presenting: appPendingDelete
            ) { target in
                Button(l10n.t("حذف", "Remove"), role: .destructive) {
                    store.deleteContainerApp(target)
                    appPendingDelete = nil
                }
                Button(l10n.t("إلغاء", "Cancel"), role: .cancel) {
                    appPendingDelete = nil
                }
            } message: { target in
                Text(
                    l10n.t(
                        "سيتم إزالة \(target.displayName) من الحاوية (يمكنك إعادة تثبيته لاحقاً من الخزنة).",
                        "Removes \(target.displayName) from the Container. You can reinstall it anytime from your Vault."
                    )
                )
            }
            .sheet(item: $appForNotifications) { target in
                ContainerNotificationsSheet(app: target)
                    .environmentObject(store)
                    .environment(\.layoutDirection, store.language.layoutDirection)
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Connection Banner

    @ViewBuilder
    private func connectionBanner(l10n: L10n) -> some View {
        let info: (Color, String, String) = {
            switch store.activeMode {
            case .pcCompanion(let pcName, let host):
                return (
                    SFTheme.positive,
                    l10n.t("متصل بكمبيوتر SignForge", "Connected to SignForge PC"),
                    "\(pcName) · \(host)"
                )
            case .zeroPcLocalVpn(let devName, let iosVer):
                return (
                    SFTheme.positive,
                    l10n.t("وضع بدون كمبيوتر نشط (Zero-PC)", "Zero-PC active (LocalDevVPN)"),
                    "\(devName) · iOS \(iosVer)"
                )
            case .offline:
                return (
                    SFTheme.warning,
                    l10n.t("محرك التجديد غير متصل حالياً", "Renewal engine offline"),
                    l10n.t("اضغط للربط بالكمبيوتر أو تفعيل LocalDevVPN", "Tap to pair PC or enable LocalDevVPN")
                )
            }
        }()

        Button {
            if store.activeMode == .offline {
                store.selectedTab = 3
            } else {
                Task { await store.refreshHybridState() }
            }
        } label: {
            HStack(spacing: 14) {
                SFStatusDot(color: info.0, size: 9)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.1)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                    Text(info.2)
                        .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                        .foregroundColor(SFTheme.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(SFTheme.textMuted)
            }
            .sfCard(padding: 18)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Spacious 2-Column KPI Cards (Matches Windows ShieldView)

    @ViewBuilder
    private func kpiGrid(l10n: L10n, inContainer: Bool) -> some View {
        let activeCount = store.apps.count
        let expiringSoon = store.apps.filter { ($0.hoursRemaining ?? 999) <= 48 }.count
        let nextHrs = store.apps.compactMap { $0.hoursRemaining }.min()

        HStack(spacing: 14) {
            kpiCard(
                label: inContainer ? l10n.t("داخل الحاوية", "Container apps") : l10n.statActive,
                value: inContainer ? "\(store.containerApps.count)" : "\(activeCount)",
                accent: SFTheme.textPrimary
            )
            kpiCard(
                label: l10n.statNextExpiry,
                value: l10n.formatHoursRemaining(nextHrs),
                accent: expiringSoon > 0 ? SFTheme.warning : SFTheme.textPrimary
            )
        }
    }

    private func kpiCard(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(.system(size: 13, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sfCard(padding: 18)
    }

    // MARK: - Spacious Container Apps Launchpad

    @ViewBuilder
    private func containerLaunchpadSection(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(l10n.t("تطبيقات الحاوية", "Container apps"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(SFTheme.textPrimary)
                SFKeycap(text: "\(store.containerApps.count)")
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    ContainerBridge.returnToContainerLauncher()
                } label: {
                    Text(l10n.t("فتح الحاوية", "Open Container"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(SFTheme.cobalt)
                }
            }

            // Multi-App Simultaneous Multitask Card (LiveProcess.appex — Spotify + WhatsApp together!)
            multitaskStatusCard(l10n: l10n)

            if store.isScanningContainerApps && store.containerApps.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().tint(SFTheme.textSecondary)
                    Text(l10n.t("جاري تحميل تطبيقات الحاوية...", "Scanning Container apps..."))
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(SFTheme.textMuted)
                }
                .sfCard()
            } else if store.containerApps.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text(
                        l10n.t(
                            "شغّل أي عدد من تطبيقات IPA بأداء الجهاز الكامل 100% واعمل لكل تطبيق أيقونة مباشرة على الشاشة الرئيسية بدون ما يأخذ مكاناً من الـ 3 تطبيقات",
                            "Run unlimited .ipa apps at 100% native performance and pin any of them directly to your Home Screen without using your 3-app limit"
                        )
                    )
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        store.selectedTab = 1
                    } label: {
                        Text(l10n.t("إضافة تطبيق جديد للحاوية", "Install app into Container"))
                    }
                    .buttonStyle(SFPrimaryButtonStyle())
                }
                .sfCard()
            } else {
                VStack(spacing: 14) {
                    ForEach(store.containerApps) { app in
                        ContainerAppCard(
                            app: app,
                            l10n: l10n,
                            liveProcessReady: ContainerBridge.isLiveProcessInstalled,
                            hasLiveRelay: store.hasRelayConfigured(for: app),
                            onLaunch: { store.launchContainerApp(app) },
                            onMultitaskLaunch: { store.launchContainerAppInMultitask(app) },
                            onConvertShared: { Task { await store.convertContainerAppToShared(app) } },
                            onToggleAlwaysMultitask: {
                                let nextMode = app.multitaskMode == 2 ? 0 : 2
                                Task { await store.setContainerAppMultitask(for: app, mode: nextMode) }
                            },
                            onHomeIcon: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                store.addHomeScreenIcon(for: app)
                            },
                            onNotify: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                appForNotifications = app
                            },
                            onDelete: { appPendingDelete = app }
                        )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func multitaskStatusCard(l10n: L10n) -> some View {
        let lpReady = ContainerBridge.isLiveProcessInstalled
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SFStatusDot(color: lpReady ? SFTheme.positive : SFTheme.warning, size: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        lpReady
                            ? l10n.t("تشغيل أكثر من تطبيق معاً (LiveProcess جاهز)", "Simultaneous Multi-App (LiveProcess Ready)")
                            : l10n.t("تعدد التطبيقات في الحاوية (Multitask)", "Container Multi-App Mode")
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(SFTheme.textPrimary)

                    Text(
                        lpReady
                            ? l10n.t(
                                "شغّل تطبيقين أو أكثر معاً في نفس الوقت (مثل أغاني/Spotify + إنستجرام) بدون إغلاق SignForge عبر نوافذ LiveProcess المتعددة",
                                "Run 2+ Container apps at the exact same time (e.g. Music/Spotify + Instagram) without closing SignForge via LiveProcess windows"
                            )
                            : l10n.t(
                                "أعد تثبيت SignForge-AllInOne ليتم توقيع LiveProcess.appex وتفعيل تشغيل أكثر من تطبيق معاً",
                                "Install SignForge-AllInOne signed with LiveProcess.appex to run 2+ Container apps simultaneously"
                            )
                    )
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            if lpReady {
                Toggle(
                    isOn: Binding(
                        get: { store.isGlobalMultitaskEnabled },
                        set: { store.toggleGlobalMultitask($0) }
                    )
                ) {
                    Text(l10n.t("فتح تطبيقات الحاوية بوضع النوافذ المتعددة تلقائياً", "Launch Container apps in Multitask windows by default"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                }
                .tint(SFTheme.cobalt)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    store.openMultiAppStage()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(SFTheme.cobalt)
                        Text(l10n.t("فتح ساحة تعدد التطبيقات (شغّل تطبيقين معاً)", "Open Multi-App Stage (Run 2+ apps together)"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))
            }
        }
        .sfCard(padding: 15)
    }

    // MARK: - Spacious 7-Day Tracked Apps & Renewal Controls

    @ViewBuilder
    private func shieldTrackedSection(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text(l10n.t("التطبيقات المراقَبة (الـ 7 أيام)", "Tracked apps (7-Day Shield)"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(SFTheme.textPrimary)
                SFKeycap(text: "\(store.apps.count)")
                Spacer()
            }

            // Primary renewal controls
            VStack(spacing: 12) {
                if !store.apps.isEmpty {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await store.renewAllApps() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 15, weight: .semibold))
                            Text(l10n.renewAll)
                        }
                    }
                    .buttonStyle(SFPrimaryButtonStyle(isDisabled: store.activeMode == .offline))
                    .disabled(store.activeMode == .offline)
                }

                HStack(spacing: 12) {
                    Button {
                        Task { await store.selfRenewSignForge() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                            Text(l10n.t("تجديد SignForge", "Self-renew"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 44))

                    Button {
                        store.addHomeScreenQuickRenewIcon()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.square")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                            Text(l10n.t("أيقونة تجديد", "Renew icon"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 44))
                }
            }

            if store.apps.isEmpty {
                VStack(alignment: .leading, spacing: 16) {
                    Text(l10n.noAppsTitle)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                    Text(l10n.noAppsHint)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(SFTheme.textSecondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 12) {
                        Button {
                            store.selectedTab = 3
                        } label: {
                            Text(l10n.t("إعداد الربط", "Setup pairing"))
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 44))

                        Button {
                            store.selectedTab = 1
                        } label: {
                            Text(l10n.tabInstall)
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 44))
                    }
                }
                .sfCard()
            } else {
                LazyVStack(spacing: 14) {
                    ForEach(store.apps) { app in
                        ShieldAppCard(
                            app: app,
                            l10n: l10n,
                            isEnablingJit: store.isEnablingJitBundleId == app.bundleId,
                            anyJitBusy: store.isEnablingJitBundleId != nil,
                            isOffline: store.activeMode == .offline,
                            onRenew: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task { await store.renewSingleApp(app) }
                            },
                            onEnableJit: {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await store.enableJitForApp(bundleId: app.bundleId, displayName: app.displayName) }
                            }
                        )
                    }
                }
            }
        }
    }
}

// MARK: - Spacious 2-Row Container App Card (Zero Cramping!)

private struct ContainerAppCard: View {
    let app: ContainerAppItem
    let l10n: L10n
    let liveProcessReady: Bool
    let hasLiveRelay: Bool
    let onLaunch: () -> Void
    let onMultitaskLaunch: () -> Void
    let onConvertShared: () -> Void
    let onToggleAlwaysMultitask: () -> Void
    let onHomeIcon: () -> Void
    let onNotify: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let notifsActive = (app.fixLocalNotification && app.fixBackgroundTaskIdentifiers) || hasLiveRelay

        VStack(alignment: .leading, spacing: 16) {
            // Top Row: Clean Icon + Uncrushed Title + Version/Shared/Multitask Badges + Overflow Menu
            HStack(spacing: 14) {
                if let data = app.iconData, let img = UIImage(data: data) {
                    Image(uiImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(SFTheme.surfaceRaised)
                            .frame(width: 48, height: 48)
                        Image(systemName: "app")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundColor(SFTheme.textSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(app.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)

                    HStack(spacing: 6) {
                        SFKeycap(text: "v\(app.version)")
                        if app.isShared {
                            SFKeycap(text: "Shared", color: SFTheme.cobalt)
                        }
                        if app.multitaskMode == 2 {
                            SFKeycap(text: "Multi", color: SFTheme.positive)
                        }
                        if app.totalSizeBytes > 0 {
                            Text(l10n.formatBytes(app.totalSizeBytes))
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .foregroundColor(SFTheme.textMuted)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    Text(app.bundleId)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundColor(SFTheme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                Menu {
                    if liveProcessReady {
                        Button(action: onMultitaskLaunch) {
                            Label(l10n.t("تشغيل في نافذة متعددة (Multitask)", "Open in Multitask window"), systemImage: "rectangle.on.rectangle")
                        }
                        Button(action: onToggleAlwaysMultitask) {
                            Label(
                                app.multitaskMode == 2
                                    ? l10n.t("إلغاء النوافذ المتعددة الدائمة", "Disable always-Multitask")
                                    : l10n.t("فتح دائماً بنافذة متعددة", "Always launch in Multitask"),
                                systemImage: app.multitaskMode == 2 ? "checkmark.rectangle.stack" : "rectangle.stack"
                            )
                        }
                    }
                    if !app.isShared {
                        Button(action: onConvertShared) {
                            Label(l10n.t("تحويل لتطبيق مشترك (Shared)", "Convert to Shared App"), systemImage: "square.2.layers.3d")
                        }
                    }
                    Button(action: onHomeIcon) {
                        Label(l10n.t("إضافة أيقونة للشاشة الرئيسية", "Add Home Screen icon"), systemImage: "plus.app")
                    }
                    Divider()
                    Button(role: .destructive, action: onDelete) {
                        Label(l10n.t("حذف من الحاوية", "Remove from Container"), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(SFTheme.textMuted)
                        .frame(width: 34, height: 34)
                }
            }

            SFDivider()

            // Bottom Row: Spacious Labeled Action Buttons (Open + Multi/Home + Zero-Delay Alerts)
            HStack(spacing: 10) {
                Button(action: onLaunch) {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(l10n.t("تشغيل", "Open"))
                    }
                }
                .buttonStyle(SFPrimaryButtonStyle(height: 40))

                if liveProcessReady {
                    Button(action: onMultitaskLaunch) {
                        HStack(spacing: 5) {
                            Image(systemName: "rectangle.on.rectangle")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(SFTheme.cobalt)
                            Text(l10n.t("متعدد", "Multi"))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 40))
                } else {
                    Button(action: onHomeIcon) {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.app")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                            Text(l10n.t("للشاشة", "Home"))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 40))
                }

                Button(action: onNotify) {
                    HStack(spacing: 6) {
                        Image(systemName: notifsActive ? "bell.badge.fill" : "bell")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(notifsActive ? SFTheme.positive : SFTheme.textSecondary)
                        Text(l10n.t("إشعارات", "Alerts"))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))
            }
        }
        .sfCard(padding: 18)
    }
}

// MARK: - Spacious Shield App Card (Matches Windows ShieldView 1:1!)

private struct ShieldAppCard: View {
    let app: UnifiedShieldApp
    let l10n: L10n
    let isEnablingJit: Bool
    let anyJitBusy: Bool
    let isOffline: Bool
    let onRenew: () -> Void
    let onEnableJit: () -> Void

    var body: some View {
        let dotColor = SFTheme.statusColor(for: app.status)
        let barColor = SFTheme.barColor(for: app.status)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                appIcon

                VStack(alignment: .leading, spacing: 4) {
                    Text(app.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)

                    HStack(spacing: 6) {
                        SFKeycap(text: "v\(app.version)")
                        Text(app.bundleId)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundColor(SFTheme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(l10n.formatHoursRemaining(app.hoursRemaining))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    HStack(spacing: 5) {
                        SFStatusDot(color: dotColor, size: 7)
                        Text(badgeLabel)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            // Signature SignForge Cobalt Progress Bar (matches Windows desktop!)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(SFTheme.surfaceRaised)
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(barColor)
                        .frame(
                            width: max(6, geo.size.width * CGFloat(min(max(app.percentRemaining, 0), 100)) / 100.0),
                            height: 6
                        )
                }
            }
            .frame(height: 6)

            // v2.0.0: Spacious 2-row footer — zero button truncation on 375pt iPhone 11 Pro / SE!
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SFStatusDot(color: app.cachedLocalIpaPath != nil || app.canRenewViaPc ? SFTheme.positive : SFTheme.textMuted, size: 6)
                    Text(app.sourceLabel)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundColor(SFTheme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if app.cachedLocalIpaPath != nil {
                        SFKeycap(text: l10n.t("في الخزنة", "Vault Ready"), color: SFTheme.positive)
                    }
                }

                if let lastErr = app.lastError, !lastErr.isEmpty {
                    Text(lastErr)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(SFTheme.negative)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Button(action: onEnableJit) {
                        HStack(spacing: 5) {
                            if isEnablingJit {
                                ProgressView().tint(SFTheme.positive).scaleEffect(0.75)
                            } else {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(anyJitBusy ? SFTheme.textMuted : SFTheme.positive)
                            }
                            Text("JIT")
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(anyJitBusy ? SFTheme.textMuted : SFTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(SFTheme.surfaceRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(SFTheme.borderStrong, lineWidth: 1)
                        )
                    }
                    .frame(maxWidth: 108)
                    .disabled(anyJitBusy)

                    Button(action: onRenew) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12.5, weight: .medium))
                            Text(l10n.renewNow)
                                .font(.system(size: 13.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundColor(isOffline ? SFTheme.textMuted : SFTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(SFTheme.surfaceRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(SFTheme.borderStrong, lineWidth: 1)
                        )
                    }
                    .disabled(isOffline)
                }
            }
        }
        .sfCard(padding: 18)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let raw = app.iconB64,
           let data = Self.decodeBase64Image(raw),
           let uiImg = UIImage(data: data) {
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(SFTheme.surfaceRaised)
                    .frame(width: 46, height: 46)
                Image(systemName: "app")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(SFTheme.textSecondary)
            }
        }
    }

    /// Decodes both raw Base64 PNG strings and `data:image/png;base64,...` Data URIs from SignForge PC & Rust core.
    private static func decodeBase64Image(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let payload: String
        if let comma = trimmed.firstIndex(of: ","), trimmed[..<comma].lowercased().contains("base64") {
            payload = String(trimmed[trimmed.index(after: comma)...])
        } else {
            payload = trimmed
        }
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }

    private var badgeLabel: String {
        switch app.status {
        case "healthy": return l10n.healthy
        case "due_soon": return l10n.dueSoon
        case "critical": return l10n.critical
        case "expired": return l10n.expired
        default: return l10n.unknown
        }
    }
}

// MARK: - 3-Tier Zero-Delay Container Notifications Sheet (v1.4.0)

private struct ContainerNotificationsSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let app: ContainerAppItem

    @State private var hooksEnabled: Bool
    @State private var relayUrl: String = ""
    @State private var authToken: String = ""
    @State private var copiedTag: String? = nil
    @State private var ntfyInstalled: Bool = false

    init(app: ContainerAppItem) {
        self.app = app
        self._hooksEnabled = State(initialValue: app.fixLocalNotification && app.fixBackgroundTaskIdentifiers)
    }

    var body: some View {
        let l10n = store.l10n
        let clickURL = ContainerBridge.buildLiveContainerLaunchURL(folderName: app.folderName, dataUUID: app.dataUUID)
        let ntfySubscribeURL = NotificationManager.ntfyAppSubscribeURL(from: relayUrl)
        let webhookSnippet = NotificationManager.buildApnsWebhookSnippet(
            topicURL: relayUrl,
            clickURL: clickURL,
            appName: app.displayName,
            hasToken: !authToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        // Tier 1: Native Local Notification & TweakLoader Hooks
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 8) {
                                SFKeycap(text: "TIER 1", color: SFTheme.positive)
                                Text(l10n.t("إشعارات الحاوية المحلية (Native)", "Native Container Local Hooks"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                            }

                            Toggle(isOn: $hooksEnabled) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(l10n.t("تفعيل خطافات الإشعارات + TweakLoader", "Enable Notification Hooks + TweakLoader"))
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Text(l10n.t("يعيد توجيه إشعارات التطبيق تلقائياً لشهادة SignForge ويفعّل TweakLoader", "Redirects UNUserNotificationCenter cleanly and ensures TweakLoader is active"))
                                        .font(.system(size: 12.5, weight: .regular))
                                        .foregroundColor(SFTheme.textSecondary)
                                }
                            }
                            .tint(SFTheme.cobalt)
                            .onChange(of: hooksEnabled) { newVal in
                                Task { await store.toggleContainerNotifications(for: app, enabled: newVal) }
                            }

                            Button {
                                store.sendTestContainerNotification(for: app)
                            } label: {
                                Text(l10n.t("تجربة إشعار فوري (3 ثوانٍ — يفتح التطبيق عند الضغط)", "Send 3s test alert (tap to launch app)"))
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 44))
                        }
                        .sfCard()

                        // Tier 2: Real-Time Foreground SSE Stream (< 200ms) + Cursor Polling + Keychain Token
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 8) {
                                SFKeycap(text: "TIER 2", color: SFTheme.cobalt)
                                Text(l10n.t("بث فوري بدون تأخير (Live SSE < 200ms)", "Real-Time Live SSE Relay (< 200ms)"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                            }

                            Text(
                                l10n.t(
                                    "اربط قناة ntfy.sh أو خادمك الخاص؛ SignForge يستمع بالبث المباشر (SSE) ويحفظ آخر إشعار بدقة دون فقدان أي رسالة",
                                    "Connect ntfy.sh or your private server — SignForge streams live via SSE with native cursor sync and zero dropped alerts"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(3)

                            TextField("https://ntfy.sh/my-private-topic", text: $relayUrl)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.horizontal, 14)
                                .frame(height: 46)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )

                            SecureField(l10n.t("Bearer Token للقنوات الخاصة (اختياري — يُحفظ في Keychain)", "Private topic Bearer token (optional — Keychain)"), text: $authToken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.system(size: 13.5, weight: .regular, design: .monospaced))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.horizontal, 14)
                                .frame(height: 46)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )

                            Button {
                                Task {
                                    await store.saveContainerNotificationRelay(
                                        for: app,
                                        ntfyUrl: relayUrl,
                                        authToken: authToken
                                    )
                                }
                            } label: {
                                Text(l10n.t("حفظ وتفعيل الاستماع الفوري (SSE)", "Save & activate Live SSE"))
                            }
                            .buttonStyle(SFPrimaryButtonStyle())
                        }
                        .sfCard()

                        // Tier 3: True < 0.5s Locked-Screen APNs Bridge via Official App Store ntfy App
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 8) {
                                SFKeycap(text: "TIER 3", color: SFTheme.positive)
                                Text(l10n.t("إشعارات شاشة القفل الفورية (APNs < 0.5ث)", "Instant Locked-Screen APNs (< 0.5s)"))
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }

                            Text(
                                l10n.t(
                                    "تصل الإشعارات لحظياً والشاشة مقفلة بدون أي استهلاك للبطارية عبر تطبيق ntfy الرسمي من App Store (يحمل شهادة APNs رسمية من أبل) — وعند الضغط على الإشعار يفتح \(app.displayName) داخل الحاوية بضغطة واحدة!",
                                    "Deliver sub-second locked-screen pushes with 0% battery drain via the official App Store ntfy app (real Apple APNs) — tapping the banner jumps directly into \(app.displayName) inside SignForge!"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)

                            if let subUrl = ntfySubscribeURL {
                                Button {
                                    if UIApplication.shared.canOpenURL(subUrl) {
                                        UIApplication.shared.open(subUrl)
                                    } else if let appStore = URL(string: "https://apps.apple.com/app/ntfy/id1625396347") {
                                        UIApplication.shared.open(appStore)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "bolt.horizontal.fill")
                                            .font(.system(size: 13.5, weight: .semibold))
                                        Text(
                                            ntfyInstalled
                                                ? l10n.t("اشترك في القناة داخل تطبيق ntfy (ضغطة واحدة)", "Subscribe in ntfy App (1 tap)")
                                                : l10n.t("تحميل تطبيق ntfy المجاني من App Store", "Get official free ntfy from App Store")
                                        )
                                    }
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))
                            }

                            HStack(spacing: 10) {
                                Button {
                                    UIPasteboard.general.string = clickURL
                                    copiedTag = "click"
                                    store.showBanner(l10n.t("تم نسخ رابط Click لفتح \(app.displayName) مباشرة", "Copied Click deep-link URL"), isError: false)
                                } label: {
                                    Text(copiedTag == "click" ? l10n.t("تم نسخ الرابط", "Copied URL") : l10n.t("نسخ رابط Click", "Copy Click URL"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))

                                Button {
                                    UIPasteboard.general.string = webhookSnippet
                                    copiedTag = "curl"
                                    store.showBanner(l10n.t("تم نسخ أمر Webhook الجاهز للإرسال الفوري", "Copied APNs Webhook curl snippet"), isError: false)
                                } label: {
                                    Text(copiedTag == "curl" ? l10n.t("تم نسخ الأمر", "Copied curl") : l10n.t("نسخ أمر Webhook", "Copy Webhook"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))
                            }
                        }
                        .sfCard()

                        // Companion Tip for Social Chat Apps (WhatsApp / Telegram / Instagram)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(l10n.t("أفضل طريقة مجانية لـ WhatsApp / Telegram / Instagram", "Best zero-delay setup for Chat & Social apps"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            Text(
                                l10n.t(
                                    "تطبيقات المحادثة المشفّرة (مثل واتساب وتليجرام) ترسل إشعاراتها من سيرفراتها مباشرة إلى APNs، وأبل تقفل APNs على الحساب المجاني. الحل الفوري المجاني بدون أي تأخير: أبقِ النسخة الرسمية من App Store مسجّلة ومخفية في مكتبة التطبيقات (App Library) لتستلم الإشعارات في 0.2 ثانية، واستخدم النسخة المعدّلة يومياً من أيقونتها على الشاشة الرئيسية أو في النوافذ المتعددة.",
                                    "Encrypted messengers push directly via Apple APNs, which Free Apple IDs cannot receive when suspended. Keep the free App Store app signed in and hidden in App Library for 0.2s pushes while using your modded Container app daily."
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .sfCard()
                    }
                    .padding(SFTheme.pageMargin)
                }
            }
            .navigationTitle(app.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(l10n.t("تم", "Done")) {
                        dismiss()
                    }
                    .foregroundColor(SFTheme.textPrimary)
                }
            }
            .onAppear {
                relayUrl = store.relayUrl(for: app)
                authToken = store.relayToken(for: app)
                ntfyInstalled = NotificationManager.isNtfyAppInstalled()
            }
        }
        .navigationViewStyle(.stack)
    }
}
