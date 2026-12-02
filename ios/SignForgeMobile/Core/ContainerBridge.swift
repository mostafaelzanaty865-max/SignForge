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
        if let lcUtils: AnyClass = NSClassFromString("LCSharedUtils") {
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
            // Inside SideStore guest mode, doc is `<LC_HOME>/Documents/SideStore/Documents`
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
        // Write to host lcUserDefaults, standard defaults, AND shared App Group suite so LiveContainer always reads it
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

    /// Resets selected guest app in host `lcUserDefaults` and relaunches cleanly into the Container App Launcher.
    @MainActor
    static func returnToContainerLauncher() {
        clearHostSelectedApp()
        relaunchHostContainer(payloadURL: nil)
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
        relaunchHostContainer(payloadURL: dest)
        return true
    }

    /// Hands an HTTPS `.ipa` download URL directly to the Container for zero-slot 100% native installation.
    @MainActor
    static func installUrlIntoContainer(_ downloadURLString: String) -> Bool {
        guard let encoded = downloadURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "livecontainer://install?url=\(encoded)") else {
            return false
        }
        if isRunningInsideContainer {
            clearHostSelectedApp()
            relaunchHostContainer(payloadURL: url)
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
        UserDefaults.standard.set(false, forKey: "LCOpenSideStore")
        UserDefaults.standard.synchronize()
    }

    /// Relaunches the host LiveContainer process (optionally delivering a `__PayloadURL` like a local `.ipa` or `livecontainer://install?url=...`).
    private static func relaunchHostContainer(payloadURL: URL?) {
        // 1. If we have a payloadURL, open host bundle via LSApplicationWorkspace with FrontBoard __PayloadURL option
        if let payloadURL = payloadURL,
           let hostBundleId = hostMainBundle()?.bundleIdentifier,
           let wsClass: AnyClass = NSClassFromString("LSApplicationWorkspace"),
           let cfgClass: AnyClass = NSClassFromString("_LSOpenConfiguration") {
            let defSel = NSSelectorFromString("defaultWorkspace")
            if wsClass.responds(to: defSel),
               let workspace = wsClass.perform(defSel)?.takeUnretainedValue() as? NSObject {
                let config = (cfgClass as! NSObject.Type).init()
                let fbOpts: NSDictionary = ["__PayloadURL": payloadURL]
                config.setValue(fbOpts, forKey: "frontBoardOptions")

                let openSel = NSSelectorFromString("openApplicationWithBundleIdentifier:configuration:completionHandler:")
                typealias OpenFn = @convention(c) (NSObject, Selector, NSString, NSObject, @escaping @convention(block) (Bool, NSError?) -> Void) -> Void
                if let imp = class_getMethodImplementation(type(of: workspace), openSel) {
                    let fn = unsafeBitCast(imp, to: OpenFn.self)
                    let block: @convention(block) (Bool, NSError?) -> Void = { _, _ in
                        raise(SIGKILL)
                    }
                    fn(workspace, openSel, hostBundleId as NSString, config, block)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        raise(SIGKILL)
                    }
                    return
                }
            }
        }

        // 2. Standard return to LiveContainer UI using LCSharedUtils.launchToGuestAppWithClassicMode(0)
        if let lcUtils: AnyClass = NSClassFromString("LCSharedUtils") {
            let sel = NSSelectorFromString("launchToGuestAppWithClassicMode:")
            if let metaCls = object_getClass(lcUtils),
               let imp = class_getMethodImplementation(metaCls, sel) {
                typealias LaunchFn = @convention(c) (AnyClass, Selector, UInt) -> Bool
                let fn = unsafeBitCast(imp, to: LaunchFn.self)
                _ = fn(lcUtils, sel, 0)
                return
            }
        }

        // 3. Fallback: clean exit so tapping SignForge reopens Container launcher
        exit(0)
    }
}
