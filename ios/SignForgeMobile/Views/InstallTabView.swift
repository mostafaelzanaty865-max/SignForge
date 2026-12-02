// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

struct InstallTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showIpaPicker = false
    @State private var chosenEngine: HybridModePreference = .hybridAuto
    @State private var directUrlInput: String = ""

    // Collapsible On-Device IPA Studio & App Cloner state
    @State private var showStudio: Bool = false
    @State private var patchName: String = ""
    @State private var patchBundleId: String = ""
    @State private var patchVersion: String = ""
    @State private var patchMinOs: String = ""
    @State private var patchFileSharing: Bool = false
    @State private var patchRemoveDevices: Bool = false
    @State private var patchStripPlugins: Bool = false
    @State private var patchStripWatch: Bool = false

    var body: some View {
        let l10n = store.l10n
        let inContainer = ContainerBridge.isRunningInsideContainer
        let hasIpa = store.selectedIpaURL != nil

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Step 1: Pick Local IPA or Fetch Direct URL
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(l10n.t("1. اختيار أو تحميل ملف IPA", "1. Select or fetch IPA"))
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                                Spacer()
                                if let url = store.selectedIpaURL {
                                    SFKeycap(text: url.lastPathComponent)
                                }
                            }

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

                            // Direct .ipa URL Downloader
                            HStack(spacing: 8) {
                                TextField(l10n.t("أو الصق رابط .ipa مباشر (https://...)", "Or paste direct .ipa URL (https://...)"), text: $directUrlInput)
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
                                    let target = directUrlInput
                                    directUrlInput = ""
                                    Task { await store.downloadDirectIpaURL(target) }
                                } label: {
                                    Text(l10n.t("تحميل", "Fetch"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.textMuted : SFTheme.bg)
                                        .padding(.horizontal, 14)
                                        .frame(height: 40)
                                        .background(directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.surfaceRaised : SFTheme.textPrimary)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .disabled(store.isDownloadingDirectUrl || directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }

                            if store.isDownloadingDirectUrl {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(l10n.t("جاري تحميل ملف IPA...", "Downloading IPA..."))
                                            .font(.system(size: 12, weight: .regular))
                                            .foregroundColor(SFTheme.textSecondary)
                                        Spacer()
                                        Text("\(Int(store.directDownloadProgress * 100))%")
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .foregroundColor(SFTheme.textPrimary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                                .fill(SFTheme.surfaceRaised)
                                                .frame(height: 4)
                                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                                .fill(SFTheme.textPrimary)
                                                .frame(width: max(6, geo.size.width * CGFloat(store.directDownloadProgress)), height: 4)
                                        }
                                    }
                                    .frame(height: 4)
                                }
                            }
                        }
                        .sfCard()

                        // Live Pure-Rust IPA Inspector + On-Device IPA Studio / App Cloner
                        if hasIpa {
                            ipaInspectorAndStudioCard(l10n: l10n)
                        }

                        // Step 2A (Primary when inside SignForge-AllInOne): 1-Tap Container Install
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
                                        "يعمل بأداء الجهاز الكامل بدون Apple ID ولا VPN ولا كمبيوتر — ويمكنك عمل أيقونة مباشرة له على الشاشة الرئيسية من تبويب الدرع",
                                        "Runs at full native speed with no Apple ID, no VPN, and no PC. Pin it to your Home Screen from the Shield tab"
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

                        // Step 2B: Standalone Sideload (Outside Container)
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
                                        let isSelected = store.selectedIpaURL?.path == item.filePath
                                        HStack(spacing: 12) {
                                            Image(systemName: "doc.zipper")
                                                .font(.system(size: 16, weight: .regular))
                                                .foregroundColor(isSelected ? SFTheme.positive : SFTheme.textSecondary)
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
                                                store.selectIpa(URL(fileURLWithPath: item.filePath))
                                            } label: {
                                                Text(isSelected ? l10n.t("محدد", "Active") : l10n.t("اختيار", "Select"))
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundColor(isSelected ? SFTheme.bg : SFTheme.textPrimary)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 6)
                                                    .background(isSelected ? SFTheme.textPrimary : SFTheme.surfaceRaised)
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
                if store.selectedIpaURL != nil && store.inspectedIpa == nil {
                    Task { await store.inspectSelectedIpa() }
                }
            }
            .onChange(of: store.inspectedIpa) { meta in
                guard let m = meta, m.ok else { return }
                patchName = m.displayName ?? ""
                patchBundleId = m.bundleId ?? ""
                patchVersion = m.version ?? ""
                patchMinOs = m.minimumOsVersion ?? ""
                patchFileSharing = m.fileSharingEnabled
                patchStripPlugins = m.appExtensionsCount > 0
                patchStripWatch = m.hasWatchApp
            }
            .sheet(isPresented: $showIpaPicker) {
                DocumentPicker(allowedTypes: [.signForgeIPA, .zip, .data]) { url in
                    store.handleIncomingURL(url)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Live IPA Inspector + On-Device IPA Studio & App Cloner (v1.2.0)

    @ViewBuilder
    private func ipaInspectorAndStudioCard(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.isInspectingIpa {
                HStack(spacing: 8) {
                    ProgressView().tint(SFTheme.textSecondary)
                    Text(l10n.t("جاري فحص ملف IPA بمحرك Rust...", "Inspecting IPA with pure-Rust engine..."))
                        .font(.system(size: 13, weight: .regular))
                        .foregroundColor(SFTheme.textSecondary)
                }
            } else if let meta = store.inspectedIpa, meta.ok {
                HStack(spacing: 12) {
                    if let b64 = meta.iconB64, let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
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
                            Image(systemName: "shippingbox")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(meta.displayName ?? meta.fileName)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(SFTheme.textPrimary)
                            .lineLimit(1)
                        Text(meta.bundleId ?? "unknown.bundle")
                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                            .foregroundColor(SFTheme.textMuted)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            SFKeycap(text: "v\(meta.version ?? "1.0")")
                            if let arch = meta.architectures.first {
                                SFKeycap(text: arch)
                            }
                            SFKeycap(text: l10n.formatBytes(Int64(meta.fileSizeBytes)))
                            if meta.estimatedAppIdsNeeded > 1 {
                                SFKeycap(text: "\(meta.estimatedAppIdsNeeded) App IDs", color: SFTheme.warning)
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(SFTheme.border)
                    .frame(height: 1)

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showStudio.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(SFTheme.textSecondary)
                        Text(l10n.t("استوديو التعديل والاستنساخ (IPA Studio)", "On-device IPA Studio & App Cloner"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(SFTheme.textPrimary)
                        Spacer()
                        Image(systemName: showStudio ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(SFTheme.textMuted)
                    }
                }
                .buttonStyle(.plain)

                if showStudio {
                    VStack(alignment: .leading, spacing: 10) {
                        studioField(l10n.t("اسم التطبيق", "Display name"), text: $patchName)

                        HStack(spacing: 8) {
                            studioField("Bundle ID", text: $patchBundleId)
                            Button {
                                let base = patchBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !base.isEmpty {
                                    patchBundleId = base.hasSuffix(".clone2") ? "\(base)b" : "\(base).clone2"
                                }
                            } label: {
                                Text(l10n.t("استنساخ", "Clone"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .padding(.horizontal, 10)
                                    .frame(height: 38)
                                    .background(SFTheme.surfaceRaised)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(SFTheme.borderStrong, lineWidth: 1)
                                    )
                            }
                        }

                        HStack(spacing: 8) {
                            studioField(l10n.t("الإصدار", "Version"), text: $patchVersion)
                            studioField(l10n.t("أقل iOS", "Min iOS"), text: $patchMinOs)
                        }

                        Toggle(isOn: $patchFileSharing) {
                            Text(l10n.t("تفعيل مشاركة ملفات التطبيق في Files", "Enable iOS Files document sharing"))
                                .font(.system(size: 13, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                        .tint(SFTheme.positive)

                        Toggle(isOn: $patchStripPlugins) {
                            Text(
                                l10n.t(
                                    "إزالة الإضافات PlugIns (\(meta.appExtensionsCount)) لتوفير App IDs",
                                    "Strip PlugIns extensions (\(meta.appExtensionsCount)) to save App IDs"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                        }
                        .tint(SFTheme.positive)

                        Toggle(isOn: $patchStripWatch) {
                            Text(l10n.t("إزالة تطبيق الساعة Watch", "Strip companion Watch app"))
                                .font(.system(size: 13, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                        .tint(SFTheme.positive)

                        Toggle(isOn: $patchRemoveDevices) {
                            Text(l10n.t("فك قيد الأجهزة المدعومة (UISupportedDevices)", "Remove UISupportedDevices lock"))
                                .font(.system(size: 13, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                        .tint(SFTheme.positive)

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            Task {
                                await store.applyOnDeviceIpaPatch(
                                    displayName: patchName,
                                    bundleId: patchBundleId,
                                    version: patchVersion,
                                    minimumOsVersion: patchMinOs,
                                    enableFileSharing: patchFileSharing,
                                    removeSupportedDevices: patchRemoveDevices,
                                    stripPlugins: patchStripPlugins,
                                    stripWatch: patchStripWatch
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if store.isPatchingIpa {
                                    ProgressView().tint(SFTheme.textPrimary)
                                }
                                Text(store.isPatchingIpa
                                     ? l10n.t("جاري بناء IPA المعدّل...", "Building patched IPA...")
                                     : l10n.t("تطبيق التعديلات وحفظ نسخة جديدة", "Build patched IPA copy"))
                            }
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 40))
                        .disabled(store.isPatchingIpa)
                    }
                    .padding(.top, 4)
                }
            } else if let err = store.inspectedIpa?.error {
                Text(err)
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundColor(SFTheme.warning)
            }
        }
        .sfCard()
    }

    private func studioField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .font(.system(size: 13, weight: .regular, design: .monospaced))
            .foregroundColor(SFTheme.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(SFTheme.deepest)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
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
