// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum AppMetadata {
    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.1.0"
    }

    static var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "17"
    }
}

enum HybridModePreference: String, CaseIterable, Identifiable, Codable {
    case hybridAuto = "hybrid_auto"
    case pcOnly = "pc_only"
    case zeroPcOnly = "zeropc_only"

    var id: String { rawValue }
}

enum ActiveTransportMode: Equatable {
    case pcCompanion(pcName: String, host: String)
    case zeroPcLocalVpn(deviceName: String, iosVersion: String)
    case offline
}

// MARK: - Auto-pushed & User-saved Companion PC Config

struct CompanionConfig: Codable, Equatable {
    var schemaVersion: Int?
    var host: String
    var tailscaleHost: String?
    var allIps: [String]?
    var port: Int
    var token: String
    var pcName: String
    var deviceUdid: String?
    var anisetteUrl: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case host
        case tailscaleHost = "tailscale_host"
        case allIps = "all_ips"
        case port
        case token
        case pcName = "pc_name"
        case deviceUdid = "device_udid"
        case anisetteUrl = "anisette_url"
    }

    var isValid: Bool {
        (!host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            !(tailscaleHost ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) &&
        !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        port > 0 && port <= 65535
    }
}

// MARK: - PC Companion API DTOs

struct CompanionPingResponse: Codable {
    let ok: Bool
    let app: String?
    let version: String?
    let pcName: String?
    let lanIp: String?
    let tailscaleIp: String?
    let allIps: [String]?
    let shieldRunning: Bool?
    let devicesCount: Int?

    enum CodingKeys: String, CodingKey {
        case ok, app, version
        case pcName = "pc_name"
        case lanIp = "lan_ip"
        case tailscaleIp = "tailscale_ip"
        case allIps = "all_ips"
        case shieldRunning = "shield_running"
        case devicesCount = "devices_count"
    }
}

struct CompanionShieldResponse: Codable {
    let daemonRunning: Bool?
    let lastScanAt: String?
    let lastScanSummary: String?
    let apps: [CompanionShieldApp]

    enum CodingKeys: String, CodingKey {
        case daemonRunning = "daemon_running"
        case lastScanAt = "last_scan_at"
        case lastScanSummary = "last_scan_summary"
        case apps
    }
}

struct CompanionShieldApp: Codable, Identifiable {
    let id: String
    let deviceUdid: String?
    let deviceName: String?
    let bundleId: String
    let displayName: String
    let version: String?
    let iconB64: String?
    let signingMode: String?
    let autoRefresh: Bool?
    let expiresAt: String?
    let lastRefreshStatus: String?
    let lastError: String?
    let source: String?
    let deviceOnline: Bool?
    let remainingSeconds: Double?
    let remainingHours: Double?
    let percentRemaining: Double?
    let health: String?
    let teamName: String?
    let isFree7Day: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case deviceUdid = "device_udid"
        case deviceName = "device_name"
        case bundleId = "bundle_id"
        case displayName = "display_name"
        case version
        case iconB64 = "icon_b64"
        case signingMode = "signing_mode"
        case autoRefresh = "auto_refresh"
        case expiresAt = "expires_at"
        case lastRefreshStatus = "last_refresh_status"
        case lastError = "last_error"
        case source
        case deviceOnline = "device_online"
        case remainingSeconds = "remaining_seconds"
        case remainingHours = "remaining_hours"
        case percentRemaining = "percent_remaining"
        case health
        case teamName = "team_name"
        case isFree7Day = "is_free_7day"
    }
}

struct CompanionDeviceDTO: Codable, Identifiable {
    var id: String { udid }
    let udid: String
    let name: String
    let iosVersion: String?
    let connectionType: String?
    let paired: Bool?

    enum CodingKeys: String, CodingKey {
        case udid, name, paired
        case iosVersion = "ios_version"
        case connectionType = "connection_type"
    }
}

struct CompanionDevicesEnvelope: Codable {
    let devices: [CompanionDeviceDTO]
}

struct CompanionJobLogLine: Codable {
    let ts: String?
    let msg: String
}

struct CompanionJobDTO: Codable {
    let id: String
    let status: String
    let stage: String
    let progress: Int
    let logs: [CompanionJobLogLine]?
    let error: String?
}

struct CompanionJobEnvelope: Codable {
    let job: CompanionJobDTO
}

struct CompanionRefreshAllResponse: Codable {
    let connectedDevices: Int?
    let refreshedJobs: [String]?
    let dueUnreachable: [String]?

    enum CodingKeys: String, CodingKey {
        case connectedDevices = "connected_devices"
        case refreshedJobs = "refreshed_jobs"
        case dueUnreachable = "due_unreachable"
    }
}

