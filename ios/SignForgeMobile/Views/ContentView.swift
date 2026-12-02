// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let l10n = store.l10n
        TabView(selection: $store.selectedTab) {
            ShieldTabView()
                .tabItem {
                    Label(l10n.tabShield, systemImage: "shield.lefthalf.filled")
                }
                .tag(0)

            InstallTabView()
                .tabItem {
                    Label(l10n.tabInstall, systemImage: "signature")
                }
                .tag(1)

            SourcesTabView()
                .tabItem {
                    Label(l10n.tabSources, systemImage: "square.grid.2x2.fill")
                }
                .tag(2)

            PairingTabView()
                .tabItem {
                    Label(l10n.tabPairing, systemImage: "qrcode.viewfinder")
                }
                .tag(3)

            SettingsTabView()
                .tabItem {
                    Label(l10n.tabSettings, systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .accentColor(SFTheme.cyan)
        .sheet(
            isPresented: Binding(
                get: { store.activeJob != nil },
                set: { isPresented in
                    if !isPresented { store.activeJob = nil }
                }
            )
        ) {
            JobProgressSheet()
                .environmentObject(store)
        }
    }
}
