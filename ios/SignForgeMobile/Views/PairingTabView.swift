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
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        SFPageHeader(
                            title: l10n.pairingTitle,
                            subtitle: l10n.t(
                                "اربط كمبيوتر SignForge للتجديد التلقائي بالبيت، أو جهّز حسابك هنا للتجديد بدون كمبيوتر عبر LocalDevVPN",
                                "Pair SignForge PC for silent Wi-Fi renewal, or set up on-device Zero-PC renewal via LocalDevVPN"
                            )
                        )

                        // Section 01: PC Companion Bridge (Zero VPN)
                        VStack(alignment: .leading, spacing: 16) {
                            sectionHeader(
                                step: "01",
                                title: l10n.t("كمبيوتر SignForge (بدون VPN)", "SignForge PC Bridge"),
                                ready: pcConnected,
                                statusText: pcConnected ? l10n.t("متصل", "Online") : l10n.t("غير متصل", "Offline")
                            )

                            Button {
                                showQRScanner = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "qrcode.viewfinder")
                                        .font(.system(size: 17, weight: .medium))
                                    Text(l10n.scanQrBtn)
                                }
                            }
                            .buttonStyle(SFPrimaryButtonStyle())

                            VStack(spacing: 12) {
                                sfTextField(l10n.t("عنوان LAN للكمبيوتر", "PC LAN IP (e.g. 192.168.1.3)"), text: $store.pcHost)
                                sfTextField(l10n.t("عنوان Tailscale (اختياري)", "Tailscale IP (optional)"), text: $store.pcTailscaleHost)
                                HStack(spacing: 10) {
                                    sfTextField(l10n.t("المنفذ", "Port"), text: $store.pcPort)
                                        .frame(width: 96)
                                    sfSecureField(l10n.t("مفتاح الربط Bearer Token", "Bearer token"), text: $store.pcToken)
                                }
                            }

                            HStack(spacing: 12) {
                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.refreshHybridState() }
                                } label: {
                                    Text(l10n.testPcBtn)
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))

                                Button {
                                    store.savePcCompanionSettings()
                                    Task { await store.pullPairingFileFromPC() }
                                } label: {
                                    Text(l10n.t("سحب ملف الاقتران", "Pull pairing file"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))
                            }

                            HStack(spacing: 10) {
                                sfTextField("signforge://pair?...", text: $manualPairingUri)
                                Button {
                                    let uri = manualPairingUri
                                    manualPairingUri = ""
                                    store.handlePairingURI(uri)
                                } label: {
                                    Text(l10n.t("ربط", "Pair"))
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                        .padding(.horizontal, 16)
                                        .frame(height: 46)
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

                        // Section 02: Zero-PC Local VPN & Pairing File
                        VStack(alignment: .leading, spacing: 16) {
                            sectionHeader(
                                step: "02",
                                title: l10n.t("وضع بدون كمبيوتر (LocalDevVPN)", "Zero-PC local VPN"),
                                ready: store.pairingValidation?.ok == true,
                                statusText: store.pairingValidation?.ok == true ? l10n.t("ملف موثّق", "Verified") : l10n.t("غير مهيّأ", "Missing")
                            )

                            if let pv = store.pairingValidation {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        SFStatusDot(color: pv.ok ? SFTheme.positive : SFTheme.negative)
                                        Text(
                                            pv.ok
                                                ? l10n.t("ملف الاقتران موثّق وجاهز للاستخدام بدون كمبيوتر", "Pairing file verified & ready for Zero-PC")
                                                : (pv.error ?? "Invalid pairing file")
                                        )
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundColor(SFTheme.textPrimary)
                                    }
                                    if let udid = pv.udid {
                                        Text("UDID · \(udid)")
                                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                                            .foregroundColor(SFTheme.textMuted)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(SFTheme.deepest)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )
                            }

                            sfTextField(l10n.t("عنوان VPN المحلي (10.7.0.1)", "Local VPN IP (10.7.0.1)"), text: $store.localVpnIp)

                            HStack(spacing: 12) {
                                Button {
                                    showPairingPicker = true
                                } label: {
                                    Text(l10n.t("استيراد ملف الاقتران", "Import pairing file"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))

                                Button {
                                    store.saveZeroPcSettings()
                                    Task { await store.testLocalVpn() }
                                } label: {
                                    Text(l10n.t("فحص LocalDevVPN", "Test LocalDevVPN"))
                                }
                                .buttonStyle(SFSecondaryButtonStyle(height: 44))
                            }

                            if let vpn = store.localVpnStatus {
                                Text(
                                    vpn.ok
                                        ? "\(vpn.deviceName ?? "iPhone") · iOS \(vpn.productVersion ?? "")"
                                        : (vpn.error ?? "LocalDevVPN offline")
                                )
                                .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                                .foregroundColor(vpn.ok ? SFTheme.positive : SFTheme.warning)
                            }
                        }
                        .sfCard()

                        // Section 03: On-Device Apple ID (Keychain Encrypted)
                        VStack(alignment: .leading, spacing: 16) {
                            sectionHeader(
                                step: "03",
                                title: l10n.t("حساب Apple ID للتجديد بدون كمبيوتر", "Apple ID for Zero-PC"),
                                ready: appleSaved,
                                statusText: appleSaved ? l10n.t("محفوظ", "Saved") : l10n.t("غير مدخل", "Not set")
                            )

                            Text(
                                l10n.t(
                                    "يُحفظ مشفّراً داخل شريحة أمان الآيفون (Keychain) ويُستخدم فقط عند تجديد SignForge أو التطبيقات المستقلة بدون كمبيوتر",
                                    "Encrypted inside iOS Hardware Keychain — used only to renew SignForge or standalone apps without a PC"
                                )
                            )
                            .font(.system(size: 13.5, weight: .regular))
                            .foregroundColor(SFTheme.textSecondary)
                            .lineSpacing(4)

                            VStack(spacing: 12) {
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
                                                .font(.system(size: 12.5, weight: active ? .medium : .regular, design: .monospaced))
                                                .foregroundColor(active ? SFTheme.textPrimary : SFTheme.textMuted)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(active ? SFTheme.surfaceRaised : SFTheme.deepest)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .stroke(active ? SFTheme.cobalt.opacity(0.6) : SFTheme.border, lineWidth: 1)
                                                )
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 12) {
                                Button {
                                    store.saveZeroPcSettings()
                                    store.showBanner(l10n.t("تم حفظ بيانات Apple ID مشفّرة في Keychain", "Saved Apple ID credentials in Keychain"), isError: false)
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
                                        .padding(.horizontal, 16)
                                        .frame(height: 48)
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
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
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
        HStack(spacing: 10) {
            SFKeycap(text: step)
            Text(title)
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundColor(SFTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                SFStatusDot(color: ready ? SFTheme.positive : SFTheme.textMuted)
                Text(statusText)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(ready ? SFTheme.positive : SFTheme.textMuted)
            }
        }
    }

    private func sfTextField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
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
    }

    private func sfSecureField(_ placeholder: String, text: Binding<String>) -> some View {
        SecureField(placeholder, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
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
    }
}
