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
                    VStack(spacing: 16) {
                        connectionRow(l10n: l10n)
                        statsRow(l10n: l10n, inContainer: inContainer)

                        if inContainer {
                            containerLaunchpadSection(l10n: l10n)
                        }

                        actionControls(l10n: l10n)

                        if store.apps.isEmpty {
                            emptyStateCard(l10n: l10n)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(l10n.t("التطبيقات المحمية (درع الـ 7 أيام)", "Tracked apps (7-Day Shield)"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(SFTheme.textSecondary)
                                    Spacer()
                                    SFKeycap(text: "\(store.apps.count)")
                                }

                                LazyVStack(spacing: 12) {
                                    ForEach(store.apps) { app in
                                        ShieldAppRow(app: app, l10n: l10n) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            Task { await store.renewSingleApp(app) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .refreshable {
                    await store.refreshHybridState()
                }
            }
            .navigationTitle(l10n.shieldTitle)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if inContainer {
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            ContainerBridge.returnToContainerLauncher()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "square.grid.2x2")
                                    .font(.system(size: 14, weight: .medium))
                                Text(l10n.t("الحاوية", "Container"))
                                    .font(.system(size: 14, weight: .medium))
                            }
                            .foregroundColor(SFTheme.textPrimary)
                        }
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
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Unified Container Apps Launchpad (v1.2.0)

    @ViewBuilder
    private func containerLaunchpadSection(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(l10n.t("تطبيقات الحاوية", "Container apps"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(SFTheme.textPrimary)
                SFKeycap(text: "\(store.containerApps.count)")
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    ContainerBridge.returnToContainerLauncher()
                } label: {
                    Text(l10n.t("واجهة الحاوية", "Container UI"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(SFTheme.textSecondary)
                }
            }

            if store.isScanningContainerApps && store.containerApps.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(SFTheme.textSecondary)
                    Text(l10n.t("جاري فحص تطبيقات الحاوية...", "Scanning Container apps..."))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(SFTheme.textMuted)
                }
                .padding(.vertical, 4)
            } else if store.containerApps.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        l10n.t(
                            "شغّل عدداً لا محدوداً من تطبيقات IPA بأداء الجهاز الكامل 100% واعمل لكل تطبيق أيقونة مباشرة على الشاشة الرئيسية",
                            "Run unlimited .ipa apps at 100% native device performance and pin any of them as a direct Home Screen icon"
                        )
                    )
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button {
                            store.selectedTab = 1
                        } label: {
                            Text(l10n.t("تثبيت IPA في الحاوية", "Install IPA in Container"))
                        }
                        .buttonStyle(SFPrimaryButtonStyle())

                        Button {
                            ContainerBridge.returnToContainerLauncher()
                        } label: {
                            Text(l10n.t("فتح الحاوية", "Open Container"))
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 44))
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(store.containerApps) { app in
                        ContainerAppRow(
                            app: app,
                            l10n: l10n,
                            onLaunch: { store.launchContainerApp(app) },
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
        .sfCard(padding: 16)
    }

    @ViewBuilder
    private func connectionRow(l10n: L10n) -> some View {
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
                    l10n.t("وضع Zero-PC نشط عبر LocalDevVPN", "Zero-PC active via LocalDevVPN"),
                    "\(devName) · iOS \(iosVer)"
                )
            case .offline:
                return (
                    SFTheme.warning,
                    l10n.t("محرك التجديد غير متصل", "Renewal engine offline"),
                    l10n.t("شغّل LocalDevVPN أو اربط كمبيوتر SignForge", "Turn on LocalDevVPN or pair SignForge PC")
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
            HStack(spacing: 12) {
                SFStatusDot(color: info.0)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.1)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                    Text(info.2)
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundColor(SFTheme.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: store.language == .ar ? "chevron.left" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(SFTheme.textMuted)
            }
            .sfCard(padding: 14)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statsRow(l10n: L10n, inContainer: Bool) -> some View {
        let activeCount = store.apps.count
        let expiringSoon = store.apps.filter { ($0.hoursRemaining ?? 999) <= 48 }.count
        let nextHrs = store.apps.compactMap { $0.hoursRemaining }.min()

        HStack(spacing: 12) {
            if inContainer {
                statTile(
                    label: l10n.t("الحاوية", "Container"),
                    value: "\(store.containerApps.count)",
                    accent: SFTheme.textPrimary
                )
            } else {
                statTile(
                    label: l10n.statActive,
                    value: "\(activeCount)",
                    accent: SFTheme.textPrimary
                )
            }
            statTile(
                label: inContainer ? l10n.t("الدرع", "Shield") : l10n.statExpiring,
                value: inContainer ? "\(activeCount)" : "\(expiringSoon)",
                accent: (!inContainer && expiringSoon > 0) ? SFTheme.warning : SFTheme.textPrimary
            )
            statTile(
                label: l10n.statNextExpiry,
                value: l10n.formatHoursRemaining(nextHrs),
                accent: expiringSoon > 0 ? SFTheme.warning : SFTheme.textPrimary
            )
        }
    }

    private func statTile(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(SFTheme.textMuted)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 20, weight: .medium, design: .monospaced))
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sfCard(padding: 14)
    }

    @ViewBuilder
    private func actionControls(l10n: L10n) -> some View {
        VStack(spacing: 8) {
            if !store.apps.isEmpty {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    Task { await store.renewAllApps() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 15, weight: .medium))
                        Text(l10n.renewAll)
                    }
                }
                .buttonStyle(SFPrimaryButtonStyle(isDisabled: store.activeMode == .offline))
                .disabled(store.activeMode == .offline)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await store.selfRenewSignForge() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(SFTheme.textSecondary)
                        Text(l10n.t("تجديد SignForge ذاتياً", "Self-renew app"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))

                Button {
                    store.addHomeScreenQuickRenewIcon()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.square")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(SFTheme.textSecondary)
                        Text(l10n.t("أيقونة التجديد السريع", "Renew icon"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))
            }
        }
    }

    private func emptyStateCard(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.noAppsTitle)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(SFTheme.textPrimary)
                Text(l10n.noAppsHint)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    store.selectedTab = 3
                } label: {
                    Text(l10n.t("إعداد الربط", "Setup pairing"))
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))

                Button {
                    store.selectedTab = 1
                } label: {
                    Text(l10n.tabInstall)
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))
            }
        }
        .sfCard(padding: 16)
    }
}

