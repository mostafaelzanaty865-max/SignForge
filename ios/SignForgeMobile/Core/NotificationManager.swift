// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import UserNotifications

/// Handles foreground notification presentation and 1-tap deep-launch directly into Container apps.
final class SignForgeNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SignForgeNotificationDelegate()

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
            Task { @MainActor in
                ContainerBridge.launchContainerApp(folderName: folder, dataUUID: uuid)
            }
        }
        completionHandler()
    }
}

enum NotificationManager {
    private static let relayStorageKey = "sf_container_notification_relays"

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
            "إشعار تجريبي من الحاوية — اضغط هنا لفتح \(app.displayName) مباشرة بأداء 100%",
            "Container notification active — tap to launch \(app.displayName) directly"
        )
        content.sound = .default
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
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Per-Container Smart Push Relay (ntfy.sh / Self-Hosted Webhook -> Tap-to-Launch)

    static func loadRelayConfigs() -> [String: ContainerRelayConfig] {
        guard let data = UserDefaults.standard.data(forKey: relayStorageKey),
              let decoded = try? JSONDecoder().decode([String: ContainerRelayConfig].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveRelayConfig(folderName: String, ntfyUrl: String) {
        var map = loadRelayConfigs()
        let clean = ntfyUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            map.removeValue(forKey: folderName)
        } else {
            let existingLast = map[folderName]?.lastSeenId
            map[folderName] = ContainerRelayConfig(ntfyUrl: clean, lastSeenId: existingLast)
        }
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: relayStorageKey)
        }
    }

    /// Polls any configured ntfy.sh / JSON notification relay endpoints and posts tap-to-open iOS banners.
    static func pollConfiguredRelays(for apps: [ContainerAppItem]) async -> Int {
        var map = loadRelayConfigs()
        guard !map.isEmpty else { return 0 }

        struct NtfyEvent: Decodable {
            let id: String?
            let event: String?
            let title: String?
            let message: String?
        }

        var deliveredCount = 0
        let center = UNUserNotificationCenter.current()

        for app in apps {
            guard var cfg = map[app.folderName] else { continue }
            let base = cfg.ntfyUrl.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard base.lowercased().hasPrefix("https://") || base.lowercased().hasPrefix("http://") else { continue }

            let pollStr = base.contains("/json") ? base : "\(base)/json?poll=1&since=6h"
            guard let url = URL(string: pollStr) else { continue }

            var req = URLRequest(url: url)
            req.timeoutInterval = 8.0
            req.setValue("SignForgeMobile/1.2", forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await URLSession.shared.data(for: req)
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

                // Deliver only events newer than lastSeenId (or the latest 1 event on first poll)
                let toPost: [NtfyEvent]
                if let lastId = cfg.lastSeenId,
                   let idx = events.lastIndex(where: { $0.id == lastId }) {
                    toPost = Array(events.suffix(from: events.index(after: idx)).suffix(3))
                } else {
                    toPost = Array(events.suffix(1))
                }

                for ev in toPost {
                    let content = UNMutableNotificationContent()
                    content.title = (ev.title?.isEmpty == false) ? "\(app.displayName) · \(ev.title!)" : app.displayName
                    content.body = ev.message ?? ""
                    content.sound = .default
                    var info: [AnyHashable: Any] = ["sf_container_folder": app.folderName]
                    if let uuid = app.dataUUID, !uuid.isEmpty {
                        info["sf_container_uuid"] = uuid
                    }
                    content.userInfo = info

                    let notifReq = UNNotificationRequest(
                        identifier: "sf_relay_\(ev.id ?? UUID().uuidString)",
                        content: content,
                        trigger: nil
                    )
                    try? await center.add(notifReq)
                    deliveredCount += 1
                }

                if let newestId = events.last?.id {
                    cfg.lastSeenId = newestId
                    map[app.folderName] = cfg
                }
            } catch {
                // Ignore transient offline relay polls
            }
        }

        if let encoded = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(encoded, forKey: relayStorageKey)
        }
        return deliveredCount
    }
}
