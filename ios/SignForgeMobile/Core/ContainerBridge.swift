// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import ObjectiveC.runtime
import UIKit

/// Bridges SignForge Mobile with the surrounding LiveContainer host when bundled inside SignForge-AllInOne.ipa.
/// Supports LiveProcess.appex Simultaneous Multi-App Multitask, Shared App Group conversion, JIT-less ZSign,
/// and Tier-1 native notification hooks.
enum ContainerBridge {
    /// Set right before relaunching into LiveContainer's Multi-App Host UI so `AppStore.handleIncomingURL`
    /// never intercepts the dying process's `__PayloadURL` and accidentally forces Single-App mode!
    static var isRelaunchingToHost: Bool = false

    /// Reads the host container's primary URL scheme (`NSUserDefaults.lcAppUrlScheme`, i.e. `CFBundleURLTypes[0]`).
    static var hostUrlScheme: String {
        let sel = NSSelectorFromString("lcAppUrlScheme")
        if UserDefaults.responds(to: sel),
           let unmanaged = UserDefaults.perform(sel),
           let s = unmanaged.takeUnretainedValue() as? String,
           !s.isEmpty, s != "liveprocess" {
            return s
        }
        return "signforge"
    }

    /// Returns true when SignForge Mobile is running inside SignForge-AllInOne (LiveContainer host).
    static var isRunningInsideContainer: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["LC_HOME_PATH"] != nil { return true }
        let path = Bundle.main.bundlePath
        return path.contains("SideStoreApp.framework") || path.contains("/Applications/")
    }

    /// Access LiveContainer's real host UserDefaults (`NSUserDefaults.lcUserDefaults`), bypassing the guest UserDefaults hook.
    private static func hostUserDefaults() -> UserDefaults? {
        let sel = NSSelectorFromString("lcUserDefaults")
        guard UserDefaults.responds(to: sel),
              let unmanaged = UserDefaults.perform(sel),
              let ud = unmanaged.takeUnretainedValue() as? UserDefaults else {
            return nil
        }
        return ud
    }

    /// Access LiveContainer's shared App Group UserDefaults (`NSUserDefaults.lcSharedDefaults` / `UserDefaults(suiteName:)`).
    private static func hostSharedDefaults() -> UserDefaults? {
        let sel = NSSelectorFromString("lcSharedDefaults")
        if UserDefaults.responds(to: sel),
           let unmanaged = UserDefaults.perform(sel),
           let ud = unmanaged.takeUnretainedValue() as? UserDefaults {
            return ud
        }
        if let groupID = detectAppGroupID(),
           let suite = UserDefaults(suiteName: groupID) {
            return suite
        }
        return nil
    }

    /// Returns the actual host bundle identifier (e.g. `com.signforge.allinone.abc123def4`).
    static var hostBundleIdentifier: String? {
        hostMainBundle()?.bundleIdentifier ?? Bundle.main.bundleIdentifier
    }

    /// Strips a trailing 10-character Apple Team ID suffix (e.g. `.abc123def4`) so Zero-PC renewal matches in-place.
    static func stripTeamIdSuffix(from bundleId: String) -> String {
        let parts = bundleId.split(separator: ".")
        if parts.count >= 3, let last = parts.last, last.count == 10,
           last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            return parts.dropLast().joined(separator: ".")
        }
        return bundleId
    }

    /// Access LiveContainer's real host main bundle (`NSUserDefaults.lcMainBundle`).
    private static func hostMainBundle() -> Bundle? {
        let sel = NSSelectorFromString("lcMainBundle")
        if UserDefaults.responds(to: sel),
           let unmanaged = UserDefaults.perform(sel),
           let bundle = unmanaged.takeUnretainedValue() as? Bundle {
            return bundle
        }
        let hostURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return Bundle(url: hostURL)
    }

    /// Detects the active Apple App Group identifier (e.g. `group.com.SideStore.SideStore.<TEAMID>`).
    static func detectAppGroupID() -> String? {
        if let lcUtils = NSClassFromString("LCSharedUtils") as? NSObject.Type {
            let sel = NSSelectorFromString("appGroupID")
            if lcUtils.responds(to: sel),
               let res = lcUtils.perform(sel)?.takeUnretainedValue() as? String,
               !res.isEmpty, res != "Unknown" {
                return res
            }
        }
        if let groups = hostMainBundle()?.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        return nil
    }

    /// Returns the root LiveContainer Documents directory (outside the guest `SideStore/` subfolder).
    static func containerRootDocumentsDirectory() -> URL? {
        if let lcHome = ProcessInfo.processInfo.environment["LC_HOME_PATH"], !lcHome.isEmpty {
            return URL(fileURLWithPath: lcHome).appendingPathComponent("Documents", isDirectory: true)
        }
        if let doc = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let parent1 = doc.deletingLastPathComponent()
            if parent1.lastPathComponent == "SideStore" {
                return parent1.deletingLastPathComponent()
            }
            return doc
        }
        return nil
    }

    /// Returns candidate directories where SignForge PC may have pushed `ALTPairingFile.mobiledevicepairing`,
    /// `companion_config.json`, or `jitless_cert.json`.
    static func candidateDocumentDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []

        if let doc = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(doc)
            let parent1 = doc.deletingLastPathComponent()
            let parent2 = parent1.deletingLastPathComponent()
            if !dirs.contains(parent1) { dirs.append(parent1) }
            if !dirs.contains(parent2) { dirs.append(parent2) }
        }

        if let rootDocs = containerRootDocumentsDirectory() {
            if !dirs.contains(rootDocs) { dirs.append(rootDocs) }
            let ssDocs = rootDocs.appendingPathComponent("SideStore/Documents", isDirectory: true)
            if !dirs.contains(ssDocs) { dirs.append(ssDocs) }
        }

        if let groupID = detectAppGroupID(),
           let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            if !dirs.contains(groupURL) { dirs.append(groupURL) }
            let lcGroupDocs = groupURL.appendingPathComponent("LiveContainer/Documents", isDirectory: true)
            if !dirs.contains(lcGroupDocs) { dirs.append(lcGroupDocs) }
        }

        return dirs
    }

    // MARK: - Simultaneous Multi-App Multitask Engine (LiveProcess.appex — v1.4.0)

    /// Returns true if `PlugIns/LiveProcess.appex` is signed and present in the host bundle,
    /// enabling running 2+ Container apps simultaneously (e.g. modded Spotify + modded WhatsApp) in 1 Apple ID slot!
    static var isLiveProcessInstalled: Bool {
        guard isRunningInsideContainer, let hostBundle = hostMainBundle() else { return false }
        let lpPath = hostBundle.bundleURL
            .appendingPathComponent("PlugIns/LiveProcess.appex", isDirectory: true)
            .path
        return FileManager.default.fileExists(atPath: lpPath)
    }

    /// Global LiveContainer Multitask Mode flag (`LCLaunchInMultitaskMode`).
    static var isGlobalMultitaskEnabled: Bool {
        get {
            if let hostUD = hostUserDefaults() {
                return hostUD.bool(forKey: "LCLaunchInMultitaskMode")
            }
            return UserDefaults.standard.bool(forKey: "LCLaunchInMultitaskMode")
        }
        set {
            if let hostUD = hostUserDefaults() {
                hostUD.set(newValue, forKey: "LCLaunchInMultitaskMode")
                hostUD.set(true, forKey: "LCSharePrivateDataWithLiveProcess")
                hostUD.synchronize()
            }
            UserDefaults.standard.set(newValue, forKey: "LCLaunchInMultitaskMode")
            UserDefaults.standard.synchronize()
            if newValue {
                configureOptimalMultitaskDefaults()
            }
        }
    }

    /// Configures LiveContainer's shared Multitask defaults for the smoothest simultaneous multi-app experience
    /// (Full-screen Virtual Window stage, bottom switcher bar, multiple apps running simultaneously, auto-restart).
    static func configureOptimalMultitaskDefaults() {
        if let shared = hostSharedDefaults() {
            shared.set(0, forKey: "LCMultitaskMode") // Virtual Window (works on every iPhone + iPad)
            shared.set(true, forKey: "LCMultitaskBottomWindowBar")
            shared.set(false, forKey: "LCMaxOneAppOnStage") // Allow 2+ apps simultaneously (Music + Instagram + WhatsApp!)
            shared.set(true, forKey: "LCRestartTerminatedApp")
            shared.set(true, forKey: "LCSkipTerminatedScreen")
            shared.synchronize()
        }
        if let hostUD = hostUserDefaults() {
            hostUD.set(true, forKey: "LCLaunchMultitaskMaximized")
            hostUD.set(true, forKey: "LCSharePrivateDataWithLiveProcess")
            hostUD.set(true, forKey: "LCSwitchAppWithoutAsking")
            hostUD.synchronize()
        }
        UserDefaults.standard.set(true, forKey: "LCLaunchMultitaskMaximized")
        UserDefaults.standard.synchronize()
    }

    /// Updates per-app `MultitaskSpecified` in `LCAppInfo.plist` (0 = Default, 1 = Off, 2 = Always Multitask).
    static func setAppMultitaskMode(for app: ContainerAppItem, mode: Int) -> Bool {
        let clamped = max(0, min(2, mode))
        let plistURL = URL(fileURLWithPath: app.bundlePath).appendingPathComponent("LCAppInfo.plist")
        var dict = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        dict["MultitaskSpecified"] = clamped
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Converts a private Container app into a Shared App inside `<AppGroup>/LiveContainer/`,
    /// unlocking full background LiveProcess Multitask AND Dual-Container (`LiveContainer2`) access!
    static func convertAppToShared(_ app: ContainerAppItem) -> Result<Void, Error> {
        if app.isShared { return .success(()) }
        guard let rootDocs = containerRootDocumentsDirectory(),
              let groupID = detectAppGroupID(),
              let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            return .failure(NSError(
                domain: "SignForgeContainer",
                code: 10,
                userInfo: [NSLocalizedDescriptionKey: "Shared App Group container is not available on this installation."]
            ))
        }

        let fm = FileManager.default
        let lcGroupRoot = groupURL.appendingPathComponent("LiveContainer", isDirectory: true)
        let sharedAppsDir = lcGroupRoot.appendingPathComponent("Applications", isDirectory: true)
        let sharedDataDir = lcGroupRoot.appendingPathComponent("Data/Application", isDirectory: true)
        let privateDataDir = rootDocs.appendingPathComponent("Data/Application", isDirectory: true)

        let srcAppURL = URL(fileURLWithPath: app.bundlePath)
        let dstAppURL = sharedAppsDir.appendingPathComponent(app.folderName, isDirectory: true)

        do {
            try fm.createDirectory(at: sharedAppsDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: sharedDataDir, withIntermediateDirectories: true)

            if fm.fileExists(atPath: dstAppURL.path) {
                return .failure(NSError(
                    domain: "SignForgeContainer",
                    code: 11,
                    userInfo: [NSLocalizedDescriptionKey: "A shared copy of \(app.displayName) already exists."]
                ))
            }

            // Collect all data container UUIDs referenced by LCAppInfo.plist (LCDataUUID + LCContainers)
            let lcInfoURL = srcAppURL.appendingPathComponent("LCAppInfo.plist")
            let lcInfo = (NSDictionary(contentsOf: lcInfoURL) as? [String: Any]) ?? [:]
            var containerUUIDs = Set<String>()
            if let primary = lcInfo["LCDataUUID"] as? String, !primary.isEmpty {
                containerUUIDs.insert(primary)
            }
            if let containers = lcInfo["LCContainers"] as? [[String: Any]] {
                for item in containers {
                    if let folder = item["folderName"] as? String, !folder.isEmpty {
                        containerUUIDs.insert(folder)
                    }
                }
            }

            // Move bundle first, then move data containers; roll back bundle move if data move fails
            try fm.moveItem(at: srcAppURL, to: dstAppURL)
            var movedData: [(URL, URL)] = []
            do {
                for uuid in containerUUIDs {
                    let srcData = privateDataDir.appendingPathComponent(uuid, isDirectory: true)
                    let dstData = sharedDataDir.appendingPathComponent(uuid, isDirectory: true)
                    if fm.fileExists(atPath: srcData.path) && !fm.fileExists(atPath: dstData.path) {
                        try fm.moveItem(at: srcData, to: dstData)
                        movedData.append((srcData, dstData))
                    }
                }
            } catch {
                for (origSrc, movedDst) in movedData {
                    try? fm.moveItem(at: movedDst, to: origSrc)
                }
                try? fm.moveItem(at: dstAppURL, to: srcAppURL)
                throw error
            }

            // Mark app for Multitask-ready shared execution
            let newPlistURL = dstAppURL.appendingPathComponent("LCAppInfo.plist")
            var updatedInfo = (NSDictionary(contentsOf: newPlistURL) as? [String: Any]) ?? [:]
            updatedInfo["isShared"] = true
            if (updatedInfo["MultitaskSpecified"] as? Int) == nil || (updatedInfo["MultitaskSpecified"] as? Int) == 1 {
                updatedInfo["MultitaskSpecified"] = 2
            }
            if let plistData = try? PropertyListSerialization.data(fromPropertyList: updatedInfo, format: .xml, options: 0) {
                try? plistData.write(to: newPlistURL, options: .atomic)
            }

            configureOptimalMultitaskDefaults()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Launches into LiveContainer's REAL Multi-App Multitask stage (`LiveProcess.appex`)
    /// using `LCSharedUtils.launchToGuestAppWithClassicMode(0)` (100% reliable on iOS 16–27; avoids
    /// private FrontBoard `__PayloadURL` rejection that exits to Home Screen on iOS 27).
    /// Marks `app` for Multitask windows without overriding the user's global Multitask toggle.
    @MainActor
    static func launchContainerAppInMultitask(_ app: ContainerAppItem) {
        configureOptimalMultitaskDefaults()
        _ = setAppMultitaskMode(for: app, mode: 2)
        clearHostSelectedApp()
        relaunchHostContainer(payloadURL: nil, classicMode: 0)
    }

    /// Opens LiveContainer's Multi-App Stage with Global Multitask enabled so users can open & switch
    /// between multiple Container apps (e.g. Music + Instagram) simultaneously in 1 tap.
    @MainActor
    static func openMultiAppStage() {
        isGlobalMultitaskEnabled = true
        returnToContainerLauncher()
    }

    /// Builds a collision-free `signforge://livecontainer-launch?...` deep link for Home Screen WebClips
    /// and Tier-3 `ntfy` APNs `Click:` headers!
    static func buildLiveContainerLaunchURL(folderName: String, dataUUID: String?) -> String {
        var comps = URLComponents()
        comps.scheme = hostUrlScheme
        comps.host = "livecontainer-launch"
        var queryItems = [URLQueryItem(name: "bundle-name", value: folderName)]
        if let uuid = dataUUID, !uuid.isEmpty {
            queryItems.append(URLQueryItem(name: "container-folder-name", value: uuid))
        }
        comps.queryItems = queryItems
        return comps.url?.absoluteString ?? "\(hostUrlScheme)://livecontainer-launch"
    }

    // MARK: - Unified Container Apps Launchpad

    private struct ScannedRow: Sendable {
        let folderName: String
        let appURL: URL
        let isShared: Bool
        let displayName: String
        let bundleId: String
        let version: String
        let dataUUID: String?
        let iconPath: String?
        let classicMode: UInt
        let sizeBytes: Int64
        let fixLocalNotif: Bool
        let fixBgTasks: Bool
        let multitaskMode: Int
        let tweakLoaderEnabled: Bool
    }

    /// Scans all apps installed inside the Container (private + shared App Group) and uncrushes their real icons via Rust.
    static func scanInstalledContainerApps() async -> [ContainerAppItem] {
        guard isRunningInsideContainer else { return [] }

        var roots: [(URL, URL, Bool)] = []
        if let rootDocs = containerRootDocumentsDirectory() {
            let appsDir = rootDocs.appendingPathComponent("Applications", isDirectory: true)
            let dataDir = rootDocs.appendingPathComponent("Data/Application", isDirectory: true)
            roots.append((appsDir, dataDir, false))
        }
        if let groupID = detectAppGroupID(),
           let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            let lcBase = groupURL.appendingPathComponent("LiveContainer", isDirectory: true)
            let appsDir = lcBase.appendingPathComponent("Applications", isDirectory: true)
            let dataDir = lcBase.appendingPathComponent("Data/Application", isDirectory: true)
            roots.append((appsDir, dataDir, true))
        }

        let immutableRoots = roots
        let scanSnapshot: [ScannedRow] = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var rawItems: [ScannedRow] = []
            var seen = Set<String>()

            for (appsDir, dataRoot, isShared) in immutableRoots {
                guard let entries = try? fm.contentsOfDirectory(
                    at: appsDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for appURL in entries where appURL.pathExtension.lowercased() == "app" {
                    let folderName = appURL.lastPathComponent
                    if seen.contains(folderName) { continue }
                    seen.insert(folderName)

                    let infoURL = appURL.appendingPathComponent("Info.plist")
                    let info = (NSDictionary(contentsOf: infoURL) as? [String: Any]) ?? [:]
                    let lcInfoURL = appURL.appendingPathComponent("LCAppInfo.plist")
                    let lcInfo = (NSDictionary(contentsOf: lcInfoURL) as? [String: Any]) ?? [:]

                    // Skip hidden container apps
                    if (lcInfo["isHidden"] as? Bool) == true { continue }

                    let bundleId = (info["CFBundleIdentifier"] as? String) ?? folderName.replacingOccurrences(of: ".app", with: "")
                    let displayName = (info["CFBundleDisplayName"] as? String)
                        ?? (info["CFBundleName"] as? String)
                        ?? folderName.replacingOccurrences(of: ".app", with: "")
                    let version = (info["CFBundleShortVersionString"] as? String)
                        ?? (info["CFBundleVersion"] as? String)
                        ?? "1.0"
                    let dataUUID = lcInfo["LCDataUUID"] as? String
                    let fixLocalNotif = (lcInfo["fixLocalNotification"] as? Bool) ?? false
                    let fixBgTasks = (lcInfo["fixBackgroundTaskIdentifiers"] as? Bool) ?? false
                    let multitaskMode = (lcInfo["MultitaskSpecified"] as? Int) ?? 0
                    let dontLoadTL = (lcInfo["dontLoadTweakLoader"] as? Bool) ?? false
                    let dontInjectTL = (lcInfo["dontInjectTweakLoader"] as? Bool) ?? false
                    let tweakLoaderEnabled = !dontLoadTL && !dontInjectTL

                    var classicMode: UInt = 0
                    if (lcInfo["classicMode"] as? Bool) == true,
                       let cache = lcInfo["LCClassicModeCache"] as? [String: Any],
                       let num = cache["defaultClassicMode"] as? NSNumber {
                        classicMode = num.uintValue
                    }

                    let iconPath = Self.findBestIconPath(in: appURL, infoPlist: info)
                    var totalSize = Self.fastDirectorySize(appURL)
                    if let uuid = dataUUID, !uuid.isEmpty {
                        let dURL = dataRoot.appendingPathComponent(uuid, isDirectory: true)
                        totalSize += Self.fastDirectorySize(dURL)
                    }

                    rawItems.append(
                        ScannedRow(
                            folderName: folderName,
                            appURL: appURL,
                            isShared: isShared,
                            displayName: displayName,
                            bundleId: bundleId,
                            version: version,
                            dataUUID: dataUUID,
                            iconPath: iconPath,
                            classicMode: classicMode,
                            sizeBytes: totalSize,
                            fixLocalNotif: fixLocalNotif,
                            fixBgTasks: fixBgTasks,
                            multitaskMode: multitaskMode,
                            tweakLoaderEnabled: tweakLoaderEnabled
                        )
                    )
                }
            }
            return rawItems
        }.value

        // Uncrush all Container app icons concurrently via pure-Rust CgBI uncrusher
        var iconMap: [Int: Data] = [:]
        await withTaskGroup(of: (Int, Data?).self) { group in
            for (idx, item) in scanSnapshot.enumerated() {
                guard let iconPath = item.iconPath else { continue }
                group.addTask {
                    if let uncrushed = await RustCoreBridge.shared.uncrushPngFile(path: iconPath) {
                        return (idx, uncrushed)
                    }
                    let fallback = try? Data(contentsOf: URL(fileURLWithPath: iconPath))
                    return (idx, fallback)
                }
            }
            for await (idx, data) in group {
                if let data = data {
                    iconMap[idx] = data
                }
            }
        }

        var results: [ContainerAppItem] = []
        results.reserveCapacity(scanSnapshot.count)
        for (idx, item) in scanSnapshot.enumerated() {
            results.append(
                ContainerAppItem(
                    id: "\(item.isShared ? "shared" : "local"):\(item.folderName)",
                    folderName: item.folderName,
                    bundlePath: item.appURL.path,
                    bundleId: item.bundleId,
                    displayName: item.displayName,
                    version: item.version,
                    dataUUID: item.dataUUID,
                    totalSizeBytes: item.sizeBytes,
                    iconData: iconMap[idx],
                    isShared: item.isShared,
                    classicMode: item.classicMode,
                    fixLocalNotification: item.fixLocalNotif,
                    fixBackgroundTaskIdentifiers: item.fixBgTasks,
                    multitaskMode: item.multitaskMode,
                    tweakLoaderEnabled: item.tweakLoaderEnabled
                )
            )
        }

        return results.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private static func findBestIconPath(in appURL: URL, infoPlist: [String: Any]) -> String? {
        let fm = FileManager.default
        var plistPrefixes: [String] = []
        if let icons = infoPlist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            plistPrefixes = files.map { $0.lowercased() }
        }

        guard let contents = try? fm.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }

        var scored: [(Int, String)] = []
        for fileURL in contents {
            let name = fileURL.lastPathComponent
            let low = name.lowercased()
            guard low.hasSuffix(".png") else { continue }
            let matchesPlist = plistPrefixes.contains { low.hasPrefix($0) }
            if matchesPlist || low.contains("appicon") || low.contains("icon") {
                var score = matchesPlist ? 120 : 0
                if low.contains("@3x") { score += 300 }
                else if low.contains("60x60@2x") || low.contains("76x76@2x") { score += 250 }
                else if low.contains("@2x") { score += 200 }
                else { score += 100 }
                scored.append((score, fileURL.path))
            }
        }
        return scored.sorted { $0.0 > $1.0 }.first?.1
    }

    private static func fastDirectorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            count += 1
            if count > 4000 { break }
            if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true,
               let sz = vals.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    /// Launches a specific installed Container guest app directly at 100% native speed.
    @MainActor
    static func launchContainerApp(folderName: String, dataUUID: String? = nil, classicMode: UInt = 0) {
        if let hostUD = hostUserDefaults() {
            hostUD.set(false, forKey: "LCOpenSideStore")
            hostUD.set(folderName, forKey: "selected")
            if let uuid = dataUUID, !uuid.isEmpty {
                hostUD.set(uuid, forKey: "selectedContainer")
            } else {
                hostUD.removeObject(forKey: "selectedContainer")
            }
            hostUD.synchronize()
        }
        UserDefaults.standard.set(false, forKey: "LCOpenSideStore")
        UserDefaults.standard.set(folderName, forKey: "selected")
        if let uuid = dataUUID, !uuid.isEmpty {
            UserDefaults.standard.set(uuid, forKey: "selectedContainer")
        } else {
            UserDefaults.standard.removeObject(forKey: "selectedContainer")
        }
        UserDefaults.standard.synchronize()

        relaunchHostContainer(payloadURL: nil, classicMode: classicMode)
    }

    /// Direct Open always launches the exact requested Container app immediately
    /// (users enter the Multi-App Stage explicitly via the Multi button or Multi-App Stage card).
    @MainActor
    static func launchContainerApp(_ app: ContainerAppItem) {
        launchContainerApp(folderName: app.folderName, dataUUID: app.dataUUID, classicMode: app.classicMode)
    }

    /// Creates a real 1-tap Home Screen WebClip icon for any Container app using its actual uncrushed PNG icon
    /// and a collision-free `signforge://livecontainer-launch` URL (never conflicts with another LiveContainer install).
    @MainActor
    static func createHomeScreenIcon(
        for app: ContainerAppItem,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let launchURL = buildLiveContainerLaunchURL(folderName: app.folderName, dataUUID: app.dataUUID)
        let iconPNG = app.iconData ?? WebClipProfileServer.fallbackAppIconPNG()
        let suffix = (app.dataUUID?.isEmpty == false) ? "\(app.bundleId).\(app.dataUUID!)" : app.bundleId
        WebClipProfileServer.shared.presentWebClipInSafari(
            label: app.displayName,
            launchURL: launchURL,
            iconPNG: iconPNG,
            identifierSuffix: suffix,
            completion: completion
        )
    }

    /// Enables or disables LiveContainer's Tier-1 native local notification & iOS 26/27 background task hooks.
    /// Explicitly ensures TweakLoader (`dontLoadTweakLoader=NO`, `dontInjectTweakLoader=NO`) is active when enabling
    /// so `TweakLoader/Notification.m` actually intercepts `UNUserNotificationCenter`!
    static func setContainerNotifications(for app: ContainerAppItem, enabled: Bool) -> Bool {
        let plistURL = URL(fileURLWithPath: app.bundlePath).appendingPathComponent("LCAppInfo.plist")
        var dict = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        dict["fixLocalNotification"] = enabled
        dict["fixBackgroundTaskIdentifiers"] = enabled
        if enabled {
            dict["dontLoadTweakLoader"] = false
            dict["dontInjectTweakLoader"] = false
        }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Deletes a Container app bundle cleanly, refusing to touch host frameworks or paths outside Applications/.
    static func deleteContainerApp(_ app: ContainerAppItem) -> Bool {
        let fm = FileManager.default
        let targetURL = URL(fileURLWithPath: app.bundlePath).resolvingSymlinksInPath()
        let targetPath = targetURL.path
        guard targetPath.contains("/Applications/"),
              !targetPath.contains("SideStoreApp.framework"),
              targetURL.pathExtension.lowercased() == "app",
              fm.fileExists(atPath: targetPath) else {
            return false
        }
        do {
            try fm.removeItem(atPath: targetPath)
            return true
        } catch {
            return false
        }
    }

    /// Clears LiveContainer's cached SideStore icon once per app version so the host top-left switcher shows our latest SignForge icon.
    static func refreshHostSideStoreIconCacheIfNeeded(currentVersion: String = AppMetadata.appVersion) {
        let key = "sf_cached_host_icon_ver"
        guard UserDefaults.standard.string(forKey: key) != currentVersion,
              let rootDocs = containerRootDocumentsDirectory() else { return }
        let cacheDir = rootDocs
            .appendingPathComponent("SideStore/Library/Caches/BuiltInSideStoreIconCache", isDirectory: true)
        try? FileManager.default.removeItem(at: cacheDir)
        UserDefaults.standard.set(currentVersion, forKey: key)
    }

    // MARK: - JIT-less ZSign Auto-Sync

    /// Automatically arms LiveContainer's JIT-less ZSign certificate (`LCCertificateData` + `LCCertificatePassword`)
    /// from the `jitless_cert.json` delivered by SignForge PC on install (mandatory on iOS 26 / iOS 27.2.1).
    @discardableResult
    static func syncJitlessCertificateFromDocuments() -> Bool {
        let fm = FileManager.default
        struct JitlessCertPayload: Codable {
            let p12B64: String
            let password: String
            enum CodingKeys: String, CodingKey {
                case p12B64 = "p12_b64"
                case password
            }
        }

        for dir in candidateDocumentDirectories() {
            let fileURL = dir.appendingPathComponent("jitless_cert.json")
            guard fm.fileExists(atPath: fileURL.path),
                  let raw = try? Data(contentsOf: fileURL),
                  let payload = try? JSONDecoder().decode(JitlessCertPayload.self, from: raw),
                  let p12Data = Data(base64Encoded: payload.p12B64),
                  !p12Data.isEmpty else {
                continue
            }

            applyJitlessCertificate(p12Data: p12Data, password: payload.password)
            try? fm.removeItem(at: fileURL)
            return true
        }
        return false
    }

    static func applyJitlessCertificate(p12Data: Data, password: String) {
        if let hostUD = hostUserDefaults() {
            hostUD.set(p12Data, forKey: "LCCertificateData")
            hostUD.set(password, forKey: "LCCertificatePassword")
            hostUD.synchronize()
        }
        UserDefaults.standard.set(p12Data, forKey: "LCCertificateData")
        UserDefaults.standard.set(password, forKey: "LCCertificatePassword")
        if let groupID = detectAppGroupID(),
           let suite = UserDefaults(suiteName: groupID) {
            suite.set(p12Data, forKey: "LCCertificateData")
            suite.set(password, forKey: "LCCertificatePassword")
            suite.set(groupID, forKey: "LCAppGroupID")
            suite.synchronize()
        }
    }

    /// Returns true if LiveContainer already has a JIT-less ZSign certificate armed.
    static var hasJitlessCertificate: Bool {
        if let groupID = detectAppGroupID(),
           let suite = UserDefaults(suiteName: groupID),
           suite.data(forKey: "LCCertificateData") != nil {
            return true
        }
        if let hostUD = hostUserDefaults(), hostUD.data(forKey: "LCCertificateData") != nil {
            return true
        }
        return UserDefaults.standard.data(forKey: "LCCertificateData") != nil
    }

    // MARK: - Container Navigation & IPA Install Handoff

    /// Resets selected guest app in host `lcUserDefaults` and relaunches cleanly into the Container App Launcher.
    @MainActor
    static func returnToContainerLauncher() {
        clearHostSelectedApp()
        relaunchHostContainer(payloadURL: nil, classicMode: 0)
    }

    /// Copies a local `.ipa` into the Container's `Documents/Inbox/` directory (safe to run off MainActor).
    static func stageLocalIpaToInbox(localIpaURL: URL) -> URL? {
        guard isRunningInsideContainer, let rootDocs = containerRootDocumentsDirectory() else {
            return nil
        }
        let fm = FileManager.default
        let inboxDir = rootDocs.appendingPathComponent("Inbox", isDirectory: true)
        try? fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        let safeName = localIpaURL.lastPathComponent.isEmpty ? "App.ipa" : localIpaURL.lastPathComponent
        let dest = inboxDir.appendingPathComponent(safeName)
        let canonSrc = localIpaURL.resolvingSymlinksInPath()
        let canonDst = dest.resolvingSymlinksInPath()

        if canonSrc != canonDst {
            do {
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: localIpaURL, to: dest)
            } catch {
                return nil
            }
        }
        return dest
    }

    /// Relaunches into the Container host after an `.ipa` has been staged in `Documents/Inbox/`.
    @MainActor
    static func relaunchWithStagedInboxIpa(_ stagedURL: URL) {
        clearHostSelectedApp()
        relaunchHostContainer(payloadURL: stagedURL, classicMode: 0)
    }

    /// Installs a local `.ipa` file directly into the Container (zero Apple ID, zero VPN, 100% native speed).
    @MainActor
    static func installLocalIpaIntoContainer(localIpaURL: URL) -> Bool {
        guard let dest = stageLocalIpaToInbox(localIpaURL: localIpaURL) else {
            return false
        }
        relaunchWithStagedInboxIpa(dest)
        return true
    }

    /// Hands an HTTPS `.ipa` download URL directly to the Container for zero-slot 100% native installation.
    @MainActor
    static func installUrlIntoContainer(_ downloadURLString: String) -> Bool {
        let scheme = isRunningInsideContainer ? hostUrlScheme : "livecontainer"
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = "install"
        comps.queryItems = [URLQueryItem(name: "url", value: downloadURLString)]
        guard let url = comps.url else { return false }

        if isRunningInsideContainer {
            clearHostSelectedApp()
            relaunchHostContainer(payloadURL: url, classicMode: 0)
            return true
        }
        UIApplication.shared.open(url)
        return true
    }

    private static func clearHostSelectedApp() {
        if let hostUD = hostUserDefaults() {
            hostUD.removeObject(forKey: "selected")
            hostUD.removeObject(forKey: "selectedContainer")
            hostUD.set(false, forKey: "LCOpenSideStore")
            hostUD.synchronize()
        }
        UserDefaults.standard.removeObject(forKey: "selected")
        UserDefaults.standard.removeObject(forKey: "selectedContainer")
        UserDefaults.standard.set(false, forKey: "LCOpenSideStore")
        UserDefaults.standard.synchronize()
    }

    private final class FrontBoardTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var resolved = false
        private var failedCount = 0

        func record(success: Bool, totalCalls: Int) -> (shouldKill: Bool, shouldFallback: Bool) {
            lock.lock()
            defer { lock.unlock() }
            if resolved { return (false, false) }
            if success {
                resolved = true
                return (true, false)
            }
            failedCount += 1
            if failedCount >= totalCalls {
                resolved = true
                return (false, true)
            }
            return (false, false)
        }

        func claimFallbackIfPending() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if resolved { return false }
            resolved = true
            return true
        }
    }

    @MainActor
    private static func relaunchViaLCSharedUtils(classicMode: UInt) {
        if let lcUtils = NSClassFromString("LCSharedUtils") as? NSObject.Type,
           let metaCls = object_getClass(lcUtils) {
            let classicSel = NSSelectorFromString("launchToGuestAppWithClassicMode:")
            if lcUtils.responds(to: classicSel),
               let imp = class_getMethodImplementation(metaCls, classicSel) {
                typealias ClassicLaunchFn = @convention(c) (AnyObject, Selector, UInt) -> Bool
                let fn = unsafeBitCast(imp, to: ClassicLaunchFn.self)
                if fn(lcUtils as AnyObject, classicSel, classicMode) {
                    return
                }
            }

            let legacySel = NSSelectorFromString("launchToGuestApp")
            if lcUtils.responds(to: legacySel),
               let imp = class_getMethodImplementation(metaCls, legacySel) {
                typealias LegacyLaunchFn = @convention(c) (AnyObject, Selector) -> Bool
                let fn = unsafeBitCast(imp, to: LegacyLaunchFn.self)
                if fn(lcUtils as AnyObject, legacySel) {
                    return
                }
            }
        }

        isRelaunchingToHost = false
        Darwin.exit(0)
    }

    /// Relaunches the host LiveContainer process (optionally delivering a `__PayloadURL` like a local `.ipa`).
    /// Never blindly calls `SIGKILL` when FrontBoard rejects `__PayloadURL` (e.g. iOS 27) — falls back cleanly
    /// to `LCSharedUtils.launchToGuestAppWithClassicMode:` so the app stays responsive instead of exiting to Home Screen!
    @MainActor
    private static func relaunchHostContainer(payloadURL: URL?, classicMode: UInt) {
        guard isRunningInsideContainer else { return }
        isRelaunchingToHost = true

        // 1. FrontBoard __PayloadURL handoff — only kill self if FrontBoard reports success == true!
        if let payloadURL = payloadURL,
           let hostBundleId = hostMainBundle()?.bundleIdentifier,
           let wsClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
           let cfgClass = NSClassFromString("_LSOpenConfiguration") as? NSObject.Type {
            let defSel = NSSelectorFromString("defaultWorkspace")
            let setFbSel = NSSelectorFromString("setFrontBoardOptions:")
            let openSel = NSSelectorFromString("openApplicationWithBundleIdentifier:configuration:completionHandler:")
            if wsClass.responds(to: defSel),
               let workspace = wsClass.perform(defSel)?.takeUnretainedValue() as? NSObject,
               workspace.responds(to: openSel) {
                let config = cfgClass.init()
                if config.responds(to: setFbSel),
                   let imp = class_getMethodImplementation(type(of: workspace), openSel) {
                    let fbOpts: NSDictionary = ["__PayloadURL": payloadURL]
                    config.setValue(fbOpts, forKey: "frontBoardOptions")

                    let tracker = FrontBoardTracker()
                    typealias CompletionBlock = @convention(block) (Bool, NSError?) -> Void
                    typealias OpenFn = @convention(c) (AnyObject, Selector, NSString, AnyObject, AnyObject) -> Void
                    let fn = unsafeBitCast(imp, to: OpenFn.self)
                    let block: CompletionBlock = { success, _ in
                        let decision = tracker.record(success: success, totalCalls: 2)
                        if decision.shouldKill {
                            Darwin.raise(SIGKILL)
                        } else if decision.shouldFallback {
                            Task { @MainActor in
                                ContainerBridge.isRelaunchingToHost = false
                                ContainerBridge.relaunchViaLCSharedUtils(classicMode: classicMode)
                            }
                        }
                    }
                    withExtendedLifetime(block) {
                        let blockObj = unsafeBitCast(block, to: AnyObject.self)
                        fn(workspace, openSel, hostBundleId as NSString, config, blockObj)
                        fn(workspace, openSel, hostBundleId as NSString, config, blockObj)
                    }
                    // Safety timeout: if FrontBoard neither succeeded nor failed within 0.65s, fall back to LCSharedUtils
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                        if tracker.claimFallbackIfPending() {
                            Task { @MainActor in
                                ContainerBridge.isRelaunchingToHost = false
                                ContainerBridge.relaunchViaLCSharedUtils(classicMode: classicMode)
                            }
                        }
                    }
                    return
                }
            }
        }

        // 2. Host Container relaunch via LCSharedUtils
        relaunchViaLCSharedUtils(classicMode: classicMode)
    }
}
