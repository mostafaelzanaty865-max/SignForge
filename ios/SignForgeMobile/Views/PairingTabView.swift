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
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Section 1: PC Companion Bridge (Zero VPN)
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                    .foregroundColor(SFTheme.emerald)
                                Text(l10n.pcBridgeHeader)
                                    .font(.headline)
                                    .foregroundColor(SFTheme.textPrimary)
                            }

                            Button {
                                showQRScanner = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "qrcode.viewfinder")
                                        .font(.title3)
                                    Text(l10n.scanQrBtn)
                                        .font(.subheadline.weight(.bold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(SFTheme.cyan)
                                .foregroundColor(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            VStack(spacing: 8) {
                                sfTextField(l10n.t("عنوان LAN للكمبيوتر (مثال 192.168.1.50)", "PC LAN IP (e.g. 192.168.1.50)"), text: $store.pcHost)
                                sfTextField(l10n.t("عنوان Tailscale (اختياري للوصول خارج المنزل)", "Tailscale IP (optional for 4G/5G)"), text: $store.pcTailscaleHost)
                                HStack(spacing: 8) {
                                    sfTextField(l10n.t("المنفذ", "Port"), text: $store.pcPort)
                                        .frame(width: 96)
                                    sfSecureField(l10n.t("مفتاح الأمان Bearer Token", "Security Bearer Token"), text: $store.pcToken)
                                }
                            }

                            HStack(spacing: 10) {
                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.refreshHybridState() }
                                } label: {
                                    Text(l10n.testPcBtn)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(SFTheme.surfaceRaised)
                                        .foregroundColor(SFTheme.cyan)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.pullPairingFileFromPC() }
                                } label: {
                                    Text(l10n.pullPairingBtn)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(SFTheme.surfaceRaised)
                                        .foregroundColor(SFTheme.emerald)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }

                            // Quick Paste signforge://pair URI
                            HStack(spacing: 8) {
                                sfTextField("signforge://pair?...", text: $manualPairingUri)
                                Button {
                                    let uri = manualPairingUri
                                    manualPairingUri = ""
                                    store.handlePairingURI(uri)
                                } label: {
                                    Text(l10n.t("ربط", "Pair"))
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(SFTheme.surfaceRaised)
                                        .foregroundColor(SFTheme.textPrimary)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .disabled(manualPairingUri.isEmpty)
                            }
                        }
                        .sfCard()

                        // Section 2: Zero-PC On-Device Pairing File & LocalDevVPN
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "iphone.radiowaves.left.and.right")
                                    .foregroundColor(SFTheme.violet)
                                Text(l10n.zeroPcHeader)
                                    .font(.headline)
                                    .foregroundColor(SFTheme.textPrimary)
                            }

                            if let pv = store.pairingValidation {
                                HStack(spacing: 10) {
                                    Image(systemName: pv.ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                        .foregroundColor(pv.ok ? SFTheme.emerald : SFTheme.crimson)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(
                                            pv.ok
                                                ? l10n.t("ملف الاقتران موثّق وجاهز لـ Zero-PC", "Pairing file verified for Zero-PC")
                                                : (pv.error ?? "Invalid pairing file")
                                        )
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(pv.ok ? SFTheme.emerald : SFTheme.crimson)
                                        if let udid = pv.udid {
                                            Text("UDID: \(udid)")
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundColor(SFTheme.textSecondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }

                            sfTextField(l10n.t("عنوان VPN المحلي (الافتراضي 10.7.0.1)", "Local VPN IP (default 10.7.0.1)"), text: $store.localVpnIp)

                            HStack(spacing: 10) {
                                Button {
                                    showPairingPicker = true
                                } label: {
                                    Text(l10n.importPairingBtn)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(SFTheme.surfaceRaised)
                                        .foregroundColor(SFTheme.textPrimary)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                Button {
                                    store.saveZeroPcSettings()
                                    Task { await store.testLocalVpn() }
                                } label: {
                                    Text(l10n.testVpnBtn)
                                        .font(.caption.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(SFTheme.violet.opacity(0.22))
                                        .foregroundColor(SFTheme.violet)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }

                            if let vpn = store.localVpnStatus {
                                Text(
                                    vpn.ok
                                        ? "Connected: \(vpn.deviceName ?? "iPhone") • iOS \(vpn.productVersion ?? "")"
                                        : (vpn.error ?? "LocalDevVPN offline")
                                )
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(vpn.ok ? SFTheme.emerald : SFTheme.amber)
                            }
                        }
                        .sfCard()

                        // Section 3: On-Device Apple ID (Keychain Encrypted) + Anisette v3
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Image(systemName: "key.icloud.fill")
                                    .foregroundColor(SFTheme.amber)
                                Text(l10n.appleIdHeader)
                                    .font(.headline)
                                    .foregroundColor(SFTheme.textPrimary)
                            }

                            Text(
                                l10n.t(
                                    "تُستخدم فقط عند التوقيع الذاتي على الآيفون بدون كمبيوتر وتُحفظ مشفّرة داخل شريحة أمان iOS Keychain ولا تغادر جهازك.",
                                    "Used only for on-device Zero-PC signing. Stored encrypted in your iPhone's Hardware Keychain and never leaves your device."
                                )
                            )
                            .font(.caption)
                            .foregroundColor(SFTheme.textSecondary)

                            sfTextField("Apple ID (example@icloud.com)", text: $store.appleIdEmail)
                                .keyboardType(.emailAddress)
                            sfSecureField(l10n.t("كلمة مرور Apple ID", "Apple ID Password"), text: $store.appleIdPassword)
                            sfTextField("Anisette v3 URL", text: $store.anisetteUrl)
                                .keyboardType(.URL)

                            HStack(spacing: 8) {
                                ForEach(
                                    ["https://ani.jkcoxson.com", "https://new.ani.sidestore.io", "https://mac-ani.jkcoxson.com"],
                                    id: \.self
                                ) { srv in
                                    Button {
                                        store.anisetteUrl = srv
                                    } label: {
                                        Text(URL(string: srv)?.host ?? srv)
                                            .font(.system(.caption2, design: .monospaced))
                                            .lineLimit(1)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 5)
                                            .background(store.anisetteUrl == srv ? SFTheme.cyan.opacity(0.2) : SFTheme.surfaceRaised)
                                            .foregroundColor(store.anisetteUrl == srv ? SFTheme.cyan : SFTheme.textSecondary)
                                            .clipShape(Capsule())
                                    }
                                }
                            }

                            HStack(spacing: 10) {
                                Button {
                                    store.saveZeroPcSettings()
                                    store.showBanner(l10n.t("تم حفظ بيانات التوقيع الذاتي في Keychain", "Saved Zero-PC credentials in iOS Keychain"), isError: false)
                                } label: {
                                    Text(l10n.saveCredsBtn)
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(SFTheme.cyan)
                                        .foregroundColor(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }

                                Button {
                                    store.clearZeroPcAppleCredentials()
                                } label: {
                                    Text(l10n.clearCredsBtn)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                        .background(SFTheme.surfaceRaised)
                                        .foregroundColor(SFTheme.crimson)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                        }
                        .sfCard()
                    }
                    .padding()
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

    private func sfTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .font(.system(.subheadline, design: .monospaced))
            .foregroundColor(SFTheme.textPrimary)
            .padding(11)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func sfSecureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .font(.system(.subheadline, design: .monospaced))
            .foregroundColor(SFTheme.textPrimary)
            .padding(11)
            .background(SFTheme.surfaceRaised)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
