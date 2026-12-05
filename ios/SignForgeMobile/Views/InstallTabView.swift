// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct InstallTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showIpaPicker = false
    @State private var chosenEngine: HybridModePreference = .hybridAuto
    @State private var directUrlInput: String = ""

    // Collapsible On-Device IPA Studio & App Cloner
    @State private var showStudio: Bool = false
    @State private var showTweakPicker: Bool = false
    @State private var stagedTweakPaths: [String] = []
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
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        SFPageHeader(
                            title: l10n.installTitle,
                            subtitle: l10n.t(
                                "اختر ملف IPA أو الصق رابط تحميل مباشر لتثبيته داخل الحاوية بلا حدود أو كتطبيق مستقل",
                                "Pick an .ipa file or paste a direct download URL to install inside Container or standalone"
                            )
                        )

                        // Step 1: Pick Local IPA or Direct Download URL
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(spacing: 10) {
                                SFKeycap(text: "01")
                                Text(l10n.t("اختيار ملف التطبيق", "Select IPA file"))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: 6)
                                if let url = store.selectedIpaURL {
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                        .foregroundColor(SFTheme.positive)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: SFTheme.radiusKeycap, style: .continuous)
                                                .stroke(SFTheme.border, lineWidth: 1)
                                        )
                                }
                            }

                            Button {
                                showIpaPicker = true
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundColor(SFTheme.textSecondary)
                                    Text(l10n.pickIpaButton)
                                }
                            }
                            .buttonStyle(SFSecondaryButtonStyle(height: 48))

                            SFDivider()

                            VStack(alignment: .leading, spacing: 10) {
                                Text(l10n.t("أو تحميل مباشر من رابط", "Or fetch from direct URL"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(SFTheme.textSecondary)

                                HStack(spacing: 10) {
                                    TextField("https://.../app.ipa", text: $directUrlInput)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled(true)
                                        .keyboardType(.URL)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .font(.system(size: 14, weight: .regular, design: .monospaced))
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
                                        let target = directUrlInput
                                        directUrlInput = ""
                                        Task { await store.downloadDirectIpaURL(target) }
                                    } label: {
                                        Text(l10n.t("تحميل", "Fetch"))
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.textMuted : SFTheme.deepest)
                                            .padding(.horizontal, 18)
                                            .frame(height: 46)
                                            .background(directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.surfaceRaised : SFTheme.textPrimary)
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .disabled(store.isDownloadingDirectUrl || directUrlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }

                            if store.isDownloadingDirectUrl {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(l10n.t("جاري تحميل ملف IPA...", "Downloading IPA..."))
                                            .font(.system(size: 13, weight: .regular))
                                            .foregroundColor(SFTheme.textSecondary)
                                        Spacer()
                                        Text("\(Int(store.directDownloadProgress * 100))%")
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            .foregroundColor(SFTheme.textPrimary)
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(SFTheme.surfaceRaised)
                                                .frame(height: 6)
                                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                .fill(SFTheme.cobalt)
                                                .frame(width: max(8, geo.size.width * CGFloat(store.directDownloadProgress)), height: 6)
                                        }
                                    }
                                    .frame(height: 6)
                                }
                            }
                        }
                        .sfCard()

                        // Live Pure-Rust IPA Inspector + On-Device IPA Studio
                        if hasIpa {
                            ipaInspectorAndStudioCard(l10n: l10n)
                        }

                        // Step 2A: Primary 1-Tap Container Install (Recommended)
                        if inContainer {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(spacing: 10) {
                                    SFKeycap(text: "02")
                                    Text(l10n.t("تثبيت داخل الحاوية", "Install inside Container"))
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Spacer()
                                    SFKeycap(text: l10n.t("موصى به", "Recommended"), color: SFTheme.positive)
                                }

                                Text(
                                    l10n.t(
                                        "يعمل بأداء الجهاز الكامل 100% بدون Apple ID ولا VPN ولا كمبيوتر، ولا يستهلك أي مكان من الـ 3 تطبيقات",
                                        "Runs at 100% native speed with no Apple ID, no VPN, and no PC — never uses your 3-app limit"
                                    )
                                )
                                .font(.system(size: 14, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)

                                Button {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    Task { await store.installSelectedLocalIPAIntoContainer() }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "square.grid.2x2")
                                            .font(.system(size: 15, weight: .semibold))
                                        Text(l10n.t("تثبيت داخل الحاوية الآن", "Install into Container"))
                                    }
                                }
                                .buttonStyle(SFPrimaryButtonStyle(isDisabled: !hasIpa))
                                .disabled(!hasIpa)
                            }
                            .sfCard()
                        }

                        // Step 2B: First-Class Standalone Zero-PC Sideload (Outside Container, Directly on Home Screen!)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 8) {
                                SFKeycap(text: inContainer ? "02B" : "02")
                                Text(
                                    inContainer
                                        ? l10n.t("تثبيت خارج الحاوية (بدون كمبيوتر)", "Standalone Install (Outside Container)")
                                        : l10n.t("توقيع وتثبيت التطبيق", "Sign and install")
                                )
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                Spacer(minLength: 4)
                                SFKeycap(text: "Zero-PC", color: SFTheme.cobalt)
                            }

                            Text(
                                l10n.t(
                                    "يثبّت التطبيق مباشرةً على الشاشة الرئيسية للآيفون بدون كمبيوتر عبر LocalDevVPN (يستخدم خانة من الـ 3 تطبيقات ويُحفظ تلقائياً في الخزنة للتجديد كل 7 أيام)",
                                    "Installs directly onto your iPhone Home Screen with zero PC via LocalDevVPN (uses 1 of 3 free slots & auto-saves to Vault for 7-day Zero-PC renewal)"
                                )
                            )
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)

                            Picker("", selection: $chosenEngine) {
                                Text("Zero-PC").tag(HybridModePreference.zeroPcOnly)
                                Text(l10n.t("تلقائي", "Auto")).tag(HybridModePreference.hybridAuto)
                                Text(l10n.t("الكمبيوتر", "PC")).tag(HybridModePreference.pcOnly)
                            }
                            .pickerStyle(.segmented)

                            VStack(spacing: 10) {
                                readinessRow(
                                    ok: store.pairingValidation?.ok == true,
                                    label: l10n.t("ملف الاقتران (.mobiledevicepairing)", "Pairing file"),
                                    detail: store.pairingValidation?.ok == true ? l10n.t("جاهز", "Ready") : l10n.t("مطلوب في الربط", "Set in Pairing")
                                )
                                SFDivider()
                                readinessRow(
                                    ok: !store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty,
                                    label: l10n.t("حساب Apple ID في Keychain", "Apple ID (Keychain)"),
                                    detail: (!store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty)
                                        ? l10n.t("محفوظ", "Saved")
                                        : l10n.t("غير مدخل", "Not set")
                                )
                                SFDivider()
                                readinessRow(
                                    ok: isPcOnline,
                                    label: l10n.t("كمبيوتر SignForge (اختياري)", "SignForge PC Bridge (optional)"),
                                    detail: isPcOnline ? l10n.t("متصل", "Online") : l10n.t("غير متصل (Zero-PC جاهز)", "Offline (Zero-PC ready)")
                                )
                            }
                            .padding(14)
                            .background(SFTheme.deepest)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(SFTheme.border, lineWidth: 1)
                            )

                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await store.installSelectedLocalIPA(overrideMode: chosenEngine) }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "iphone.and.arrow.forward")
                                        .font(.system(size: 15, weight: .semibold))
                                    Text(standaloneInstallButtonLabel(inContainer: inContainer, l10n: l10n))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.82)
                                }
                            }
                            .buttonStyle(SFPrimaryButtonStyle(isDisabled: !hasIpa))
                            .disabled(!hasIpa)
                        }
                        .sfCard()

                        // Local On-Device IPA Vault
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 10) {
                                Text(l10n.localVaultTitle)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(SFTheme.textPrimary)
                                SFKeycap(text: "\(store.vaultItems.count)")
                                Spacer()
                            }

                            if store.vaultItems.isEmpty {
                                Text(l10n.localVaultEmpty)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                                    .lineSpacing(4)
                            } else {
                                VStack(spacing: 12) {
                                    ForEach(store.vaultItems) { item in
                                        let isSelected = store.selectedIpaURL?.path == item.filePath
                                        HStack(spacing: 12) {
                                            Image(systemName: "doc.zipper")
                                                .font(.system(size: 18, weight: .regular))
                                                .foregroundColor(isSelected ? SFTheme.cobalt : SFTheme.textSecondary)
                                                .frame(width: 28)

                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(item.fileName)
                                                    .font(.system(size: 14.5, weight: .medium))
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
                                                    .foregroundColor(isSelected ? SFTheme.deepest : SFTheme.textPrimary)
                                                    .padding(.horizontal, 14)
                                                    .frame(height: 36)
                                                    .background(isSelected ? SFTheme.textPrimary : SFTheme.surfaceRaised)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            }
                                            Button {
                                                store.deleteVaultItem(item)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 15, weight: .regular))
                                                    .foregroundColor(SFTheme.textMuted)
                                                    .frame(width: 34, height: 36)
                                            }
                                        }
                                        .padding(12)
                                        .background(SFTheme.deepest)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(isSelected ? SFTheme.cobalt.opacity(0.45) : SFTheme.border, lineWidth: 1)
                                        )
                                    }
                                }
                            }
                        }
                        .sfCard()
                    }
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if inContainer {
                        Button {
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
                    }
                }
            }
            .onAppear {
                chosenEngine = store.modePreference
                store.scanLocalIpaVault()
                if let m = store.inspectedIpa, m.ok {
                    syncPatchFields(from: m)
                } else if store.selectedIpaURL != nil {
                    Task { await store.inspectSelectedIpa() }
                }
            }
            .onChange(of: store.selectedIpaURL) { _ in
                stagedTweakPaths = []
            }
            .onChange(of: store.inspectedIpa) { meta in
                guard let m = meta, m.ok else { return }
                syncPatchFields(from: m)
            }
            .sheet(isPresented: $showIpaPicker) {
                DocumentPicker(allowedTypes: [.signForgeIPA, .zip, .data]) { url in
                    store.handleIncomingURL(url)
                }
            }
            .sheet(isPresented: $showTweakPicker) {
                DocumentPicker(allowedTypes: [.data, .item]) { url in
                    if let staged = store.stageIncomingTweakFile(url),
                       !stagedTweakPaths.contains(staged.path) {
                        stagedTweakPaths.append(staged.path)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - Spacious IPA Inspector + On-Device IPA Studio

    @ViewBuilder
    private func ipaInspectorAndStudioCard(l10n: L10n) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if store.isInspectingIpa {
                HStack(spacing: 10) {
                    ProgressView().tint(SFTheme.textSecondary)
                    Text(l10n.t("جاري فحص ملف IPA بمحرك Rust...", "Inspecting IPA with pure-Rust engine..."))
                        .font(.system(size: 14, weight: .regular))
                        .foregroundColor(SFTheme.textSecondary)
                }
            } else if let meta = store.inspectedIpa, meta.ok {
                HStack(spacing: 14) {
                    if let b64 = meta.iconB64, let data = Data(base64Encoded: b64), let img = UIImage(data: data) {
                        Image(uiImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(SFTheme.surfaceRaised)
                                .frame(width: 52, height: 52)
                            Image(systemName: "shippingbox")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text(meta.displayName ?? meta.fileName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(SFTheme.textPrimary)
                            .lineLimit(1)
                        Text(meta.bundleId ?? "unknown.bundle")
                            .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                            .foregroundColor(SFTheme.textMuted)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            SFKeycap(text: "v\(meta.version ?? "1.0")")
                            if let arch = meta.architectures.first {
                                SFKeycap(text: arch)
                            }
                            SFKeycap(text: l10n.formatBytes(Int64(meta.fileSizeBytes)))
                        }
                    }
                }

                SFDivider()

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        showStudio.toggle()
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(SFTheme.cobalt)
                        Text(l10n.t("استوديو التعديل والاستنساخ (اختياري)", "IPA Studio & App Cloner (optional)"))
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundColor(SFTheme.textPrimary)
                        Spacer()
                        Image(systemName: showStudio ? "chevron.up" : "chevron.down")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(SFTheme.textMuted)
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)

                if showStudio {
                    VStack(alignment: .leading, spacing: 14) {
                        studioField(l10n.t("اسم التطبيق", "Display name"), text: $patchName, forceLTR: false)

                        HStack(spacing: 10) {
                            studioField("Bundle ID", text: $patchBundleId)
                            Button {
                                let base = patchBundleId.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !base.isEmpty {
                                    patchBundleId = base.hasSuffix(".clone2") ? "\(base)b" : "\(base).clone2"
                                }
                            } label: {
                                Text(l10n.t("استنساخ", "Clone"))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .padding(.horizontal, 14)
                                    .frame(height: 44)
                                    .background(SFTheme.surfaceRaised)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(SFTheme.borderStrong, lineWidth: 1)
                                    )
                            }
                        }

                        HStack(spacing: 10) {
                            studioField(l10n.t("الإصدار", "Version"), text: $patchVersion)
                            studioField(l10n.t("أقل iOS", "Min iOS"), text: $patchMinOs)
                        }

                        VStack(spacing: 12) {
                            Toggle(isOn: $patchFileSharing) {
                                Text(l10n.t("تفعيل مشاركة ملفات التطبيق في Files", "Enable iOS Files document sharing"))
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textSecondary)
                            }
                            .tint(SFTheme.cobalt)

                            Toggle(isOn: $patchStripPlugins) {
                                Text(
                                    l10n.t(
                                        "إزالة الإضافات PlugIns (\(meta.appExtensionsCount))",
                                        "Strip PlugIns extensions (\(meta.appExtensionsCount))"
                                    )
                                )
                                .font(.system(size: 14, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                            }
                            .tint(SFTheme.cobalt)

                            Toggle(isOn: $patchStripWatch) {
                                Text(l10n.t("إزالة تطبيق الساعة Watch", "Strip companion Watch app"))
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textSecondary)
                            }
                            .tint(SFTheme.cobalt)

                            Toggle(isOn: $patchRemoveDevices) {
                                Text(l10n.t("فك قيد الأجهزة المدعومة", "Remove UISupportedDevices lock"))
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textSecondary)
                            }
                            .tint(SFTheme.cobalt)
                        }

                        // v1.5.0: Pure-Rust On-Device Mach-O Tweak Injector (.dylib / .deb)
                        SFDivider()

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(l10n.t("حقن تويكات Mach-O (.dylib / .deb)", "Mach-O Tweak Injector (.dylib / .deb)"))
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(SFTheme.textPrimary)
                                    Text(l10n.t("يفك .deb ويحقن LC_LOAD_DYLIB محلياً بمحرك Rust", "Unpacks .deb & patches LC_LOAD_DYLIB on-device in pure Rust"))
                                        .font(.system(size: 12, weight: .regular))
                                        .foregroundColor(SFTheme.textMuted)
                                }
                                Spacer()
                                Button {
                                    showTweakPicker = true
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 12, weight: .semibold))
                                        Text(l10n.t("إضافة", "Add"))
                                            .font(.system(size: 12.5, weight: .medium))
                                    }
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

                            if !stagedTweakPaths.isEmpty {
                                VStack(spacing: 8) {
                                    ForEach(stagedTweakPaths, id: \.self) { tPath in
                                        HStack(spacing: 8) {
                                            Image(systemName: "puzzlepiece.extension")
                                                .font(.system(size: 13))
                                                .foregroundColor(SFTheme.cobalt)
                                            Text(URL(fileURLWithPath: tPath).lastPathComponent)
                                                .font(.system(size: 12.5, design: .monospaced))
                                                .foregroundColor(SFTheme.textPrimary)
                                                .lineLimit(1)
                                            Spacer()
                                            Button {
                                                stagedTweakPaths.removeAll { $0 == tPath }
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .font(.system(size: 15))
                                                    .foregroundColor(SFTheme.textMuted)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 38)
                                        .background(SFTheme.deepest)
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .stroke(SFTheme.cobalt.opacity(0.35), lineWidth: 1)
                                        )
                                    }
                                }
                            }
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let tweaks = stagedTweakPaths
                            Task {
                                await store.applyOnDeviceIpaPatch(
                                    displayName: patchName,
                                    bundleId: patchBundleId,
                                    version: patchVersion,
                                    minimumOsVersion: patchMinOs,
                                    enableFileSharing: patchFileSharing,
                                    removeSupportedDevices: patchRemoveDevices,
                                    stripPlugins: patchStripPlugins,
                                    stripWatch: patchStripWatch,
                                    injectTweakPaths: tweaks
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if store.isPatchingIpa {
                                    ProgressView().tint(SFTheme.textPrimary)
                                }
                                Text(store.isPatchingIpa
                                     ? l10n.t("جاري بناء النسخة المعدّلة...", "Building patched IPA...")
                                     : l10n.t("تطبيق التعديلات وحفظ نسخة جديدة", "Build patched IPA copy"))
                            }
                        }
                        .buttonStyle(SFSecondaryButtonStyle(height: 46))
                        .disabled(store.isPatchingIpa)
                    }
                    .padding(.top, 4)
                }
            } else if let err = store.inspectedIpa?.error {
                Text(err)
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                    .foregroundColor(SFTheme.warning)
            }
        }
        .sfCard()
    }

    private func syncPatchFields(from m: RustIpaInspectResult) {
        patchName = m.displayName ?? ""
        patchBundleId = m.bundleId ?? ""
        patchVersion = m.version ?? ""
        patchMinOs = m.minimumOsVersion ?? ""
        patchFileSharing = m.fileSharingEnabled
        patchStripPlugins = m.appExtensionsCount > 0
        patchStripWatch = m.hasWatchApp
    }

    private func standaloneInstallButtonLabel(inContainer: Bool, l10n: L10n) -> String {
        guard inContainer else { return l10n.signAndInstall }
        switch chosenEngine {
        case .pcOnly:
            return l10n.t("تثبيت مستقل عبر الكمبيوتر", "Install Standalone via PC")
        case .zeroPcOnly:
            return l10n.t("تثبيت مستقل على الشاشة الرئيسية (Zero-PC)", "Install Standalone on Home Screen (Zero-PC)")
        case .hybridAuto:
            return l10n.t("تثبيت مستقل على الشاشة الرئيسية (تلقائي)", "Install Standalone on Home Screen (Auto)")
        }
    }

    @ViewBuilder
    private func studioField(_ placeholder: String, text: Binding<String>, forceLTR: Bool = true) -> some View {
        let base = TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .font(.system(size: 14, weight: .regular, design: forceLTR ? .monospaced : .default))
            .foregroundColor(SFTheme.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(SFTheme.deepest)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(SFTheme.border, lineWidth: 1)
            )
        if forceLTR {
            base.environment(\.layoutDirection, .leftToRight)
        } else {
            base
        }
    }

    private var isPcOnline: Bool {
        if case .pcCompanion = store.activeMode { return true }
        return false
    }

    private func readinessRow(ok: Bool, label: String, detail: String) -> some View {
        HStack(spacing: 10) {
            SFStatusDot(color: ok ? SFTheme.positive : SFTheme.textMuted)
            Text(label)
                .font(.system(size: 13.5, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(detail)
                .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                .foregroundColor(ok ? SFTheme.positive : SFTheme.textMuted)
        }
    }
}
