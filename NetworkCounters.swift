//
//  NetworkCounters.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Reads per-interface byte counters and classifies interfaces.
//
//  Why sysctl(NET_RT_IFLIST2) and not getifaddrs: getifaddrs hands back
//  `struct if_data`, whose byte counters are 32-bit and wrap every 4 GiB —
//  every ~34 s at gigabit speeds. NET_RT_IFLIST2 returns `if_data64` with
//  64-bit counters that never wrap in practice, so a counter going down can
//  only mean a genuine reset (interface down/up), which `networkDelta` guards.
//
//  Why classify: VPN/Private Relay tunnels (utun*, ipsec*, ppp*) carry traffic
//  that is also counted, encrypted, on the physical interface beneath them, so
//  adding both double-counts. Totals, live speeds, and history therefore sum
//  only physical interfaces; tunnels still get their own per-interface rows.
//

import Darwin
import Foundation

/// One interface's cumulative byte counters as reported by the kernel.
struct InterfaceCounters: Equatable {
    let name: String
    let type: UInt8      // IFT_* from <net/if_types.h>
    let bytesIn: UInt64
    let bytesOut: UInt64
}

enum InterfaceKind: String, Equatable {
    /// Real traffic on the wire or air (Ethernet, Wi-Fi, USB/Thunderbolt adapters, tethering).
    case physical
    /// VPN, iCloud Private Relay, PPP — re-encapsulated over a physical interface.
    case tunnel
    /// AirDrop / Sidecar / Universal Control links (AWDL, LLW, NAN) — local, not internet traffic.
    case peerToPeer
    case loopback
    case other

    /// Only physical interfaces contribute to totals, speeds, and history.
    var countsTowardTotals: Bool { self == .physical }

    private static let tunnelPrefixes = ["utun", "ipsec", "ppp", "gif", "stf", "tun", "tap"]
    private static let peerToPeerPrefixes = ["awdl", "llw", "nan"]

    // Values from <net/if_types.h>, spelled out so classification is testable
    // without depending on how the C macros import.
    static let typeEthernet: UInt8 = 0x06
    static let typeLoopback: UInt8 = 0x18
    static let typePPP: UInt8      = 0x17
    static let typeIEEE80211: UInt8 = 0x47
    static let typeCellular: UInt8 = 0xFF

    static func classify(name: String, type: UInt8) -> InterfaceKind {
        if type == typeLoopback || name.hasPrefix("lo") { return .loopback }
        if type == typePPP || tunnelPrefixes.contains(where: name.hasPrefix) { return .tunnel }
        if peerToPeerPrefixes.contains(where: name.hasPrefix) { return .peerToPeer }
        if type == typeEthernet || type == typeIEEE80211 || type == typeCellular { return .physical }
        return .other
    }
}

enum NetworkCounters {
    /// Snapshot of every interface's 64-bit counters. Returns [] if the sysctl
    /// fails — callers treat that like "no traffic this tick".
    static func read() -> [InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, u_int(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return [] }

        // The table can grow between the size query and the read (an
        // interface appearing); leave headroom rather than failing the tick.
        length += length / 8
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, u_int(mib.count), &buffer, &length, nil, 0) == 0 else { return [] }

        var result: [InterfaceCounters] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            let headerSize = MemoryLayout<if_msghdr>.size
            while offset + headerSize <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0 else { break }

                if Int32(header.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if let name = interfaceName(index: message.ifm_index) {
                        result.append(InterfaceCounters(name: name,
                                                         type: message.ifm_data.ifi_type,
                                                         bytesIn: message.ifm_data.ifi_ibytes,
                                                         bytesOut: message.ifm_data.ifi_obytes))
                    }
                }
                offset += messageLength
            }
        }
        return result
    }

    private static func interfaceName(index: UInt16) -> String? {
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        guard if_indextoname(UInt32(index), &name) != nil else { return nil }
        return String(cString: name)
    }
}
