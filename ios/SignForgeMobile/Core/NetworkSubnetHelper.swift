// Copyright (c) 2026 Mostafa Elzanaty
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

/// Detected iOS Wi-Fi (`en0`) & `LocalDevVPN` (`utun*`) IPv4 configuration.
/// On iOS 26.4+ / iOS 27.x, `lockdownd` rejects loopback VPN peers outside the active Wi-Fi
/// subnet (such as the legacy `10.7.0.1`), so LocalDevVPN must use two unused `/32` addresses
/// inside the current Wi-Fi subnet with "Allow Intermediate Addresses" enabled.
struct LocalNetworkSnapshot: Equatable {
    let wifiIp: String?
    let wifiNetmask: String?
    let wifiCidrPrefix: Int?
    let recommendedTunnelIp: String?
    let recommendedDeviceIp: String?
    let activeUtunIps: [String]
    let detectedSameSubnetPeerCandidates: [String]
    let hasLegacy107Tunnel: Bool
    let iosRequiresSameSubnet: Bool

    var recommendedTunnelCidr: String? {
        recommendedTunnelIp.map { "\($0)/32" }
    }

    var recommendedDeviceCidr: String? {
        recommendedDeviceIp.map { "\($0)/32" }
    }
}

enum NetworkSubnetHelper {
    static var iosRequiresSameSubnet: Bool {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4)
    }

    static func inspect() -> LocalNetworkSnapshot {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return LocalNetworkSnapshot(
                wifiIp: nil,
                wifiNetmask: nil,
                wifiCidrPrefix: nil,
                recommendedTunnelIp: nil,
                recommendedDeviceIp: nil,
                activeUtunIps: [],
                detectedSameSubnetPeerCandidates: [],
                hasLegacy107Tunnel: false,
                iosRequiresSameSubnet: iosRequiresSameSubnet
            )
        }
        defer { freeifaddrs(ifaddrPtr) }

        var wifiIpHost: UInt32?
        var wifiMaskHost: UInt32?
        var utunEntries: [(addr: UInt32, dst: UInt32?)] = []

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && !isLoopback else { continue }

            guard let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let name = String(cString: current.pointee.ifa_name)
            guard let addrHost = ipv4HostOrder(from: sa) else { continue }
            let maskHost = current.pointee.ifa_netmask.flatMap { ipv4HostOrder(from: $0) }

            if name == "en0" {
                wifiIpHost = addrHost
                wifiMaskHost = maskHost
            } else if name.hasPrefix("utun") {
                // Skip Tailscale CGNAT (100.64.0.0/10) and link-local (169.254.0.0/16)
                let firstOctet = (addrHost >> 24) & 0xFF
                let secondOctet = (addrHost >> 16) & 0xFF
                if firstOctet == 100 && (secondOctet & 0xC0) == 64 { continue }
                if firstOctet == 169 && secondOctet == 254 { continue }

                var dstHost: UInt32? = nil
                if (flags & IFF_POINTOPOINT) != 0,
                   let dstSa = current.pointee.ifa_dstaddr,
                   dstSa.pointee.sa_family == UInt8(AF_INET) {
                    dstHost = ipv4HostOrder(from: dstSa)
                }
                utunEntries.append((addr: addrHost, dst: dstHost))
            }
        }

        let wifiIpStr = wifiIpHost.map(formatIPv4)
        let wifiMaskStr = wifiMaskHost.map(formatIPv4)
        let cidr = wifiMaskHost.map { Int($0.nonzeroBitCount) }

        var recTunnel: String? = nil
        var recDevice: String? = nil
        if let ip = wifiIpHost, let mask = wifiMaskHost {
            if let pair = computeSafeUnusedPair(wifiIp: ip, netmask: mask) {
                recTunnel = formatIPv4(pair.tunnel)
                recDevice = formatIPv4(pair.device)
            }
        }

        let activeUtunStrings = utunEntries.map { formatIPv4($0.addr) }
        let hasLegacy107 = activeUtunStrings.contains(where: { $0.hasPrefix("10.7.") })

        // Build smart auto-probe candidates if LocalDevVPN is already active in the Wi-Fi subnet
        var peerCandidates: [String] = []
        if let ip = wifiIpHost, let mask = wifiMaskHost {
            let wifiNet = ip & mask
            let wifiBroadcast = wifiNet | ~mask
            for entry in utunEntries {
                if (entry.addr & mask) == wifiNet {
                    if let dst = entry.dst, dst != entry.addr, (dst & mask) == wifiNet, dst > wifiNet && dst < wifiBroadcast {
                        appendUnique(&peerCandidates, formatIPv4(dst))
                    }
                    let plusOne = entry.addr &+ 1
                    if plusOne > wifiNet && plusOne < wifiBroadcast && plusOne != ip {
                        appendUnique(&peerCandidates, formatIPv4(plusOne))
                    }
                    let minusOne = entry.addr &- 1
                    if minusOne > wifiNet + 1 && minusOne < wifiBroadcast && minusOne != ip {
                        appendUnique(&peerCandidates, formatIPv4(minusOne))
                    }
                }
            }
            if let recDev = recDevice {
                appendUnique(&peerCandidates, recDev)
            }
        }

        return LocalNetworkSnapshot(
            wifiIp: wifiIpStr,
            wifiNetmask: wifiMaskStr,
            wifiCidrPrefix: cidr,
            recommendedTunnelIp: recTunnel,
            recommendedDeviceIp: recDevice,
            activeUtunIps: activeUtunStrings,
            detectedSameSubnetPeerCandidates: peerCandidates,
            hasLegacy107Tunnel: hasLegacy107,
            iosRequiresSameSubnet: iosRequiresSameSubnet
        )
    }

    /// Returns whether `ipString` falls inside the active Wi-Fi subnet (or `nil` if Wi-Fi is disconnected).
    static func isInCurrentWifiSubnet(_ ipString: String, snapshot: LocalNetworkSnapshot) -> Bool? {
        guard let wifiStr = snapshot.wifiIp,
              let maskStr = snapshot.wifiNetmask,
              let wifi = parseIPv4(wifiStr),
              let mask = parseIPv4(maskStr),
              let target = parseIPv4(ipString) else {
            return nil
        }
        return (target & mask) == (wifi & mask)
    }

    private static func computeSafeUnusedPair(wifiIp: UInt32, netmask: UInt32) -> (tunnel: UInt32, device: UInt32)? {
        let network = wifiIp & netmask
        let broadcast = network | ~netmask
        guard broadcast > network + 4 else { return nil }

        let hostSpan = broadcast - network
        let preferredTunnel: UInt32 = hostSpan >= 30 ? (broadcast - 15) : (broadcast - 3)
        let preferredDevice: UInt32 = preferredTunnel + 1

        let gateway = network + 1
        if preferredTunnel > gateway && preferredDevice < broadcast &&
            preferredTunnel != wifiIp && preferredDevice != wifiIp {
            return (preferredTunnel, preferredDevice)
        }

        // Fallback scan downward from top of subnet avoiding broadcast, gateway, and phone's own IP
        var picked: [UInt32] = []
        var candidate = broadcast - 1
        while candidate > gateway && picked.count < 2 {
            if candidate != wifiIp {
                picked.append(candidate)
            }
            candidate -= 1
        }
        guard picked.count == 2 else { return nil }
        return (tunnel: picked[1], device: picked[0])
    }

    private static func ipv4HostOrder(from sa: UnsafePointer<sockaddr>) -> UInt32? {
        guard sa.pointee.sa_family == UInt8(AF_INET) else { return nil }
        return sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
            UInt32(bigEndian: sin.pointee.sin_addr.s_addr)
        }
    }

    private static func parseIPv4(_ str: String) -> UInt32? {
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/").first.map(String.init) ?? ""
        let parts = clean.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 <= 255 }) else { return nil }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }

    private static func formatIPv4(_ hostOrder: UInt32) -> String {
        let a = (hostOrder >> 24) & 0xFF
        let b = (hostOrder >> 16) & 0xFF
        let c = (hostOrder >> 8) & 0xFF
        let d = hostOrder & 0xFF
        return "\(a).\(b).\(c).\(d)"
    }

    private static func appendUnique(_ arr: inout [String], _ value: String) {
        if !arr.contains(value) {
            arr.append(value)
        }
    }
}
