// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI
import UIKit

/// Streams an IPA download to disk with real progress callbacks and task cancellation on iOS 15.0+.
private final class StreamingIpaDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var finished = false
    private var session: URLSession?
    private var activeTask: URLSessionDownloadTask?

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    func cancel() {
        lock.lock()
        let task = activeTask
        let sess = session
        lock.unlock()
        task?.cancel()
        sess?.invalidateAndCancel()
        completeOnce(.failure(CancellationError()))
    }

    func download(from url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.lock.lock()
                if self.finished {
                    self.lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                self.continuation = cont

                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 25.0
                cfg.timeoutIntervalForResource = 600.0
                let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
                self.session = s

                var req = URLRequest(url: url)
                req.setValue("SignForgeMobile/\(AppMetadata.appVersion)", forHTTPHeaderField: "User-Agent")
                let task = s.downloadTask(with: req)
                self.activeTask = task
                self.lock.unlock()

                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func completeOnce(_ result: Result<URL, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            finished = true
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        activeTask = nil
        let s = session
        session = nil
        lock.unlock()

        s?.finishTasksAndInvalidate()
        switch result {
        case .success(let url): cont.resume(returning: url)
        case .failure(let err): cont.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let frac = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
        onProgress(frac)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            completeOnce(.failure(NSError(domain: "SignForgeDownload", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])))
            return
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf_dl_\(UUID().uuidString).ipa")
        do {
            if FileManager.default.fileExists(atPath: tempCopy.path) {
                try FileManager.default.removeItem(at: tempCopy)
            }
            try FileManager.default.moveItem(at: location, to: tempCopy)
            onProgress(1.0)
            completeOnce(.success(tempCopy))
        } catch {
            completeOnce(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            completeOnce(.failure(error))
        } else {
            // Safety fallback if didFinishDownloadingTo was never invoked on an empty/aborted transfer
            completeOnce(.failure(URLError(.badServerResponse)))
        }
    }
}

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    static let defaultAnisetteServers: [String] = [
        "https://ani.jkcoxson.com",
        "https://new.ani.sidestore.io",
        "https://mac-ani.jkcoxson.com",
        "https://ani.sidestore.io"
    ]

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

    // Unified Container Launchpad (Inside SignForge-AllInOne)
    @Published var containerApps: [ContainerAppItem] = []
    @Published var isScanningContainerApps: Bool = false
    @Published var isGlobalMultitaskEnabled: Bool = ContainerBridge.isGlobalMultitaskEnabled
    @Published var activeRelayStreamCount: Int = 0

    // PC Companion Settings
    @Published var pcHost: String = ""
    @Published var pcTailscaleHost: String = ""
    @Published var pcAllIps: [String] = []
    @Published var pcPort: String = "18421"
    @Published var pcToken: String = ""
    @Published var pcName: String = "SignForge PC"
    @Published var targetDeviceUdid: String = ""

    // Zero-PC On-Device Settings
    @Published var pairingPath: String = ""
    @Published var pairingValidation: PairingValidationDTO?
    @Published var localVpnIp: String = "10.7.0.1"
    @Published var localVpnStatus: LocalVpnStatusDTO?
    @Published var localNetwork: LocalNetworkSnapshot = NetworkSubnetHelper.inspect()
    @Published var appleIdEmail: String = ""
    @Published var appleIdPassword: String = ""
    @Published var anisetteUrl: String = "https://ani.jkcoxson.com"
    @Published var anisetteProbes: [RustAnisetteProbe] = []
    @Published var isBenchmarkingAnisette: Bool = false

    // Install, On-Device IPA Studio & Local IPA Vault
    @Published var selectedIpaURL: URL?
    @Published var inspectedIpa: RustIpaInspectResult?
    @Published var isInspectingIpa: Bool = false
    @Published var isPatchingIpa: Bool = false
    @Published var isDownloadingDirectUrl: Bool = false
    @Published var directDownloadProgress: Double = 0
    @Published var vaultItems: [LocalVaultItem] = []

    // AltStore / SideStore Repo Sources
    @Published var sources: [RepoSourceRecord] = []
    @Published var repoAppsBySource: [String: [AltStoreRepoApp]] = [:]
    @Published var loadingSources: Bool = false

    // Active Job & Diagnostics (keep iPhone screen awake during active Zero-PC/PC installs so LocalDevVPN never suspends mid-transfer!)
    @Published var activeJob: ActiveJobState? {
        didSet {
            UIApplication.shared.isIdleTimerDisabled = hasRunningJob
        }
    }
    @Published var isJobSheetPresented: Bool = false
    @Published var rustVersion: RustVersionResponse?

    // v1.5.0: Zero-PC JIT & In-App Update Checker
    @Published var isEnablingJitBundleId: String? = nil
    @Published var latestReleaseTag: String? = nil
    @Published var latestReleaseUrl: String? = nil
    @Published var isCheckingUpdate: Bool = false
    @Published private(set) var availableRepoUpdates: [SmartRepoUpdate] = []

    var hasNewerReleaseAvailable: Bool {
        guard let tag = latestReleaseTag, !tag.isEmpty else { return false }
        return isNewerVersion(AppMetadata.appVersion, candidate: tag)
    }

    var hasRunningJob: Bool {
        guard let st = activeJob?.status else { return false }
        return st == "running" || st == "queued" || st == "awaiting_2fa"
    }

    func openJobSheet() {
        guard activeJob != nil else { return }
        isJobSheetPresented = true
    }

    func minimizeOrDismissJobSheet() {
        isJobSheetPresented = false
        if !hasRunningJob {
            activeJob = nil
        }
    }

    func cancelActiveJob() async {
        activeOperationToken = nil
        activeDownloader?.cancel()
        activeDownloader = nil
        if let job = activeJob, job.isRustJob {
            _ = await RustCoreBridge.shared.cancelJob(jobId: job.id)
        }
        jobPollTask?.cancel()
        jobPollTask = nil
        isJobSheetPresented = false
        activeJob = nil
        showBanner(l10n.t("تم إلغاء العملية بنجاح", "Cancelled active job"), isError: false)
    }

    private let companionClient = CompanionClient()
    private var jobPollTask: Task<Void, Never>?
    private var bannerDismissTask: Task<Void, Never>?
    private var refreshGeneration: Int = 0
    private var activeOperationToken: UUID?
    private weak var activeDownloader: StreamingIpaDownloader?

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

        _ = RustCoreBridge.shared.ensureInitialized(dataDir: supportDirectory.path)
        loadPersistedSettings()
        loadSources()
        scanLocalIpaVault()
    }

    func bootstrap() async {
        _ = RustCoreBridge.shared.ensureInitialized(dataDir: supportDirectory.path)
        self.rustVersion = RustCoreBridge.shared.versionInfo()
        NotificationManager.requestPermission()
        BackgroundRenewalScheduler.scheduleNext()

        if ContainerBridge.syncJitlessCertificateFromDocuments() {
            showBanner(
                l10n.t("تم تفعيل شهادة JIT-less للحاوية تلقائياً — جاهز لتشغيل التطبيقات بأداء 100%", "JIT-less Container certificate armed automatically — ready for 100% native apps"),
                isError: false
            )
        }
        if ContainerBridge.isLiveProcessInstalled {
            ContainerBridge.configureOptimalMultitaskDefaults()
        }
        isGlobalMultitaskEnabled = ContainerBridge.isGlobalMultitaskEnabled
        ContainerBridge.refreshHostSideStoreIconCacheIfNeeded(currentVersion: AppMetadata.appVersion)
        refreshLocalNetworkSnapshot()
        importAutoPushedFilesFromDocuments()
        await refreshPairingValidation()
        await refreshHybridState()
        await pollContainerNotificationRelays()
        await startLiveNotificationStreams()
        SignForgeNotificationDelegate.shared.markAppReadyAndFlushPending()
        await refreshAllSources()
    }

    func onAppBecameActive() async {
        refreshLocalNetworkSnapshot()
        isGlobalMultitaskEnabled = ContainerBridge.isGlobalMultitaskEnabled
        if !containerApps.isEmpty {
            await pollContainerNotificationRelays()
            await startLiveNotificationStreams()
        }
    }

    func startLiveNotificationStreams() async {
        guard !containerApps.isEmpty else {
            activeRelayStreamCount = 0
            return
        }
        await NtfyRelayService.shared.startLiveStreams(for: containerApps)
        let configured = NotificationManager.loadRelayConfigs()
        let configuredValid = containerApps.filter { app in
            guard let url = configured[app.folderName]?.ntfyUrl else { return false }
            return NtfyRelayService.buildEndpointURL(baseUrl: url, sinceCursor: nil, pollOnly: false) != nil
        }.count
        if configuredValid == 0 {
            activeRelayStreamCount = 0
            return
        }
        // Poll real connected stream count once streams finish initial TLS handshake
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let liveCount = await NtfyRelayService.shared.activeStreamCount
            await MainActor.run {
                self?.activeRelayStreamCount = liveCount
            }
        }
    }

    // MARK: - Persistence & Auto-Pushed Documents Discovery

    private func loadPersistedSettings() {
        let ud = UserDefaults.standard
        pcHost = ud.string(forKey: "sf_pc_host") ?? ""
        pcTailscaleHost = ud.string(forKey: "sf_pc_ts_host") ?? ""
        pcAllIps = ud.stringArray(forKey: "sf_pc_all_ips") ?? []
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

    @discardableResult
    func savePcCompanionSettings() -> Bool {
        let ud = UserDefaults.standard
        ud.set(pcHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_host")
        ud.set(pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_ts_host")
        ud.set(pcAllIps, forKey: "sf_pc_all_ips")
        ud.set(pcPort.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_port")
        ud.set(pcName.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_pc_name")
        ud.set(targetDeviceUdid.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_target_udid")
        let cleanToken = pcToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanToken.isEmpty {
            return KeychainStore.delete(forKey: "companion_token")
        }
        return KeychainStore.save(cleanToken, forKey: "companion_token")
    }

    @discardableResult
    func saveZeroPcSettings() -> Bool {
        let ud = UserDefaults.standard
        ud.set(localVpnIp.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_vpn_ip")
        ud.set(anisetteUrl.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_anisette_url")
        ud.set(appleIdEmail.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "sf_apple_email")
        ud.set(pairingPath, forKey: "sf_pairing_path")
        if appleIdPassword.isEmpty {
            return KeychainStore.delete(forKey: "apple_id_password")
        }
        return KeychainStore.save(appleIdPassword, forKey: "apple_id_password")
    }

    func clearZeroPcAppleCredentials() {
        let prevEmail = appleIdEmail
        appleIdEmail = ""
        appleIdPassword = ""
        UserDefaults.standard.removeObject(forKey: "sf_apple_email")
        KeychainStore.delete(forKey: "apple_id_password")
        Task {
            _ = await RustCoreBridge.shared.clearCredentialsCache(appleId: prevEmail.isEmpty ? nil : prevEmail)
        }
        showBanner(l10n.t("تم مسح بيانات وجلسة Apple ID من Keychain", "Cleared Apple ID credentials & cached session"), isError: false)
    }

    func currentCompanionConfig() -> CompanionConfig {
        CompanionConfig(
            schemaVersion: 2,
            host: pcHost.trimmingCharacters(in: .whitespacesAndNewlines),
            tailscaleHost: pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : pcTailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines),
            allIps: pcAllIps.isEmpty ? nil : pcAllIps,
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
                if !cfg.host.isEmpty { pcHost = cfg.host }
                if let ts = cfg.tailscaleHost, !ts.isEmpty { pcTailscaleHost = ts }
                if let ips = cfg.allIps, !ips.isEmpty { pcAllIps = ips }
                if cfg.port > 0 { pcPort = String(cfg.port) }
                if !cfg.token.isEmpty { pcToken = cfg.token }
                if !cfg.pcName.isEmpty { pcName = cfg.pcName }
                if let udid = cfg.deviceUdid, !udid.isEmpty { targetDeviceUdid = udid }
                if let ani = cfg.anisetteUrl, !ani.isEmpty { anisetteUrl = ani }
                let tokenSaved = savePcCompanionSettings()
                saveZeroPcSettings()
                if tokenSaved && !pcToken.isEmpty {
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
        bannerDismissTask?.cancel()
        bannerMessage = message
        bannerIsError = isError
        let delayNs: UInt64 = isError ? 8_000_000_000 : 5_000_000_000
        bannerDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self?.bannerMessage == message {
                    self?.bannerMessage = nil
                }
            }
        }
    }

    func dismissBanner() {
        bannerDismissTask?.cancel()
        bannerDismissTask = nil
        bannerMessage = nil
    }

    // MARK: - Unified Container Launchpad (v1.2.0)

    func refreshContainerApps() async {
        guard ContainerBridge.isRunningInsideContainer else {
            containerApps = []
            recomputeAvailableRepoUpdates()
            return
        }
        isScanningContainerApps = true
        defer { isScanningContainerApps = false }
        containerApps = await ContainerBridge.scanInstalledContainerApps()
        recomputeAvailableRepoUpdates()
    }

    func launchContainerApp(_ app: ContainerAppItem) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        ContainerBridge.launchContainerApp(app)
    }

    func launchContainerAppInMultitask(_ app: ContainerAppItem) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard ContainerBridge.isLiveProcessInstalled else {
            showBanner(
                l10n.t(
                    "ميزة تعدد التطبيقات (LiveProcess) تحتاج إعادة تثبيت SignForge-AllInOne مع تفعيل LiveProcess",
                    "Multi-App Multitask requires SignForge-AllInOne signed with LiveProcess.appex"
                ),
                isError: true
            )
            return
        }
        ContainerBridge.launchContainerAppInMultitask(app)
    }

    func openMultiAppStage() {
        isGlobalMultitaskEnabled = true
        ContainerBridge.openMultiAppStage()
    }

    func toggleGlobalMultitask(_ enabled: Bool) {
        ContainerBridge.isGlobalMultitaskEnabled = enabled
        isGlobalMultitaskEnabled = enabled
        showBanner(
            enabled
                ? l10n.t("تم تفعيل وضع تشغيل أكثر من تطبيق معاً (Multitask)", "Enabled Simultaneous Multi-App Multitask mode")
                : l10n.t("تم إيقاف وضع النوافذ المتعددة الافتراضي", "Disabled default Multitask mode"),
            isError: false
        )
    }

    func setContainerAppMultitask(for app: ContainerAppItem, mode: Int) async {
        if ContainerBridge.setAppMultitaskMode(for: app, mode: mode) {
            await refreshContainerApps()
            showBanner(
                mode == 2
                    ? l10n.t("سيُفتح \(app.displayName) دائماً في نافذة متعددة مع التطبيقات الأخرى", "\(app.displayName) set to Always open in Multitask window")
                    : l10n.t("تم تحديث وضع تعدد التطبيقات لـ \(app.displayName)", "Updated Multitask mode for \(app.displayName)"),
                isError: false
            )
        }
    }

    func convertContainerAppToShared(_ app: ContainerAppItem) async {
        let res = await Task.detached(priority: .userInitiated) {
            ContainerBridge.convertAppToShared(app)
        }.value
        switch res {
        case .success:
            await refreshContainerApps()
            showBanner(
                l10n.t(
                    "تم تحويل \(app.displayName) إلى تطبيق مشترك (Shared) — جاهز للتشغيل المتزامن مع التطبيقات الأخرى!",
                    "Converted \(app.displayName) to Shared App — ready for simultaneous Multitask & Dual-Container!"
                ),
                isError: false
            )
        case .failure(let err):
            showBanner(err.localizedDescription, isError: true)
        }
    }

    func addHomeScreenIcon(for app: ContainerAppItem) {
        ContainerBridge.createHomeScreenIcon(for: app) { [weak self] result in
            Task { @MainActor in
                guard let self = self else { return }
                switch result {
                case .success:
                    self.showBanner(
                        self.l10n.t(
                            "تم فتح أيقونة \(app.displayName) في Safari — اضغط سماح ثم ثبّت الملف من الإعدادات لإضافتها للشاشة الرئيسية",
                            "Opened \(app.displayName) Home Screen icon in Safari — tap Allow, then install in Settings"
                        ),
                        isError: false
                    )
                case .failure(let err):
                    self.showBanner(err.localizedDescription, isError: true)
                }
            }
        }
    }

    func deleteContainerApp(_ app: ContainerAppItem) {
        if ContainerBridge.deleteContainerApp(app) {
            NotificationManager.removeRelayConfig(folderName: app.folderName)
            containerApps.removeAll { $0.id == app.id }
            recomputeAvailableRepoUpdates()
            Task { await self.startLiveNotificationStreams() }
            showBanner(
                l10n.t("تم حذف \(app.displayName) من الحاوية", "Removed \(app.displayName) from Container"),
                isError: false
            )
        } else {
            showBanner(
                l10n.t("تعذّر حذف \(app.displayName)", "Could not remove \(app.displayName)"),
                isError: true
            )
        }
    }

    func toggleContainerNotifications(for app: ContainerAppItem, enabled: Bool) async {
        if ContainerBridge.setContainerNotifications(for: app, enabled: enabled) {
            NotificationManager.requestPermission()
            await refreshContainerApps()
            showBanner(
                enabled
                    ? l10n.t("تم تفعيل إشعارات الحاوية ومهام الخلفية لتطبيق \(app.displayName)", "Enabled Container notifications & iOS 27 background tasks for \(app.displayName)")
                    : l10n.t("تم إيقاف إشعارات الحاوية لتطبيق \(app.displayName)", "Disabled Container notification hooks for \(app.displayName)"),
                isError: false
            )
        } else {
            showBanner(l10n.t("تعذّر تعديل إعدادات الإشعارات في الحاوية", "Could not update Container notification flags"), isError: true)
        }
    }

    func relayUrl(for app: ContainerAppItem) -> String {
        NotificationManager.loadRelayConfigs()[app.folderName]?.ntfyUrl ?? ""
    }

    func relayToken(for app: ContainerAppItem) -> String {
        NotificationManager.relayAuthToken(for: app.folderName) ?? ""
    }

    func hasRelayConfigured(for app: ContainerAppItem) -> Bool {
        !(NotificationManager.loadRelayConfigs()[app.folderName]?.ntfyUrl.isEmpty ?? true)
    }

    func saveContainerNotificationRelay(for app: ContainerAppItem, ntfyUrl: String, authToken: String = "") async {
        let clean = ntfyUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard NotificationManager.saveRelayConfig(folderName: app.folderName, ntfyUrl: clean, authToken: authToken) else {
            showBanner(
                l10n.t(
                    "رابط القناة غير صالح — أدخل رابطاً يبدأ بـ https:// مثل https://ntfy.sh/my-topic",
                    "Invalid relay URL — enter a full https:// topic URL like https://ntfy.sh/my-topic"
                ),
                isError: true
            )
            return
        }
        NotificationManager.requestPermission()
        let delivered = await NotificationManager.pollConfiguredRelays(for: [app])
        await startLiveNotificationStreams()
        if clean.isEmpty {
            showBanner(l10n.t("تم مسح رابط جسر الإشعارات", "Cleared notification relay URL"), isError: false)
        } else if delivered > 0 {
            showBanner(l10n.t("تم الربط الفوري (SSE) واستلام \(delivered) إشعار جديد", "Live SSE connected — delivered \(delivered) notification(s)"), isError: false)
        } else {
            showBanner(l10n.t("تم تفعيل جسر الإشعارات الفوري (SSE) لتطبيق \(app.displayName)", "Live SSE notification relay active for \(app.displayName)"), isError: false)
        }
    }

    func sendTestContainerNotification(for app: ContainerAppItem) {
        NotificationManager.requestPermission()
        NotificationManager.scheduleContainerTestNotification(for: app, lang: language)
        showBanner(
            l10n.t("سيصلك إشعار تجريبي خلال 3 ثوانٍ — اضغط عليه لفتح \(app.displayName) مباشرة", "Test notification arrives in 3s — tap it to open \(app.displayName)"),
            isError: false
        )
    }

    func pollContainerNotificationRelays() async {
        guard !containerApps.isEmpty else { return }
        _ = await NotificationManager.pollConfiguredRelays(for: containerApps)
    }

    // MARK: - On-Device IPA Inspector, Studio Patcher & Direct URL Downloader (v1.2.0)

    func selectIpa(_ url: URL) {
        selectedIpaURL = url
        Task { await inspectSelectedIpa() }
    }

    func inspectSelectedIpa() async {
        guard let url = selectedIpaURL else {
            inspectedIpa = nil
            return
        }
        isInspectingIpa = true
        defer { isInspectingIpa = false }
        let res = await RustCoreBridge.shared.inspectIpa(path: url.path)
        inspectedIpa = res
        if res.ok, let bid = res.bundleId, !bid.isEmpty {
            recordVaultBundleId(fileName: url.lastPathComponent, bundleId: bid)
        }
    }

    func applyOnDeviceIpaPatch(
        displayName: String,
        bundleId: String,
        version: String,
        minimumOsVersion: String,
        enableFileSharing: Bool,
        removeSupportedDevices: Bool,
        stripPlugins: Bool,
        stripWatch: Bool,
        injectTweakPaths: [String] = []
    ) async {
        guard let sourceURL = selectedIpaURL else {
            showBanner(l10n.t("اختر ملف IPA أولاً", "Select an .ipa file first"), isError: true)
            return
        }
        isPatchingIpa = true
        defer { isPatchingIpa = false }

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let cleanCustomName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let prefix = cleanCustomName.isEmpty ? baseName : cleanCustomName
        let stamp = Int(Date().timeIntervalSince1970) % 10000
        let outFileName = "\(prefix)_patched_\(stamp).ipa"
        let outURL = ipaVaultDirectory.appendingPathComponent(outFileName)

        let res = await RustCoreBridge.shared.patchIpa(
            sourcePath: sourceURL.path,
            outputPath: outURL.path,
            displayName: displayName,
            bundleId: bundleId,
            version: version,
            minimumOsVersion: minimumOsVersion,
            enableFileSharing: enableFileSharing,
            removeSupportedDevices: removeSupportedDevices,
            stripPlugins: stripPlugins,
            stripWatch: stripWatch,
            injectTweakPaths: injectTweakPaths
        )

        if res.ok {
            scanLocalIpaVault()
            selectedIpaURL = outURL
            await inspectSelectedIpa()
            let count = res.appliedPatches.count
            showBanner(
                l10n.t(
                    "تم تجهيز \(outFileName) بنجاح (\(count) تعديل) — جاهز للتثبيت داخل الحاوية أو مستقل",
                    "Built \(outFileName) (\(count) patch(es) applied) — ready to install"
                ),
                isError: false
            )
        } else {
            showBanner(res.error ?? "On-device IPA patch failed", isError: true)
        }
    }

    func downloadDirectIpaURL(_ rawURL: String) async {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            showBanner(
                l10n.t("أدخل رابط تحميل مباشر صحيح يبدأ بـ https://", "Enter a valid direct https:// IPA link"),
                isError: true
            )
            return
        }

        isDownloadingDirectUrl = true
        directDownloadProgress = 0.02
        defer {
            isDownloadingDirectUrl = false
            directDownloadProgress = 0
        }

        let downloader = StreamingIpaDownloader { frac in
            Task { @MainActor [weak self] in
                self?.directDownloadProgress = frac
            }
        }

        do {
            let tempFile = try await downloader.download(from: url)
            defer { try? FileManager.default.removeItem(at: tempFile) }

            let rawLast = url.lastPathComponent
                .trimmingCharacters(in: CharacterSet(charactersIn: "/."))
                .replacingOccurrences(of: "/", with: "_")
            let suggested = rawLast.isEmpty ? "DownloadedApp.ipa" : rawLast
            let cleanName = suggested.lowercased().hasSuffix(".ipa") ? suggested : "\(suggested).ipa"
            if let cached = await cacheIpaToVaultAsync(from: tempFile, customName: cleanName) {
                selectedIpaURL = cached
                await inspectSelectedIpa()
                showBanner(
                    l10n.t("تم تحميل وفحص \(cached.lastPathComponent) — جاهز للتثبيت", "Downloaded & inspected \(cached.lastPathComponent) — ready to install"),
                    isError: false
                )
            }
        } catch is CancellationError {
            // User cancelled cleanly
        } catch {
            showBanner(
                l10n.t("فشل التحميل المباشر: \(error.localizedDescription)", "Direct download failed: \(error.localizedDescription)"),
                isError: true
            )
        }
    }

    // MARK: - Live Anisette v3 Speed Benchmarker (v1.2.0)

    func benchmarkAnisetteServers() async {
        isBenchmarkingAnisette = true
        defer { isBenchmarkingAnisette = false }

        var candidates = Self.defaultAnisetteServers
        let current = anisetteUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !current.isEmpty && !candidates.contains(where: { $0.caseInsensitiveCompare(current) == .orderedSame }) {
            candidates.insert(current, at: 0)
        }
        anisetteProbes = await RustCoreBridge.shared.probeAnisetteServers(urls: candidates)
    }

    func selectFastestAnisetteServer() {
        guard let fastest = anisetteProbes.first(where: { $0.online }) else {
            showBanner(
                l10n.t("لم يتم العثور على خادم Anisette متصل حالياً", "No online Anisette mirror detected right now"),
                isError: true
            )
            return
        }
        anisetteUrl = fastest.url
        saveZeroPcSettings()
        showBanner(
            l10n.t(
                "تم اختيار أسرع خادم: \(URL(string: fastest.url)?.host ?? fastest.url) (\(fastest.latencyMs) ms)",
                "Selected fastest mirror: \(URL(string: fastest.url)?.host ?? fastest.url) (\(fastest.latencyMs) ms)"
            ),
            isError: false
        )
    }

    // MARK: - Self-Renewal & Home Screen WebClip Shortcut

    /// Ensures an IPA's CFBundleIdentifier matches the exact target app before Zero-PC renewal so it ALWAYS updates
    /// in-place (preserving 100% of app data & chats and never colliding with another LiveContainer installation).
    private func prepareIpaForInPlaceRenewal(ipaPath: String, targetInstalledBundleId: String?) async -> String {
        guard let rawTarget = targetInstalledBundleId, !rawTarget.isEmpty else { return ipaPath }
        let desiredBaseId = ContainerBridge.stripTeamIdSuffix(from: rawTarget)
        guard !desiredBaseId.isEmpty else { return ipaPath }

        let meta = await RustCoreBridge.shared.inspectIpa(path: ipaPath)
        guard meta.ok else { return ipaPath }
        let currentId = (meta.bundleId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let needsIdPatch = currentId.caseInsensitiveCompare(desiredBaseId) != .orderedSame
        let needsStrip = meta.hasWatchApp

        if !needsIdPatch && !needsStrip {
            return ipaPath
        }

        let cacheDir = supportDirectory.appendingPathComponent("renew_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let safeOut = desiredBaseId.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        let outURL = cacheDir.appendingPathComponent("\(safeOut)_inplace.ipa")

        let patched = await RustCoreBridge.shared.patchIpa(
            sourcePath: ipaPath,
            outputPath: outURL.path,
            displayName: nil,
            bundleId: needsIdPatch ? desiredBaseId : nil,
            version: nil,
            minimumOsVersion: nil,
            enableFileSharing: false,
            removeSupportedDevices: false,
            stripPlugins: false,
            stripWatch: needsStrip
        )
        return patched.ok ? patched.outputPath : ipaPath
    }

    func selfRenewSignForge() async {
        if hasRunningJob {
            openJobSheet()
            showBanner(
                l10n.t("توجد عملية توقيع شغّالة بالفعل — تم فتح نافذة المتابعة", "A signing job is already running — reopening progress"),
                isError: false
            )
            return
        }

        let isAllInOne = ContainerBridge.isRunningInsideContainer
        let ipaName = isAllInOne ? "SignForge-AllInOne.ipa" : "SignForge-iOS.ipa"
        let hostId = ContainerBridge.hostBundleIdentifier
        let baseHostId = hostId.map { ContainerBridge.stripTeamIdSuffix(from: $0) } ?? ""
        let releaseUrlStr = "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest/download/\(ipaName)"

        if let existing = vaultItems.first(where: { item in
            let f = item.fileName.lowercased()
            return f == ipaName.lowercased()
                || (!baseHostId.isEmpty && f.contains(baseHostId.lowercased()))
                || (isAllInOne && f.contains("signforge-allinone"))
        }) {
            let readyPath = await prepareIpaForInPlaceRenewal(ipaPath: existing.filePath, targetInstalledBundleId: hostId)
            await startZeroPcSideload(ipaPath: readyPath, title: "SignForge")
            return
        }

        guard let dlUrl = URL(string: releaseUrlStr) else { return }
        let opToken = UUID()
        activeOperationToken = opToken
        activeJob = ActiveJobState(
            id: "self-renew-dl",
            title: ipaName,
            engineLabel: "Zero-PC Self-Renewal (\(normalizedLocalVpnIp))",
            isRustJob: false,
            status: "running",
            stage: "download",
            progress: 8,
            logs: [l10n.t("جاري تحميل أحدث نسخة \(ipaName) للتجديد الذاتي...", "Fetching latest \(ipaName) for Zero-PC self-renewal...")],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        let downloader = StreamingIpaDownloader { frac in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeOperationToken == opToken else { return }
                self.activeJob?.progress = 8 + Int(frac * 35.0)
            }
        }
        activeDownloader = downloader
        defer {
            if activeDownloader === downloader {
                activeDownloader = nil
            }
        }

        do {
            let tmpUrl = try await downloader.download(from: dlUrl)
            defer { try? FileManager.default.removeItem(at: tmpUrl) }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            guard let cached = await cacheIpaToVaultAsync(from: tmpUrl, customName: ipaName) else {
                throw URLError(.cannotCreateFile)
            }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            let readyPath = await prepareIpaForInPlaceRenewal(ipaPath: cached.path, targetInstalledBundleId: hostId)
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            await startZeroPcSideload(ipaPath: readyPath, title: "SignForge", replacingPlaceholder: true)
        } catch is CancellationError {
            return
        } catch {
            guard activeOperationToken == opToken else { return }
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
        let iconPNG = WebClipProfileServer.fallbackAppIconPNG()
        WebClipProfileServer.shared.presentWebClipInSafari(
            label: label,
            launchURL: "signforge://auto-renew",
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
        // Ignore self-delivered __PayloadURL while SignForge Mobile is terminating to cold-boot LiveContainer Host!
        guard !ContainerBridge.isRelaunchingToHost else { return }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "signforge" || scheme == "sidestore" || scheme == "livecontainer" {
            let host = (url.host ?? "").lowercased()
            if host == "livecontainer-launch" {
                if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let items = comps.queryItems {
                    let bundleName = items.first(where: { $0.name == "bundle-name" })?.value
                    let containerName = items.first(where: { $0.name == "container-folder-name" })?.value
                    if let folder = bundleName, !folder.isEmpty {
                        // Always launch the exact target Container app requested by the WebClip / deep link
                        ContainerBridge.launchContainerApp(folderName: folder, dataUUID: containerName)
                        return
                    }
                }
            }
            if host == "install" {
                if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
                   let dlUrl = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                   !dlUrl.isEmpty {
                    if ContainerBridge.isRunningInsideContainer {
                        Task { await self.installUrlIntoContainer(dlUrl, title: "IPA") }
                    } else {
                        selectedTab = 1
                        Task { await downloadDirectIpaURL(dlUrl) }
                    }
                    return
                }
            }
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

        let ext = url.pathExtension.lowercased()
        if ext == "ipa" || ext == "tipa" {
            let cleanName = ext == "tipa"
                ? "\(url.deletingPathExtension().lastPathComponent).ipa"
                : url.lastPathComponent
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let cached = await self.cacheIpaToVaultAsync(from: url, customName: cleanName) {
                    self.selectedIpaURL = cached
                    self.selectedTab = 1
                    self.showBanner(
                        self.l10n.t("تم استيراد \(cached.lastPathComponent) — جاهز للتثبيت", "Imported \(cached.lastPathComponent) — ready to install"),
                        isError: false
                    )
                    await self.inspectSelectedIpa()
                }
            }
        } else if ext == "mobiledevicepairing" || ext == "plist" {
            importPairingFile(from: url)
        } else {
            showBanner(
                l10n.t(
                    "نوع الملف غير مدعوم (\(ext.isEmpty ? "غير معروف" : ".\(ext)")) — اختر ملف .ipa أو .mobiledevicepairing",
                    "Unsupported file type (\(ext.isEmpty ? "unknown" : ".\(ext)")) — pick an .ipa or .mobiledevicepairing file"
                ),
                isError: true
            )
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

        let dict = Dictionary(
            items.compactMap { item -> (String, String)? in
                guard let val = item.value else { return nil }
                return (item.name.lowercased(), val)
            },
            uniquingKeysWith: { _, latest in latest }
        )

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
        if let ipsStr = dict["ips"], !ipsStr.isEmpty {
            pcAllIps = ipsStr.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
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
            let canonSrc = sourceURL.resolvingSymlinksInPath()
            let canonDst = dest.resolvingSymlinksInPath()
            if canonSrc != canonDst {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: sourceURL, to: dest)
            }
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

    var normalizedLocalVpnIp: String {
        let trimmed = localVpnIp.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.split(separator: "/").first.map(String.init) ?? ""
        return bare.isEmpty ? "10.7.0.1" : bare
    }

    func refreshLocalNetworkSnapshot() {
        localNetwork = NetworkSubnetHelper.inspect()
    }

    func applyRecommendedLocalVpnIp() {
        refreshLocalNetworkSnapshot()
        guard let rec = localNetwork.recommendedDeviceIp, !rec.isEmpty else { return }
        localVpnIp = rec
        saveZeroPcSettings()
        showBanner(
            l10n.t("تم تعيين عنوان الجهاز إلى \(rec) — اضغط فحص LocalDevVPN الآن", "Device IP set to \(rec) — tap Test LocalDevVPN"),
            isError: false
        )
    }

    /// Builds ordered candidate IPs for LocalDevVPN: the user's configured IP first, followed by
    /// any detected same-subnet `utun` peer candidates (for iOS 26.4+/27 same-subnet LocalDevVPN).
    private func localVpnProbeCandidates() -> [String] {
        refreshLocalNetworkSnapshot()
        var list: [String] = [normalizedLocalVpnIp]
        if !localNetwork.activeUtunIps.isEmpty {
            for cand in localNetwork.detectedSameSubnetPeerCandidates where !list.contains(cand) {
                list.append(cand)
            }
        }
        return list
    }

    func testLocalVpn() async {
        guard !pairingPath.isEmpty else {
            showBanner(l10n.t("استورد ملف .mobiledevicepairing أولاً", "Import a .mobiledevicepairing file first"), isError: true)
            return
        }
        let candidates = localVpnProbeCandidates()
        var primaryResult: LocalVpnStatusDTO?

        for (idx, ip) in candidates.enumerated() {
            let res = await RustCoreBridge.shared.checkLocalVpn(pairingPath: pairingPath, deviceIp: ip)
            if idx == 0 {
                primaryResult = res
            }
            if res.ok {
                if ip != normalizedLocalVpnIp {
                    localVpnIp = ip
                    saveZeroPcSettings()
                }
                localVpnStatus = res
                let name = res.deviceName ?? "iPhone"
                let ver = res.productVersion ?? ""
                showBanner(l10n.t("LocalDevVPN متصل: \(name) (iOS \(ver)) عبر \(ip)", "LocalDevVPN connected: \(name) (iOS \(ver)) via \(ip)"), isError: false)
                await refreshHybridState()
                return
            }
        }

        if let res = primaryResult {
            localVpnStatus = res
            showBanner(res.error ?? "LocalDevVPN unreachable", isError: true)
        }
    }

    private static let vaultIndexKey = "sf_vault_bundle_index"

    private func loadVaultBundleIndex() -> [String: String] {
        UserDefaults.standard.dictionary(forKey: Self.vaultIndexKey) as? [String: String] ?? [:]
    }

    private func recordVaultBundleId(fileName: String, bundleId: String) {
        var idx = loadVaultBundleIndex()
        idx[fileName] = bundleId
        UserDefaults.standard.set(idx, forKey: Self.vaultIndexKey)
    }

    private func removeVaultBundleId(fileName: String) {
        var idx = loadVaultBundleIndex()
        if idx.removeValue(forKey: fileName) != nil {
            UserDefaults.standard.set(idx, forKey: Self.vaultIndexKey)
        }
    }

    func cacheIpaToVaultAsync(from sourceURL: URL, customName: String? = nil) async -> URL? {
        let rawName = customName ?? sourceURL.lastPathComponent
        let cleanName = rawName.lowercased().hasSuffix(".ipa") ? rawName : "\(rawName).ipa"
        let dest = ipaVaultDirectory.appendingPathComponent(cleanName)
        do {
            try await Task.detached(priority: .userInitiated) {
                let canonSrc = sourceURL.resolvingSymlinksInPath()
                let canonDst = dest.resolvingSymlinksInPath()
                if canonSrc != canonDst {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.copyItem(at: sourceURL, to: dest)
                }
            }.value
            scanLocalIpaVault()
            Task {
                let meta = await RustCoreBridge.shared.inspectIpa(path: dest.path)
                if meta.ok, let bid = meta.bundleId, !bid.isEmpty {
                    self.recordVaultBundleId(fileName: cleanName, bundleId: bid)
                }
            }
            return dest
        } catch {
            showBanner("Vault cache failed: \(error.localizedDescription)", isError: true)
            return nil
        }
    }

    func cacheIpaToVault(from sourceURL: URL, customName: String? = nil) -> URL? {
        let rawName = customName ?? sourceURL.lastPathComponent
        let cleanName = rawName.lowercased().hasSuffix(".ipa") ? rawName : "\(rawName).ipa"
        let dest = ipaVaultDirectory.appendingPathComponent(cleanName)
        do {
            let canonSrc = sourceURL.resolvingSymlinksInPath()
            let canonDst = dest.resolvingSymlinksInPath()
            if canonSrc != canonDst {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: sourceURL, to: dest)
            }
            scanLocalIpaVault()
            Task {
                let meta = await RustCoreBridge.shared.inspectIpa(path: dest.path)
                if meta.ok, let bid = meta.bundleId, !bid.isEmpty {
                    self.recordVaultBundleId(fileName: cleanName, bundleId: bid)
                }
            }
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
        removeVaultBundleId(fileName: item.fileName)
        if selectedIpaURL?.path == item.filePath {
            selectedIpaURL = nil
            inspectedIpa = nil
        }
        scanLocalIpaVault()
    }

    private func findCachedIpa(forBundleId bundleId: String, displayName: String) -> String? {
        let lowBid = bundleId.lowercased()
        let baseBid = ContainerBridge.stripTeamIdSuffix(from: bundleId).lowercased()
        let lowName = displayName.lowercased().replacingOccurrences(of: " ", with: "")
        let isOwnHost = (ContainerBridge.hostBundleIdentifier?.caseInsensitiveCompare(bundleId) == .orderedSame)

        // 1. Exact bundle-ID match from inspected Vault index (works even when the user renamed the IPA file!)
        let idx = loadVaultBundleIndex()
        if let exact = vaultItems.first(where: { item in
            guard let storedBid = idx[item.fileName]?.lowercased(), !storedBid.isEmpty else { return false }
            let storedBase = ContainerBridge.stripTeamIdSuffix(from: storedBid).lowercased()
            return storedBid == lowBid || (!baseBid.isEmpty && (storedBid == baseBid || storedBase == baseBid))
        }) {
            return exact.filePath
        }

        // 2. Fallback to filename heuristics
        return vaultItems.first(where: { item in
            let f = item.fileName.lowercased().replacingOccurrences(of: " ", with: "")
            if f.contains(lowBid) || (!baseBid.isEmpty && f.contains(baseBid)) {
                return true
            }
            if isOwnHost && (f.contains("signforge-allinone") || f.contains("signforge.allinone")) {
                return true
            }
            return !lowName.isEmpty && f.contains(lowName)
        })?.filePath
    }

    // MARK: - Hybrid Auto Discovery (Parallel PC-First -> Zero-PC Fallback)

    func refreshHybridState() async {
        refreshGeneration += 1
        let gen = refreshGeneration
        isRefreshingShield = true
        defer {
            if gen == refreshGeneration {
                isRefreshingShield = false
            }
        }
        scanLocalIpaVault()
        await refreshContainerApps()
        guard gen == refreshGeneration else { return }
        activeRelayStreamCount = await NtfyRelayService.shared.activeStreamCount

        // 1. Try PC Companion First (parallel multi-interface race across LAN + Hotspot + Tailscale!)
        if modePreference != .zeroPcOnly {
            let cfg = currentCompanionConfig()
            if cfg.isValid {
                do {
                    let (ping, activeHost) = try await companionClient.ping(config: cfg)
                    guard gen == refreshGeneration else { return }
                    if ping.ok {
                        let resolvedPcName = ping.pcName ?? cfg.pcName
                        pcName = resolvedPcName
                        if let lan = ping.lanIp, !lan.isEmpty, lan != "127.0.0.1", lan != "::1" {
                            pcHost = lan
                        }
                        if let ts = ping.tailscaleIp, !ts.isEmpty { pcTailscaleHost = ts }
                        if let ips = ping.allIps, !ips.isEmpty { pcAllIps = ips }
                        savePcCompanionSettings()

                        activeMode = .pcCompanion(pcName: resolvedPcName, host: activeHost)

                        let freshCfg = currentCompanionConfig()
                        async let shieldTask = companionClient.fetchShield(config: freshCfg)
                        async let devicesTask = companionClient.fetchDevices(config: freshCfg)
                        let shield = try await shieldTask
                        guard gen == refreshGeneration else { return }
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
                            let resolvedIcon = resolveAndCacheAppIcon(bundleId: a.bundleId, incomingB64: a.iconB64)
                            return UnifiedShieldApp(
                                id: a.id,
                                pcAppId: a.source == "signforge" ? a.id : nil,
                                bundleId: a.bundleId,
                                displayName: a.displayName,
                                version: a.version ?? "1.0",
                                iconB64: resolvedIcon,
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
                        recomputeAvailableRepoUpdates()
                        Task { await hydrateMissingShieldIconsFromVault() }
                        NotificationManager.scheduleExpiryAlerts(for: apps, enabled: notificationsEnabled, lang: language)
                        return
                    }
                } catch {
                    guard gen == refreshGeneration else { return }
                    if modePreference == .pcOnly {
                        activeMode = .offline
                        showBanner(error.localizedDescription, isError: true)
                        return
                    }
                }
            }
        }

        // 2. Fallback to Zero-PC On-Device Engine (via LocalDevVPN — auto-probes same-subnet utun on iOS 26.4+/27)
        if modePreference != .pcOnly && !pairingPath.isEmpty {
            let candidates = localVpnProbeCandidates()
            var connectedSnap: RustDeviceAppsSnapshot?
            var connectedIp = normalizedLocalVpnIp

            for ip in candidates {
                let candidateSnap = await RustCoreBridge.shared.inspectDeviceApps(pairingPath: pairingPath, deviceIp: ip)
                guard gen == refreshGeneration else { return }
                if candidateSnap.ok {
                    connectedSnap = candidateSnap
                    connectedIp = ip
                    if ip != normalizedLocalVpnIp {
                        localVpnIp = ip
                        saveZeroPcSettings()
                    }
                    break
                }
            }

            if let snap = connectedSnap, snap.ok {
                let dName = snap.deviceName ?? "iPhone"
                let iosVer = snap.productVersion ?? ""
                activeMode = .zeroPcLocalVpn(deviceName: dName, iosVersion: iosVer)
                localVpnStatus = LocalVpnStatusDTO(
                    ok: true,
                    deviceIp: connectedIp,
                    deviceName: dName,
                    productVersion: iosVer,
                    productType: nil,
                    udid: snap.udid,
                    hostId: nil,
                    error: nil
                )
                if let udid = snap.udid, !udid.isEmpty, targetDeviceUdid.isEmpty {
                    targetDeviceUdid = udid
                    savePcCompanionSettings()
                }
                let list = snap.sideloadedApps ?? []
                apps = list.map { a in
                    let cachedPath = findCachedIpa(forBundleId: a.bundleId, displayName: a.displayName)
                    let resolvedIcon = resolveAndCacheAppIcon(bundleId: a.bundleId, incomingB64: nil)
                    return UnifiedShieldApp(
                        id: a.bundleId,
                        pcAppId: nil,
                        bundleId: a.bundleId,
                        displayName: a.displayName,
                        version: a.version,
                        iconB64: resolvedIcon,
                        expiresAt: a.expiresAt,
                        hoursRemaining: a.hoursRemaining,
                        percentRemaining: computePercent(hours: a.hoursRemaining, isFree: a.isFree7Day),
                        status: a.status,
                        isFree7Day: a.isFree7Day,
                        canRenewViaPc: false,
                        cachedLocalIpaPath: cachedPath,
                        sourceLabel: "Zero-PC (\(connectedIp))",
                        lastError: nil
                    )
                }
                recomputeAvailableRepoUpdates()
                Task { await hydrateMissingShieldIconsFromVault() }
                NotificationManager.scheduleExpiryAlerts(for: apps, enabled: notificationsEnabled, lang: language)
                return
            }
        }

        guard gen == refreshGeneration else { return }
        activeMode = .offline
        localVpnStatus = nil
    }

    // MARK: - Standalone Shield App Icon Cache & Pure-Rust IPA Vault Hydrator (v2.0.3)

    private var appIconCacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("sf_app_icons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func normalizedIconKey(for bundleId: String) -> String {
        let stripped = ContainerBridge.stripTeamIdSuffix(from: bundleId).lowercased()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return stripped.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }.map(String.init).joined()
    }

    private func stripBase64DataUri(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let comma = raw.firstIndex(of: ","), raw[..<comma].lowercased().contains("base64") {
            return String(raw[raw.index(after: comma)...])
        }
        return raw
    }

    private func resolveAndCacheAppIcon(bundleId: String, incomingB64: String?) -> String? {
        let cacheFile = appIconCacheDirectory.appendingPathComponent("\(normalizedIconKey(for: bundleId)).png")

        // 1. Fresh incoming Base64 icon from SignForge PC Companion -> strip data: URI & cache on disk
        if let clean = stripBase64DataUri(incomingB64),
           let data = Data(base64Encoded: clean, options: .ignoreUnknownCharacters),
           !data.isEmpty {
            try? data.write(to: cacheFile, options: .atomic)
            return clean
        }

        // 2. Local disk cache (instant, persists across PC -> Zero-PC switches!)
        if let cached = try? Data(contentsOf: cacheFile), !cached.isEmpty {
            return cached.base64EncodedString()
        }

        // 3. Built-in SignForge / LiveContainer self-icon
        let low = bundleId.lowercased()
        if low.contains("signforge") || low.contains("livecontainer") {
            if let selfPng = WebClipProfileServer.fallbackAppIconPNG(), !selfPng.isEmpty {
                try? selfPng.write(to: cacheFile, options: .atomic)
                return selfPng.base64EncodedString()
            }
        }
        return nil
    }

    private func hydrateMissingShieldIconsFromVault() async {
        let snapshot = apps
        for item in snapshot where item.iconB64 == nil {
            guard let ipaPath = item.cachedLocalIpaPath, !ipaPath.isEmpty else { continue }
            let meta = await RustCoreBridge.shared.inspectIpa(path: ipaPath)
            guard meta.ok, let clean = resolveAndCacheAppIcon(bundleId: item.bundleId, incomingB64: meta.iconB64) else {
                continue
            }
            if let idx = apps.firstIndex(where: { $0.id == item.id }) {
                let cur = apps[idx]
                apps[idx] = UnifiedShieldApp(
                    id: cur.id,
                    pcAppId: cur.pcAppId,
                    bundleId: cur.bundleId,
                    displayName: cur.displayName,
                    version: cur.version,
                    iconB64: clean,
                    expiresAt: cur.expiresAt,
                    hoursRemaining: cur.hoursRemaining,
                    percentRemaining: cur.percentRemaining,
                    status: cur.status,
                    isFree7Day: cur.isFree7Day,
                    canRenewViaPc: cur.canRenewViaPc,
                    cachedLocalIpaPath: cur.cachedLocalIpaPath,
                    sourceLabel: cur.sourceLabel,
                    lastError: cur.lastError
                )
            }
        }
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

    // MARK: - Hybrid Renew & Multi-App Zero-PC Sequential Queue (v1.2.0)

    func renewAllApps() async {
        if hasRunningJob {
            openJobSheet()
            showBanner(
                l10n.t("يوجد تجديد شغّال بالفعل — تم فتح نافذة المتابعة", "A renewal is already running — reopening progress"),
                isError: false
            )
            return
        }
        switch activeMode {
        case .pcCompanion:
            do {
                let res = try await companionClient.refreshAll(config: currentCompanionConfig())
                let jobs = res.refreshedJobs ?? []
                if !jobs.isEmpty {
                    showBanner(
                        l10n.t("تم بدء تجديد \(jobs.count) تطبيق عبر كمبيوتر SignForge", "Started renewing \(jobs.count) app(s) via SignForge PC"),
                        isError: false
                    )
                    startPollingPcJobs(jobIds: jobs, title: l10n.renewAll)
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
            let renewable = apps.filter { $0.cachedLocalIpaPath != nil }
                .sorted { ($0.hoursRemaining ?? 999) < ($1.hoursRemaining ?? 999) }
            guard !renewable.isEmpty else {
                showBanner(
                    l10n.t("أضف ملفات الـ IPA إلى الخزنة أولاً لتجديدها في وضع Zero-PC", "Install or cache your IPA in the Vault first to renew in Zero-PC mode"),
                    isError: true
                )
                return
            }
            let dueFirst = renewable.filter { ($0.hoursRemaining ?? 999) <= 48 }
            let queue = dueFirst.isEmpty ? renewable : dueFirst
            await runZeroPcRenewalQueue(queue)
        case .offline:
            showBanner(l10n.statusOffline, isError: true)
        }
    }

    private func runZeroPcRenewalQueue(_ queue: [UnifiedShieldApp]) async {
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

        var succeeded = 0
        for (idx, app) in queue.enumerated() {
            guard let path = app.cachedLocalIpaPath else { continue }
            let readyPath = await prepareIpaForInPlaceRenewal(ipaPath: path, targetInstalledBundleId: app.bundleId)
            let batchLabel = queue.count > 1 ? "[\(idx + 1)/\(queue.count)] \(app.displayName)" : app.displayName
            let ok = await runZeroPcSideloadAndWait(ipaPath: readyPath, title: batchLabel)
            if ok {
                succeeded += 1
            } else {
                break
            }
        }
        await refreshHybridState()
        if succeeded > 0 {
            showBanner(
                l10n.t("تم تجديد \(succeeded) من \(queue.count) تطبيق بنجاح بدون كمبيوتر", "Renewed \(succeeded)/\(queue.count) app(s) cleanly in Zero-PC mode"),
                isError: false
            )
        }
    }

    func renewSingleApp(_ app: UnifiedShieldApp) async {
        if hasRunningJob {
            openJobSheet()
            showBanner(
                l10n.t("يوجد تجديد شغّال بالفعل — تم فتح نافذة المتابعة", "A renewal is already running — reopening progress"),
                isError: false
            )
            return
        }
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
            let readyPath = await prepareIpaForInPlaceRenewal(ipaPath: localPath, targetInstalledBundleId: app.bundleId)
            await startZeroPcSideload(ipaPath: readyPath, title: app.displayName)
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

    func installSelectedLocalIPAIntoContainer() async {
        guard let url = selectedIpaURL else {
            showBanner(l10n.t("اختر ملف IPA أولاً", "Select an .ipa file first"), isError: true)
            return
        }
        let cachedURL: URL
        if url.path.hasPrefix(ipaVaultDirectory.path) {
            cachedURL = url
        } else {
            cachedURL = (await cacheIpaToVaultAsync(from: url)) ?? url
        }
        let staged = await Task.detached(priority: .userInitiated) {
            ContainerBridge.stageLocalIpaToInbox(localIpaURL: cachedURL)
        }.value
        if let stagedURL = staged {
            ContainerBridge.relaunchWithStagedInboxIpa(stagedURL)
        } else {
            showBanner(
                l10n.t(
                    "تثبيت الحاوية متاح داخل SignForge-AllInOne — افتح الحاوية واضغط + لإضافة الملف.",
                    "Container install requires SignForge-AllInOne — open Container and tap + to add the IPA."
                ),
                isError: true
            )
        }
    }

    /// Downloads an HTTPS `.ipa` directly inside SignForge with progress & cancellation, stages it into
    /// Container `Inbox/`, and hands it cleanly to LiveContainer (never hits iOS 27 FrontBoard rejection).
    func installUrlIntoContainer(_ downloadURLString: String, title: String) async {
        guard ContainerBridge.isRunningInsideContainer else {
            _ = ContainerBridge.installUrlIntoContainer(downloadURLString)
            return
        }
        if hasRunningJob {
            openJobSheet()
            return
        }
        guard let dlUrl = URL(string: downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = dlUrl.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            showBanner(l10n.t("رابط التحميل غير صالح", "Invalid download URL"), isError: true)
            return
        }

        let opToken = UUID()
        activeOperationToken = opToken
        activeJob = ActiveJobState(
            id: "container-dl",
            title: title,
            engineLabel: "All-in-One Container",
            isRustJob: false,
            status: "running",
            stage: "download",
            progress: 5,
            logs: [l10n.t("جاري تحميل \(title) لتثبيته داخل الحاوية...", "Downloading \(title) for Container installation...")],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        let downloader = StreamingIpaDownloader { frac in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeOperationToken == opToken else { return }
                self.activeJob?.progress = 5 + Int(frac * 85.0)
            }
        }
        activeDownloader = downloader
        defer {
            if activeDownloader === downloader {
                activeDownloader = nil
            }
        }

        do {
            let tmpUrl = try await downloader.download(from: dlUrl)
            defer { try? FileManager.default.removeItem(at: tmpUrl) }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }

            let cleanTitle = title.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            let fileName = (cleanTitle.isEmpty ? "ContainerApp" : cleanTitle) + ".ipa"
            guard let cached = await cacheIpaToVaultAsync(from: tmpUrl, customName: fileName) else {
                throw URLError(.cannotCreateFile)
            }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            activeJob?.progress = 95
            let staged = await Task.detached(priority: .userInitiated) {
                ContainerBridge.stageLocalIpaToInbox(localIpaURL: cached)
            }.value
            guard activeOperationToken == opToken else { return }
            if let stagedURL = staged {
                activeJob?.status = "completed"
                activeJob?.stage = "done"
                activeJob?.progress = 100
                isJobSheetPresented = false
                activeJob = nil
                ContainerBridge.relaunchWithStagedInboxIpa(stagedURL)
            } else {
                throw NSError(domain: "SignForgeContainer", code: 20, userInfo: [NSLocalizedDescriptionKey: "Failed to stage IPA into Container Inbox"])
            }
        } catch is CancellationError {
            return
        } catch {
            guard activeOperationToken == opToken else { return }
            activeJob?.status = "failed"
            activeJob?.stage = "error"
            activeJob?.error = error.localizedDescription
        }
    }

    func installSelectedLocalIPA(overrideMode: HybridModePreference? = nil) async {
        if hasRunningJob {
            openJobSheet()
            showBanner(
                l10n.t("توجد عملية تثبيت شغّالة بالفعل — تم فتح نافذة المتابعة", "An install job is already running — reopening progress"),
                isError: false
            )
            return
        }
        guard let url = selectedIpaURL else {
            showBanner(l10n.t("اختر ملف IPA أولاً", "Select an .ipa file first"), isError: true)
            return
        }
        let pref = overrideMode ?? modePreference
        let cachedURL: URL
        if url.path.hasPrefix(ipaVaultDirectory.path) {
            cachedURL = url
        } else {
            cachedURL = (await cacheIpaToVaultAsync(from: url)) ?? url
        }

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
        isJobSheetPresented = true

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

    func startZeroPcSideload(ipaPath: String, title: String, replacingPlaceholder: Bool = false) async {
        if hasRunningJob && !replacingPlaceholder {
            openJobSheet()
            showBanner(
                l10n.t("توجد عملية توقيع شغّالة بالفعل — تم فتح نافذة المتابعة", "A signing job is already running — reopening progress"),
                isError: false
            )
            return
        }
        guard !pairingPath.isEmpty else {
            if replacingPlaceholder {
                activeJob = nil
                isJobSheetPresented = false
            }
            showBanner(l10n.t("ملف الاقتران (.mobiledevicepairing) غير موجود — استورده من تبويب الربط", "Missing .mobiledevicepairing file — import it in the Pairing tab"), isError: true)
            selectedTab = 3
            return
        }
        guard !appleIdEmail.isEmpty, !appleIdPassword.isEmpty else {
            if replacingPlaceholder {
                activeJob = nil
                isJobSheetPresented = false
            }
            showBanner(l10n.t("أدخل حساب Apple ID في تبويب الربط (محفظة Keychain) للتوقيع بدون كمبيوتر", "Enter your Apple ID in the Pairing tab (Keychain) for on-device Zero-PC signing"), isError: true)
            selectedTab = 3
            return
        }

        let targetIp = normalizedLocalVpnIp
        let serial = pairingValidation?.udid ?? (targetDeviceUdid.isEmpty ? "signforge-mobile" : targetDeviceUdid)
        let start = await RustCoreBridge.shared.startSideload(
            ipaPath: ipaPath,
            pairingPath: pairingPath,
            deviceIp: targetIp,
            appleId: appleIdEmail,
            applePassword: appleIdPassword,
            anisetteUrl: anisetteUrl,
            anisetteSerial: serial
        )

        guard start.ok, let jobId = start.jobId else {
            let errMsg = start.error ?? "Failed to start on-device sideload job"
            if replacingPlaceholder {
                activeJob?.status = "failed"
                activeJob?.stage = "error"
                activeJob?.error = errMsg
                activeJob?.logs.append("Error: \(errMsg)")
            }
            showBanner(errMsg, isError: true)
            return
        }

        activeJob = ActiveJobState(
            id: jobId,
            title: title,
            engineLabel: "Zero-PC Rust Engine (\(targetIp))",
            isRustJob: true,
            status: "running",
            stage: "init",
            progress: 5,
            logs: ["Started pure-Rust on-device signer (isideload + idevice)"],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        startPollingRustJob(jobId: jobId)
    }

    private func runZeroPcSideloadAndWait(ipaPath: String, title: String) async -> Bool {
        let targetIp = normalizedLocalVpnIp
        let serial = pairingValidation?.udid ?? (targetDeviceUdid.isEmpty ? "signforge-mobile" : targetDeviceUdid)
        let start = await RustCoreBridge.shared.startSideload(
            ipaPath: ipaPath,
            pairingPath: pairingPath,
            deviceIp: targetIp,
            appleId: appleIdEmail,
            applePassword: appleIdPassword,
            anisetteUrl: anisetteUrl,
            anisetteSerial: serial
        )
        guard start.ok, let jobId = start.jobId else {
            showBanner(start.error ?? "Failed to start Zero-PC renewal", isError: true)
            return false
        }

        jobPollTask?.cancel()
        activeJob = ActiveJobState(
            id: jobId,
            title: title,
            engineLabel: "Zero-PC Rust Engine (\(targetIp))",
            isRustJob: true,
            status: "running",
            stage: "init",
            progress: 5,
            logs: ["Started Zero-PC sequential renewal for \(title)"],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        var consecutiveMisses = 0
        while !Task.isCancelled {
            guard activeJob?.id == jobId else { return false }
            let env = await RustCoreBridge.shared.getJob(jobId: jobId)
            if env.ok, let snap = env.job {
                consecutiveMisses = 0
                let prevStatus = activeJob?.status
                activeJob?.status = snap.status
                activeJob?.stage = snap.stage
                activeJob?.progress = snap.progress
                activeJob?.logs = snap.logs
                activeJob?.error = snap.error
                activeJob?.twoFactor = snap.twoFactor
                if snap.status == "awaiting_2fa" && (!isJobSheetPresented || prevStatus != "awaiting_2fa") {
                    isJobSheetPresented = true
                    UINotificationFeedbackGenerator().notificationOccurred(.warning)
                }
                if snap.status == "completed" { return true }
                if snap.status == "failed" { return false }
            } else {
                consecutiveMisses += 1
                if consecutiveMisses >= 25 {
                    activeJob?.status = "failed"
                    activeJob?.stage = "error"
                    activeJob?.error = env.error ?? "Lost track of on-device signing job"
                    return false
                }
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        return false
    }

    func submitRustTwoFactor(action: String, code: String = "", phoneId: UInt32? = nil) async {
        guard let job = activeJob, job.isRustJob else { return }
        let (ok, err) = await RustCoreBridge.shared.submitTwoFactor(jobId: job.id, action: action, code: code, phoneId: phoneId)
        if !ok, let err = err {
            showBanner(err, isError: true)
        }
    }

    private func startPollingPcJob(jobId: String, title: String) {
        startPollingPcJobs(jobIds: [jobId], title: title)
    }

    private func startPollingPcJobs(jobIds: [String], title: String) {
        guard let firstId = jobIds.first else { return }
        jobPollTask?.cancel()
        let initialTitle = jobIds.count > 1 ? "[1/\(jobIds.count)] \(title)" : title
        activeJob = ActiveJobState(
            id: firstId,
            title: initialTitle,
            engineLabel: "SignForge PC (\(pcName))",
            isRustJob: false,
            status: "running",
            stage: "inspect",
            progress: 10,
            logs: [],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        let cfg = currentCompanionConfig()
        jobPollTask = Task { [weak self] in
            guard let self = self else { return }
            var anyCompleted = false
            for (idx, jobId) in jobIds.enumerated() {
                if Task.isCancelled { break }
                if idx > 0 {
                    self.activeJob = ActiveJobState(
                        id: jobId,
                        title: "[\(idx + 1)/\(jobIds.count)] \(title)",
                        engineLabel: "SignForge PC (\(self.pcName))",
                        isRustJob: false,
                        status: "running",
                        stage: "inspect",
                        progress: 10,
                        logs: [],
                        error: nil,
                        twoFactor: nil
                    )
                }
                var consecutiveErrors = 0
                while !Task.isCancelled {
                    guard self.activeJob?.id == jobId else { return }
                    do {
                        let dto = try await self.companionClient.fetchJob(config: cfg, jobId: jobId)
                        consecutiveErrors = 0
                        let lines = (dto.logs ?? []).map { $0.msg }
                        self.activeJob?.status = dto.status
                        self.activeJob?.stage = dto.stage
                        self.activeJob?.progress = dto.progress
                        self.activeJob?.logs = lines
                        self.activeJob?.error = dto.error

                        if dto.status == "completed" {
                            anyCompleted = true
                            break
                        }
                        if dto.status == "failed" {
                            if anyCompleted {
                                await self.refreshHybridState()
                            }
                            return
                        }
                    } catch {
                        consecutiveErrors += 1
                        self.activeJob?.logs.append("Poll warning (\(consecutiveErrors)/20): \(error.localizedDescription)")
                        if consecutiveErrors >= 20 {
                            self.activeJob?.status = "failed"
                            self.activeJob?.stage = "error"
                            self.activeJob?.error = self.l10n.t(
                                "انقطع الاتصال بكمبيوتر SignForge أثناء متابعة العملية: \(error.localizedDescription)",
                                "Lost connection to SignForge PC while tracking job: \(error.localizedDescription)"
                            )
                            return
                        }
                    }
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
            }
            if anyCompleted && !Task.isCancelled {
                await self.refreshHybridState()
            }
        }
    }

    private func startPollingRustJob(jobId: String) {
        jobPollTask?.cancel()
        jobPollTask = Task { [weak self] in
            guard let self = self else { return }
            var consecutiveMisses = 0
            while !Task.isCancelled {
                guard self.activeJob?.id == jobId else { break }
                let env = await RustCoreBridge.shared.getJob(jobId: jobId)
                if env.ok, let snap = env.job {
                    consecutiveMisses = 0
                    let prevStatus = self.activeJob?.status
                    self.activeJob?.status = snap.status
                    self.activeJob?.stage = snap.stage
                    self.activeJob?.progress = snap.progress
                    self.activeJob?.logs = snap.logs
                    self.activeJob?.error = snap.error
                    self.activeJob?.twoFactor = snap.twoFactor

                    if snap.status == "awaiting_2fa" && (!self.isJobSheetPresented || prevStatus != "awaiting_2fa") {
                        self.isJobSheetPresented = true
                        UINotificationFeedbackGenerator().notificationOccurred(.warning)
                    }

                    if snap.status == "completed" || snap.status == "failed" {
                        if snap.status == "completed" {
                            await self.refreshHybridState()
                        }
                        break
                    }
                } else {
                    consecutiveMisses += 1
                    if consecutiveMisses >= 25 {
                        self.activeJob?.status = "failed"
                        self.activeJob?.stage = "error"
                        self.activeJob?.error = env.error ?? "Lost track of on-device signing job"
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
        recomputeAvailableRepoUpdates()
    }

    func refreshAllSources() async {
        loadingSources = true
        defer { loadingSources = false }
        let snapshot = sources
        await withTaskGroup(of: Void.self) { group in
            for rec in snapshot {
                group.addTask { [weak self] in
                    await self?.fetchSingleSource(rec)
                }
            }
        }
        recomputeAvailableRepoUpdates()
    }

    private func fetchSingleSource(_ rec: RepoSourceRecord) async {
        guard let url = URL(string: rec.url) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("SignForgeMobile/\(AppMetadata.appVersion)", forHTTPHeaderField: "User-Agent")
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
            recomputeAvailableRepoUpdates()
        } catch {
            // Keep existing cached entries if a remote source is temporarily offline
        }
    }

    func installRepoApp(_ app: AltStoreRepoApp) async {
        if hasRunningJob {
            openJobSheet()
            showBanner(
                l10n.t("توجد عملية تثبيت شغّالة بالفعل — تم فتح نافذة المتابعة", "An install job is already running — reopening progress"),
                isError: false
            )
            return
        }
        guard let dlStr = app.effectiveDownloadURL, let dlUrl = URL(string: dlStr) else {
            showBanner("No download URL available for \(app.name)", isError: true)
            return
        }

        let safeFile = "\(app.bundleIdentifier ?? app.name).ipa"
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: " ", with: "_")

        if case .pcCompanion = activeMode, modePreference != .zeroPcOnly {
            var udid = targetDeviceUdid
            if udid.isEmpty {
                udid = pcDevices.first(where: { $0.paired == true })?.udid ?? pcDevices.first?.udid ?? ""
            }
            if !udid.isEmpty {
                let opToken = UUID()
                activeOperationToken = opToken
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
                isJobSheetPresented = true
                do {
                    let job = try await companionClient.sideloadRepoURL(
                        config: currentCompanionConfig(),
                        url: dlStr,
                        filename: safeFile,
                        deviceUdid: udid
                    )
                    guard activeOperationToken == opToken else { return }
                    startPollingPcJob(jobId: job.id, title: app.name)
                    return
                } catch {
                    guard activeOperationToken == opToken else { return }
                    activeJob?.status = "failed"
                    activeJob?.stage = "error"
                    activeJob?.error = error.localizedDescription
                    return
                }
            }
        }

        let opToken = UUID()
        activeOperationToken = opToken
        activeJob = ActiveJobState(
            id: "repo-dl",
            title: app.name,
            engineLabel: "Zero-PC Rust Engine (\(normalizedLocalVpnIp))",
            isRustJob: false,
            status: "running",
            stage: "download",
            progress: 8,
            logs: [l10n.t("جاري تحميل \(app.name) إلى خزنة الآيفون...", "Downloading \(app.name) into on-device IPA Vault...")],
            error: nil,
            twoFactor: nil
        )
        isJobSheetPresented = true

        let downloader = StreamingIpaDownloader { frac in
            Task { @MainActor [weak self] in
                guard let self = self, self.activeOperationToken == opToken else { return }
                self.activeJob?.progress = 8 + Int(frac * 35.0)
            }
        }
        activeDownloader = downloader
        defer {
            if activeDownloader === downloader {
                activeDownloader = nil
            }
        }

        do {
            let tmpUrl = try await downloader.download(from: dlUrl)
            defer { try? FileManager.default.removeItem(at: tmpUrl) }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            guard let cached = await cacheIpaToVaultAsync(from: tmpUrl, customName: safeFile) else {
                throw URLError(.cannotCreateFile)
            }
            guard activeOperationToken == opToken, !Task.isCancelled else { return }
            await startZeroPcSideload(ipaPath: cached.path, title: app.name, replacingPlaceholder: true)
        } catch is CancellationError {
            return
        } catch {
            guard activeOperationToken == opToken else { return }
            activeJob?.status = "failed"
            activeJob?.stage = "error"
            activeJob?.error = error.localizedDescription
            activeJob?.logs.append("Download error: \(error.localizedDescription)")
        }
    }

    // MARK: - v1.5.0: On-Device Tweak Staging, Zero-PC JIT, Curated Open-Source Repos & Smart Updates

    var curatedOpenSourceRepos: [CuratedRepoItem] {
        [
            CuratedRepoItem(
                id: "altstore-official",
                name: "AltStore Official",
                url: "https://apps.altstore.io",
                category: "Official & Emulators",
                summaryAr: "دليل AltStore الرسمي ويضم محاكي Delta وتطبيقات مفتوحة المصدر موثّقة.",
                summaryEn: "Official AltStore catalog including Delta Emulator and verified open-source apps."
            ),
            CuratedRepoItem(
                id: "sidestore-community",
                name: "SideStore Community",
                url: "https://community-apps.sidestore.io/sidecommunity.json",
                category: "Open-Source",
                summaryAr: "تطبيقات وأدوات ومحاكيات مفتوحة المصدر منتقاة بإشراف SideStore.",
                summaryEn: "Curated open-source utilities, emulators, and community iOS projects."
            ),
            CuratedRepoItem(
                id: "utm-official",
                name: "UTM Virtual Machines",
                url: "https://alt.getutm.app",
                category: "Virtualization & JIT",
                summaryAr: "إصدارات UTM الرسمية مفتوحة المصدر لتشغيل أنظمة التشغيل الافتراضية (تدعم JIT).",
                summaryEn: "Official UTM & UTM SE open-source QEMU virtual machine releases (JIT-ready)."
            ),
            CuratedRepoItem(
                id: "provenance-official",
                name: "Provenance Emulator",
                url: "https://provenance-emu.com/apps.json",
                category: "Emulators & JIT",
                summaryAr: "محاكي ألعاب كلاسيكية متعدد الأنظمة مفتوح المصدر مباشرة من فريق Provenance.",
                summaryEn: "Multi-system open-source retro gaming emulator directly from Provenance."
            ),
        ]
    }

    private func normalizedBundleIdForUpdate(_ bid: String) -> String {
        let lower = bid.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = lower.split(separator: ".")
        if let last = parts.last, last.count == 10, last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), parts.count >= 3 {
            return parts.dropLast().joined(separator: ".")
        }
        return lower
    }

    private func isNewerVersion(_ installed: String, candidate: String) -> Bool {
        func nums(_ v: String) -> [Int] {
            let cleaned = v.trimmingCharacters(in: .whitespacesAndNewlines)
            var out: [Int] = []
            var cur = ""
            for ch in cleaned {
                if ch.isNumber {
                    cur.append(ch)
                } else if !cur.isEmpty {
                    if let n = Int(cur) { out.append(n) }
                    cur = ""
                }
            }
            if !cur.isEmpty, let n = Int(cur) { out.append(n) }
            return out.isEmpty ? [0] : out
        }
        var a = nums(installed)
        var b = nums(candidate)
        let n = max(a.count, b.count)
        while a.count < n { a.append(0) }
        while b.count < n { b.append(0) }
        for i in 0..<n {
            if b[i] != a[i] { return b[i] > a[i] }
        }
        return false
    }

    private func recomputeAvailableRepoUpdates() {
        var latestByNormBid: [String: (AltStoreRepoApp, String)] = [:]
        for src in sources {
            for app in (repoAppsBySource[src.id] ?? []) {
                guard let bid = app.bundleIdentifier, !bid.isEmpty else { continue }
                let norm = normalizedBundleIdForUpdate(bid)
                if let existing = latestByNormBid[norm] {
                    if isNewerVersion(existing.0.effectiveVersion, candidate: app.effectiveVersion) {
                        latestByNormBid[norm] = (app, src.name)
                    }
                } else {
                    latestByNormBid[norm] = (app, src.name)
                }
            }
        }

        var updates: [SmartRepoUpdate] = []
        var seen = Set<String>()
        for cApp in containerApps {
            let norm = normalizedBundleIdForUpdate(cApp.bundleId)
            if let (repoApp, srcName) = latestByNormBid[norm],
               isNewerVersion(cApp.version, candidate: repoApp.effectiveVersion),
               !seen.contains(norm) {
                seen.insert(norm)
                updates.append(SmartRepoUpdate(
                    installedBundleId: cApp.bundleId,
                    displayName: cApp.displayName,
                    installedVersion: cApp.version,
                    latestVersion: repoApp.effectiveVersion,
                    sourceName: srcName,
                    repoApp: repoApp,
                    isContainerApp: true
                ))
            }
        }
        for sApp in apps {
            let norm = normalizedBundleIdForUpdate(sApp.bundleId)
            if let (repoApp, srcName) = latestByNormBid[norm],
               isNewerVersion(sApp.version, candidate: repoApp.effectiveVersion),
               !seen.contains(norm) {
                seen.insert(norm)
                updates.append(SmartRepoUpdate(
                    installedBundleId: sApp.bundleId,
                    displayName: sApp.displayName,
                    installedVersion: sApp.version,
                    latestVersion: repoApp.effectiveVersion,
                    sourceName: srcName,
                    repoApp: repoApp,
                    isContainerApp: false
                ))
            }
        }
        availableRepoUpdates = updates
    }

    func stageIncomingTweakFile(_ sourceUrl: URL) -> URL? {
        let accessed = sourceUrl.startAccessingSecurityScopedResource()
        defer { if accessed { sourceUrl.stopAccessingSecurityScopedResource() } }
        let fname = sourceUrl.lastPathComponent
        let low = fname.lowercased()
        guard low.hasSuffix(".dylib") || low.hasSuffix(".deb") else {
            showBanner(l10n.t("يدعم حقن التويكات ملفات .dylib و .deb فقط", "Tweak injector supports .dylib and .deb files"), isError: true)
            return nil
        }
        let stageDir = documentsDirectory.appendingPathComponent("Tweaks_Stage", isDirectory: true)
        try? FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        let dst = stageDir.appendingPathComponent(fname)
        let canonSrc = sourceUrl.resolvingSymlinksInPath()
        let canonDst = dst.resolvingSymlinksInPath()
        if canonSrc == canonDst {
            return dst
        }
        try? FileManager.default.removeItem(at: dst)
        do {
            try FileManager.default.copyItem(at: sourceUrl, to: dst)
            return dst
        } catch {
            showBanner(l10n.t("تعذر نسخ ملف التويك: \(error.localizedDescription)", "Could not stage tweak: \(error.localizedDescription)"), isError: true)
            return nil
        }
    }

    func enableJitForApp(bundleId: String, displayName: String) async {
        let cleanPairing = pairingPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPairing.isEmpty else {
            showBanner(l10n.t("استورد ملف الاقتران .mobiledevicepairing في تبويب الربط أولاً", "Import your .mobiledevicepairing file in Pairing first"), isError: true)
            return
        }
        isEnablingJitBundleId = bundleId
        defer { isEnablingJitBundleId = nil }
        let res = await RustCoreBridge.shared.enableJit(
            pairingPath: cleanPairing,
            deviceIp: normalizedLocalVpnIp,
            bundleId: bundleId
        )
        if res.ok {
            let pidStr = res.pid.map { " (PID \($0))" } ?? ""
            showBanner(
                l10n.t(
                    "تم تفعيل تسريع JIT بنجاح لتطبيق \(displayName)\(pidStr)",
                    "Hardware JIT armed for \(displayName)\(pidStr)"
                ),
                isError: false
            )
        } else {
            showBanner(res.error ?? l10n.t("فشل تفعيل JIT — تأكد من تشغيل LocalDevVPN", "JIT failed — ensure LocalDevVPN is connected"), isError: true)
        }
    }

    func checkForSignForgeUpdate() async {
        guard let url = URL(string: "https://api.github.com/repos/mostafaelzanaty865-max/SignForge/releases/latest") else { return }
        isCheckingUpdate = true
        defer { isCheckingUpdate = false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        req.setValue("SignForgeMobile/\(AppMetadata.appVersion)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                showBanner(l10n.t("استجابة غير صالحة من GitHub", "Invalid response from GitHub"), isError: true)
                return
            }
            guard (200...299).contains(http.statusCode) else {
                showBanner(
                    l10n.t(
                        "تعذر فحص التحديثات من GitHub (HTTP \(http.statusCode))",
                        "GitHub update check failed (HTTP \(http.statusCode))"
                    ),
                    isError: true
                )
                return
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = obj["tag_name"] as? String else {
                showBanner(l10n.t("تعذر قراءة بيانات الإصدار من GitHub", "Could not parse GitHub release metadata"), isError: true)
                return
            }
            let cleanLatest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
            latestReleaseTag = cleanLatest
            latestReleaseUrl = (obj["html_url"] as? String) ?? "https://github.com/mostafaelzanaty865-max/SignForge/releases/latest"
            if isNewerVersion(AppMetadata.appVersion, candidate: cleanLatest) {
                showBanner(
                    l10n.t("يتوفر تحديث جديد لـ SignForge: v\(cleanLatest)", "New SignForge release available: v\(cleanLatest)"),
                    isError: false
                )
            } else {
                showBanner(
                    l10n.t("أنت على أحدث إصدار (v\(AppMetadata.appVersion))", "You are up to date (v\(AppMetadata.appVersion))"),
                    isError: false
                )
            }
        } catch {
            showBanner(l10n.t("تعذر التحقق من التحديثات حالياً", "Could not reach GitHub releases"), isError: true)
        }
    }
}
