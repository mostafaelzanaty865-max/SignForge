// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UIKit

@main
struct SignForgeMobileApp: App {
    @ObservedObject private var store = AppStore.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundRenewalScheduler.register()

        let tabAppearance = UITabBarAppearance()
        tabAppearance.configureWithOpaqueBackground()
        tabAppearance.backgroundColor = UIColor(red: 0.055, green: 0.060, blue: 0.072, alpha: 1.0)
        UITabBar.appearance().standardAppearance = tabAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabAppearance

        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = UIColor(red: 0.043, green: 0.047, blue: 0.055, alpha: 1.0)
        navAppearance.titleTextAttributes = [.foregroundColor: UIColor.white]
        navAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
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
                    if newPhase == .background {
                        BackgroundRenewalScheduler.scheduleNext()
                    }
                }
        }
    }
}
