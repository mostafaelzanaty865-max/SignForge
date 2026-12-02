// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct PairingTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showQRScanner = false
    @State private var showPairingPicker = false
    @State private var manualPairingUri: String = ""

    var body: some View {
        let l10n = store.l10n
        let pcConnected: Bool = {
            if case .pcCompanion = store.activeMode { return true }
            return false
        }()
        let appleSaved = !store.appleIdEmail.isEmpty && !store.appleIdPassword.isEmpty

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Section 1: PC Companion Bridge (Zero VPN)
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(
                                step: "01",
                                title: l10n.t("كمبيوتر SignForge (بدون VPN)", "SignForge PC Bridge (no VPN)"),
                                ready: pcConnected,
                                statusText: pcConnected ? l10n.t("متصل", "Online") : l10n.t("غير متصل", "Offline")
                            )

                            Button {
                                showQRScanner = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "qrcode.viewfinder")
                                        .font(.system(size: 16, weight: .medium))
                                    Text(l10n.scanQrBtn)
                                }
                            }
                            .buttonStyle(SFPrimaryButtonStyle())

                            VStack(spacing: 8) {
                                sfTextField(l10n.t("عنوان LAN للكمبيوتر", "PC LAN IP (e.g. 192.168.1.50)"), text: $store.pcHost)
                                sfTextField(l10n.t("عنوان Tailscale (اختياري)", "Tailscale IP (optional)"), text: $store.pcTailscaleHost)
                                HStack(spacing: 8) {
                                    sfTextField(l10n.t("المنفذ", "Port"), text: $store.pcPort)
                                        .frame(width: 88)
                                    sfSecureField(l10n.t("مفتاح الربط Bearer Token", "Bearer token"), text: $store.pcToken)
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.refreshHybridState() }
                                } label: {
                                    Text(l10n.testPcBtn)
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))

                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.pullPairingFileFromPC() }
                                } label: {
                                    Text(l10n.t("سحب ملف الاقتران", "Pull pairing file"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))
                            }

                            HStack(spacing: 8) {
                                sfTextField("signforge://pair?...", text: $manualPairingUri)
                                Button {
                                    let uri = manualPairingUri
                                    manualPairingUri = ""
                                    store.handlePairingURI(uri)
                                } label: {
                                    Text(l10n.t("ربط", "Pair"))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                        .padding(.horizontal, 14)
                                        .frame(height: 40)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(SFTheme.borderStrong, lineWidth: 1)
                                        )
                                }
                                .disabled(manualPairingUri.isEmpty)
                            }
                        }
                        .sfCard()

                        // Section 2: Zero-PC Local VPN & Pairing File
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(
                                step: "02",
                                title: l10n.t("وضع Zero-PC (بدون كمبيوتر)", "Zero-PC local VPN (no PC)"),
                                ready: store.pairingValidation?.ok == true,
                                statusText: store.pairingValidation?.ok == true ? l10n.t("ملف موثّق", "Verified") : l10n.t("غير مهيّأ", "Missing")
                            )

                            if let pv = store.pairingValidation {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        SFStatusDot(color: pv.ok ? SFTheme.positive : SFTheme.negative)
                                        Text(
                                            pv.ok
                                                ? l10n.t("ملف الاقتران موثّق وجاهز", "Pairing file verified")
                                                : (pv.error ?? "Invalid pairing file")
                                        )
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                    }
                                    if let udid = pv.udid {
                                        Text("UDID · \(udid)")
                                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                                            .foregroundColor(SFTheme.textMuted)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(SFTheme.deepest)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )
                            }

                            sfTextField(l10n.t("عنوان VPN المحلي (10.7.0.1)", "Local VPN IP (10.7.0.1)"), text: $store.localVpnIp)

                            HStack(spacing: 8) {
                                Button {
                                    showPairingPicker = true
                                } label: {
                                    Text(l10n.t("استيراد ملف الاقتران", "Import pairing file"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))

                                Button {
                                    store.saveZeroPcSettings()
                                    Task { await store.testLocalVpn() }
                                } label: {
                                    Text(l10n.t("فحص LocalDevVPN", "Test LocalDevVPN"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 40))
                            }

                            if let vpn = store.localVpnStatus {
                                Text(
                                    vpn.ok
                                        ? "\(vpn.deviceName ?? "iPhone") · iOS \(vpn.productVersion ?? "")"
                                        : (vpn.error ?? "LocalDevVPN offline")
                                )
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .foregroundColor(vpn.ok ? SFTheme.positive : SFTheme.warning)
                            }
                        }
                        .sfCard()

                        // Section 3: On-Device Apple ID (Keychain Encrypted)
                        VStack(alignment: .leading, spacing: 12) {
                            sectionHeader(
                                step: "03",
                                title: l10n.t("حساب Apple ID للتجديد الذاتي", "On-device Apple ID (Keychain)"),
                                ready: appleSaved,
                                statusText: appleSaved ? l10n.t("محفوظ", "Saved") : l10n.t("غير مدخل", "Not set")
                            )

                            Text(
                                l10n.t(
                                    "يُحفظ مشفراً داخل iOS Hardware Keychain ويُستخدم فقط عند التجديد أو التوقيع بدون كمبيوتر",
                                    "Stored encrypted inside iOS Hardware Keychain and used only when signing or renewing without a PC"
                                )
                            )
                            .font(.system(size: 13, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)

                            VStack(spacing: 8) {
                                sfTextField("Apple ID", text: $store.appleIdEmail)
                                    .keyboardType(.emailAddress)
                                sfSecureField(l10n.t("كلمة المرور", "Password"), text: $store.appleIdPassword)
                                sfTextField("Anisette v3 URL", text: $store.anisetteUrl)
                                    .keyboardType(.URL)
                            }

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(
                                        ["https://ani.jkcoxson.com", "https://new.ani.sidestore.io", "https://mac-ani.jkcoxson.com"],
                                        id: \.self
                                    ) { srv in
                                        let active = store.anisetteUrl == srv
                                        Button {
                                            store.anisetteUrl = srv
                                        } label: {
                                            Text(URL(string: srv)?.host ?? srv)
                                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                                .foregroundColor(active ? SFTheme.textPrimary : SFTheme.textMuted)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(active ? SFTheme.surfaceRaised : SFTheme.deepest)
                                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .stroke(active ? SFTheme.borderStrong : SFTheme.border, lineWidth: 1)
                                                )
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 8) {
                                Button {
                                    store.saveZeroPcSettings()
                                    store.showBanner(l10n.t("تم حفظ بيانات Apple ID في Keychain", "Saved Apple ID credentials in Keychain"), isError: false)
                                } label: {
                                    Text(l10n.saveCredsBtn)
                                }
                                .buttonStyle(SFPrimaryButtonStyle())

                                Button {
                                    store.clearZeroPcAppleCredentials()
                                } label: {
                                    Text(l10n.clearCredsBtn)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(SFTheme.negative)
                                        .padding(.horizontal, 14)
                                        .frame(height: 44)
                                        .background(SFTheme.surfaceRaised)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(SFTheme.border, lineWidth: 1)
                                        )
                                }
                            }
                        }
                        .sfCard()
                    }
                    .padding(16)
                }
            }
            .navigationTitle(l10n.pairingTitle)
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet(l10n: l10n) { scanned in
                    store.handlePairingURI(scanned)
                }
            }
            .sheet(isPresented: $showPairingPicker) {
                DocumentPicker(allowedTypes: [.signForgePairing, .propertyList, .xml, .data]) { url in
                    store.importPairingFile(from: url)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func sectionHeader(step: String, title: String, ready: Bool, statusText: String) -> some View {
        HStack(spacing: 8) {
            SFKeycap(text: step)
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(SFTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 5) {
                SFStatusDot(color: ready ? SFTheme.positive : SFTheme.textMuted)
                Text(statusText)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundColor(ready ? SFTheme.positive : SFTheme.textMuted)
            }
        }
    }

    private func sfTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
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
    }

    private func sfSecureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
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
    }
}
