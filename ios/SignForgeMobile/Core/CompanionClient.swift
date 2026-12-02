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
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 15.0
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)

        let upCfg = URLSessionConfiguration.default
        upCfg.timeoutIntervalForRequest = 30.0
        upCfg.timeoutIntervalForResource = 600.0
        self.uploadSession = URLSession(configuration: upCfg)
    }

    private func candidateHosts(for config: CompanionConfig) -> [String] {
        var hosts: [String] = []
        if let last = lastWorkingHost,
           last == config.host || last == config.tailscaleHost {
            hosts.append(last)
        }
        let primary = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty && !hosts.contains(primary) {
            hosts.append(primary)
        }
        if let ts = config.tailscaleHost?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ts.isEmpty && !hosts.contains(ts) {
            hosts.append(ts)
        }
        return hosts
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
            guard let url = URL(string: "http://\(host):\(config.port)\(path)") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = timeout
            req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let jsonBody = jsonBody {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
            }

            do {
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

    func ping(config: CompanionConfig) async throws -> (CompanionPingResponse, String) {
        let (data, host) = try await requestData(config: config, path: "/companion/ping", timeout: 4.5)
        let dto = try JSONDecoder().decode(CompanionPingResponse.self, from: data)
        return (dto, host)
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
        let encoded = appId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appId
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
        let encoded = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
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
        let host = lastWorkingHost ?? config.host
        guard let url = URL(string: "http://\(host):\(config.port)/companion/ipa/sideload") else {
            throw CompanionClientError.unreachable("Invalid PC host URL")
        }

        let boundary = "SignForgeBoundary-\(UUID().uuidString)"
        let tempMultipartURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("sf_upload_\(UUID().uuidString).multipart")

        // Stream multipart form body to disk so large IPAs (500MB+) do not exhaust iOS RAM
        FileManager.default.createFile(atPath: tempMultipartURL.path, contents: nil)
        let outHandle = try FileHandle(forWritingTo: tempMultipartURL)
        defer {
            try? outHandle.close()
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

        let safeName = fileURL.lastPathComponent.isEmpty ? "app.ipa" : fileURL.lastPathComponent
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

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await uploadSession.upload(for: req, fromFile: tempMultipartURL)
        guard let http = response as? HTTPURLResponse else {
            throw CompanionClientError.unreachable("No HTTP response during IPA upload")
        }
        if http.statusCode == 401 { throw CompanionClientError.unauthorized }
        if !(200...299).contains(http.statusCode) {
            throw CompanionClientError.serverError(Self.extractErrorDetail(data) ?? "Upload failed (HTTP \(http.statusCode))")
        }
        return try JSONDecoder().decode(CompanionJobEnvelope.self, from: data).job
    }

    func downloadPairingFile(config: CompanionConfig, udid: String) async throws -> Data {
        let encoded = udid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? udid
        let (data, _) = try await requestData(
            config: config,
            path: "/companion/pairing-file/\(encoded)",
            timeout: 20.0
        )
        return data
    }
}
