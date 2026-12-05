// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SourcesTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var newRepoURL: String = ""
    @State private var searchQuery: String = ""
    @State private var expandedSources: Set<String> = []

    var body: some View {
        let l10n = store.l10n
        let inContainer = ContainerBridge.isRunningInsideContainer

        NavigationView {
            ZStack {
                SFTheme.bg.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: SFTheme.sectionGap) {
                        SFPageHeader(
                            title: l10n.sourcesTitle,
                            subtitle: l10n.t(
                                "أضف سورسات AltStore وSideStore وثبّت أي تطبيق مباشرة داخل الحاوية أو مستقل",
                                "Add AltStore & SideStore JSON repos and install directly into Container or standalone"
                            )
                        )

                        // v1.5.0: Smart Updates Available Banner
                        if !store.availableRepoUpdates.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    Image(systemName: "arrow.up.circle.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(SFTheme.cobalt)
                                    Text(l10n.t("تحديثات متوفرة لتطبيقاتك", "Smart updates available"))
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundColor(SFTheme.textPrimary)
                                    SFKeycap(text: "\(store.availableRepoUpdates.count)", color: SFTheme.positive)
                                }

                                VStack(spacing: 10) {
                                    ForEach(store.availableRepoUpdates) { upd in
                                        HStack(spacing: 12) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(upd.displayName)
                                                    .font(.system(size: 14.5, weight: .semibold))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .lineLimit(1)
                                                Text("v\(upd.installedVersion) -> v\(upd.latestVersion) · \(upd.sourceName)")
                                                    .font(.system(size: 12, design: .monospaced))
                                                    .foregroundColor(SFTheme.positive)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 8)
                                            Button {
                                                if upd.isContainerApp && inContainer, let dl = upd.repoApp.effectiveDownloadURL {
                                                    Task { await store.installUrlIntoContainer(dl, title: upd.displayName) }
                                                } else {
                                                    Task { await store.installRepoApp(upd.repoApp) }
                                                }
                                            } label: {
                                                Text(l10n.t("تحديث", "Update"))
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundColor(SFTheme.deepest)
                                                    .padding(.horizontal, 14)
                                                    .frame(height: 34)
                                                    .background(SFTheme.textPrimary)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            }
                                        }
                                        .padding(12)
                                        .background(SFTheme.deepest)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(SFTheme.cobalt.opacity(0.4), lineWidth: 1)
                                        )
                                    }
                                }
                            }
                            .sfCard(padding: 16)
                        }

                        // v1.5.0: Curated Official Open-Source Repo Directory
                        VStack(alignment: .leading, spacing: 12) {
                            Text(l10n.t("دليل السورسات الموثوقة مفتوحة المصدر", "Official Open-Source Repo Directory"))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(SFTheme.textPrimary)

                            VStack(spacing: 10) {
                                ForEach(store.curatedOpenSourceRepos) { item in
                                    let isAdded = store.sources.contains {
                                        $0.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                                            .caseInsensitiveCompare(item.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) == .orderedSame
                                    }
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.name)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(SFTheme.textPrimary)
                                                .lineLimit(1)
                                            SFKeycap(text: item.category)
                                            Text(l10n.t(item.summaryAr, item.summaryEn))
                                                .font(.system(size: 12, weight: .regular))
                                                .foregroundColor(SFTheme.textSecondary)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 6)
                                        if isAdded {
                                            SFKeycap(text: l10n.t("مضاف", "Added"), color: SFTheme.positive)
                                        } else {
                                            Button {
                                                Task { await store.addRepoSource(urlString: item.url) }
                                            } label: {
                                                Text(l10n.t("إضافة", "Add"))
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundColor(SFTheme.textPrimary)
                                                    .padding(.horizontal, 12)
                                                    .frame(height: 32)
                                                    .background(SFTheme.surfaceRaised)
                                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                            .stroke(SFTheme.borderStrong, lineWidth: 1)
                                                    )
                                            }
                                        }
                                    }
                                    .padding(12)
                                    .background(SFTheme.deepest)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(SFTheme.border, lineWidth: 1)
                                    )
                                }
                            }
                        }
                        .sfCard(padding: 16)

                        // Add source bar
                        HStack(spacing: 10) {
                            TextField(l10n.t("رابط سورس AltStore / SideStore", "AltStore / SideStore source URL"), text: $newRepoURL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .keyboardType(.URL)
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundColor(SFTheme.textPrimary)
                                .padding(.horizontal, 14)
                                .frame(height: 46)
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
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.textMuted : SFTheme.deepest)
                                    .padding(.horizontal, 18)
                                    .frame(height: 46)
                                    .background(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? SFTheme.surfaceRaised : SFTheme.textPrimary)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .disabled(newRepoURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        .sfCard(padding: 16)

                        // Search bar
                        if !allApps.isEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                                TextField(l10n.t("ابحث في التطبيقات...", "Search apps..."), text: $searchQuery)
                                    .font(.system(size: 15, weight: .regular))
                                    .foregroundColor(SFTheme.textPrimary)
                                    .autocorrectionDisabled(true)
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(SFTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(SFTheme.border, lineWidth: 1)
                            )
                        }

                        // Sources & spacious 2-row app cards
                        ForEach(store.sources) { source in
                            let apps = filteredApps(for: source.id)
                            VStack(alignment: .leading, spacing: 16) {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(source.name)
                                            .font(.system(size: 16.5, weight: .semibold))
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
                                            .font(.system(size: 15, weight: .regular))
                                            .foregroundColor(SFTheme.textMuted)
                                            .frame(width: 34, height: 34)
                                    }
                                }

                                if apps.isEmpty {
                                    Text(
                                        store.loadingSources
                                            ? l10n.t("جاري تحميل قائمة التطبيقات...", "Loading repository catalog...")
                                            : l10n.t("لا توجد تطبيقات مطابقة", "No matching apps in this source")
                                    )
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundColor(SFTheme.textMuted)
                                    .padding(.vertical, 6)
                                } else {
                                    let isExpanded = expandedSources.contains(source.id)
                                    let visibleApps = isExpanded ? apps : Array(apps.prefix(25))
                                    VStack(spacing: 14) {
                                        ForEach(visibleApps) { app in
                                            VStack(alignment: .leading, spacing: 14) {
                                                HStack(spacing: 14) {
                                                    if let iconStr = app.iconURL, let iconUrl = URL(string: iconStr) {
                                                        AsyncImage(url: iconUrl) { phase in
                                                            switch phase {
                                                            case .success(let img):
                                                                img.resizable().aspectRatio(contentMode: .fill)
                                                            default:
                                                                fallbackRepoIcon
                                                            }
                                                        }
                                                        .frame(width: 48, height: 48)
                                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                                    } else {
                                                        fallbackRepoIcon
                                                    }

                                                    VStack(alignment: .leading, spacing: 4) {
                                                        HStack(spacing: 8) {
                                                            Text(app.name)
                                                                .font(.system(size: 15.5, weight: .semibold))
                                                                .foregroundColor(SFTheme.textPrimary)
                                                                .lineLimit(1)
                                                            SFKeycap(text: "v\(app.effectiveVersion)")
                                                        }
                                                        if let sub = app.subtitle ?? app.developerName, !sub.isEmpty {
                                                            Text(sub)
                                                                .font(.system(size: 13, weight: .regular))
                                                                .foregroundColor(SFTheme.textSecondary)
                                                                .lineLimit(2)
                                                        }
                                                        if app.effectiveSize > 0 {
                                                            Text(l10n.formatBytes(app.effectiveSize))
                                                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                                                .foregroundColor(SFTheme.textMuted)
                                                        }
                                                    }
                                                }

                                                HStack(spacing: 10) {
                                                    if inContainer, let dlUrl = app.effectiveDownloadURL {
                                                        Button {
                                                            Task { await store.installUrlIntoContainer(dlUrl, title: app.name) }
                                                        } label: {
                                                            Text(l10n.t("تثبيت في الحاوية", "Install in Container"))
                                                        }
                                                        .buttonStyle(SFPrimaryButtonStyle(height: 40))
                                                    }

                                                    Button {
                                                        Task { await store.installRepoApp(app) }
                                                    } label: {
                                                        Text(inContainer ? l10n.t("مستقل", "Standalone") : l10n.installViaHybrid)
                                                    }
                                                    .buttonStyle(SFSecondaryButtonStyle(height: 40))
                                                }
                                            }
                                            .padding(14)
                                            .background(SFTheme.deepest)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(SFTheme.border, lineWidth: 1)
                                            )
                                        }

                                        if apps.count > 25 {
                                            Button {
                                                if isExpanded {
                                                    expandedSources.remove(source.id)
                                                } else {
                                                    expandedSources.insert(source.id)
                                                }
                                            } label: {
                                                Text(
                                                    isExpanded
                                                        ? l10n.t("عرض أقل (أول 25 تطبيق)", "Show fewer (first 25)")
                                                        : l10n.t("عرض كل التطبيقات (\(apps.count))", "Show all \(apps.count) apps")
                                                )
                                            }
                                            .buttonStyle(SFSecondaryButtonStyle(height: 40))
                                        }
                                    }
                                }
                            }
                            .sfCard()
                        }
                    }
                    .padding(.horizontal, SFTheme.pageMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await store.refreshAllSources()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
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
                                .frame(width: 34, height: 34)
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(SFTheme.surfaceRaised)
                .frame(width: 48, height: 48)
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 18, weight: .regular))
                .foregroundColor(SFTheme.textSecondary)
        }
    }
}
