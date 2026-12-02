// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

@main
struct SignForgeMobileApp: App {
    @UIApplicationDelegateAdaptor(SignForgeAppDelegate.self) private var appDelegate
    @ObservedObject private var store = AppStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        NotificationManager.installDelegate()
        BackgroundRenewalScheduler.register()

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.063, alpha: 1.0)
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let barAppearance = UINavigationBarAppearance()
        barAppearance.configureWithOpaqueBackground()
        barAppearance.backgroundColor = UIColor(red: 0.078, green: 0.078, blue: 0.082, alpha: 1.0)
        barAppearance.titleTextAttributes = [.foregroundColor: UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 1.0)]
        barAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor(red: 0.929, green: 0.929, blue: 0.929, alpha: 1.0)]
        UINavigationBar.appearance().standardAppearance = barAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = barAppearance
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environment(\.layoutDirection, store.language.layoutDirection)
                .preferredColorScheme(.dark)
                .task {
                    await store.bootstrap()
                }
                .onOpenURL { url in
                    store.handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { newPhase in
                    switch newPhase {
                    case .active:
                        Task { await store.onAppBecameActive() }
                    case .background:
                        Task { await NtfyRelayService.shared.stopLiveStreams() }
                        BackgroundRenewalScheduler.scheduleNext()
                    default:
                        break
                    }
                }
        }
    }
}