private struct ContainerAppRow: View {
    let app: ContainerAppItem
    let l10n: L10n
    let onLaunch: () -> Void
    let onHomeIcon: () -> Void
    let onNotify: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let notifsActive = app.fixLocalNotification && app.fixBackgroundTaskIdentifiers

        HStack(spacing: 10) {
            if let data = app.iconData, let img = UIImage(data: data) {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(SFTheme.surfaceRaised)
                        .frame(width: 42, height: 42)
                    Image(systemName: "app")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(SFTheme.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(SFTheme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text("v\(app.version)")
                    if app.totalSizeBytes > 0 {
                        Text("· \(l10n.formatBytes(app.totalSizeBytes))")
                    }
                    if app.isShared {
                        Text("· Shared")
                    }
                }
                .font(.system(size: 11, weight: .regular, design: .monospaced))
                .foregroundColor(SFTheme.textMuted)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: onLaunch) {
                Text(l10n.t("تشغيل", "Open"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(SFTheme.bg)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(SFTheme.textPrimary)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Button(action: onNotify) {
                Image(systemName: notifsActive ? "bell.fill" : "bell")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(notifsActive ? SFTheme.positive : SFTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(SFTheme.surfaceRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(notifsActive ? SFTheme.positive.opacity(0.35) : SFTheme.border, lineWidth: 1)
                    )
            }

            Button(action: onHomeIcon) {
                Image(systemName: "plus.app")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(SFTheme.surfaceRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(SFTheme.border, lineWidth: 1)
                    )
            }

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(SFTheme.textMuted)
                    .frame(width: 26, height: 32)
            }
        }
        .padding(10)
        .background(SFTheme.deepest)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(SFTheme.border, lineWidth: 1)
        )
    }
}

private struct ContainerNotificationsSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let app: ContainerAppItem

    @State private var hooksEnabled: Bool
    @State private var relayUrl: String = ""

    init(app: ContainerAppItem) {
        self.app = app
        self._hooksEnabled = State(initialValue: app.fixLocalNotification || app.fixBackgroundTaskIdentifiers)
    }

    var body: some View {
        let l10n = store.l10n

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // 1. Native Container Local Notifications & iOS 27 Background Tasks
                        VStack(alignment: .leading, spacing: 12) {
                            Toggle(isOn: $hooksEnabled) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(l10n.t("إشعارات الحاوية ومهام الخلفية (iOS 27)", "Container notifications & background tasks"))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Text(l10n.t("يفعّل fixLocalNotification وfixBackgroundTaskIdentifiers لهذا التطبيق داخل الحاوية", "Enables fixLocalNotification & fixBackgroundTaskIdentifiers in LCAppInfo.plist"))
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundColor(SFTheme.textMuted)
                                }
                            }
                            .tint(SFTheme.positive)
                            .onChange(of: hooksEnabled) { newVal in
                                Task { await store.toggleContainerNotifications(for: app, enabled: newVal) }
                            }

                            Button {
                                store.sendTestContainerNotification(for: app)
                            } label: {
                                Text(l10n.t("إرسال إشعار تجريبي (يفتح التطبيق عند الضغط)", "Send test notification (tap to launch app)"))
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 40))
                        }
                        .sfCard()

                        // 2. Smart Push Relay (ntfy.sh / Webhook -> Tap-to-Open Container App)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(l10n.t("جسر الإشعارات الذكي (ntfy / Webhook)", "Smart Notification Relay (ntfy / Webhook)"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            Text(
                                l10n.t(
                                    "اربط قناة ntfy.sh أو خادمك الخاص ليصلك إشعار حقيقي يفتح \(app.displayName) مباشرة عند الضغط عليه",
                                    "Connect an ntfy.sh topic or JSON relay so incoming alerts open \(app.displayName) directly on tap"
                                )
                            )
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)

                            TextField("https://ntfy.sh/my-private-topic", text: $relayUrl)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .font(.system(size: 13, weight: .regular, design: .monospaced))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )

                            Button {
                                Task { await store.saveContainerNotificationRelay(for: app, ntfyUrl: relayUrl) }
                            } label: {
                                Text(l10n.t("حفظ وفحص الإشعارات الآن", "Save & poll relay now"))
                            }
                            .buttonStyle(SFPrimaryButtonStyle())
                        }
                        .sfCard()

                        // 3. Honest Remote APNs Advice for Social / Chat Apps on Free Apple ID
                        VStack(alignment: .leading, spacing: 6) {
                            Text(l10n.t("معلومة مهمة لإشعارات السوشيال شات (بحساب مجاني)", "Remote push tip for Free Apple IDs"))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(SFTheme.textPrimary)

                            Text(
                                l10n.t(
                                    "أبل تمنع إشعارات الخادم الفورية (APNs) على الحسابات المجانية. أفضل حيلة مجانية لتطبيقات مثل Telegram/AyuGram وInstagram وYouTube وX هي تثبيت النسخة الرسمية من App Store وإخفائها في مكتبة التطبيقات لتستلم الإشعارات الفورية، بينما تستخدم النسخة المعدّلة يومياً من أيقونتها على الشاشة الرئيسية.",
                                    "Apple blocks remote APNs tokens on Free Apple IDs. For instant push banners in Telegram/AyuGram, Instagram, YouTube, or X, keep the free App Store app signed in and hidden in App Library for instant notifications while using your Container app from its Home Screen icon."
                                )
                            )
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .sfCard()
                    }
                    .padding(16)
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
            }
        }
        .navigationViewStyle(.stack)
    }
}

