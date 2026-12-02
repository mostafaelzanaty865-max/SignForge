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
        let inContainer = ContainerBridge.isRunningInsideContainer
        let hasIpa = store.selectedIpaURL != nil

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Step 1: Pick IPA
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(l10n.t("1. اختيار ملف التطبيق", "1. Select IPA file"))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                                Spacer()
                                if let url = store.selectedIpaURL {
                                    SFKeycap(text: url.lastPathComponent)
                                }
                            }

                            Text(
                                store.selectedIpaURL == nil
                                    ? l10n.t("اختر أي ملف .ipa من تطبيق الملفات أو من خزنتك المحفوظة بالأسفل", "Choose any .ipa from iOS Files or from your cached vault below")
                                    : l10n.t("الملف جاهز — اختر طريقة التثبيت المناسبة أدناه", "File selected — choose how to install below")
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)

                            Button {
                                showIpaPicker = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundColor(SFTheme.textSecondary)
                                    Text(l10n.pickIpaButton)
                                }
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 44))
                        }
                        .sfCard()

                        // Step 2A (Primary when inside SignForge-AllInOne): 1-Tap Container Install (0 Apple IDs, 0 VPN, 100% speed)
                        if inContainer {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text(l10n.t("2. تثبيت داخل الحاوية (موصى به)", "2. Install inside Container (Recommended)"))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Spacer()
                                    SFKeycap(text: l10n.t("بلا حدود · 100%", "Unlimited · Native"), color: SFTheme.positive)
                                }

                                Text(
                                    l10n.t(
                                        "يعمل بأداء الجهاز الكامل بدون Apple ID ولا VPN ولا كمبيوتر — ويمكنك بعدها عمل أيقونة مباشرة له على الشاشة الرئيسية",
                                        "Runs at full native speed with no Apple ID, no VPN, and no PC. Long-press in Container to add a Home Screen icon"
                                    )
                                )
                                .font(.system(size: 13, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)

                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    store.installSelectedLocalIPAIntoContainer()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "square.grid.2x2")
                                            .font(.system(size: 15, weight: .medium))
                                        Text(l10n.t("تثبيت داخل الحاوية الآن", "Install into Container"))
                                    }
                                }
                                .buttonStyle(SFPrimaryButtonStyle(isDisabled: !hasIpa))
                                .disabled(!hasIpa)
                            }
                            .sfCard()
                        }

                        // Step 2B: Standalone Sideload (Outside Container — via PC Companion OR Zero-PC Rust Engine)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(
                                inContainer
                                    ? l10n.t("أو توقيع كتطبيق مستقل (خارج الحاوية)", "Or sign as standalone app (outside Container)")
                                    : l10n.t("2. توقيع وتثبيت التطبيق", "2. Sign and install")
                            )
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(SFTheme.textPrimary)

                            Picker("", selection: $chosenEngine) {
                                Text(l10n.t("تلقائي", "Auto")).tag(HybridModePreference.hybridAuto)
                                Text(l10n.t("الكمبيوتر", "PC")).tag(HybridModePreference.pcOnly)
                                Text("Zero-PC").tag(HybridModePreference.zeroPcOnly)
                            }
                            .pickerStyle(.segmented)

                            // Clear live prerequisite status so the user ALWAYS understands what is ready before tapping
                            VStack(spacing: 6) {
                                readinessRow(
                                    ok: isPcOnline,
                                    label: l10n.t("كمبيوتر SignForge (بدون VPN)", "SignForge PC Bridge (no VPN)"),
                                    detail: isPcOnline ? l10n.t("متصل", "Online") : l10n.t("غير متصل", "Offline")
                                )
                                readinessRow(
                                    ok: store.pairingValidation?.ok == true,
                                    label: l10n.t("ملف الاقتران (.mobiledevicepairing)", "Pairing file (.mobiledevicepairing)"),
                                    detail: store.pairingValidation?.ok == true ? l10n.t("جاهز", "Ready") : l10n.t("مطلوب في الربط", "Set in Pairing")
                                )
                                readinessRow(
                                    ok: !store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty,
                                    label: l10n.t("حساب Apple ID في Keychain (لـ Zero-PC)", "Apple ID in Keychain (for Zero-PC)"),
                                    detail: (!store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty)
                                        ? l10n.t("محفوظ", "Saved")
                                        : l10n.t("غير مدخل", "Not set")
                                )
                            }
                            .padding(12)
                            .background(SFTheme.deepest)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(SFTheme.border, lineWidth: 1)
                            )

                            if inContainer {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    Task { await store.installSelectedLocalIPA(overrideMode: chosenEngine) }
                                } label: {
                                    Text(l10n.t("توقيع وتثبيت مستقل", "Sign & install standalone"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))
                                .disabled(!hasIpa)
                                .opacity(hasIpa ? 1.0 : 0.45)
                            } else {
                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    Task { await store.installSelectedLocalIPA(overrideMode: chosenEngine) }
                                } label: {
                                    Text(l10n.signAndInstall)
                                }
                                .buttonStyle(SFPrimaryButtonStyle(isDisabled: !hasIpa))
                                .disabled(!hasIpa)
                            }
                        }
                        .sfCard()

                        // Step 3: Local On-Device IPA Vault
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(l10n.localVaultTitle)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                                Spacer()
                                SFKeycap(text: "\(store.vaultItems.count)")
                            }

                            if store.vaultItems.isEmpty {
                                Text(l10n.localVaultEmpty)
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(store.vaultItems) { item in
                                        HStack(spacing: 12) {
                                            Image(systemName: "doc.zipper")
                                                .font(.system(size: 16, weight: .regular))
                                                .foregroundColor(SFTheme.textSecondary)
                                                .frame(width: 24)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.fileName)
                                                    .font(.system(size: 14, weight: .medium))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text(l10n.formatBytes(item.sizeBytes))
                                                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                                                    .foregroundColor(SFTheme.textMuted)
                                            }
                                            Spacer(minLength: 8)
                                            Button {
                                                store.selectedIpaURL = URL(fileURLWithPath: item.filePath)
                                            } label: {
                                                Text(l10n.t("اختيار", "Select"))
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 6)
                                                    .background(SFTheme.surfaceRaised)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            }
                                            Button {
                                                store.deleteVaultItem(item)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 14, weight: .regular))
                                                    .foregroundColor(SFTheme.textMuted)
                                                    .frame(width: 32, height: 32)
                                            }
                                        }
                                        .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                        .sfCard()
                    }
                    .padding(16)
                }
            }
            .navigationTitle(l10n.installTitle)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if inContainer {
                        Button {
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
            }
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

    private var isPcOnline: Bool {
        if case .pcCompanion = store.activeMode { return true }
        return false
    }

    private func readinessRow(ok: Bool, label: String, detail: String) -> some View {
        HStack(spacing: 8) {
            SFStatusDot(color: ok ? SFTheme.positive : SFTheme.textMuted)
            Text(label)
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(detail)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundColor(ok ? SFTheme.positive : SFTheme.textMuted)
        }
    }
}
