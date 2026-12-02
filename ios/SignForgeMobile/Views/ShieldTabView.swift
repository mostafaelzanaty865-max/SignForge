// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

struct ShieldTabView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        connectionRow(l10n: l10n)
                        statsRow(l10n: l10n)
                        actionControls(l10n: l10n)

                        if store.apps.isEmpty {
                            emptyStateCard(l10n: l10n)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(l10n.t("التطبيقات المحمية", "Tracked apps"))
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
                    if ContainerBridge.isRunningInsideContainer {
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
        }
        .navigationViewStyle(.stack)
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
                    l10n.t("غير متصل بمحرك التجديد", "Renewal engine offline"),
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
    private func statsRow(l10n: L10n) -> some View {
        let activeCount = store.apps.count
        let expiringSoon = store.apps.filter { ($0.hoursRemaining ?? 999) <= 48 }.count
        let nextHrs = store.apps.compactMap { $0.hoursRemaining }.min()

        HStack(spacing: 12) {
            statTile(
                label: l10n.statActive,
                value: "\(activeCount)",
                accent: SFTheme.textPrimary
            )
            statTile(
                label: l10n.statExpiring,
                value: "\(expiringSoon)",
                accent: expiringSoon > 0 ? SFTheme.warning : SFTheme.textPrimary
            )
            statTile(
                label: l10n.statNextExpiry,
                value: l10n.formatHoursRemaining(nextHrs),
                accent: SFTheme.textPrimary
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
                        Text(l10n.t("أيقونة للشاشة الرئيسية", "Home icon"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                .buttonStyle(SFSecondaryButtonStyle(height: 40))
            }
        }
    }

    private func emptyStateCard(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(l10n.noAppsTitle)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundColor(SFTheme.textPrimary)
                Text(l10n.noAppsHint)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundColor(SFTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                if ContainerBridge.isRunningInsideContainer {
                    Button {
                        ContainerBridge.returnToContainerLauncher()
                    } label: {
                        Text(l10n.t("فتح الحاوية", "Open Container"))
                    }
                    .buttonStyle(SFPrimaryButtonStyle())

                    Button {
                        store.selectedTab = 3
                    } label: {
                        Text(l10n.t("إعداد الربط", "Setup pairing"))
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 44))
                } else {
                    Button {
                        store.selectedTab = 3
                    } label: {
                        Text(l10n.t("إعداد الربط", "Setup pairing"))
                    }
                    .buttonStyle(SFPrimaryButtonStyle())

                    Button {
                        store.selectedTab = 1
                    } label: {
                        Text(l10n.tabInstall)
                    }
                    .buttonStyle(SFSecondaryButtonStyle(height: 44))
                }
            }
        }
        .sfCard(padding: 20)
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
