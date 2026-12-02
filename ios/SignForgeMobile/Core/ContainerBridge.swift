// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import ObjectiveC.runtime
import UIKit

/// Bridges SignForge Mobile with the surrounding LiveContainer host when bundled inside SignForge-AllInOne.ipa.
enum ContainerBridge {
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

    /// Returns the actual host bundle identifier (e.g. `com.signforge.allinone.q6jupzxd56`).
    static var hostBundleIdentifier: String? {
        hostMainBundle()?.bundleIdentifier ?? Bundle.main.bundleIdentifier
    }

    /// Strips a trailing 10-character Apple Team ID suffix (e.g. `.q6jupzxd56`) so Zero-PC renewal matches in-place.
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

    // MARK: - Unified Container Apps Launchpad (v1.2.0)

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
        var discovered: [(folderName: String, appURL: URL, dataRoot: URL, isShared: Bool, displayName: String, bundleId: String, version: String, dataUUID: String?, iconPath: String?, classicMode: UInt, sizeBytes: Int64, fixLocalNotif: Bool, fixBgTasks: Bool)] = []
        var seenFolders = Set<String>()

        let scanSnapshot = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var rawItems: [(String, URL, URL, Bool, String, String, String, String?, String?, UInt, Int64, Bool, Bool)] = []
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

