// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SourcesTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var newRepoURL: String = ""
    @State private var searchQuery: String = ""

    var body: some View {
        let l10n = store.l10n
        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Add Repo Source Input
                        HStack(spacing: 10) {
                            TextField(l10n.addRepoPlaceholder, text: $newRepoURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .font(.subheadline)
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(11)
                                .background(SFTheme.surfaceRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                            Button {
                                let target = newRepoURL
                                newRepoURL = ""
                                Task { await store.addRepoSource(urlString: target) }
                            } label: {
                                Text(l10n.addRepoButton)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .background(SFTheme.cyan)
                                    .foregroundColor(.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            }
                            .disabled(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .sfCard(padding: 12)

                        // Search filter
                        if !allApps.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundColor(SFTheme.textSecondary)
                                TextField(l10n.t("ابحث في تطبيقات المصادر...", "Search repo apps..."), text: $searchQuery)
                                    .font(.subheadline)
                                    .foregroundColor(SFTheme.textPrimary)
                                    .autocorrectionDisabled(true)
                            }
                            .padding(11)
                            .background(SFTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SFTheme.border, lineWidth: 1)
                            )
                        }

                        // Sources & Their Apps
                        ForEach(store.sources) { source in
                            let apps = filteredApps(for: source.id)
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(source.name)
                                            .font(.headline)
                                            .foregroundColor(SFTheme.textPrimary)
                                        Text(source.url)
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundColor(SFTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        store.removeRepoSource(source)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption)
                                            .foregroundColor(SFTheme.crimson.opacity(0.85))
                                    }
                                }

                                if apps.isEmpty {
                                    Text(
                                        store.loadingSources
                                            ? l10n.t("جاري تحميل قائمة التطبيقات...", "Fetching repo catalog...")
                                            : l10n.t("لا توجد تطبيقات مطابقة", "No matching apps in this source")
                                    )
                                    .font(.caption)
                                    .foregroundColor(SFTheme.textSecondary)
                                } else {
                                    ForEach(apps.prefix(25)) { app in
                                        Divider().background(SFTheme.border)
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
                                                .frame(width: 42, height: 42)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            } else {
                                                fallbackRepoIcon
                                            }

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(app.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .lineLimit(1)
                                                HStack(spacing: 6) {
                                                    Text("v\(app.effectiveVersion)")
                                                    if app.effectiveSize > 0 {
                                                        Text("• \(l10n.formatBytes(app.effectiveSize))")
                                                    }
                                                }
                                                .font(.system(.caption2, design: .monospaced))
                                                .foregroundColor(SFTheme.textSecondary)

                                                if let sub = app.subtitle ?? app.developerName, !sub.isEmpty {
                                                    Text(sub)
                                                        .font(.caption2)
                                                        .foregroundColor(SFTheme.textSecondary)
                                                        .lineLimit(1)
                                                }
                                            }

                                            Spacer()

                                            VStack(alignment: .trailing, spacing: 6) {
                                                if ContainerBridge.isRunningInsideContainer, let dlUrl = app.effectiveDownloadURL {
                                                    Button {
                                                        _ = ContainerBridge.installUrlIntoContainer(dlUrl)
                                                    } label: {
                                                        Text(l10n.t("داخل الحاوية", "Container"))
                                                            .font(.caption2.weight(.bold))
                                                            .padding(.horizontal, 12)
                                                            .padding(.vertical, 6)
                                                            .background(SFTheme.violet)
                                                            .foregroundColor(.white)
                                                            .clipShape(Capsule())
                                                    }
                                                }
                                                Button {
                                                    Task { await store.installRepoApp(app) }
                                                } label: {
                                                    Text(l10n.installViaHybrid)
                                                        .font(.caption.weight(.bold))
                                                        .padding(.horizontal, 14)
                                                        .padding(.vertical, 7)
                                                        .background(SFTheme.cyan)
                                                        .foregroundColor(.black)
                                                        .clipShape(Capsule())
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
                    .padding()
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
                            ProgressView().tint(SFTheme.cyan)
                        } else {
                            Image(systemName: "arrow.clockwise").foregroundColor(SFTheme.cyan)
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
                .frame(width: 42, height: 42)
            Image(systemName: "square.stack.3d.up.fill")
                .foregroundColor(SFTheme.cyan)
        }
    }
}
