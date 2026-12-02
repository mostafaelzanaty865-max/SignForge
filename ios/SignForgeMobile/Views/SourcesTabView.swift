// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SourcesTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var newRepoURL: String = ""
    @State private var searchQuery: String = ""

    var body: some View {
        let l10n = store.l10n
        let inContainer = ContainerBridge.isRunningInsideContainer

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Add source bar
                        HStack(spacing: 8) {
                            TextField(l10n.t("رابط سورس AltStore / SideStore", "AltStore / SideStore source URL"), text: $newRepoURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(SFTheme.border, lineWidth: 1)
                                )

                            Button {
                                let target = newRepoURL
                                newRepoURL = ""
                                Task { await store.addRepoSource(urlString: target) }
                            } label: {
                                Text(l10n.addRepoButton)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.textMuted : SFTheme.bg)
                                    .padding(.horizontal, 16)
                                    .frame(height: 40)
                                    .background(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.surfaceRaised : SFTheme.textPrimary)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .sfCard(padding: 12)

                        // Search filter
                        if !allApps.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                                TextField(l10n.t("بحث", "Search"), text: $searchQuery)
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .autocorrectionDisabled(true)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(SFTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(SFTheme.border, lineWidth: 1)
                            )
                        }

                        // Sources & their apps
                        ForEach(store.sources) { source in
                            let apps = filteredApps(for: source.id)
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(source.name)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundColor(SFTheme.textPrimary)
                                        Text(source.url)
                                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                                            .foregroundColor(SFTheme.textMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    Button {
                                        store.removeRepoSource(source)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 14, weight: .regular))
                                            .foregroundColor(SFTheme.textMuted)
                                            .frame(width: 32, height: 32)
                                    }
                                }

                                if apps.isEmpty {
                                    Text(
                                        store.loadingSources
                                            ? l10n.t("جاري تحميل قائمة التطبيقات...", "Loading repository catalog...")
                                            : l10n.t("لا توجد تطبيقات مطابقة", "No matching apps in this source")
                                    )
                                    .font(.system(size: 13, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                                } else {
                                    ForEach(apps.prefix(25)) { app in
                                        Rectangle()
                                            .fill(SFTheme.border)
                                            .frame(height: 1)

                                        HStack(spacing: 12) {
                                            if let iconStr = app.iconURL, let iconUrl = URL(string: iconStr) {
                                                AsyncImage(url: iconUrl) { phase in
                                                    switch phase {
                                                    case .success(let img):
                                                        img.resizable().aspectRatio(contentMode: .fill)
                                                    default:
                                                        fallbackRepoIcon
                                                    }
                                                }
                                                .frame(width: 40, height: 40)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            } else {
                                                fallbackRepoIcon
                                            }

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(app.name)
                                                    .font(.system(size: 14, weight: .medium))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text("v\(app.effectiveVersion)")
                                                    if app.effectiveSize > 0 {
                                                        Text("· \(l10n.formatBytes(app.effectiveSize))")
                                                    }
                                                }
                                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                                .foregroundColor(SFTheme.textMuted)
                                                if let sub = app.subtitle ?? app.developerName, !sub.isEmpty {
                                                    Text(sub)
                                                        .font(.system(size: 12, weight: .regular))
                                                        .foregroundColor(SFTheme.textSecondary)
                                                        .lineLimit(1)
                                                }
                                            }

                                            Spacer(minLength: 8)

                                            VStack(alignment: .trailing, spacing: 6) {
                                                if inContainer, let dlUrl = app.effectiveDownloadURL {
                                                    Button {
                                                        _ = ContainerBridge.installUrlIntoContainer(dlUrl)
                                                    } label: {
                                                        Text(l10n.t("للحاوية", "Container"))
                                                            .font(.system(size: 12, weight: .medium))
                                                            .foregroundColor(SFTheme.bg)
                                                            .padding(.horizontal, 12)
                                                            .padding(.vertical, 6)
                                                            .background(SFTheme.textPrimary)
                                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                    }
                                                }

                                                Button {
                                                    Task { await store.installRepoApp(app) }
                                                } label: {
                                                    Text(inContainer ? l10n.t("مستقل", "Standalone") : l10n.installViaHybrid)
                                                        .font(.system(size: 12, weight: .medium))
                                                        .foregroundColor(inContainer ? SFTheme.textSecondary : SFTheme.bg)
                                                        .padding(.horizontal, 12)
                                                        .padding(.vertical, 6)
                                                        .background(inContainer ? SFTheme.surfaceRaised : SFTheme.textPrimary)
                                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                                .stroke(inContainer ? SFTheme.borderStrong : Color.clear, lineWidth: 1)
                                                        )
                                                }
                                            }
                                        }
                                        .padding(.vertical, 4)
                                    }
                                }
                            }
                            .sfCard()
                        }
                    }
                    .padding(16)
                }
                .refreshable {
                    await store.refreshAllSources()
                }
            }
            .navigationTitle(l10n.sourcesTitle)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.refreshAllSources() }
                    } label: {
                        if store.loadingSources {
                            ProgressView().tint(SFTheme.textSecondary)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(SFTheme.textSecondary)
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var allApps: [AltStoreRepoApp] {
        store.repoAppsBySource.values.flatMap { $0 }
    }

    private func filteredApps(for sourceId: String) -> [AltStoreRepoApp] {
        let items = store.repoAppsBySource[sourceId] ?? []
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return items }
        return items.filter {
            $0.name.lowercased().contains(q)
                || ($0.bundleIdentifier?.lowercased().contains(q) ?? false)
                || ($0.subtitle?.lowercased().contains(q) ?? false)
        }
    }

    private var fallbackRepoIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(SFTheme.surfaceRaised)
                .frame(width: 40, height: 40)
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 16, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
        }
    }
}