// MARK: - Rust Core FFI DTOs

struct RustVersionResponse: Codable {
    let ok: Bool
    let name: String?
    let version: String?
    let engine: String?
    let defaultVpnIp: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, name, version, engine, error
        case defaultVpnIp = "default_vpn_ip"
    }
}

struct PairingValidationDTO: Codable {
    let ok: Bool
    let path: String?
    let udid: String?
    let hostId: String?
    let systemBuid: String?
    let wifiMac: String?
    let hasRppairing: Bool?
    let hasEscrowBag: Bool?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, path, udid, error
        case hostId = "host_id"
        case systemBuid = "system_buid"
        case wifiMac = "wifi_mac"
        case hasRppairing = "has_rppairing"
        case hasEscrowBag = "has_escrow_bag"
    }
}

struct LocalVpnStatusDTO: Codable {
    let ok: Bool
    let deviceIp: String?
    let deviceName: String?
    let productVersion: String?
    let productType: String?
    let udid: String?
    let hostId: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, udid, error
        case deviceIp = "device_ip"
        case deviceName = "device_name"
        case productVersion = "product_version"
        case productType = "product_type"
        case hostId = "host_id"
    }
}

struct RustInstalledAppDTO: Codable, Identifiable {
    var id: String { bundleId }
    let bundleId: String
    let displayName: String
    let version: String
    let signerIdentity: String?
    let teamId: String?
    let expiresAt: String?
    let hoursRemaining: Double?
    let isExpired: Bool
    let isFree7Day: Bool
    let status: String
    let profileUuid: String?
    let isSideloaded: Bool

    enum CodingKeys: String, CodingKey {
        case version, status
        case bundleId = "bundle_id"
        case displayName = "display_name"
        case signerIdentity = "signer_identity"
        case teamId = "team_id"
        case expiresAt = "expires_at"
        case hoursRemaining = "hours_remaining"
        case isExpired = "is_expired"
        case isFree7Day = "is_free_7day"
        case profileUuid = "profile_uuid"
        case isSideloaded = "is_sideloaded"
    }
}

struct RustDeviceAppsSnapshot: Codable {
    let ok: Bool
    let deviceName: String?
    let productVersion: String?
    let udid: String?
    let totalUserApps: Int?
    let sideloadedApps: [RustInstalledAppDTO]?
    let profilesCount: Int?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, udid, error
        case deviceName = "device_name"
        case productVersion = "product_version"
        case totalUserApps = "total_user_apps"
        case sideloadedApps = "sideloaded_apps"
        case profilesCount = "profiles_count"
    }
}

struct RustStartJobResponse: Codable {
    let ok: Bool
    let jobId: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case jobId = "job_id"
    }
}

struct RustTrustedNumber: Codable, Identifiable {
    let id: UInt32
    let numberWithDialCode: String
    let lastTwoDigits: String?
    let pushMode: String?
}

struct RustTwoFactorChallenge: Codable {
    let lastError: String?
    let unknown: Bool
    let sms: Bool
    let selectedNumberId: UInt32?
    let numbers: [RustTrustedNumber]

    enum CodingKeys: String, CodingKey {
        case unknown, sms, numbers
        case lastError = "last_error"
        case selectedNumberId = "selected_number_id"
    }
}

struct RustJobSnapshot: Codable {
    let id: String
    let status: String
    let stage: String
    let progress: Int
    let logs: [String]
    let error: String?
    let twoFactor: RustTwoFactorChallenge?

    enum CodingKeys: String, CodingKey {
        case id, status, stage, progress, logs, error
        case twoFactor = "two_factor"
    }
}

struct RustJobEnvelope: Codable {
    let ok: Bool
    let job: RustJobSnapshot?
    let error: String?
}

// MARK: - v1.2.0 On-Device IPA Studio, Patcher & Anisette Benchmarker DTOs

