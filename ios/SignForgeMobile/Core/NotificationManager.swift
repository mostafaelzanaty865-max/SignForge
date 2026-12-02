// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import UserNotifications

enum NotificationManager {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    static func scheduleExpiryAlerts(for apps: [UnifiedShieldApp], enabled: Bool, lang: AppLanguage) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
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
