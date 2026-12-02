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
                        hybridStatusBanner(l10n: l10n)

                        if let msg = store.bannerMessage {
                            alertBanner(msg, isError: store.bannerIsError)
                        }

                        statsStrip(l10n: l10n)

                        if !store.apps.isEmpty {
                            Button {
                                let gen = UIImpactFeedbackGenerator(style: .medium)
                                gen.impactOccurred()
                                Task { await store.renewAllApps() }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                        .font(.title3)
                                    Text(l10n.renewAll)
                                        .font(.headline)
                                    Spacer()
                                    Text(actionEngineBadge(l10n: l10n))
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(Color.black.opacity(0.22))
                                        .clipShape(Capsule())
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .background(SFTheme.cyan)
                                .foregroundColor(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            .disabled(store.activeMode == .offline)
                            .opacity(store.activeMode == .offline ? 0.45 : 1.0)
                        }

                        // Quick Self-Renew + Home Screen Icon Action Row
                        HStack(spacing: 10) {
                            Button {
                                Task { await store.selfRenewSignForge() }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "sparkles")
                                        .font(.caption.weight(.bold))
                                    Text(l10n.t("تجديد SignForge ذاتياً", "Self-Renew SignForge"))
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(SFTheme.surface)
                                .foregroundColor(SFTheme.violet)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(SFTheme.violet.opacity(0.35), lineWidth: 1)
                                )
                            }

                            Button {
                                store.addHomeScreenQuickRenewIcon()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "plus.app.fill")
                                        .font(.caption.weight(.bold))
                                    Text(l10n.t("أيقونة للشاشة الرئيسية", "Home Screen Icon"))
                                        .font(.caption.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(SFTheme.surface)
                                .foregroundColor(SFTheme.cyan)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(SFTheme.cyan.opacity(0.35), lineWidth: 1)
                                )
                            }
                        }

                        if store.apps.isEmpty {
                            emptyShieldCard(l10n: l10n)
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(store.apps) { app in
                                    ShieldAppCard(app: app, l10n: l10n) {
                                        let gen = UIImpactFeedbackGenerator(style: .light)
                                        gen.impactOccurred()
                                        Task { await store.renewSingleApp(app) }
                                    }
                                }
                            }
                        }
                    }
                    .padding()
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
                            ContainerBridge.returnToContainerLauncher()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "square.grid.2x2.fill")
                                Text(l10n.t("الحاوية", "Container"))
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundColor(SFTheme.cyan)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.refreshHybridState() }
                    } label: {
                        if store.isRefreshingShield {
                            ProgressView().tint(SFTheme.cyan)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .foregroundColor(SFTheme.cyan)
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    @ViewBuilder
    private func hybridStatusBanner(l10n: L10n) -> some View {
        let info: (Color, String, String, String) = {
            switch store.activeMode {
            case .pcCompanion(let pcName, let host):
                return (SFTheme.emerald, "desktopcomputer", l10n.statusPcOnline, "\(pcName) (\(host))")
            case .zeroPcLocalVpn(let devName, let iosVer):
                return (SFTheme.violet, "iphone.radiowaves.left.and.right", l10n.statusZeroPcOnline, "\(devName) • iOS \(iosVer)")
            case .offline:
                return (SFTheme.amber, "bolt.slash.fill", l10n.statusOffline, l10n.t("اضغط هنا لإعداد الربط أو LocalDevVPN", "Tap to configure PC Bridge or LocalDevVPN"))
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
                ZStack {
                    Circle()
                        .fill(info.0.opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: info.1)
                        .foregroundColor(info.0)
                        .font(.system(size: 17, weight: .semibold))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(info.2)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                    Text(info.3)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(SFTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                Circle()
                    .fill(info.0)
                    .frame(width: 9, height: 9)
            }
            .sfCard(padding: 14)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statsStrip(l10n: L10n) -> some View {
        let activeCount = store.apps.count
        let expiringSoon = store.apps.filter { ($0.hoursRemaining ?? 999) <= 48 }.count
        let nextHrs = store.apps.compactMap { $0.hoursRemaining }.min()

        HStack(spacing: 10) {
            statTile(title: l10n.statActive, value: "\(activeCount)", accent: SFTheme.cyan)
            statTile(title: l10n.statExpiring, value: "\(expiringSoon)", accent: expiringSoon > 0 ? SFTheme.amber : SFTheme.emerald)
            statTile(title: l10n.statNextExpiry, value: l10n.formatHoursRemaining(nextHrs), accent: SFTheme.textPrimary)
        }
    }

    private func statTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundColor(SFTheme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(.callout, design: .monospaced).weight(.bold))
                .foregroundColor(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sfCard(padding: 12)
    }

    private func emptyShieldCard(l10n: L10n) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 44))
                .foregroundColor(SFTheme.cyan.opacity(0.85))
            Text(l10n.noAppsTitle)
                .font(.headline)
                .foregroundColor(SFTheme.textPrimary)
            Text(l10n.noAppsHint)
                .font(.subheadline)
                .foregroundColor(SFTheme.textSecondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Button {
                    store.selectedTab = 3
                } label: {
                    Text(l10n.tabPairing)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(SFTheme.cyan)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                }
                Button {
                    store.selectedTab = 1
                } label: {
                    Text(l10n.tabInstall)
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(SFTheme.surfaceRaised)
                        .foregroundColor(SFTheme.textPrimary)
                        .clipShape(Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .sfCard(padding: 24)
    }

    private func alertBanner(_ msg: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundColor(isError ? SFTheme.crimson : SFTheme.emerald)
            Text(msg)
                .font(.caption)
                .foregroundColor(SFTheme.textPrimary)
            Spacer()
            Button {
                store.bannerMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(SFTheme.textSecondary)
            }
        }
        .padding(12)
        .background((isError ? SFTheme.crimson : SFTheme.emerald).opacity(0.14))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func actionEngineBadge(l10n: L10n) -> String {
        switch store.activeMode {
        case .pcCompanion: return l10n.t("عبر Wi-Fi", "PC Wi-Fi")
        case .zeroPcLocalVpn: return "Zero-PC"
        case .offline: return l10n.t("غير متصل", "Offline")
        }
    }
}

private struct ShieldAppCard: View {
    let app: UnifiedShieldApp
    let l10n: L10n
    let onRenew: () -> Void

    var body: some View {
        let color = SFTheme.statusColor(for: app.status)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                appIconView

                VStack(alignment: .leading, spacing: 3) {
                    Text(app.displayName)
                        .font(.headline)
                        .foregroundColor(SFTheme.textPrimary)
                        .lineLimit(1)
                    Text("\(app.bundleId) • v\(app.version)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(SFTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(l10n.formatHoursRemaining(app.hoursRemaining))
                        .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        .foregroundColor(color)
                    Text(badgeLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(color.opacity(0.15))
                        .foregroundColor(color)
                        .clipShape(Capsule())
                }
            }

            // Remaining Lifetime Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(SFTheme.surfaceRaised)
                        .frame(height: 6)
                    Capsule()
                        .fill(color)
                        .frame(
                            width: max(6, geo.size.width * CGFloat(min(max(app.percentRemaining, 0), 100)) / 100.0),
                            height: 6
                        )
                }
            }
            .frame(height: 6)

            HStack {
                HStack(spacing: 6) {
                    Image(systemName: app.canRenewViaPc ? "wifi" : (app.cachedLocalIpaPath != nil ? "internaldrive" : "info.circle"))
                        .font(.caption2)
                    Text(app.sourceLabel)
                        .font(.caption2)
                }
                .foregroundColor(SFTheme.textSecondary)

                Spacer()

                Button(action: onRenew) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                        Text(l10n.renewNow)
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(SFTheme.surfaceRaised)
                    .foregroundColor(SFTheme.cyan)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(SFTheme.cyan.opacity(0.35), lineWidth: 1))
                }
            }
        }
        .sfCard()
    }

    @ViewBuilder
    private var appIconView: some View {
        if let b64 = app.iconB64,
           let data = Data(base64Encoded: b64),
           let uiImg = UIImage(data: data) {
            Image(uiImage: uiImg)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(SFTheme.surfaceRaised)
                    .frame(width: 44, height: 44)
                Image(systemName: "app.badge.checkmark.fill")
                    .font(.title3)
                    .foregroundColor(SFTheme.cyan)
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
