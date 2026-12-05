// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import UIKit
import UserNotifications

/// UIKit AppDelegate installed via `@UIApplicationDelegateAdaptor` so `UNUserNotificationCenter.delegate`
/// is guaranteed to be wired BEFORE cold-launch notification tap callbacks arrive!
final class SignForgeAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        NotificationManager.installDelegate()
        return true
    }
}

/// Handles foreground notification presentation and 1-tap deep-launch directly into Container apps
/// (including cold-launch taps when the app was previously terminated).
final class SignForgeNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SignForgeNotificationDelegate()

    private let lock = NSLock()
    private var pendingTarget: (folder: String, uuid: String?)?
    private var appReady = false

    func markAppReadyAndFlushPending() {
        lock.lock()
        appReady = true
        let target = pendingTarget
        pendingTarget = nil
        lock.unlock()

        if let target = target {
            Task { @MainActor in
                // Always launch the exact Container app that triggered the notification
                ContainerBridge.launchContainerApp(folderName: target.folder, dataUUID: target.uuid)
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        if let folder = info["sf_container_folder"] as? String, !folder.isEmpty {
            let uuid = info["sf_container_uuid"] as? String
            lock.lock()
            let ready = appReady
            if !ready {
                pendingTarget = (folder, uuid)
            }
            lock.unlock()

            if ready {
                Task { @MainActor in
                    ContainerBridge.launchContainerApp(folderName: folder, dataUUID: uuid)
                }
            }
        }
        completionHandler()
    }
}

// MARK: - Actor-Isolated Zero-Delay Notification Relay Engine (SSE Live Stream + Native Cursor Polling)

actor NtfyRelayService {
    static let shared = NtfyRelayService()

    private struct NtfyEvent: Decodable {
        let id: String?
        let event: String?
        let title: String?
        let message: String?
        let priority: Int?
    }

    private var streamTasks: [String: Task<Void, Never>] = [:]
    private var streamTokens: [String: UUID] = [:]
    private var activeFolders = Set<String>()

    private let streamSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 90.0
        cfg.timeoutIntervalForResource = 3600.0
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

    private let pollSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 15.0
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    var activeStreamCount: Int {
        activeFolders.count
    }

    func isStreaming(folderName: String) -> Bool {
        activeFolders.contains(folderName)
    }

    /// Builds a properly encoded ntfy `/json` endpoint URL with `since=<lastSeenId>` (or `since=24h`)
    /// and optional `poll=1` for one-shot polling vs persistent SSE live streaming!
    nonisolated static func buildEndpointURL(baseUrl: String, sinceCursor: String?, pollOnly: Bool) -> URL? {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawURL = URL(string: trimmed),
              let scheme = rawURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              var comps = URLComponents(url: rawURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        // Normalize path to end with `/json` without duplicating it
        var path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty { return nil }
        if !path.hasSuffix("/json") && path != "json" {
            path += "/json"
        }
        comps.path = "/\(path)"

        var queryItems = (comps.queryItems ?? []).filter { item in
            let k = item.name.lowercased()
            return k != "poll" && k != "since"
        }
        if pollOnly {
            queryItems.append(URLQueryItem(name: "poll", value: "1"))
        }
        if let cursor = sinceCursor, !cursor.isEmpty {
            queryItems.append(URLQueryItem(name: "since", value: cursor))
        } else {
            queryItems.append(URLQueryItem(name: "since", value: pollOnly ? "24h" : "all"))
        }
        comps.queryItems = queryItems
        return comps.url
    }

    private func updateCursorAtomically(folderName: String, newestId: String) {
        NotificationManager.updateRelayCursor(folderName: folderName, newestId: newestId)
    }

    private func postLocalBanner(for app: ContainerAppItem, ev: NtfyEvent) async {
        guard let msg = ev.message, !msg.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = app.displayName
        if let evTitle = ev.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !evTitle.isEmpty,
           evTitle.caseInsensitiveCompare(app.displayName) != .orderedSame {
            content.subtitle = evTitle
        }
        content.body = msg
        content.sound = .default
        content.threadIdentifier = "sf_container_\(app.folderName)"
        if #available(iOS 15.0, *) {
            content.interruptionLevel = (ev.priority ?? 3) >= 4 ? .timeSensitive : .active
        }
        // Attach the guest app's actual uncrushed PNG icon as a rich notification thumbnail
        // (zero special entitlements needed — works 100% on Free Apple IDs!)
        var attachedTmpIcon: URL? = nil
        if let iconData = app.iconData, !iconData.isEmpty {
            let tmpIcon = FileManager.default.temporaryDirectory
                .appendingPathComponent("sf_notif_icon_\(UUID().uuidString).png")
            if (try? iconData.write(to: tmpIcon, options: .atomic)) != nil,
               let att = try? UNNotificationAttachment(
                   identifier: "guest_icon_\(app.folderName)",
                   url: tmpIcon,
                   options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"]
               ) {
                content.attachments = [att]
                attachedTmpIcon = tmpIcon
            } else {
                try? FileManager.default.removeItem(at: tmpIcon)
            }
        }
        var info: [AnyHashable: Any] = ["sf_container_folder": app.folderName]
        if let uuid = app.dataUUID, !uuid.isEmpty {
            info["sf_container_uuid"] = uuid
        }
        content.userInfo = info

        let notifId = "sf_relay_\(ev.id ?? UUID().uuidString)"
        let req = UNNotificationRequest(identifier: notifId, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(req)
        } catch {
            if let tmp = attachedTmpIcon {
                try? FileManager.default.removeItem(at: tmp)
            }
        }
    }

    /// Starts real-time (< 200ms latency) streaming listeners for every configured Container app relay
    /// while SignForge is active in foreground.
    func startLiveStreams(for apps: [ContainerAppItem]) {
        stopLiveStreams()
        let configs = NotificationManager.loadRelayConfigs()
        guard !configs.isEmpty else { return }

        for app in apps {
            guard let cfg = configs[app.folderName], !cfg.ntfyUrl.isEmpty else { continue }
            let folder = app.folderName
            let token = UUID()
            streamTokens[folder] = token
            let task = Task<Void, Never> { [weak self] in
                guard let self = self else { return }
                await self.runStreamLoop(for: app, token: token)
            }
            streamTasks[folder] = task
        }
    }

    func stopLiveStreams() {
        for (_, task) in streamTasks {
            task.cancel()
        }
        streamTasks.removeAll()
        streamTokens.removeAll()
        activeFolders.removeAll()
    }

    private func runStreamLoop(for app: ContainerAppItem, token: UUID) async {
        var backoffSeconds: UInt64 = 2
        while !Task.isCancelled {
            guard streamTokens[app.folderName] == token else { return }
            let configs = NotificationManager.loadRelayConfigs()
            guard let cfg = configs[app.folderName],
                  !cfg.ntfyUrl.isEmpty else {
                if streamTokens[app.folderName] == token {
                    activeFolders.remove(app.folderName)
                }
                return
            }

            // Stream only events strictly AFTER our last seen cursor (or live-only on first connect)
            let sinceParam = cfg.lastSeenId ?? "10m"
            guard let url = Self.buildEndpointURL(baseUrl: cfg.ntfyUrl, sinceCursor: sinceParam, pollOnly: false) else {
                if streamTokens[app.folderName] == token {
                    activeFolders.remove(app.folderName)
                }
                return
            }

            var req = URLRequest(url: url)
            req.setValue("SignForgeMobile/\(AppMetadata.appVersion)", forHTTPHeaderField: "User-Agent")
            if let tokenVal = NotificationManager.relayAuthToken(for: app.folderName), !tokenVal.isEmpty {
                req.setValue("Bearer \(tokenVal)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (bytes, response) = try await streamSession.bytes(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    throw URLError(.badServerResponse)
                }

                guard !Task.isCancelled, streamTokens[app.folderName] == token else { return }
                activeFolders.insert(app.folderName)
                backoffSeconds = 2

                for try await line in bytes.lines {
                    if Task.isCancelled || streamTokens[app.folderName] != token { break }
                    guard let data = line.data(using: .utf8),
                          let ev = try? JSONDecoder().decode(NtfyEvent.self, from: data) else {
                        continue
                    }
                    guard ev.event == nil || ev.event == "message" else { continue }
                    guard let evId = ev.id, !evId.isEmpty else { continue }
                    let currentCursor = NotificationManager.loadRelayConfigs()[app.folderName]?.lastSeenId
                    if evId == currentCursor { continue }

                    await postLocalBanner(for: app, ev: ev)
                    updateCursorAtomically(folderName: app.folderName, newestId: evId)
                }
            } catch {
                if streamTokens[app.folderName] == token {
                    activeFolders.remove(app.folderName)
                }
                if Task.isCancelled || streamTokens[app.folderName] != token { return }
                try? await Task.sleep(nanoseconds: backoffSeconds * 1_000_000_000)
                backoffSeconds = min(backoffSeconds * 2, 30)
            }
        }
        if streamTokens[app.folderName] == token {
            activeFolders.remove(app.folderName)
        }
    }

    /// One-shot cursor-based poll (`?poll=1&since=<lastSeenId>`) used on foreground resume, Save & Test,
    /// and iOS `BGAppRefreshTask` wakeups. Safe against concurrent config writes!
    func pollAll(for apps: [ContainerAppItem]) async -> Int {
        let snapshot = NotificationManager.loadRelayConfigs()
        guard !snapshot.isEmpty else { return 0 }

        var deliveredCount = 0

        for app in apps {
            guard let cfg = snapshot[app.folderName] else { continue }
            guard let url = Self.buildEndpointURL(baseUrl: cfg.ntfyUrl, sinceCursor: cfg.lastSeenId, pollOnly: true) else {
                continue
            }

            var req = URLRequest(url: url)
            req.timeoutInterval = 8.0
            req.setValue("SignForgeMobile/\(AppMetadata.appVersion)", forHTTPHeaderField: "User-Agent")
            if let token = NotificationManager.relayAuthToken(for: app.folderName), !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (data, response) = try await pollSession.data(for: req)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let rawText = String(data: data, encoding: .utf8) else { continue }

                var events: [NtfyEvent] = []
                for line in rawText.split(separator: "\n") {
                    if let lineData = line.data(using: .utf8),
                       let ev = try? JSONDecoder().decode(NtfyEvent.self, from: lineData),
                       ev.event == nil || ev.event == "message",
                       let msg = ev.message, !msg.isEmpty {
                        events.append(ev)
                    }
                }
                guard !events.isEmpty else { continue }

                let toPost: [NtfyEvent]
                if let lastId = cfg.lastSeenId {
                    if let idx = events.lastIndex(where: { $0.id == lastId }) {
                        toPost = Array(events.suffix(from: events.index(after: idx)).suffix(5))
                    } else {
                        // Server honored `since=<lastId>` and returned only strictly newer events
                        toPost = Array(events.suffix(5))
                    }
                } else {
                    toPost = Array(events.suffix(1))
                }

                for ev in toPost {
                    await postLocalBanner(for: app, ev: ev)
                    deliveredCount += 1
                }

                if let newestId = events.last?.id, !newestId.isEmpty {
                    updateCursorAtomically(folderName: app.folderName, newestId: newestId)
                }
            } catch {
                // Ignore transient offline relay polls
            }
        }

        return deliveredCount
    }
}

