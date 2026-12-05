// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum CompanionClientError: LocalizedError {
    case notConfigured
    case unauthorized
    case serverError(String)
    case unreachable(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "SignForge PC Companion is not paired yet."
        case .unauthorized:
            return "Invalid Companion pairing token — re-scan the QR code in SignForge PC."
        case .serverError(let msg):
            return msg
        case .unreachable(let msg):
            return msg
        }
    }
}

actor CompanionClient {
    private let session: URLSession
    private let uploadSession: URLSession
    private var lastWorkingHost: String?

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10.0
        cfg.timeoutIntervalForResource = 180.0
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)

        let upCfg = URLSessionConfiguration.default
        upCfg.timeoutIntervalForRequest = 30.0
        upCfg.timeoutIntervalForResource = 600.0
        self.uploadSession = URLSession(configuration: upCfg)
    }

    private func normalizeHost(_ raw: String?) -> String? {
        guard var clean = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty else {
            return nil
        }
        if clean.lowercased().hasPrefix("http://") {
            clean = String(clean.dropFirst(7))
        } else if clean.lowercased().hasPrefix("https://") {
            clean = String(clean.dropFirst(8))
        }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let slashIdx = clean.firstIndex(of: "/") {
            clean = String(clean[..<slashIdx])
        }
        guard !clean.isEmpty else { return nil }
        // Distinguish bracketed IPv6 (`[::1]:18421`), `host:port` (1 colon), and bare IPv6 (2+ colons)
        if clean.hasPrefix("[") {
            if let closeBracket = clean.firstIndex(of: "]") {
                clean = String(clean[...closeBracket])
            }
        } else {
            let colonCount = clean.filter { $0 == ":" }.count
            if colonCount == 1, let colonIdx = clean.firstIndex(of: ":") {
                clean = String(clean[..<colonIdx])
            } else if colonCount >= 2 {
                clean = "[\(clean)]"
            }
        }
        guard !clean.isEmpty else { return nil }
        return clean
    }

    private func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#&=%")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private func candidateHosts(for config: CompanionConfig) -> [String] {
        var hosts: [String] = []
        func appendUnique(_ raw: String?) {
            guard let clean = normalizeHost(raw),
                  !hosts.contains(clean) else { return }
            hosts.append(clean)
        }
        if let last = lastWorkingHost {
            appendUnique(last)
        }
        appendUnique(config.host)
        appendUnique(config.tailscaleHost)
        for extra in (config.allIps ?? []) {
            appendUnique(extra)
        }
        return hosts
    }

    private func requestSingleHost(
        host: String,
        port: Int,
        token: String,
        path: String,
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        timeout: TimeInterval = 8.0
    ) async throws -> Data {
        guard let url = URL(string: "http://\(host):\(port)\(path)") else {
            throw CompanionClientError.unreachable("Invalid PC host URL: \(host)")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let jsonBody = jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw CompanionClientError.unreachable("Invalid HTTP response from \(host)")
        }
        if http.statusCode == 401 {
            throw CompanionClientError.unauthorized
        }
        if !(200...299).contains(http.statusCode) {
            let msg = Self.extractErrorDetail(data) ?? "HTTP \(http.statusCode)"
            throw CompanionClientError.serverError(msg)
        }
        return data
    }

    private func requestData(
        config: CompanionConfig,
        path: String,
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        timeout: TimeInterval = 8.0
    ) async throws -> (Data, String) {
        guard config.isValid else { throw CompanionClientError.notConfigured }
        let hosts = candidateHosts(for: config)
        var lastErr: Error = CompanionClientError.unreachable("No SignForge PC host configured")

        for host in hosts {
            do {
                let data = try await requestSingleHost(
                    host: host,
                    port: config.port,
                    token: config.token,
                    path: path,
                    method: method,
                    jsonBody: jsonBody,
                    timeout: timeout
                )
                lastWorkingHost = host
                return (data, host)
            } catch let err as CompanionClientError {
                if case .unauthorized = err { throw err }
                if case .serverError = err { throw err }
                lastErr = err
            } catch {
                lastErr = CompanionClientError.unreachable("PC unreachable at \(host):\(config.port) — \(error.localizedDescription)")
            }
        }
        throw lastErr
    }

    private static func extractErrorDetail(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["detail"] as? String) ?? (obj["message"] as? String)
    }

    /// Races all known PC interfaces (LAN, Hotspot, Tailscale, all_ips) in parallel and returns the fastest responding host.
    func ping(config: CompanionConfig) async throws -> (CompanionPingResponse, String) {
        guard config.isValid else { throw CompanionClientError.notConfigured }
        let hosts = candidateHosts(for: config)
        guard !hosts.isEmpty else { throw CompanionClientError.notConfigured }

        if hosts.count == 1, let onlyHost = hosts.first {
            let data = try await requestSingleHost(
                host: onlyHost,
                port: config.port,
                token: config.token,
                path: "/companion/ping",
                timeout: 4.0
            )
            let dto = try JSONDecoder().decode(CompanionPingResponse.self, from: data)
            lastWorkingHost = onlyHost
            return (dto, onlyHost)
        }

        let port = config.port
        let token = config.token
        let sess = self.session

        let winning: (CompanionPingResponse, String) = try await withThrowingTaskGroup(
            of: Result<(CompanionPingResponse, String), Error>.self
        ) { group in
            for host in hosts {
                group.addTask {
                    guard let url = URL(string: "http://\(host):\(port)/companion/ping") else {
                        return .failure(CompanionClientError.unreachable("Invalid host \(host)"))
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.timeoutInterval = 3.5
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    req.setValue("application/json", forHTTPHeaderField: "Accept")
                    do {
                        let (data, response) = try await sess.data(for: req)
                        guard let http = response as? HTTPURLResponse else {
                            return .failure(CompanionClientError.unreachable("No HTTP response from \(host)"))
                        }
                        if http.statusCode == 401 {
                            return .failure(CompanionClientError.unauthorized)
                        }
                        guard (200...299).contains(http.statusCode) else {
                            let msg = Self.extractErrorDetail(data) ?? "HTTP \(http.statusCode)"
                            return .failure(CompanionClientError.serverError(msg))
                        }
                        let dto = try JSONDecoder().decode(CompanionPingResponse.self, from: data)
                        return .success((dto, host))
                    } catch {
                        return .failure(CompanionClientError.unreachable("PC unreachable at \(host):\(port)"))
                    }
                }
            }

            var firstError: Error = CompanionClientError.unreachable("SignForge PC unreachable across all configured interfaces")
            for try await result in group {
                switch result {
                case .success(let pair):
                    group.cancelAll()
                    return pair
                case .failure(let err):
                    if case CompanionClientError.unauthorized = err {
                        group.cancelAll()
                        throw err
                    }
                    firstError = err
                }
            }
            throw firstError
        }

        lastWorkingHost = winning.1
        return winning
    }

    func fetchShield(config: CompanionConfig) async throws -> CompanionShieldResponse {
        let (data, _) = try await requestData(config: config, path: "/companion/shield", timeout: 14.0)
        return try JSONDecoder().decode(CompanionShieldResponse.self, from: data)
    }

    func fetchDevices(config: CompanionConfig) async throws -> [CompanionDeviceDTO] {
        let (data, _) = try await requestData(config: config, path: "/companion/devices", timeout: 10.0)
        return try JSONDecoder().decode(CompanionDevicesEnvelope.self, from: data).devices
    }

    func refreshOne(config: CompanionConfig, appId: String) async throws -> CompanionJobDTO {
        let encoded = encodePathSegment(appId)
        let (data, _) = try await requestData(
            config: config,
            path: "/companion/shield/refresh/\(encoded)",
            method: "POST",
            timeout: 15.0
        )
        return try JSONDecoder().decode(CompanionJobEnvelope.self, from: data).job
    }

    func refreshAll(config: CompanionConfig) async throws -> CompanionRefreshAllResponse {
        let (data, _) = try await requestData(
            config: config,
            path: "/companion/shield/refresh-all",
            method: "POST",
            timeout: 20.0
        )
        return try JSONDecoder().decode(CompanionRefreshAllResponse.self, from: data)
    }

    func fetchJob(config: CompanionConfig, jobId: String) async throws -> CompanionJobDTO {
        let encoded = encodePathSegment(jobId)
        let (data, _) = try await requestData(config: config, path: "/companion/jobs/\(encoded)", timeout: 8.0)
        return try JSONDecoder().decode(CompanionJobEnvelope.self, from: data).job
    }

    func sideloadRepoURL(
        config: CompanionConfig,
        url: String,
        filename: String,
        deviceUdid: String
    ) async throws -> CompanionJobDTO {
        let body: [String: Any] = [
            "url": url,
            "filename": filename,
            "device_udid": deviceUdid,
            "signing_mode": "apple_id",
            "auto_refresh": true
        ]
        let (data, _) = try await requestData(
            config: config,
            path: "/companion/ipa/sideload-url",
            method: "POST",
            jsonBody: body,
            timeout: 120.0
        )
        return try JSONDecoder().decode(CompanionJobEnvelope.self, from: data).job
    }

    func uploadAndSideloadIPA(
        config: CompanionConfig,
        fileURL: URL,
        deviceUdid: String
    ) async throws -> CompanionJobDTO {
        guard config.isValid else { throw CompanionClientError.notConfigured }
        let hosts = candidateHosts(for: config)
        guard !hosts.isEmpty else {
            throw CompanionClientError.unreachable("No SignForge PC host configured")
        }

        let boundary = "SignForgeBoundary-\(UUID().uuidString)"
        let tempMultipartURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf_upload_\(UUID().uuidString).multipart")

        FileManager.default.createFile(atPath: tempMultipartURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: tempMultipartURL)
        var outHandleClosed = false
        defer {
            if !outHandleClosed {
                try? outHandle.close()
            }
            try? FileManager.default.removeItem(at: tempMultipartURL)
        }

        func appendString(_ str: String) throws {
            if let d = str.data(using: .utf8) {
                try outHandle.write(contentsOf: d)
            }
        }

        let fields: [(String, String)] = [
            ("device_udid", deviceUdid),
            ("signing_mode", "apple_id"),
            ("auto_refresh", "true")
        ]
        for (name, val) in fields {
            try appendString("--\(boundary)\r\n")
            try appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            try appendString("\(val)\r\n")
        }

        let safeName = (fileURL.lastPathComponent.isEmpty ? "app.ipa" : fileURL.lastPathComponent)
            .replacingOccurrences(of: "\"", with: "_")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        try appendString("--\(boundary)\r\n")
        try appendString("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n")
        try appendString("Content-Type: application/octet-stream\r\n\r\n")

        let inHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? inHandle.close() }
        while let chunk = try inHandle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try outHandle.write(contentsOf: chunk)
        }
        try appendString("\r\n--\(boundary)--\r\n")
        try outHandle.synchronize()
        try outHandle.close()
        outHandleClosed = true

        // Fail over cleanly across all PC interfaces (LAN, Hotspot, Tailscale)
        var lastError: Error = CompanionClientError.unreachable("PC unreachable during IPA upload")
        for host in hosts {
            guard let url = URL(string: "http://\(host):\(config.port)/companion/ipa/sideload") else {
                continue
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

            do {
                let (data, response) = try await uploadSession.upload(for: req, fromFile: tempMultipartURL)
                guard let http = response as? HTTPURLResponse else {
                    lastError = CompanionClientError.unreachable("No HTTP response from \(host) during IPA upload")
                    continue
                }
                if http.statusCode == 401 { throw CompanionClientError.unauthorized }
                if !(200...299).contains(http.statusCode) {
                    throw CompanionClientError.serverError(Self.extractErrorDetail(data) ?? "Upload failed (HTTP \(http.statusCode))")
                }
                lastWorkingHost = host
                return try JSONDecoder().decode(CompanionJobEnvelope.self, from: data).job
            } catch let err as CompanionClientError {
                if case .unauthorized = err { throw err }
                if case .serverError = err { throw err }
                lastError = err
            } catch {
                lastError = CompanionClientError.unreachable("Upload to \(host):\(config.port) failed — \(error.localizedDescription)")
            }
        }
        throw lastError
    }

    func downloadPairingFile(config: CompanionConfig, udid: String) async throws -> Data {
        let encoded = encodePathSegment(udid)
        let (data, _) = try await requestData(
            config: config,
            path: "/companion/pairing-file/\(encoded)",
            timeout: 20.0
        )
        return data
    }
}
