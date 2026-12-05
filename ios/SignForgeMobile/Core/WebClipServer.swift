// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Network
import UIKit

/// Serves an Apple `com.apple.webClip.managed` `.mobileconfig` profile over an ephemeral local
/// loopback HTTP server (`127.0.0.1`) so the user can add 1-tap Home Screen App Icons directly from iOS!
final class WebClipProfileServer {
    static let shared = WebClipProfileServer()
    private var listener: NWListener?
    private var currentPayload: Data?
    private var stopWorkItem: DispatchWorkItem?
    private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    private let queue = DispatchQueue(label: "com.signforge.webclip.server")

    private init() {}

    /// Loads SignForge's real pre-rendered PNG app icon from the bundle when an app icon isn't available
    /// (`UIImage(named: "AppIcon")` returns nil on iOS for AppIcon asset sets).
    static func fallbackAppIconPNG() -> Data? {
        let candidates = [
            "SFAppIcon60x60@3x.png",
            "AppIcon60x60@3x.png",
            "DefaultIcon.png",
            "SFAppIcon60x60@2x.png",
            "AppIcon60x60@2x.png"
        ]
        var bundles: [Bundle] = [Bundle.main]
        let hostDir = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if let hostBundle = Bundle(url: hostDir) {
            bundles.append(hostBundle)
        }
        for bundle in bundles {
            for name in candidates {
                let url = bundle.bundleURL.appendingPathComponent(name)
                if let data = try? Data(contentsOf: url), !data.isEmpty {
                    return data
                }
            }
        }
        return UIImage(named: "AppIcon")?.pngData()
    }

    /// Build an Apple `.mobileconfig` XML plist containing a full-screen WebClip icon pointing to `launchURL`.
    static func buildMobileConfig(
        label: String,
        launchURL: String,
        iconPNG: Data?,
        identifierSuffix: String
    ) -> Data? {
        let clipUUID = UUID().uuidString
        let rootUUID = UUID().uuidString
        let safeSuffix = identifierSuffix
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9.-]", with: "-", options: .regularExpression)

        var webClip: [String: Any] = [
            "FullScreen": true,
            "IgnoreManifestScope": true,
            "IsRemovable": true,
            "Label": label,
            "PayloadDescription": "SignForge Home Screen Launcher for \(label)",
            "PayloadDisplayName": label,
            "PayloadIdentifier": "com.signforge.webclip.\(safeSuffix).\(clipUUID)",
            "PayloadType": "com.apple.webClip.managed",
            "PayloadUUID": clipUUID,
            "PayloadVersion": 1,
            "Precomposed": true,
            "URL": launchURL
        ]
        if let iconData = iconPNG ?? fallbackAppIconPNG(), !iconData.isEmpty {
            webClip["Icon"] = iconData
        }

        let rootProfile: [String: Any] = [
            "PayloadContent": [webClip],
            "PayloadDescription": "Adds a 1-tap Home Screen icon for \(label) powered by SignForge.",
            "PayloadDisplayName": "SignForge — \(label)",
            "PayloadIdentifier": "com.signforge.profile.\(safeSuffix)",
            "PayloadOrganization": "SignForge",
            "PayloadRemovalDisallowed": false,
            "PayloadType": "Configuration",
            "PayloadUUID": rootUUID,
            "PayloadVersion": 1
        ]

        return try? PropertyListSerialization.data(fromPropertyList: rootProfile, format: .xml, options: 0)
    }

    /// Starts a temporary localhost HTTP server (protected with a UIKit background task while Safari fetches)
    /// and opens Safari to download the Home Screen Icon profile.
    @MainActor
    func presentWebClipInSafari(
        label: String,
        launchURL: String,
        iconPNG: Data?,
        identifierSuffix: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        guard let profileData = Self.buildMobileConfig(
            label: label,
            launchURL: launchURL,
            iconPNG: iconPNG,
            identifierSuffix: identifierSuffix
        ) else {
            completion(.failure(NSError(domain: "SignForgeWebClip", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to build .mobileconfig profile"])))
            return
        }

        // Begin background task synchronously on MainActor before switching to Safari so iOS never suspends early
        let newTaskId = UIApplication.shared.beginBackgroundTask(withName: "SignForgeWebClipServer") { [weak self] in
            self?.stop()
        }

        queue.async { [weak self] in
            guard let self = self else {
                if newTaskId != .invalid {
                    DispatchQueue.main.async {
                        UIApplication.shared.endBackgroundTask(newTaskId)
                    }
                }
                return
            }
            self.stopOnQueue()
            self.bgTaskId = newTaskId
            self.currentPayload = profileData

            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                // Bind strictly to IPv4 loopback (127.0.0.1) so the profile is never exposed on LAN
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
                let nwListener = try NWListener(using: params)
                self.listener = nwListener

                var completed = false
                nwListener.stateUpdateHandler = { [weak self] state in
                    guard let self = self else { return }
                    switch state {
                    case .ready:
                        guard !completed, let port = nwListener.port?.rawValue else { return }
                        completed = true
                        let targetStr = "http://127.0.0.1:\(port)/signforge.mobileconfig"
                        DispatchQueue.main.async {
                            if let url = URL(string: targetStr) {
                                UIApplication.shared.open(url)
                                completion(.success(()))
                            }
                        }
                        let workItem = DispatchWorkItem { [weak self] in
                            self?.stopOnQueue()
                        }
                        self.stopWorkItem = workItem
                        self.queue.asyncAfter(deadline: .now() + 90, execute: workItem)
                    case .failed(let err):
                        guard !completed else { return }
                        completed = true
                        self.stopOnQueue()
                        DispatchQueue.main.async {
                            completion(.failure(err))
                        }
                    default:
                        break
                    }
                }

                nwListener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                nwListener.start(queue: self.queue)
            } catch {
                self.stopOnQueue()
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self = self, let body = self.currentPayload else {
                conn.cancel()
                return
            }
            let reqLine = data.flatMap { String(data: $0, encoding: .utf8) }?
                .components(separatedBy: "\r\n")
                .first ?? ""
            let isProfileRequest = reqLine.contains("/signforge.mobileconfig")

            if !isProfileRequest {
                let notFound = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(notFound.utf8), completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }

            let header = [
                "HTTP/1.1 200 OK",
                "Content-Type: application/x-apple-aspen-config",
                "Content-Disposition: attachment; filename=\"SignForge.mobileconfig\"",
                "Cache-Control: no-store",
                "Content-Length: \(body.count)",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            var response = Data(header.utf8)
            response.append(body)
            conn.send(content: response, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }

    private func stopOnQueue() {
        stopWorkItem?.cancel()
        stopWorkItem = nil
        listener?.cancel()
        listener = nil
        currentPayload = nil
        let taskId = bgTaskId
        bgTaskId = .invalid
        if taskId != .invalid {
            DispatchQueue.main.async {
                UIApplication.shared.endBackgroundTask(taskId)
            }
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }
}
