// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SignForgeCore

final class RustCoreBridge {
    static let shared = RustCoreBridge()
    private let initLock = NSLock()
    private var didInitialize = false

    private init() {}

    private func consumeCString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr = ptr else {
            return #"{"ok":false,"error":"Null response from signforge-core"}"#
        }
        defer { sf_free_string(ptr) }
        return String(cString: ptr)
    }

    private func decodeJSON<T: Decodable>(_ raw: String, as type: T.Type) -> T? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    func ensureInitialized(dataDir: String) -> Bool {
        initLock.lock()
        if didInitialize {
            initLock.unlock()
            return true
        }
        initLock.unlock()

        let ok = initialize(dataDir: dataDir)
        if ok {
            initLock.lock()
            didInitialize = true
            initLock.unlock()
        }
        return ok
    }

    func initialize(dataDir: String) -> Bool {
        let raw = dataDir.withCString { cStr in
            consumeCString(sf_init(cStr))
        }
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ok = dict["ok"] as? Bool else {
            return false
        }
        if ok {
            initLock.lock()
            didInitialize = true
            initLock.unlock()
        }
        return ok
    }

    func versionInfo() -> RustVersionResponse {
        let raw = consumeCString(sf_version())
        return decodeJSON(raw, as: RustVersionResponse.self)
            ?? RustVersionResponse(ok: false, name: nil, version: nil, engine: nil, defaultVpnIp: nil, error: "Decode failed")
    }

    func validatePairingFile(path: String) async -> PairingValidationDTO {
        await Task.detached(priority: .userInitiated) {
            let raw = path.withCString { cStr in
                self.consumeCString(sf_validate_pairing_file(cStr))
            }
            return self.decodeJSON(raw, as: PairingValidationDTO.self)
                ?? PairingValidationDTO(ok: false, path: path, udid: nil, hostId: nil, systemBuid: nil, wifiMac: nil, hasRppairing: nil, hasEscrowBag: nil, error: "Failed to parse pairing validation JSON")
        }.value
    }

    func checkLocalVpn(pairingPath: String, deviceIp: String = "10.7.0.1") async -> LocalVpnStatusDTO {
        await Task.detached(priority: .userInitiated) {
            let raw = pairingPath.withCString { pPtr in
                deviceIp.withCString { ipPtr in
                    self.consumeCString(sf_check_local_vpn(pPtr, ipPtr))
                }
            }
            return self.decodeJSON(raw, as: LocalVpnStatusDTO.self)
                ?? LocalVpnStatusDTO(ok: false, deviceIp: deviceIp, deviceName: nil, productVersion: nil, productType: nil, udid: nil, hostId: nil, error: "Failed to parse local VPN response")
        }.value
    }

    func inspectDeviceApps(pairingPath: String, deviceIp: String = "10.7.0.1") async -> RustDeviceAppsSnapshot {
        await Task.detached(priority: .userInitiated) {
            let raw = pairingPath.withCString { pPtr in
                deviceIp.withCString { ipPtr in
                    self.consumeCString(sf_inspect_device_apps(pPtr, ipPtr))
                }
            }
            return self.decodeJSON(raw, as: RustDeviceAppsSnapshot.self)
                ?? RustDeviceAppsSnapshot(ok: false, deviceName: nil, productVersion: nil, udid: nil, totalUserApps: 0, sideloadedApps: [], profilesCount: 0, error: "Failed to parse device apps JSON")
        }.value
    }

    func startSideload(
        ipaPath: String,
        pairingPath: String,
        deviceIp: String,
        appleId: String,
        applePassword: String,
        anisetteUrl: String,
        anisetteSerial: String
    ) async -> RustStartJobResponse {
        let payload: [String: Any] = [
            "ipa_path": ipaPath,
            "pairing_path": pairingPath,
            "device_ip": deviceIp,
            "apple_id": appleId,
            "apple_password": applePassword,
            "anisette_url": anisetteUrl,
            "anisette_serial": anisetteSerial,
            "increased_memory_limit": false,
            "machine_name": "SignForge Mobile"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return RustStartJobResponse(ok: false, jobId: nil, error: "Failed to encode sideload request")
        }

        return await Task.detached(priority: .userInitiated) {
            let raw = jsonStr.withCString { cStr in
                self.consumeCString(sf_start_sideload(cStr))
            }
            return self.decodeJSON(raw, as: RustStartJobResponse.self)
                ?? RustStartJobResponse(ok: false, jobId: nil, error: "Failed to parse job start JSON")
        }.value
    }

    func getJob(jobId: String) async -> RustJobEnvelope {
        await Task.detached(priority: .utility) {
            let raw = jobId.withCString { cStr in
                self.consumeCString(sf_get_job(cStr))
            }
            return self.decodeJSON(raw, as: RustJobEnvelope.self)
                ?? RustJobEnvelope(ok: false, job: nil, error: "Failed to decode job snapshot")
        }.value
    }

    func submitTwoFactor(jobId: String, action: String, code: String = "", phoneId: UInt32? = nil) async -> (Bool, String?) {
        var payload: [String: Any] = [
            "action": action,
            "code": code
        ]
        if let pid = phoneId {
            payload["phone_id"] = pid
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return (false, "Failed to encode 2FA response")
        }

        return await Task.detached(priority: .userInitiated) {
            let raw = jobId.withCString { idPtr in
                jsonStr.withCString { bodyPtr in
                    self.consumeCString(sf_submit_2fa(idPtr, bodyPtr))
                }
            }
            guard let d = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return (false, "Invalid response from Rust core")
            }
            let ok = (obj["ok"] as? Bool) ?? false
            let err = obj["error"] as? String
            return (ok, err)
        }.value
    }

    func cancelJob(jobId: String) async -> (Bool, String?) {
        await Task.detached(priority: .userInitiated) {
            let raw = jobId.withCString { idPtr in
                self.consumeCString(sf_cancel_job(idPtr))
            }
            guard let d = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                return (false, "Invalid response from Rust core")
            }
            return ((obj["ok"] as? Bool) ?? false, obj["error"] as? String)
        }.value
    }

    @discardableResult
    func clearCredentialsCache(appleId: String? = nil) async -> Int {
        await Task.detached(priority: .utility) {
            let raw: String
            if let email = appleId, !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                raw = email.withCString { ptr in
                    self.consumeCString(sf_clear_credentials_cache(ptr))
                }
            } else {
                raw = self.consumeCString(sf_clear_credentials_cache(nil))
            }
            guard let d = raw.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let removed = obj["removed"] as? Int else {
                return 0
            }
            return removed
        }.value
    }

    // MARK: - v1.2.0 Pure-Rust On-Device IPA Studio, CgBI Uncrusher & Anisette Benchmarker

    func inspectIpa(path: String) async -> RustIpaInspectResult {
        await Task.detached(priority: .userInitiated) {
            let raw = path.withCString { cStr in
                self.consumeCString(sf_inspect_ipa(cStr))
            }
            return self.decodeJSON(raw, as: RustIpaInspectResult.self)
                ?? RustIpaInspectResult(
                    ok: false,
                    fileName: URL(fileURLWithPath: path).lastPathComponent,
                    fileSizeBytes: 0,
                    displayName: nil,
                    bundleId: nil,
                    version: nil,
                    buildNumber: nil,
                    minimumOsVersion: nil,
                    executable: nil,
                    architectures: [],
                    frameworks: [],
                    plugins: [],
                    appExtensionsCount: 0,
                    hasWatchApp: false,
                    estimatedAppIdsNeeded: 1,
                    fileSharingEnabled: false,
                    specialApp: nil,
                    iconB64: nil,
                    error: "Failed to parse IPA inspection JSON"
                )
        }.value
    }

    func patchIpa(
        sourcePath: String,
        outputPath: String,
        displayName: String?,
        bundleId: String?,
        version: String?,
        minimumOsVersion: String?,
        enableFileSharing: Bool,
        removeSupportedDevices: Bool,
        stripPlugins: Bool,
        stripWatch: Bool,
        injectTweakPaths: [String] = []
    ) async -> RustPatchIpaResult {
        var payload: [String: Any] = [
            "source_path": sourcePath,
            "output_path": outputPath,
            "enable_file_sharing": enableFileSharing,
            "remove_supported_devices": removeSupportedDevices,
            "strip_plugins": stripPlugins,
            "strip_watch": stripWatch
        ]
        if !injectTweakPaths.isEmpty {
            payload["inject_tweak_paths"] = injectTweakPaths
        }
        if let dn = displayName, !dn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["display_name"] = dn.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let bid = bundleId, !bid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["bundle_id"] = bid.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let ver = version, !ver.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["version"] = ver.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let minOs = minimumOsVersion, !minOs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["minimum_os_version"] = minOs.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return RustPatchIpaResult(ok: false, outputPath: outputPath, appliedPatches: [], outputSizeBytes: 0, error: "Failed to encode patch request")
        }

        return await Task.detached(priority: .userInitiated) {
            let raw = jsonStr.withCString { cStr in
                self.consumeCString(sf_patch_ipa(cStr))
            }
            return self.decodeJSON(raw, as: RustPatchIpaResult.self)
                ?? RustPatchIpaResult(ok: false, outputPath: outputPath, appliedPatches: [], outputSizeBytes: 0, error: "Failed to decode patch response")
        }.value
    }

    func uncrushPngFile(path: String) async -> Data? {
        await Task.detached(priority: .utility) {
            let raw = path.withCString { cStr in
                self.consumeCString(sf_uncrush_png_file(cStr))
            }
            guard let env = self.decodeJSON(raw, as: RustUncrushPngResponse.self),
                  env.ok,
                  let b64 = env.pngB64 else {
                return nil
            }
            return Data(base64Encoded: b64)
        }.value
    }

    func probeAnisetteServers(urls: [String]) async -> [RustAnisetteProbe] {
        guard let data = try? JSONSerialization.data(withJSONObject: urls),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return []
        }
        return await Task.detached(priority: .userInitiated) {
            let raw = jsonStr.withCString { cStr in
                self.consumeCString(sf_probe_anisette(cStr))
            }
            return self.decodeJSON(raw, as: RustAnisetteProbeEnvelope.self)?.servers ?? []
        }.value
    }

    // MARK: - v1.5.0 On-Device Zero-PC Hardware JIT Enabler (CoreDeviceProxy RSD + debugproxy)

    func enableJit(pairingPath: String, deviceIp: String, bundleId: String) async -> RustJitEnableResult {
        await Task.detached(priority: .userInitiated) {
            let raw = pairingPath.withCString { pPtr in
                deviceIp.withCString { ipPtr in
                    bundleId.withCString { bPtr in
                        self.consumeCString(sf_enable_jit(pPtr, ipPtr, bPtr))
                    }
                }
            }
            return self.decodeJSON(raw, as: RustJitEnableResult.self)
                ?? RustJitEnableResult(ok: false, bundleId: bundleId, pid: nil, method: nil, detail: nil, error: "Failed to parse JIT response JSON")
        }.value
    }
}
