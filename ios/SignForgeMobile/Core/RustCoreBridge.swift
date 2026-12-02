// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SignForgeCore

final class RustCoreBridge {
    static let shared = RustCoreBridge()
    private let decoder = JSONDecoder()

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
        return try? decoder.decode(type, from: data)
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
}