struct RustIpaInspectResult: Codable, Equatable {
    let ok: Bool
    let fileName: String
    let fileSizeBytes: UInt64
    let displayName: String?
    let bundleId: String?
    let version: String?
    let buildNumber: String?
    let minimumOsVersion: String?
    let executable: String?
    let architectures: [String]
    let frameworks: [String]
    let plugins: [String]
    let appExtensionsCount: Int
    let hasWatchApp: Bool
    let estimatedAppIdsNeeded: Int
    let fileSharingEnabled: Bool
    let specialApp: String?
    let iconB64: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, version, executable, architectures, frameworks, plugins, error
        case fileName = "file_name"
        case fileSizeBytes = "file_size_bytes"
        case displayName = "display_name"
        case bundleId = "bundle_id"
        case buildNumber = "build_number"
        case minimumOsVersion = "minimum_os_version"
        case appExtensionsCount = "app_extensions_count"
        case hasWatchApp = "has_watch_app"
        case estimatedAppIdsNeeded = "estimated_app_ids_needed"
        case fileSharingEnabled = "file_sharing_enabled"
        case specialApp = "special_app"
        case iconB64 = "icon_b64"
    }

    init(
        ok: Bool,
        fileName: String,
        fileSizeBytes: UInt64,
        displayName: String?,
        bundleId: String?,
        version: String?,
        buildNumber: String?,
        minimumOsVersion: String?,
        executable: String?,
        architectures: [String],
        frameworks: [String],
        plugins: [String],
        appExtensionsCount: Int,
        hasWatchApp: Bool,
        estimatedAppIdsNeeded: Int,
        fileSharingEnabled: Bool,
        specialApp: String?,
        iconB64: String?,
        error: String?
    ) {
        self.ok = ok
        self.fileName = fileName
        self.fileSizeBytes = fileSizeBytes
        self.displayName = displayName
        self.bundleId = bundleId
        self.version = version
        self.buildNumber = buildNumber
        self.minimumOsVersion = minimumOsVersion
        self.executable = executable
        self.architectures = architectures
        self.frameworks = frameworks
        self.plugins = plugins
        self.appExtensionsCount = appExtensionsCount
        self.hasWatchApp = hasWatchApp
        self.estimatedAppIdsNeeded = estimatedAppIdsNeeded
        self.fileSharingEnabled = fileSharingEnabled
        self.specialApp = specialApp
        self.iconB64 = iconB64
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.fileName = (try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? ""
        self.fileSizeBytes = (try? c.decodeIfPresent(UInt64.self, forKey: .fileSizeBytes)) ?? 0
        self.displayName = try? c.decodeIfPresent(String.self, forKey: .displayName)
        self.bundleId = try? c.decodeIfPresent(String.self, forKey: .bundleId)
        self.version = try? c.decodeIfPresent(String.self, forKey: .version)
        self.buildNumber = try? c.decodeIfPresent(String.self, forKey: .buildNumber)
        self.minimumOsVersion = try? c.decodeIfPresent(String.self, forKey: .minimumOsVersion)
        self.executable = try? c.decodeIfPresent(String.self, forKey: .executable)
        self.architectures = (try? c.decodeIfPresent([String].self, forKey: .architectures)) ?? []
        self.frameworks = (try? c.decodeIfPresent([String].self, forKey: .frameworks)) ?? []
        self.plugins = (try? c.decodeIfPresent([String].self, forKey: .plugins)) ?? []
        self.appExtensionsCount = (try? c.decodeIfPresent(Int.self, forKey: .appExtensionsCount)) ?? 0
        self.hasWatchApp = (try? c.decodeIfPresent(Bool.self, forKey: .hasWatchApp)) ?? false
        self.estimatedAppIdsNeeded = (try? c.decodeIfPresent(Int.self, forKey: .estimatedAppIdsNeeded)) ?? 1
        self.fileSharingEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .fileSharingEnabled)) ?? false
        self.specialApp = try? c.decodeIfPresent(String.self, forKey: .specialApp)
        self.iconB64 = try? c.decodeIfPresent(String.self, forKey: .iconB64)
        self.error = try? c.decodeIfPresent(String.self, forKey: .error)
    }
}

struct RustPatchIpaResult: Codable {
    let ok: Bool
    let outputPath: String
    let appliedPatches: [String]
    let outputSizeBytes: UInt64
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case outputPath = "output_path"
        case appliedPatches = "applied_patches"
        case outputSizeBytes = "output_size_bytes"
    }

    init(
        ok: Bool,
        outputPath: String,
        appliedPatches: [String],
        outputSizeBytes: UInt64,
        error: String?
    ) {
        self.ok = ok
        self.outputPath = outputPath
        self.appliedPatches = appliedPatches
        self.outputSizeBytes = outputSizeBytes
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try c.decode(Bool.self, forKey: .ok)
        self.outputPath = (try? c.decodeIfPresent(String.self, forKey: .outputPath)) ?? ""
        self.appliedPatches = (try? c.decodeIfPresent([String].self, forKey: .appliedPatches)) ?? []
        self.outputSizeBytes = (try? c.decodeIfPresent(UInt64.self, forKey: .outputSizeBytes)) ?? 0
        self.error = try? c.decodeIfPresent(String.self, forKey: .error)
    }
}

struct RustUncrushPngResponse: Codable {
    let ok: Bool
    let pngB64: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, error
        case pngB64 = "png_b64"
    }
}