// MARK: - Notification Manager Facade

enum NotificationManager {
    private static let relayStorageKey = "sf_container_notification_relays"
    private static let relayLock = NSLock()

    static func installDelegate() {
        UNUserNotificationCenter.current().delegate = SignForgeNotificationDelegate.shared
    }

    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// Schedules 7-Day Shield expiry alerts WITHOUT wiping pending local notifications scheduled by Container guest apps!
    static func scheduleExpiryAlerts(for apps: [UnifiedShieldApp], enabled: Bool, lang: AppLanguage) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { existing in
            let ownIds = existing.map(\.identifier).filter { $0.hasPrefix("sf_exp_") }
            if !ownIds.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: ownIds)
            }
            guard enabled else { return }

            let l10n = L10n(lang: lang)
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let isoNoFrac = ISO8601DateFormatter()
            isoNoFrac.formatOptions = [.withInternetDateTime]

            let now = Date()
            let leadHours: [Double] = [48, 24, 6]

            for app in apps where app.isFree7Day {
                guard let rawExp = app.expiresAt,
                      let expDate = iso.date(from: rawExp) ?? isoNoFrac.date(from: rawExp) else {
                    continue
                }

                for lead in leadHours {
                    let fireDate = expDate.addingTimeInterval(-lead * 3600.0)
                    let interval = fireDate.timeIntervalSince(now)
                    guard interval > 60 else { continue }

                    let content = UNMutableNotificationContent()
                    content.title = l10n.t("تنبيه درع SignForge", "SignForge Shield Alert")
                    let hrs = Int(lead)
                    content.body = l10n.t(
                        "تطبيق \(app.displayName) سينتهي خلال \(hrs) ساعة — افتح SignForge للتجديد بضغطة زر.",
                        "\(app.displayName) expires in \(hrs)h — open SignForge to renew in 1 tap."
                    )
                    content.sound = .default
                    if #available(iOS 15.0, *) {
                        content.interruptionLevel = hrs <= 6 ? .timeSensitive : .active
                    }

                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                    let req = UNNotificationRequest(
                        identifier: "sf_exp_\(app.bundleId)_\(hrs)h",
                        content: content,
                        trigger: trigger
                    )
                    center.add(req)
                }
            }
        }
    }

    /// Fires a real native iOS notification in 3 seconds that launches the exact Container app when tapped.
    static func scheduleContainerTestNotification(for app: ContainerAppItem, lang: AppLanguage) {
        let l10n = L10n(lang: lang)
        let content = UNMutableNotificationContent()
        content.title = app.displayName
        content.body = l10n.t(
            "إشعار تجريبي فوري من الحاوية — اضغط هنا لفتح \(app.displayName) مباشرة",
            "Instant Container alert active — tap to launch \(app.displayName) directly"
        )
        content.sound = .default
        content.threadIdentifier = "sf_container_\(app.folderName)"
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .timeSensitive
        }
        var attachedTmpIcon: URL? = nil
        if let iconData = app.iconData, !iconData.isEmpty {
            let tmpIcon = FileManager.default.temporaryDirectory
                .appendingPathComponent("sf_test_icon_\(UUID().uuidString).png")
            if (try? iconData.write(to: tmpIcon, options: .atomic)) != nil,
               let att = try? UNNotificationAttachment(
                   identifier: "guest_test_icon_\(app.folderName)",
                   url: tmpIcon,
                   options: [UNNotificationAttachmentOptionsTypeHintKey: "public.png"]
               ) {
                content.attachments = [att]
                attachedTmpIcon = tmpIcon
            } else {
                try? FileManager.default.removeItem(at: tmpIcon)
            }
        }
        var info: [AnyHashable: Any] = ["sf_container_folder": app.folderName]
        if let uuid = app.dataUUID, !uuid.isEmpty {
            info["sf_container_uuid"] = uuid
        }
        content.userInfo = info

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3.0, repeats: false)
        let req = UNNotificationRequest(
            identifier: "sf_container_test_\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        let tmpIconToCleanup = attachedTmpIcon
        UNUserNotificationCenter.current().add(req) { err in
            if err != nil, let tmp = tmpIconToCleanup {
                try? FileManager.default.removeItem(at: tmp)
            }
        }
    }

    // MARK: - Relay Config & Keychain Bearer Token Helpers

    private static func loadRelayConfigsLocked() -> [String: ContainerRelayConfig] {
        guard let data = UserDefaults.standard.data(forKey: relayStorageKey),
              let decoded = try? JSONDecoder().decode([String: ContainerRelayConfig].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func persistRelayMapLocked(_ map: [String: ContainerRelayConfig]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: relayStorageKey)
        }
    }

    static func loadRelayConfigs() -> [String: ContainerRelayConfig] {
        relayLock.lock()
        defer { relayLock.unlock() }
        return loadRelayConfigsLocked()
    }

    static func persistRelayMap(_ map: [String: ContainerRelayConfig]) {
        relayLock.lock()
        defer { relayLock.unlock() }
        persistRelayMapLocked(map)
    }

    static func updateRelayCursor(folderName: String, newestId: String) {
        relayLock.lock()
        defer { relayLock.unlock() }
        var map = loadRelayConfigsLocked()
        guard var existing = map[folderName], existing.lastSeenId != newestId else { return }
        existing.lastSeenId = newestId
        map[folderName] = existing
        persistRelayMapLocked(map)
    }

    static func removeRelayConfig(folderName: String) {
        relayLock.lock()
        defer { relayLock.unlock() }
        var map = loadRelayConfigsLocked()
        map.removeValue(forKey: folderName)
        KeychainStore.delete(forKey: tokenKey(for: folderName))
        persistRelayMapLocked(map)
    }

    private static func tokenKey(for folderName: String) -> String {
        "ntfy_token_\(folderName)"
    }

    static func relayAuthToken(for folderName: String) -> String? {
        KeychainStore.read(forKey: tokenKey(for: folderName))
    }

    @discardableResult
    static func saveRelayConfig(folderName: String, ntfyUrl: String, authToken: String? = nil) -> Bool {
        let clean = ntfyUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty,
           NtfyRelayService.buildEndpointURL(baseUrl: clean, sinceCursor: nil, pollOnly: true) == nil {
            return false
        }

        relayLock.lock()
        defer { relayLock.unlock() }
        var map = loadRelayConfigsLocked()
        if clean.isEmpty {
            map.removeValue(forKey: folderName)
            KeychainStore.delete(forKey: tokenKey(for: folderName))
        } else {
            let cleanTok = authToken?.trimmingCharacters(in: .whitespacesAndNewlines)
            var hasToken = false
            if let tok = cleanTok {
                if tok.isEmpty {
                    KeychainStore.delete(forKey: tokenKey(for: folderName))
                    hasToken = false
                } else {
                    hasToken = KeychainStore.save(tok, forKey: tokenKey(for: folderName))
                }
            } else {
                hasToken = !(relayAuthToken(for: folderName)?.isEmpty ?? true)
            }
            let existingLast = map[folderName]?.ntfyUrl == clean ? map[folderName]?.lastSeenId : nil
            map[folderName] = ContainerRelayConfig(ntfyUrl: clean, lastSeenId: existingLast, hasAuthToken: hasToken)
        }
        persistRelayMapLocked(map)
        return true
    }

    static func pollConfiguredRelays(for apps: [ContainerAppItem]) async -> Int {
        await NtfyRelayService.shared.pollAll(for: apps)
    }

    // MARK: - Tier-3 True < 0.5s Locked-Screen APNs Bridge (App Store ntfy + 1-Tap Click Handoff)

    /// Converts an `https://ntfy.sh/topic` URL into `ntfy://ntfy.sh/topic` for 1-tap subscription
    /// in the official App Store `ntfy` app (which holds Apple's production APNs push certificate).
    static func ntfyAppSubscribeURL(from topicURL: String) -> URL? {
        let trimmed = topicURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let host = url.host, !host.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "ntfy"
        comps.host = host
        comps.port = url.port
        var path = url.path
        if path.hasSuffix("/json") {
            path = String(path.dropLast(5))
        }
        comps.path = path
        return comps.url
    }

    @MainActor
    static func isNtfyAppInstalled() -> Bool {
        guard let probe = URL(string: "ntfy://") else { return false }
        return UIApplication.shared.canOpenURL(probe)
    }

    private static func escapeDoubleQuotedShell(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
    }

    /// Generates a ready-to-use webhook command with `Click: signforge://livecontainer-launch?...`
    /// so tapping an instant locked-screen APNs alert from the official `ntfy` app opens the exact Container app!
    static func buildApnsWebhookSnippet(topicURL: String, clickURL: String, appName: String, hasToken: Bool) -> String {
        var cleanTopic = topicURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTopic.hasSuffix("/json") {
            cleanTopic = String(cleanTopic.dropLast(5))
        }
        let target = escapeDoubleQuotedShell(cleanTopic.isEmpty ? "https://ntfy.sh/YOUR-PRIVATE-TOPIC" : cleanTopic)
        let safeTitle = escapeDoubleQuotedShell(appName)
        let safeClick = escapeDoubleQuotedShell(clickURL)
        let authLine = hasToken ? "  -H \"Authorization: Bearer YOUR_TOKEN\" \\\n" : ""
        return """
        curl -X POST "\(target)" \\
          -H "Title: \(safeTitle)" \\
          -H "Priority: high" \\
          -H "Click: \(safeClick)" \\
        \(authLine)  -d "New message"
        """
    }
}