private struct ShieldAppRow: View {
    let app: UnifiedShieldApp
    let l10n: L10n
    let onRenew: () -> Void

    var body: some View {
        let color = SFTheme.statusColor(for: app.status)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                appIcon

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.displayName)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(app.bundleId) · v\(app.version)")
                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                        .foregroundColor(SFTheme.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    Text(l10n.formatHoursRemaining(app.hoursRemaining))
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundColor(SFTheme.textPrimary)
                    HStack(spacing: 5) {
                        SFStatusDot(color: color)
                        Text(badgeLabel)
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                    }
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(SFTheme.surfaceRaised)
                        .frame(height: 4)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color)
                        .frame(
                            width: max(4, geo.size.width * CGFloat(min(max(app.percentRemaining, 0), 100)) / 100.0),
                            height: 4
                        )
                }
            }
            .frame(height: 4)

            HStack {
                Text(app.sourceLabel)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundColor(SFTheme.textMuted)

                Spacer()

                Button(action: onRenew) {
                    Text(l10n.renewNow)
                        .font(.system(size: 13, weight: .medium))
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
            }
        }
        .sfCard(padding: 16)
    }

    @ViewBuilder
    private var appIcon: some View {
        if let b64 = app.iconB64,
           let data = Data(base64Encoded: b64),
           let uiImg = UIImage(data: data) {
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(SFTheme.surfaceRaised)
                    .frame(width: 40, height: 40)
                Image(systemName: "app")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(SFTheme.textSecondary)
            }
        }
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