struct RustAnisetteProbe: Codable, Identifiable, Equatable {
    var id: String { url }
    let url: String
    let online: Bool
    let latencyMs: UInt64
    let statusCode: UInt16?
    let detail: String

    enum CodingKeys: String, CodingKey {
        case url, online, detail
        case latencyMs = "latency_ms"
        case statusCode = "status_code"
    }
}

struct RustAnisetteProbeEnvelope: Codable {
    let ok: Bool
    let servers: [RustAnisetteProbe]?
    let error: String?
}

// MARK: - Unified Container Launchpad App Model (Inside SignForge-AllInOne)

struct ContainerAppItem: Identifiable, Equatable {
    let id: String
    let folderName: String
    let bundlePath: String
    let bundleId: String
    let displayName: String
    let version: String
    let dataUUID: String?
    let totalSizeBytes: Int64
    let iconData: Data?
    let isShared: Bool
    let classicMode: UInt
    let fixLocalNotification: Bool
    let fixBackgroundTaskIdentifiers: Bool
    let multitaskMode: Int // 0 = Default, 1 = Disabled, 2 = Multitask Enabled
    let tweakLoaderEnabled: Bool
}

struct ContainerRelayConfig: Codable, Equatable {
    var ntfyUrl: String
    var lastSeenId: String?
    var hasAuthToken: Bool?
}

// MARK: - Unified App Shield Card (Combines PC Companion + Zero-PC On-Device!)

struct UnifiedShieldApp: Identifiable {
    let id: String
    let pcAppId: String?
    let bundleId: String
    let displayName: String
    let version: String
    let iconB64: String?
    let expiresAt: String?
    let hoursRemaining: Double?
    let percentRemaining: Double
    let status: String // healthy | due_soon | critical | expired | unknown
    let isFree7Day: Bool
    let canRenewViaPc: Bool
    let cachedLocalIpaPath: String?
    let sourceLabel: String
    let lastError: String?
}

// MARK: - Unified Active Job Presentation

struct ActiveJobState: Identifiable {
    let id: String
    let title: String
    let engineLabel: String
    let isRustJob: Bool
    var status: String // running | awaiting_2fa | completed | failed
    var stage: String
    var progress: Int
    var logs: [String]
    var error: String?
    var twoFactor: RustTwoFactorChallenge?
}

// MARK: - Local IPA Vault Record

struct LocalVaultItem: Identifiable, Codable, Equatable {
    let id: String
    let fileName: String
    let filePath: String
    let bundleHint: String?
    let sizeBytes: Int64
    let addedAt: Date
}

// MARK: - AltStore / SideStore JSON Repo Store Models

struct RepoSourceRecord: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var url: String
    var subtitle: String?
    var iconURL: String?
}

struct AltStoreRepoPayload: Codable {
    let name: String?
    let subtitle: String?
    let iconURL: String?
    let apps: [AltStoreRepoApp]?
}

struct AltStoreRepoApp: Codable, Identifiable {
    var id: String { bundleIdentifier ?? name }
    let name: String
    let bundleIdentifier: String?
    let developerName: String?
    let subtitle: String?
    let localizedDescription: String?
    let iconURL: String?
    let version: String?
    let downloadURL: String?
    let size: Int64?
    let versions: [AltStoreRepoVersion]?

    var effectiveDownloadURL: String? {
        if let direct = downloadURL, !direct.isEmpty { return direct }
        return versions?.first?.downloadURL
    }

    var effectiveVersion: String {
        if let v = version, !v.isEmpty { return v }
        return versions?.first?.version ?? "1.0"
    }

    var effectiveSize: Int64 {
        if let s = size, s > 0 { return s }
        return versions?.first?.size ?? 0
    }
}

struct AltStoreRepoVersion: Codable {
    let version: String?
    let downloadURL: String?
    let size: Int64?
    let date: String?
}

// MARK: - v1.5.0 Pure-Rust Zero-PC JIT & Open-Source Repo Directory DTOs

struct RustJitEnableResult: Codable {
    let ok: Bool
    let bundleId: String?
    let pid: UInt64?
    let method: String?
    let detail: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case ok, pid, method, detail, error
        case bundleId = "bundle_id"
    }
}

struct CuratedRepoItem: Identifiable {
    let id: String
    let name: String
    let url: String
    let category: String
    let summaryAr: String
    let summaryEn: String
}

struct SmartRepoUpdate: Identifiable {
    var id: String { "\(installedBundleId):\(latestVersion)" }
    let installedBundleId: String
    let displayName: String
    let installedVersion: String
    let latestVersion: String
    let sourceName: String
    let repoApp: AltStoreRepoApp
    let isContainerApp: Bool
}
