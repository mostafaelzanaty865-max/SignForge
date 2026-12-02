// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

struct InstallTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showIpaPicker = false
    @State private var chosenEngine: HybridModePreference = .hybridAuto

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // IPA Drop / Picker Card
                        VStack(spacing: 14) {
                            Image(systemName: store.selectedIpaURL == nil ? "doc.badge.plus" : "shippingbox.fill")
                                .font(.system(size: 38))
                                .foregroundColor(SFTheme.cyan)

                            if let url = store.selectedIpaURL {
                                Text(url.lastPathComponent)
                                    .font(.system(.headline, design: .monospaced))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            } else {
                                Text(l10n.pickIpaHint)
                                    .font(.subheadline)
                                    .foregroundColor(SFTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }

                            Button {
                                showIpaPicker = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.fill")
                                    Text(l10n.pickIpaButton)
                                        .font(.subheadline.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(SFTheme.surfaceRaised)
                                .foregroundColor(SFTheme.textPrimary)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(SFTheme.cyan.opacity(0.4), lineWidth: 1)
                                )
                            }
                        }
                        .sfCard(padding: 20)

                        // Engine Picker + Action Button
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.engineSection)
                                .font(.caption.weight(.semibold))
                                .foregroundColor(SFTheme.textSecondary)

                            Picker("", selection: $chosenEngine) {
                                Text(l10n.t("هجين تلقائي", "Hybrid Auto")).tag(HybridModePreference.hybridAuto)
                                Text(l10n.t("كمبيوتر PC", "SignForge PC")).tag(HybridModePreference.pcOnly)
                                Text("Zero-PC").tag(HybridModePreference.zeroPcOnly)
                            }
                            .pickerStyle(.segmented)

                            Text(engineHint(l10n: l10n))
                                .font(.caption)
                                .foregroundColor(SFTheme.textSecondary)

                            Button {
                                let gen = UIImpactFeedbackGenerator(style: .medium)
                                gen.impactOccurred()
                                Task { await store.installSelectedLocalIPA(overrideMode: chosenEngine) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "signature")
                                    Text(l10n.signAndInstall)
                                        .font(.headline)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(store.selectedIpaURL == nil ? SFTheme.surfaceRaised : SFTheme.cyan)
                                .foregroundColor(store.selectedIpaURL == nil ? SFTheme.textSecondary : .black)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .disabled(store.selectedIpaURL == nil)
                        }
                        .sfCard()

                        // Local On-Device IPA Vault
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "internaldrive.fill")
                                    .foregroundColor(SFTheme.cyan)
                                Text(l10n.localVaultTitle)
                                    .font(.headline)
                                    .foregroundColor(SFTheme.textPrimary)
                                Spacer()
                                Text("\(store.vaultItems.count)")
                                    .font(.system(.caption, design: .monospaced).weight(.bold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(SFTheme.surfaceRaised)
                                    .foregroundColor(SFTheme.textSecondary)
                                    .clipShape(Capsule())
                            }

                            if store.vaultItems.isEmpty {
                                Text(l10n.localVaultEmpty)
                                    .font(.caption)
                                    .foregroundColor(SFTheme.textSecondary)
                            } else {
                                ForEach(store.vaultItems) { item in
                                    HStack(spacing: 12) {
                                        Image(systemName: "app.dashed")
                                            .foregroundColor(SFTheme.cyan)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.fileName)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundColor(SFTheme.textPrimary)
                                                .lineLimit(1)
                                            Text(l10n.formatBytes(item.sizeBytes))
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundColor(SFTheme.textSecondary)
                                        }
                                        Spacer()
                                        Button {
                                            store.selectedIpaURL = URL(fileURLWithPath: item.filePath)
                                        } label: {
                                            Text(l10n.t("اختيار", "Select"))
                                                .font(.caption.weight(.semibold))
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(SFTheme.surfaceRaised)
                                                .foregroundColor(SFTheme.cyan)
                                                .clipShape(Capsule())
                                        }
                                        Button {
                                            store.deleteVaultItem(item)
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.caption)
                                                .foregroundColor(SFTheme.crimson)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                        .sfCard()
                    }
                    .padding()
                }
            }
            .navigationTitle(l10n.installTitle)
            .onAppear {
                chosenEngine = store.modePreference
                store.scanLocalIpaVault()
            }
            .sheet(isPresented: $showIpaPicker) {
                DocumentPicker(allowedTypes: [.signForgeIPA, .zip, .data]) { url in
                    store.handleIncomingURL(url)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func engineHint(l10n: L10n) -> String {
        switch chosenEngine {
        case .hybridAuto:
            return l10n.t(
                "يستخدم كمبيوتر SignForge عبر Wi-Fi تلقائياً إذا كان متاحاً، ويتحول فورياً لمحرك Rust الذاتي (Zero-PC) إذا كان الكمبيوتر مغلقاً.",
                "Uses SignForge PC over Wi-Fi when reachable, and seamlessly switches to the embedded Rust Zero-PC engine when your PC is off."
            )
        case .pcOnly:
            return l10n.t(
                "يرفع ملف IPA لكمبيوتر SignForge للتوقيع والتثبيت عبر Wi-Fi بدون الحاجة لأي VPN.",
                "Streams the IPA to SignForge PC for signing and Wi-Fi installation with zero VPN needed."
            )
        case .zeroPcOnly:
            return l10n.t(
                "يوقّع ويثبّت التطبيق بالكامل داخل الآيفون عبر محرك Rust المدمج مع LocalDevVPN (10.7.0.1).",
                "Signs and installs completely on-device using the embedded Rust engine via LocalDevVPN (10.7.0.1)."
            )
        }
    }
}
