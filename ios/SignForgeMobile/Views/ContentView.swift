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
            // Floating minimized job pill — lets user re-open active signing / 2FA sheet with 1 tap
            if let job = store.activeJob, !store.isJobSheetPresented {
                VStack {
                    Spacer()
                    Button {
                        store.openJobSheet()
                    } label: {
                        HStack(spacing: 12) {
                            if job.status == "awaiting_2fa" {
                                SFStatusDot(color: SFTheme.warning, size: 10)
                            } else if job.status == "completed" {
                                SFStatusDot(color: SFTheme.positive, size: 10)
                            } else if job.status == "failed" {
                                SFStatusDot(color: SFTheme.negative, size: 10)
                            } else {
                                ProgressView()
                                    .progressViewStyle(CircularProgressViewStyle(tint: SFTheme.cobalt))
                                    .scaleEffect(0.85)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    job.status == "awaiting_2fa"
                                        ? l10n.t("مطلوب كود التحقق 2FA — اضغط للإدخال", "Apple 2FA code required — tap to enter")
                                        : job.title
                                )
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(job.status == "awaiting_2fa" ? SFTheme.warning : SFTheme.textPrimary)
                                .lineLimit(1)

                                Text(
                                    job.status == "completed"
                                        ? l10n.t("اكتمل التجديد — اضغط لعرض السجل", "Renewal finished — tap for log")
                                        : job.status == "failed"
                                            ? l10n.t("فشلت العملية — اضغط لعرض السبب", "Operation failed — tap for details")
                                            : l10n.t("جاري العمل في الخلفية · \(job.progress)% — اضغط للفتح", "Running in background · \(job.progress)% — tap to open")
                                )
                                .font(.system(size: 12, weight: .regular))
                                .foregroundColor(SFTheme.textSecondary)
                                .lineLimit(1)
                            }

                            Spacer(minLength: 6)

                            Text("\(job.progress)%")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(job.status == "awaiting_2fa" ? SFTheme.warning : SFTheme.cobalt)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(SFTheme.surfaceRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(
                                    job.status == "awaiting_2fa" ? SFTheme.warning.opacity(0.65) : SFTheme.cobalt.opacity(0.5),
                                    lineWidth: 1.2
                                )
                        )
                        .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 6)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.bottom, 64)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.bannerMessage)
        .animation(.easeOut(duration: 0.2), value: store.isJobSheetPresented)
        .sheet(
            isPresented: Binding(
                get: { store.isJobSheetPresented && store.activeJob != nil },
                set: { isPresented in
                    if !isPresented {
                        store.minimizeOrDismissJobSheet()
                    }
                }
            )
        ) {
            JobProgressSheet()
                .environmentObject(store)
        }
    }
}
