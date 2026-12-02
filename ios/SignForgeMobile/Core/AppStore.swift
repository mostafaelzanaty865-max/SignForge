// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    // Navigation & UI
    @Published var selectedTab: Int = 0
    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "sf_lang")
        }
    }
    @Published var modePreference: HybridModePreference {
        didSet {
            UserDefaults.standard.set(modePreference.rawValue, forKey: "sf_mode_pref")
        }
    }
    @Published var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: "sf_notifs_enabled")
            NotificationManager.scheduleExpiryAlerts(for: apps, enabled: notificationsEnabled, lang: language)
        }
    }

    // Active Connection & Shield State
    @Published var activeMode: ActiveTransportMode = .offline
    @Published var isRefreshingShield: Bool = false
    @Published var apps: [UnifiedShieldApp] = []
    @Published var pcDevices: [CompanionDeviceDTO] = []
    @Published var bannerMessage: String?
    @Published var bannerIsError: Bool = false

    // PC Companion Settings
    @Published var pcHost: String = ""
    @Published var pcTailscaleHost: String = ""
    @Published var pcPort: String = "18421"
    @Published var pcToken: String = ""
    @Published var pcName: String = "SignForge PC"
    @Published var targetDeviceUdid: String = ""

    // Zero-PC On-Device Settings
    @Published var pairingPath: String = ""
    @Published var pairingValidation: PairingValidationDTO?
    @Published var localVpnIp: String = "10.7.0.1"
    @Published var localVpnStatus: LocalVpnStatusDTO?
    @Published var appleIdEmail: String = ""
    @Published var appleIdPassword: String = ""
    @Published var anisetteUrl: String = "https://ani.jkcoxson.com"

    // Install & Local IPA Vault
    @Published var selectedIpaURL: URL?
    @Published var vaultItems: [LocalVaultItem] = []

    // AltStore / SideStore Repo Sources
    @Published var sources: [RepoSourceRecord] = []
    @Published var repoAppsBySource: [String: [AltStoreRepoApp]] = [:]
    @Published var loadingSources: Bool = false

    // Active Job & Diagnostics
    @Published var activeJob: ActiveJobState?
    @Published var rustVersion: RustVersionResponse?

    private let companionClient = CompanionClient()
    private var jobPollTask: Task<Void, Never>?

    var l10n: L10n { L10n(lang: language) }

    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SignForgeMobile", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    var ipaVaultDirectory: URL {
        let dir = documentsDirectory.appendingPathComponent("IPA_Vault", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        if let savedLang = UserDefaults.standard.string(forKey: "sf_lang"),
           let parsed = AppLanguage(rawValue: savedLang) {
            self.language = parsed
        } else {
            let preferred = Locale.preferredLanguages.first ?? "en"
            self.language = preferred.hasPrefix("ar") ? .ar : .en
        }

        if let savedMode = UserDefaults.standard.string(forKey: "sf_mode_pref"),
           let parsed = HybridModePreference(rawValue: savedMode) {
            self.modePreference = parsed
        } else {
            self.modePreference = .hybridAuto
        }

        if UserDefaults.standard.object(forKey: "sf_notifs_enabled") != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "sf_notifs_enabled")
        } else {
            self.notificationsEnabled = true
        }

        loadPersistedSettings()
        loadSources()
        scanLocalIpaVault()
    }

    func bootstrap() async {
        _ = RustCoreBridge.shared.initialize(dataDir: supportDirectory.path)
        self.rustVersion = RustCoreBridge.shared.versionInfo()
        NotificationManager.requestPermission()
        BackgroundRenewalScheduler.scheduleNext()

        if ContainerBridge.syncJitlessCertificateFromDocuments() {
            showBanner(
                l10n.t("تم تفعيل شهادة JIT-less للحاوية تلقائياً — جاهز لتشغيل التطبيقات بأداء 100%", "JIT-less Container certificate armed automatically — ready for 100% native apps"),
                isError: false
            )
        }
        importAutoPushedFilesFromDocuments()
        await refreshPairingValidation()
        await refreshHybridState()
        await refreshAllSources()
    }

    // MARK: - Persistence & Auto-Pushed Documents Discovery

    private func loadPersistedSettings() {
        let ud = UserDefaults.standard
        pcHost = ud.string(forKey: "sf_pc_host") ?? ""
        pcTailscaleHost = ud.string(forKey: "sf_pc_ts_host") ?? ""
        pcPort = ud.string(forKey: "sf_pc_port") ?? "18421"
        pcName = ud.string(forKey: "sf_pc_name") ?? "SignForge PC"
        targetDeviceUdid = ud.string(forKey: "sf_target_udid") ?? ""
        localVpnIp = ud.string(forKey: "sf_vpn_ip") ?? "10.7.0.1"
        anisetteUrl = ud.string(forKey: "sf_anisette_url") ?? "https://ani.jkcoxson.com"
        appleIdEmail = ud.string(forKey: "sf_apple_email") ?? ""

        pcToken = KeychainStore.read(forKey: "companion_token") ?? ""
        appleIdPassword = KeychainStore.read(forKey: "apple_id_password") ?? ""

        let defaultPairing = documentsDirectory.appendingPathComponent("ALTPairingFile.mobiledevicepairing")
        if FileManager.default.fileExists(atPath: defaultPairing.path) {
            pairingPath = defaultPairing.path
        } else {
            pairingPath = ud.string(forKey: "sf_pairing_path") ?? ""
        }
    }

    func savePcCompanionSettings() {
        let ud = UserDefaults.standard
        ud.set(pcHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_host")
        ud.set(pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_ts_host")
        ud.set(pcPort.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_port")
        ud.set(pcName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_name")
        ud.set(targetDeviceUdid.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_target_udid")
        KeychainStore.save(pcToken.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "companion_token")
    }

    func saveZeroPcSettings() {
        let ud = UserDefaults.standard
        ud.set(localVpnIp.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_vpn_ip")
        ud.set(anisetteUrl.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_anisette_url")
        ud.set(appleIdEmail.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_apple_email")
        ud.set(pairingPath, forKey: "sf_pairing_path")
        if !appleIdPassword.isEmpty {
            KeychainStore.save(appleIdPassword, forKey: "apple_id_password")
        }
    }

    func clearZeroPcAppleCredentials() {
        appleIdEmail = ""
        appleIdPassword = ""
        UserDefaults.standard.removeObject(forKey: "sf_apple_email")
        KeychainStore.delete(forKey: "apple_id_password")
        showBanner(l10n.t("تم مسح بيانات Apple ID من Keychain", "Cleared Apple ID credentials from Keychain"), isError: false)
    }

    func currentCompanionConfig() -> CompanionConfig {
        CompanionConfig(
            schemaVersion: 1,
            host: pcHost.trimmingCharacters(in: .whitespacesAndNewlines),
            tailscaleHost: pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines),
            port: Int(pcPort) ?? 18421,
            token: pcToken.trimmingCharacters(in: .whitespacesAndNewlines),
            pcName: pcName.isEmpty ? "SignForge PC" : pcName,
            deviceUdid: targetDeviceUdid.isEmpty ? nil : targetDeviceUdid,
            anisetteUrl: anisetteUrl
        )
    }

    /// Reads `companion_config.json` and `ALTPairingFile.mobiledevicepairing` auto-pushed by SignForge PC on install!
    private func importAutoPushedFilesFromDocuments() {
        let fm = FileManager.default
        let searchDirs = ContainerBridge.candidateDocumentDirectories()

        for dir in searchDirs {
            let cfgURL = dir.appendingPathComponent("companion_config.json")
            if fm.fileExists(atPath: cfgURL.path),
               let data = try? Data(contentsOf: cfgURL),
               let cfg = try? JSONDecoder().decode(CompanionConfig.self, from: data) {
                if pcHost.isEmpty || pcToken.isEmpty {
                    pcHost = cfg.host
                    pcTailscaleHost = cfg.tailscaleHost ?? ""
                    pcPort = String(cfg.port)
                    if !cfg.token.isEmpty {
                        pcToken = cfg.token
                    }
                    if !cfg.pcName.isEmpty {
                        pcName = cfg.pcName
                    }
                    if let udid = cfg.deviceUdid, !udid.isEmpty {
                        targetDeviceUdid = udid
                    }
                    if let ani = cfg.anisetteUrl, !ani.isEmpty {
                        anisetteUrl = ani
                    }
                    savePcCompanionSettings()
                    saveZeroPcSettings()
                }
                // Remove plaintext config from Documents once token is safely stored in iOS Keychain
                if !pcToken.isEmpty {
                    try? fm.removeItem(at: cfgURL)
                }
                break
            }
        }

        let pairingNames = ["ALTPairingFile.mobiledevicepairing", "pairingFile.mobiledevicepairing"]
        for dir in searchDirs {
            for name in pairingNames {
                let candidate = dir.appendingPathComponent(name)
                if fm.fileExists(atPath: candidate.path) {
                    pairingPath = candidate.path
                    UserDefaults.standard.set(pairingPath, forKey: "sf_pairing_path")
                    return
                }
            }
        }
    }

    func showBanner(_ message: String, isError: Bool = false) {
        bannerMessage = message
        bannerIsError = isError
    }

    // MARK: - Self-Renewal & Home Screen WebClip Shortcut

    func selfRenewSignForge() async {
        let isAllInOne = ContainerBridge.isRunningInsideContainer
        let ipaName = isAllInOne ? "SignForge-AllInOne.ipa" : "SignForge-iOS.ipa"
        let releaseUrlStr = "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest/download/\(ipaName)"

        // If already cached locally in Vault, renew immediately over Zero-PC!
        if let existing = vaultItems.first(where: { $0.fileName.caseInsensitiveCompare(ipaName) == .orderedSame }) {
            await startZeroPcSideload(ipaPath: existing.filePath, title: ipaName)
            return
        }

        guard let dlUrl = URL(string: releaseUrlStr) else { return }
        activeJob = ActiveJobState(
            id: "self-renew-dl",
            title: ipaName,
            engineLabel: "Zero-PC Self-Renewal (10.7.0.1)",
            isRustJob: false,
            status: "running",
            stage: "download",
            progress: 12,
            logs: [l10n.t("جاري تحميل أحدث نسخة \(ipaName) للتجديد الذاتي...", "Fetching latest \(ipaName) for Zero-PC self-renewal...")],
            error: nil,
            twoFactor: nil
        )
        do {
            let (tmpUrl, response) = try await URLSession.shared.download(from: dlUrl)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            guard let cached = cacheIpaToVault(from: tmpUrl, customName: ipaName) else {
                throw URLError(.cannotCreateFile)
            }
            await startZeroPcSideload(ipaPath: cached.path, title: ipaName)
        } catch {
            activeJob?.status = "failed"
            activeJob?.stage = "error"
            activeJob?.error = l10n.t(
                "تعذّر تحميل \(ipaName) — يمكنك أيضاً اختيار ملف الـ IPA من خزنة الملفات لتجديده ذاتياً: \(error.localizedDescription)",
                "Could not fetch \(ipaName) — you can also pick the IPA in Install tab to cache it: \(error.localizedDescription)"
            )
        }
    }

    func addHomeScreenQuickRenewIcon() {
        let label = l10n.t("تجديد SignForge", "Renew SignForge")
        let iconPNG = UIImage(named: "AppIcon")?.pngData()
        let scheme = ContainerBridge.isRunningInsideContainer ? "sidestore" : "signforge"
        WebClipProfileServer.shared.presentWebClipInSafari(
            label: label,
            launchURL: "\(scheme)://auto-renew",
            iconPNG: iconPNG,
            identifierSuffix: "quick-renew"
        ) { [weak self] result in
            Task { @MainActor in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.showBanner(
                        self.l10n.t(
                            "تم فتح ملف الأيقونة في Safari — اضغط سماح ثم ثبّت الملف من الإعدادات لإضافة الأيقونة للشاشة الرئيسية.",
                            "Opened Home Screen icon profile in Safari — tap Allow, then install it in iOS Settings."
                        ),
                        isError: false
                    )
                case .failure(let err):
                    self.showBanner(err.localizedDescription, isError: true)
                }
            }
        }
    }

    // MARK: - Deep Links & Incoming Files

    func handleIncomingURL(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "signforge" || scheme == "sidestore" {
            let host = (url.host ?? "").lowercased()
            if host == "auto-renew" || host == "renew" {
                selectedTab = 0
                showBanner(l10n.t("جاري تشغيل التجديد التلقائي...", "Running automatic renewal..."), isError: false)
                Task {
                    await refreshHybridState()
                    await renewAllApps()
                }
                return
            }
            handlePairingURI(url.absoluteString)
            return
        }

        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.lowercased()
        if ext == "ipa" {
            if let cached = cacheIpaToVault(from: url) {
                selectedIpaURL = cached
                selectedTab = 1
                showBanner(
                    l10n.t("تم استيراد \(cached.lastPathComponent) — جاهز للتثبيت", "Imported \(cached.lastPathComponent) — ready to install"),
                    isError: false
                )
            }
        } else if ext == "mobiledevicepairing" || ext == "plist" {
            importPairingFile(from: url)
        }
    }

    func handlePairingURI(_ raw: String) {
        guard let comps = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "signforge" || scheme == "sidestore"),
              let items = comps.queryItems else {
            showBanner(l10n.t("كود QR غير صالح — تأكد من مسح كود SignForge PC", "Invalid pairing QR — scan the SignForge PC Companion QR"), isError: true)
            return
        }

        let dict = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name.lowercased(), val)
        })

        guard let host = dict["host"], !host.isEmpty,
              let token = dict["token"], !token.isEmpty else {
            showBanner(l10n.t("الرابط لا يحتوي على عنوان أو مفتاح الربط", "Pairing URI is missing host or security token"), isError: true)
            return
        }

        pcHost = host
        pcPort = dict["port"] ?? "18421"
        pcToken = token
        pcName = dict["pc"] ?? "SignForge PC"
        pcTailscaleHost = dict["ts"] ?? ""
        if let ani = dict["ani"], !ani.isEmpty {
            anisetteUrl = ani
        }
        savePcCompanionSettings()
        saveZeroPcSettings()

        showBanner(l10n.t("تم ربط الكمبيوتر \(pcName) — جاري التحقق...", "Paired with \(pcName) — verifying connection..."), isError: false)
        Task {
            await refreshHybridState()
        }
    }

    // MARK: - Pairing File & Local IPA Vault

    func importPairingFile(from sourceURL: URL) {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let dest = documentsDirectory.appendingPathComponent("ALTPairingFile.mobiledevicepairing")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            pairingPath = dest.path
            UserDefaults.standard.set(pairingPath, forKey: "sf_pairing_path")
            Task {
                await refreshPairingValidation()
                if pairingValidation?.ok == true {
                    showBanner(l10n.t("تم استيراد ملف الاقتران بنجاح", "Pairing file imported and verified"), isError: false)
                    await refreshHybridState()
                } else {
                    showBanner(pairingValidation?.error ?? "Invalid pairing file", isError: true)
                }
            }
        } catch {
            showBanner("Import failed: \(error.localizedDescription)", isError: true)
        }
    }

    func pullPairingFileFromPC() async {
        let cfg = currentCompanionConfig()
        guard cfg.isValid else {
            showBanner(l10n.t("اربط كمبيوتر SignForge أولاً", "Pair SignForge PC first"), isError: true)
            return
        }
        do {
            var udid = targetDeviceUdid
            if udid.isEmpty {
                let devices = try await companionClient.fetchDevices(config: cfg)
                pcDevices = devices
                udid = devices.first(where: { $0.paired == true })?.udid ?? devices.first?.udid ?? ""
                targetDeviceUdid = udid
                savePcCompanionSettings()
            }
            guard !udid.isEmpty else {
                showBanner(l10n.t("لا يوجد آيفون متصل على كمبيوتر SignForge", "No paired iPhone detected on SignForge PC"), isError: true)
                return
            }
            let bytes = try await companionClient.downloadPairingFile(config: cfg, udid: udid)
            let dest = documentsDirectory.appendingPathComponent("ALTPairingFile.mobiledevicepairing")
            try bytes.write(to: dest, options: .atomic)
            pairingPath = dest.path
            UserDefaults.standard.set(pairingPath, forKey: "sf_pairing_path")
            await refreshPairingValidation()
            showBanner(l10n.t("تم سحب وحفظ ملف الاقتران من الكمبيوتر لوضع Zero-PC", "Pulled pairing file from SignForge PC for Zero-PC mode"), isError: false)
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    func refreshPairingValidation() async {
        guard !pairingPath.isEmpty else {
            pairingValidation = nil
            return
        }
        let res = await RustCoreBridge.shared.validatePairingFile(path: pairingPath)
        pairingValidation = res
        if let udid = res.udid, !udid.isEmpty, targetDeviceUdid.isEmpty {
            targetDeviceUdid = udid
            savePcCompanionSettings()
        }
    }

    func testLocalVpn() async {
        guard !pairingPath.isEmpty else {
            showBanner(l10n.t("استورد ملف .mobiledevicepairing أولاً", "Import a .mobiledevicepairing file first"), isError: true)
            return
        }
        let res = await RustCoreBridge.shared.checkLocalVpn(pairingPath: pairingPath, deviceIp: localVpnIp)
        localVpnStatus = res
        if res.ok {
            let name = res.deviceName ?? "iPhone"
            let ver = res.productVersion ?? ""
            showBanner(l10n.t("LocalDevVPN متصل: \(name) (iOS \(ver))", "LocalDevVPN connected: \(name) (iOS \(ver))"), isError: false)
            await refreshHybridState()
        } else {
            showBanner(res.error ?? "LocalDevVPN unreachable", isError: true)
        }
    }

    func cacheIpaToVault(from sourceURL: URL, customName: String? = nil) -> URL? {
        let rawName = customName ?? sourceURL.lastPathComponent
        let cleanName = rawName.lowercased().hasSuffix(".ipa") ? rawName : "\(rawName).ipa"
        let dest = ipaVaultDirectory.appendingPathComponent(cleanName)
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            scanLocalIpaVault()
            return dest
        } catch {
            showBanner("Vault cache failed: \(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func scanLocalIpaVault() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: ipaVaultDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            vaultItems = []
            return
        }

        let items: [LocalVaultItem] = urls
            .filter { $0.pathExtension.lowercased() == "ipa" }
            .map { url in
                let attrs = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(attrs?.fileSize ?? 0)
                let date = attrs?.contentModificationDate ?? Date()
                let hint = url.deletingPathExtension().lastPathComponent
                return LocalVaultItem(
                    id: url.path,
                    fileName: url.lastPathComponent,
                    filePath: url.path,
                    bundleHint: hint,
                    sizeBytes: size,
                    addedAt: date
                )
            }
            .sorted { $0.addedAt > $1.addedAt }
        vaultItems = items
    }

    func deleteVaultItem(_ item: LocalVaultItem) {
        try? FileManager.default.removeItem(atPath: item.filePath)
        scanLocalIpaVault()
    }

    private func findCachedIpa(forBundleId bundleId: String, displayName: String) -> String? {
        let lowBid = bundleId.lowercased()
        let lowName = displayName.lowercased().replacingOccurrences(of: " ", with: "")
        return vaultItems.first(where: { item in
            let f = item.fileName.lowercased().replacingOccurrences(of: " ", with: "")
            return f.contains(lowBid) || (!lowName.isEmpty && f.contains(lowName))
        })?.filePath
    }

    // MARK: - Hybrid Auto Discovery (PC-First -> Zero-PC Fallback)

    func refreshHybridState() async {
        isRefreshingShield = true
        defer { isRefreshingShield = false }
        scanLocalIpaVault()

        // 1. Try PC Companion First (unless Zero-PC Only selected)
        if modePreference != .zeroPcOnly {
            let cfg = currentCompanionConfig()
            if cfg.isValid {
                do {
                    let (ping, activeHost) = try await companionClient.ping(config: cfg)
                    if ping.ok {
                        let resolvedPcName = ping.pcName ?? cfg.pcName
                        pcName = resolvedPcName
                        activeMode = .pcCompanion(pcName: resolvedPcName, host: activeHost)

                        async let shieldTask = companionClient.fetchShield(config: cfg)
                        async let devicesTask = companionClient.fetchDevices(config: cfg)
                        let shield = try await shieldTask
                        if let devs = try? await devicesTask {
                            pcDevices = devs
                            if targetDeviceUdid.isEmpty, let first = devs.first(where: { $0.paired == true }) ?? devs.first {
                                targetDeviceUdid = first.udid
                                savePcCompanionSettings()
                            }
                        }

                        apps = shield.apps.map { a in
                            let hrs = a.remainingHours
                            let pct = (a.percentRemaining ?? computePercent(hours: hrs, isFree: a.isFree7Day ?? true))
                            let statusStr = mapPcHealth(a.health, hours: hrs)
                            return UnifiedShieldApp(
                                id: a.id,
                                pcAppId: a.source == "signforge" ? a.id : nil,
                                bundleId: a.bundleId,
                                displayName: a.displayName,
                                version: a.version ?? "1.0",
                                iconB64: a.iconB64,
                                expiresAt: a.expiresAt,
                                hoursRemaining: hrs,
                                percentRemaining: min(max(pct, 0), 100),
                                status: statusStr,
                                isFree7Day: a.isFree7Day ?? (a.signingMode == "apple_id"),
                                canRenewViaPc: a.source == "signforge",
                                cachedLocalIpaPath: findCachedIpa(forBundleId: a.bundleId, displayName: a.displayName),
                                sourceLabel: resolvedPcName,
                                lastError: a.lastError
                            )
                        }
                        NotificationManager.scheduleExpiryAlerts(for: apps, enabled: notificationsEnabled, lang: language)
                        return
                    }
                } catch {
                    if modePreference == .pcOnly {
                        activeMode = .offline
                        showBanner(error.localizedDescription, isError: true)
                        return
                    }
                }
            }
        }

        // 2. Fallback to Zero-PC On-Device Engine (via LocalDevVPN / StosVPN 10.7.0.1)
        if modePreference != .pcOnly && !pairingPath.isEmpty {
            let snap = await RustCoreBridge.shared.inspectDeviceApps(pairingPath: pairingPath, deviceIp: localVpnIp)
            if snap.ok {
                let dName = snap.deviceName ?? "iPhone"
                let iosVer = snap.productVersion ?? ""
                activeMode = .zeroPcLocalVpn(deviceName: dName, iosVersion: iosVer)
                if let udid = snap.udid, !udid.isEmpty, targetDeviceUdid.isEmpty {
                    targetDeviceUdid = udid
                    savePcCompanionSettings()
                }
                let list = snap.sideloadedApps ?? []
                apps = list.map { a in
                    UnifiedShieldApp(
                        id: a.bundleId,
                        pcAppId: nil,
                        bundleId: a.bundleId,
                        displayName: a.displayName,
                        version: a.version,
                        iconB64: nil,
                        expiresAt: a.expiresAt,
                        hoursRemaining: a.hoursRemaining,
                        percentRemaining: computePercent(hours: a.hoursRemaining, isFree: a.isFree7Day),
                        status: a.status,
                        isFree7Day: a.isFree7Day,
                        canRenewViaPc: false,
                        cachedLocalIpaPath: findCachedIpa(forBundleId: a.bundleId, displayName: a.displayName),
                        sourceLabel: "Zero-PC (10.7.0.1)",
                        lastError: nil
                    )
                }
                NotificationManager.scheduleExpiryAlerts(for: apps, enabled: notificationsEnabled, lang: language)
                return
            }
        }

        activeMode = .offline
    }

    private func computePercent(hours: Double?, isFree: Bool) -> Double {
        guard let h = hours else { return 0 }
        let total = isFree ? 168.0 : (365.0 * 24.0)
        return min(max((h / total) * 100.0, 0.0), 100.0)
    }

    private func mapPcHealth(_ health: String?, hours: Double?) -> String {
        if let h = hours {
            if h <= 0 { return "expired" }
            if h <= 24 { return "critical" }
            if h <= 48 { return "due_soon" }
            return "healthy"
        }
        switch health {
        case "healthy": return "healthy"
        case "warning": return "due_soon"
        case "expired": return "expired"
        default: return "unknown"
        }
    }

    // MARK: - Hybrid Renew & Sideload Execution

    func renewAllApps() async {
        switch activeMode {
        case .pcCompanion:
            do {
                let res = try await companionClient.refreshAll(config: currentCompanionConfig())
                let count = res.refreshedJobs?.count ?? 0
                if count > 0 {
                    showBanner(
                        l10n.t("تم بدء تجديد \(count) تطبيق عبر كمبيوتر SignForge", "Started renewing \(count) app(s) via SignForge PC"),
                        isError: false
                    )
                    if let firstId = res.refreshedJobs?.first {
                        startPollingPcJob(jobId: firstId, title: l10n.renewAll)
                    }
                } else {
                    showBanner(
                        l10n.t("جميع التطبيقات سليمة ولا يوجد تطبيق مستحق للتجديد الآن", "All apps are healthy — none due for renewal right now"),
                        isError: false
                    )
                }
            } catch {
                showBanner(error.localizedDescription, isError: true)
            }
        case .zeroPcLocalVpn:
            if let firstRenewable = apps.first(where: { $0.cachedLocalIpaPath != nil }) {
                await renewSingleApp(firstRenewable)
            } else {
                showBanner(
                    l10n.t("أضف ملفات الـ IPA إلى الخزنة أولاً لتجديدها في وضع Zero-PC", "Install or cache your IPA in the Vault first to renew in Zero-PC mode"),
                    isError: true
                )
            }
        case .offline:
            showBanner(l10n.statusOffline, isError: true)
        }
    }

    func renewSingleApp(_ app: UnifiedShieldApp) async {
        if case .pcCompanion = activeMode, let pcId = app.pcAppId {
            do {
                let job = try await companionClient.refreshOne(config: currentCompanionConfig(), appId: pcId)
                startPollingPcJob(jobId: job.id, title: app.displayName)
                return
            } catch {
                showBanner(error.localizedDescription, isError: true)
                return
            }
        }

        if let localPath = app.cachedLocalIpaPath {
            await startZeroPcSideload(ipaPath: localPath, title: app.displayName)
        } else {
            showBanner(
                l10n.t(
                    "لتجديد \(app.displayName) بدون كمبيوتر، اختر ملف الـ IPA الخاص به مرة واحدة من تبويب التثبيت ليُحفظ في الخزنة.",
                    "To renew \(app.displayName) without a PC, pick its .ipa once in the Install tab so it is cached in your Vault."
                ),
                isError: true
            )
            selectedTab = 1
        }
    }

    func installSelectedLocalIPAIntoContainer() {
        guard let url = selectedIpaURL else {
            showBanner(l10n.t("اختر ملف IPA أولاً", "Select an .ipa file first"), isError: true)
            return
        }
        let cachedURL = url.path.hasPrefix(ipaVaultDirectory.path) ? url : (cacheIpaToVault(from: url) ?? url)
        if !ContainerBridge.installLocalIpaIntoContainer(localIpaURL: cachedURL) {
            showBanner(
                l10n.t(
                    "تثبيت الحاوية متاح داخل SignForge-AllInOne — افتح الحاوية واضغط + لإضافة الملف.",
                    "Container install requires SignForge-AllInOne — open Container and tap + to add the IPA."
                ),
                isError: true
            )
        }
    }

    func installSelectedLocalIPA(overrideMode: HybridModePreference? = nil) async {
        guard let url = selectedIpaURL else {
            showBanner(l10n.t("اختر ملف IPA أولاً", "Select an .ipa file first"), isError: true)
            return
        }
        let pref = overrideMode ?? modePreference
        let cachedURL = url.path.hasPrefix(ipaVaultDirectory.path) ? url : (cacheIpaToVault(from: url) ?? url)

        let shouldUsePc: Bool
        switch pref {
        case .pcOnly:
            shouldUsePc = true
        case .zeroPcOnly:
            shouldUsePc = false
        case .hybridAuto:
            if case .pcCompanion = activeMode {
                shouldUsePc = true
            } else {
                shouldUsePc = false
            }
        }

        if shouldUsePc {
            await startPcUploadSideload(ipaURL: cachedURL)
        } else {
            await startZeroPcSideload(ipaPath: cachedURL.path, title: cachedURL.lastPathComponent)
        }
    }

    private func startPcUploadSideload(ipaURL: URL) async {
        let cfg = currentCompanionConfig()
        guard cfg.isValid else {
            showBanner(l10n.t("كمبيوتر SignForge غير مربوط بعد", "SignForge PC Companion is not paired yet"), isError: true)
            return
        }
        var udid = targetDeviceUdid
        if udid.isEmpty {
            udid = pcDevices.first(where: { $0.paired == true })?.udid ?? pcDevices.first?.udid ?? ""
        }
        guard !udid.isEmpty else {
            showBanner(l10n.t("وصّل الآيفون بكمبيوتر SignForge عبر Wi-Fi أو USB أولاً", "Connect your iPhone to SignForge PC over Wi-Fi or USB first"), isError: true)
            return
        }

        activeJob = ActiveJobState(
            id: "uploading",
            title: ipaURL.lastPathComponent,
            engineLabel: "SignForge PC (\(pcName))",
            isRustJob: false,
            status: "running",
            stage: "upload",
            progress: 12,
            logs: [l10n.t("جاري رفع ملف IPA إلى كمبيوتر SignForge عبر الشبكة المحلية...", "Streaming IPA to SignForge PC over LAN...")],
            error: nil,
            twoFactor: nil
        )

        do {
            let job = try await companionClient.uploadAndSideloadIPA(config: cfg, fileURL: ipaURL, deviceUdid: udid)
            startPollingPcJob(jobId: job.id, title: ipaURL.lastPathComponent)
        } catch {
            activeJob?.status = "failed"
            activeJob?.stage = "error"
            activeJob?.error = error.localizedDescription
            activeJob?.logs.append("Error: \(error.localizedDescription)")
        }
    }

    func startZeroPcSideload(ipaPath: String, title: String) async {
        guard !pairingPath.isEmpty else {
            showBanner(l10n.t("ملف الاقتران (.mobiledevicepairing) غير موجود — استورده من تبويب الربط", "Missing .mobiledevicepairing file — import it in the Pairing tab"), isError: true)
            selectedTab = 3
            return
        }
        guard !appleIdEmail.isEmpty, !appleIdPassword.isEmpty else {
            showBanner(l10n.t("أدخل حساب Apple ID في تبويب الربط (محفظة Keychain) للتوقيع بدون كمبيوتر", "Enter your Apple ID in the Pairing tab (Keychain) for on-device Zero-PC signing"), isError: true)
            selectedTab = 3
            return
        }

        let serial = pairingValidation?.udid ?? (targetDeviceUdid.isEmpty ? "signforge-mobile" : targetDeviceUdid)
        let start = await RustCoreBridge.shared.startSideload(
            ipaPath: ipaPath,
            pairingPath: pairingPath,
            deviceIp: localVpnIp,
            appleId: appleIdEmail,
            applePassword: appleIdPassword,
            anisetteUrl: anisetteUrl,
            anisetteSerial: serial
        )

        guard start.ok, let jobId = start.jobId else {
            showBanner(start.error ?? "Failed to start on-device sideload job", isError: true)
            return
        }

        activeJob = ActiveJobState(
            id: jobId,
            title: title,
            engineLabel: "Zero-PC Rust Engine (10.7.0.1)",
            isRustJob: true,
            status: "running",
            stage: "init",
            progress: 5,
            logs: ["Started pure-Rust on-device signer (isideload + idevice)"],
            error: nil,
            twoFactor: nil
        )

        startPollingRustJob(jobId: jobId)
    }

    func submitRustTwoFactor(action: String, code: String = "", phoneId: UInt32? = nil) async {
        guard let job = activeJob, job.isRustJob else { return }
        let (ok, err) = await RustCoreBridge.shared.submitTwoFactor(jobId: job.id, action: action, code: code, phoneId: phoneId)
        if !ok, let err = err {
            showBanner(err, isError: true)
        }
    }

    private func startPollingPcJob(jobId: String, title: String) {
        jobPollTask?.cancel()
        activeJob = ActiveJobState(
            id: jobId,
            title: title,
            engineLabel: "SignForge PC (\(pcName))",
            isRustJob: false,
            status: "running",
            stage: "inspect",
            progress: 10,
            logs: [],
            error: nil,
            twoFactor: nil
        )

        let cfg = currentCompanionConfig()
        jobPollTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                do {
                    let dto = try await self.companionClient.fetchJob(config: cfg, jobId: jobId)
                    let lines = (dto.logs ?? []).map { $0.msg }
                    self.activeJob?.status = dto.status
                    self.activeJob?.stage = dto.stage
                    self.activeJob?.progress = dto.progress
                    self.activeJob?.logs = lines
                    self.activeJob?.error = dto.error

                    if dto.status == "completed" || dto.status == "failed" {
                        if dto.status == "completed" {
                            await self.refreshHybridState()
                        }
                        break
                    }
                } catch {
                    self.activeJob?.logs.append("Poll warning: \(error.localizedDescription)")
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }

    private func startPollingRustJob(jobId: String) {
        jobPollTask?.cancel()
        jobPollTask = Task { [weak self] in
            guard let self = self else { return }
            while !Task.isCancelled {
                let env = await RustCoreBridge.shared.getJob(jobId: jobId)
                if env.ok, let snap = env.job {
                    self.activeJob?.status = snap.status
                    self.activeJob?.stage = snap.stage
                    self.activeJob?.progress = snap.progress
                    self.activeJob?.logs = snap.logs
                    self.activeJob?.error = snap.error
                    self.activeJob?.twoFactor = snap.twoFactor

                    if snap.status == "completed" || snap.status == "failed" {
                        if snap.status == "completed" {
                            await self.refreshHybridState()
                        }
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    // MARK: - AltStore / SideStore JSON Repo Store

    private func loadSources() {
        if let data = UserDefaults.standard.data(forKey: "sf_repo_sources"),
           let decoded = try? JSONDecoder().decode([RepoSourceRecord].self, from: data),
           !decoded.isEmpty {
            sources = decoded
        } else {
            sources = [
                RepoSourceRecord(
                    id: "sidestore_official",
                    name: "SideStore Official",
                    url: "https://community-apps.sidestore.io/sidecommunity.json",
                    subtitle: "Community Open-Source iOS Apps",
                    iconURL: nil
                ),
                RepoSourceRecord(
                    id: "altstore_classic",
                    name: "AltStore Classic",
                    url: "https://apps.altstore.io",
                    subtitle: "Official AltStore Repository",
                    iconURL: nil
                )
            ]
            persistSources()
        }
    }

    private func persistSources() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: "sf_repo_sources")
        }
    }

    func addRepoSource(urlString: String) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else {
            showBanner(l10n.t("أدخل رابط HTTPS صحيح لسورس JSON", "Enter a valid https:// repo JSON URL"), isError: true)
            return
        }
        if sources.contains(where: { $0.url.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            showBanner(l10n.t("هذا السورس مضاف بالفعل", "This source is already added"), isError: false)
            return
        }
        let rec = RepoSourceRecord(
            id: UUID().uuidString,
            name: url.host ?? "Custom Source",
            url: trimmed,
            subtitle: nil,
            iconURL: nil
        )
        sources.insert(rec, at: 0)
        persistSources()
        await fetchSingleSource(rec)
    }

    func removeRepoSource(_ rec: RepoSourceRecord) {
        sources.removeAll { $0.id == rec.id }
        repoAppsBySource.removeValue(forKey: rec.id)
        persistSources()
    }

    func refreshAllSources() async {
        loadingSources = true
        defer { loadingSources = false }
        for rec in sources {
            await fetchSingleSource(rec)
        }
    }

    private func fetchSingleSource(_ rec: RepoSourceRecord) async {
        guard let url = URL(string: rec.url) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("SignForgeMobile/1.1", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return }
            let payload = try JSONDecoder().decode(AltStoreRepoPayload.self, from: data)
            if let idx = sources.firstIndex(where: { $0.id == rec.id }) {
                if let name = payload.name, !name.isEmpty { sources[idx].name = name }
                if let sub = payload.subtitle { sources[idx].subtitle = sub }
                if let icon = payload.iconURL { sources[idx].iconURL = icon }
                persistSources()
            }
            repoAppsBySource[rec.id] = (payload.apps ?? []).filter { $0.effectiveDownloadURL != nil }
        } catch {
            // Keep existing cached entries if a remote source is temporarily offline
        }
    }

    func installRepoApp(_ app: AltStoreRepoApp) async {
        guard let dlStr = app.effectiveDownloadURL, let dlUrl = URL(string: dlStr) else {
            showBanner("No download URL available for \(app.name)", isError: true)
            return
        }

        let safeFile = "\(app.bundleIdentifier ?? app.name).ipa"
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")

        // In PC-First mode, let SignForge PC download, sign & push over Wi-Fi directly (ultra fast!)
        if case .pcCompanion = activeMode, modePreference != .zeroPcOnly {
            var udid = targetDeviceUdid
            if udid.isEmpty {
                udid = pcDevices.first(where: { $0.paired == true })?.udid ?? pcDevices.first?.udid ?? ""
            }
            if !udid.isEmpty {
                activeJob = ActiveJobState(
                    id: "repo-pc",
                    title: app.name,
                    engineLabel: "SignForge PC (\(pcName))",
                    isRustJob: false,
                    status: "running",
                    stage: "download",
                    progress: 10,
                    logs: [l10n.t("كمبيوتر SignForge يقوم بتحميل وتوقيع \(app.name)...", "SignForge PC is fetching and signing \(app.name)...")],
                    error: nil,
                    twoFactor: nil
                )
                do {
                    let job = try await companionClient.sideloadRepoURL(
                        config: currentCompanionConfig(),
                        url: dlStr,
                        filename: safeFile,
                        deviceUdid: udid
                    )
                    startPollingPcJob(jobId: job.id, title: app.name)
                    return
                } catch {
                    activeJob?.status = "failed"
                    activeJob?.stage = "error"
                    activeJob?.error = error.localizedDescription
                    return
                }
            }
        }

        // Otherwise download IPA to on-device Vault and sign via Rust Zero-PC engine!
        activeJob = ActiveJobState(
            id: "repo-dl",
            title: app.name,
            engineLabel: "Zero-PC Rust Engine (10.7.0.1)",
            isRustJob: false,
            status: "running",
            stage: "download",
            progress: 12,
            logs: [l10n.t("جاري تحميل \(app.name) إلى خزنة الآيفون...", "Downloading \(app.name) into on-device IPA Vault...")],
            error: nil,
            twoFactor: nil
        )

        do {
            let (tmpUrl, response) = try await URLSession.shared.download(from: dlUrl)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            guard let cached = cacheIpaToVault(from: tmpUrl, customName: safeFile) else {
                throw URLError(.cannotCreateFile)
            }
            await startZeroPcSideload(ipaPath: cached.path, title: app.name)
        } catch {
            activeJob?.status = "failed"
            activeJob?.stage = "error"
            activeJob?.error = error.localizedDescription
            activeJob?.logs.append("Download error: \(error.localizedDescription)")
        }
    }
}
