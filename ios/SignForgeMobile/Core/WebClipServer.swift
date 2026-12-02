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
    private let queue = DispatchQueue(label: "com.signforge.webclip.server")

    private init() {}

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
        if let iconData = iconPNG, !iconData.isEmpty {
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

    /// Starts a temporary localhost HTTP server and opens Safari to download the Home Screen Icon profile.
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

        stop()
        currentPayload = profileData

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let nwListener = try NWListener(using: params, on: .any)
            self.listener = nwListener

            nwListener.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    guard let port = nwListener.port?.rawValue else { return }
                    let targetStr = "http://127.0.0.1:\(port)/signforge.mobileconfig"
                    DispatchQueue.main.async {
                        if let url = URL(string: targetStr) {
                            UIApplication.shared.open(url)
                            completion(.success(()))
                        }
                    }
                    // Auto-stop local server after 90 seconds
                    self.queue.asyncAfter(deadline: .now() + 90) { [weak self] in
                        self?.stop()
                    }
                case .failed(let err):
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
            nwListener.start(queue: queue)
        } catch {
            completion(.failure(error))
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, _, _ in
            guard let self = self, let body = self.currentPayload else {
                conn.cancel()
                return
            }
            let header = [
                "HTTP/1.1 200 OK",
                "Content-Type: application/x-apple-aspen-config",
                "Content-Disposition: attachment; filename=\"SignForge.mobileconfig\"",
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

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