                    rawItems.append((folderName, appURL, dataRoot, isShared, displayName, bundleId, version, dataUUID, iconPath, classicMode, totalSize, fixLocalNotif, fixBgTasks))
                }
            }
            return rawItems
        }.value

        for row in scanSnapshot {
            if seenFolders.contains(row.0) { continue }
            seenFolders.insert(row.0)
            discovered.append((row.0, row.1, row.2, row.3, row.4, row.5, row.6, row.7, row.8, row.9, row.10, row.11, row.12))
        }

        var results: [ContainerAppItem] = []
        for item in discovered {
            var iconData: Data? = nil
            if let iconPath = item.iconPath {
                if let uncrushed = await RustCoreBridge.shared.uncrushPngFile(path: iconPath) {
                    iconData = uncrushed
                } else {
                    iconData = try? Data(contentsOf: URL(fileURLWithPath: iconPath))
                }
            }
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
                    iconData: iconData,
                    isShared: item.isShared,
                    classicMode: item.classicMode,
                    fixLocalNotification: item.fixLocalNotif,
                    fixBackgroundTaskIdentifiers: item.fixBgTasks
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
        var comps = URLComponents()
        comps.scheme = "signforge"
        comps.host = "livecontainer-launch"
        var queryItems = [URLQueryItem(name: "bundle-name", value: app.folderName)]
        if let uuid = app.dataUUID, !uuid.isEmpty {
            queryItems.append(URLQueryItem(name: "container-folder-name", value: uuid))
        }
        comps.queryItems = queryItems
        guard let launchURL = comps.url?.absoluteString else {
            completion(.failure(NSError(domain: "SignForgeContainer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to build launch URL"])))
            return
        }
        let iconPNG = app.iconData ?? UIImage(named: "AppIcon")?.pngData()
        WebClipProfileServer.shared.presentWebClipInSafari(
            label: app.displayName,
            launchURL: launchURL,
            iconPNG: iconPNG,
            identifierSuffix: app.bundleId,
            completion: completion
        )
    }

    /// Enables or disables LiveContainer's native local notification & iOS 26/27 background task hooks for a guest app.
    static func setContainerNotifications(for app: ContainerAppItem, enabled: Bool) -> Bool {
        let plistURL = URL(fileURLWithPath: app.bundlePath).appendingPathComponent("LCAppInfo.plist")
        var dict = (NSDictionary(contentsOf: plistURL) as? [String: Any]) ?? [:]
        dict["fixLocalNotification"] = enabled
        dict["fixBackgroundTaskIdentifiers"] = enabled
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Deletes a Container app bundle cleanly.
    static func deleteContainerApp(_ app: ContainerAppItem) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: app.bundlePath) else { return false }
        do {
            try fm.removeItem(atPath: app.bundlePath)
            return true
        } catch {
            return false
        }
    }

    /// Clears LiveContainer's cached SideStore icon once per app version so the host top-left switcher shows our latest SignForge icon.
    static func refreshHostSideStoreIconCacheIfNeeded(currentVersion: String = "1.2.0") {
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

    /// Installs a local `.ipa` file directly into the Container (zero Apple ID, zero VPN, 100% native speed).
    @MainActor
    static func installLocalIpaIntoContainer(localIpaURL: URL) -> Bool {
        guard isRunningInsideContainer, let rootDocs = containerRootDocumentsDirectory() else {
            return false
        }
        let fm = FileManager.default
        let inboxDir = rootDocs.appendingPathComponent("Inbox", isDirectory: true)
        try? fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        let safeName = localIpaURL.lastPathComponent.isEmpty ? "App.ipa" : localIpaURL.lastPathComponent
        let dest = inboxDir.appendingPathComponent(safeName)
        do {
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: localIpaURL, to: dest)
        } catch {
            return false
        }

        clearHostSelectedApp()
        relaunchHostContainer(payloadURL: dest, classicMode: 0)
        return true
    }

    /// Hands an HTTPS `.ipa` download URL directly to the Container for zero-slot 100% native installation.
    @MainActor
    static func installUrlIntoContainer(_ downloadURLString: String) -> Bool {
        let scheme = isRunningInsideContainer ? "signforge" : "livecontainer"
        guard let encoded = downloadURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(scheme)://install?url=\(encoded)") else {
            return false
        }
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

    /// Relaunches the host LiveContainer process (optionally delivering a `__PayloadURL` like a local `.ipa` or `signforge://install?url=...`).
    private static func relaunchHostContainer(payloadURL: URL?, classicMode: UInt) {
        // 1. Optional FrontBoard __PayloadURL handoff (for direct local IPA or URL install into Container)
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

                    typealias CompletionBlock = @convention(block) (Bool, NSError?) -> Void
                    typealias OpenFn = @convention(c) (AnyObject, Selector, NSString, AnyObject, AnyObject) -> Void
                    let fn = unsafeBitCast(imp, to: OpenFn.self)
                    let block: CompletionBlock = { _, _ in
                        Darwin.raise(SIGKILL)
                    }
                    let blockObj = unsafeBitCast(block, to: AnyObject.self)
                    fn(workspace, openSel, hostBundleId as NSString, config, blockObj)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        Darwin.raise(SIGKILL)
                    }
                    return
                }
            }
        }

        // 2. Host Container relaunch via LCSharedUtils — always check responds(to:) first so we never hit _objc_msgForward!
        if let lcUtils = NSClassFromString("LCSharedUtils") as? NSObject.Type,
           let metaCls = object_getClass(lcUtils) {
            let classicSel = NSSelectorFromString("launchToGuestAppWithClassicMode:")
            if lcUtils.responds(to: classicSel),
               let imp = class_getMethodImplementation(metaCls, classicSel) {
                typealias ClassicLaunchFn = @convention(c) (AnyObject, Selector, UInt) -> Bool
                let fn = unsafeBitCast(imp, to: ClassicLaunchFn.self)
                _ = fn(lcUtils as AnyObject, classicSel, classicMode)
                return
            }

            let legacySel = NSSelectorFromString("launchToGuestApp")
            if lcUtils.responds(to: legacySel),
               let imp = class_getMethodImplementation(metaCls, legacySel) {
                typealias LegacyLaunchFn = @convention(c) (AnyObject, Selector) -> Bool
                let fn = unsafeBitCast(imp, to: LegacyLaunchFn.self)
                _ = fn(lcUtils as AnyObject, legacySel)
                return
            }
        }

        // 3. Safe fallback: clean exit so tapping SignForge reopens the selected Container target
        Darwin.exit(0)
    }
}
