// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import BackgroundTasks
import Foundation

#if canImport(AppIntents)
import AppIntents

@available(iOS 16.0, *)
struct RenewAllSignForgeAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "Renew All SignForge Apps"
    static var description = IntentDescription(
        "Automatically renews due sideloaded apps via SignForge PC Wi-Fi or on-device Zero-PC (LocalDevVPN) without manual steps."
    )
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = AppStore.shared
        await store.refreshHybridState()
        await store.renewAllApps()
        let msg = store.l10n.t(
            "بدأ SignForge عملية تجديد التطبيقات المستحقة تلقائياً.",
            "SignForge started renewing all due apps automatically."
        )
        return .result(dialog: IntentDialog("\(msg)"))
    }
}

@available(iOS 16.0, *)
struct CheckSignForgeShieldIntent: AppIntent {
    static var title: LocalizedStringResource = "Check SignForge 7-Day Shield"
    static var description = IntentDescription("Checks how many days remain before your sideloaded apps expire.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = AppStore.shared
        await store.refreshHybridState()
        let count = store.apps.count
        let soonest = store.apps.compactMap { $0.hoursRemaining }.min()
        let summary: String
        if count == 0 {
            summary = store.l10n.t(
                "لا توجد تطبيقات متصلة حالياً — تأكد من تشغيل SignForge PC أو LocalDevVPN.",
                "No reachable apps detected — ensure SignForge PC or LocalDevVPN is active."
            )
        } else {
            let formatted = store.l10n.formatHoursRemaining(soonest)
            summary = store.l10n.t(
                "يوجد \(count) تطبيق محمي — أقرب موعد انتهاء بعد \(formatted).",
                "\(count) app(s) tracked — next expiry in \(formatted)."
            )
        }
        return .result(dialog: IntentDialog("\(summary)"))
    }
}

@available(iOS 17.0, *)
struct SignForgeShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RenewAllSignForgeAppsIntent(),
            phrases: [
                "Renew apps with \(.applicationName)",
                "Auto renew \(.applicationName)"
            ],
            shortTitle: "Renew Apps",
            systemImageName: "arrow.triangle.2.circlepath.circle.fill"
        )
        AppShortcut(
            intent: CheckSignForgeShieldIntent(),
            phrases: [
                "Check shield in \(.applicationName)",
                "App expiry in \(.applicationName)"
            ],
            shortTitle: "Check 7-Day Shield",
            systemImageName: "shield.lefthalf.filled"
        )
    }
}
#endif

/// Schedules iOS Background App Refresh (`BGAppRefreshTask`) so SignForge checks & renews apps silently in the background.
enum BackgroundRenewalScheduler {
    static let taskIdentifier = "com.signforge.mobile.autorefresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    static func scheduleNext() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        // Wake up roughly every 6 hours when device is idle/charging
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func handle(_ task: BGAppRefreshTask) {
        scheduleNext()

        let work = Task { @MainActor in
            let store = AppStore.shared
            await store.refreshHybridState()
            await store.pollContainerNotificationRelays()
            let hasDue = store.apps.contains { ($0.hoursRemaining ?? 999) <= 48 }
            if hasDue && store.activeMode != .offline {
                await store.renewAllApps()
            }
            task.setTaskCompleted(success: true)
        }

        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }
}
