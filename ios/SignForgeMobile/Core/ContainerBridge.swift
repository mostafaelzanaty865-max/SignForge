// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import UIKit

/// Bridges SignForge Mobile with the surrounding LiveContainer runtime when bundled inside SignForge-AllInOne.ipa.
enum ContainerBridge {
    /// Returns true when SignForge Mobile is running inside SignForge-AllInOne (LiveContainer host).
    static var isRunningInsideContainer: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["LC_HOME_PATH"] != nil { return true }
        let path = Bundle.main.bundlePath
        return path.contains("SideStoreApp.framework") || path.contains("/Applications/")
    }

    /// Detects the active Apple App Group identifier (e.g. `group.com.SideStore.SideStore.<TEAMID>`).
    static func detectAppGroupID() -> String? {
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        // Check host bundle Info.plist (two directories up from Frameworks/SideStoreApp.framework)
        let hostURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if let hostBundle = Bundle(url: hostURL),
           let groups = hostBundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        return nil
    }

    /// Returns candidate directories where SignForge PC may have pushed `ALTPairingFile.mobiledevicepairing`,
    /// `companion_config.json`, or `jitless_cert.json` (covers standalone & All-in-One container layouts).
    static func candidateDocumentDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []

        if let doc = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            dirs.append(doc)
            // When inside LiveContainer, guest Documents may be `<LC>/Documents/SideStore/Documents`
            // Check parent `<LC>/Documents` too so root pairing files are discovered automatically.
            let parent1 = doc.deletingLastPathComponent()
            let parent2 = parent1.deletingLastPathComponent()
            if !dirs.contains(parent1) { dirs.append(parent1) }
            if !dirs.contains(parent2) { dirs.append(parent2) }
        }

        if let lcHome = ProcessInfo.processInfo.environment["LC_HOME_PATH"], !lcHome.isEmpty {
            let lcDocs = URL(fileURLWithPath: lcHome).appendingPathComponent("Documents", isDirectory: true)
            if !dirs.contains(lcDocs) { dirs.append(lcDocs) }
            let ssDocs = lcDocs.appendingPathComponent("SideStore/Documents", isDirectory: true)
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
    /// from the `jitless_cert.json` delivered by SignForge PC on install (required for iOS 26 / iOS 27.2.1!).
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
            // Remove plaintext p12 json from Documents once safely persisted to UserDefaults / AppGroup
            try? fm.removeItem(at: fileURL)
            return true
        }
        return false
    }

    static func applyJitlessCertificate(p12Data: Data, password: String) {
        UserDefaults.standard.set(p12Data, forKey: "LCCertificateData")
        UserDefaults.standard.set(password, forKey: "LCCertificatePassword")
        if let groupID = detectAppGroupID(),
           let suite = UserDefaults(suiteName: groupID) {
            suite.set(p12Data, forKey: "LCCertificateData")
            suite.set(password, forKey: "LCCertificatePassword")
            suite.set(groupID, forKey: "LCAppGroupID")
        }
    }

    /// Returns true if LiveContainer already has a JIT-less ZSign certificate armed.
    static var hasJitlessCertificate: Bool {
        if let groupID = detectAppGroupID(),
           let suite = UserDefaults(suiteName: groupID),
           suite.data(forKey: "LCCertificateData") != nil {
            return true
        }
        return UserDefaults.standard.data(forKey: "LCCertificateData") != nil
    }

    /// Opens the host Container App Launcher screen (unlimited installed apps + Home Screen icon maker).
    @MainActor
    static func returnToContainerLauncher() {
        UserDefaults.standard.removeObject(forKey: "selected")
        UserDefaults.standard.set(false, forKey: "LCOpenSideStore")
        if let url = URL(string: "livecontainer://open-livecontainer") {
            UIApplication.shared.open(url)
        }
    }

    /// Hands an HTTPS `.ipa` download URL directly to the Container so it installs with ZERO Apple ID slots
    /// and 100% native ARM64 device performance.
    @MainActor
    static func installUrlIntoContainer(_ downloadURLString: String) -> Bool {
        guard let encoded = downloadURLString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "livecontainer://install?url=\(encoded)") else {
            return false
        }
        UIApplication.shared.open(url)
        return true
    }
}
