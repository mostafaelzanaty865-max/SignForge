// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let l10n = store.l10n
        ZStack(alignment: .top) {
            TabView(selection: $store.selectedTab) {
                ShieldTabView()
                    .tabItem {
                        Label(l10n.tabShield, systemImage: "shield")
                    }
                    .tag(0)

                InstallTabView()
                    .tabItem {
                        Label(l10n.tabInstall, systemImage: "square.and.arrow.down")
                    }
                    .tag(1)

                SourcesTabView()
                    .tabItem {
                        Label(l10n.tabSources, systemImage: "square.grid.2x2")
                    }
                    .tag(2)

                PairingTabView()
                    .tabItem {
                        Label(l10n.tabPairing, systemImage: "link")
                    }
                    .tag(3)

                SettingsTabView()
                    .tabItem {
                        Label(l10n.tabSettings, systemImage: "slider.horizontal.3")
                    }
                    .tag(4)
            }
            .accentColor(SFTheme.cobalt)

            // Global status toast visible cleanly above EVERY tab
            if let msg = store.bannerMessage {
                HStack(spacing: 12) {
                    SFStatusDot(color: store.bannerIsError ? SFTheme.negative : SFTheme.positive)
                    Text(msg)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundColor(SFTheme.textPrimary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            store.bannerMessage = nil
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(SFTheme.textMuted)
                            .frame(width: 28, height: 28)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(SFTheme.surfaceRaised)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            store.bannerIsError ? SFTheme.negative.opacity(0.45) : SFTheme.borderStrong,
                            lineWidth: 1
                        )
                )
                .shadow(color: Color.black.opacity(0.42), radius: 14, x: 0, y: 8)
                .padding(.horizontal, SFTheme.pageMargin)
                .padding(.top, 10)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.bannerMessage)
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
