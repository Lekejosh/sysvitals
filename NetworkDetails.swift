//
//  NetworkDetails.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Local network facts for the panel's Network tile — all read from the
//  system, with no network traffic:
//   - the primary interface and its LAN address (IPv4, and IPv6 when the
//     network hands out a real one — link-local fe80:: addresses are hidden),
//   - the router and DNS servers (System Configuration's dynamic store),
//   - addresses on VPN tunnels, when one is connected,
//   - Wi-Fi radio details (signal, channel, band, link speed, standard,
//     security) from CoreWLAN. None of these need Location Services.
//
//  The public IP needs an outside service; that's PublicIPLookup.swift.
//

import Foundation
import Darwin
import SystemConfiguration
import CoreWLAN

struct WiFiDetails: Equatable {
    let rssi: Int              // dBm
    let noise: Int             // dBm
    let channel: Int?
    let band: String?          // "2.4 GHz", "5 GHz", "6 GHz"
    let widthMHz: Int?
    let txRateMbps: Double
    let generation: String?    // "Wi-Fi 6"
    let security: String?      // "WPA2"

    enum Quality: String {
        case excellent = "Excellent", good = "Good", fair = "Fair", weak = "Weak"
    }

    var quality: Quality { Self.quality(rssi: rssi) }

    /// Rough bands used by most Wi-Fi tools.
    static func quality(rssi: Int) -> Quality {
        switch rssi {
        case (-55)...: return .excellent
        case (-65)...: return .good
        case (-75)...: return .fair
        default:       return .weak
        }
    }

    // CoreWLAN enum raw values (CoreWLANTypes.h), mapped to what people call them.

    static func bandLabel(_ raw: Int) -> String? {
        switch raw {
        case 1: return "2.4 GHz"
        case 2: return "5 GHz"
        case 3: return "6 GHz"
        default: return nil
        }
    }

    static func widthMHz(_ raw: Int) -> Int? {
        switch raw {
        case 1: return 20
        case 2: return 40
        case 3: return 80
        case 4: return 160
        default: return nil
        }
    }

    static func generation(_ raw: Int) -> String? {
        switch raw {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "Wi-Fi 4"
        case 5: return "Wi-Fi 5"
        case 6: return "Wi-Fi 6"
        case 7: return "Wi-Fi 7"
        default: return nil
        }
    }

    static func securityLabel(_ raw: Int) -> String? {
        switch raw {
        case 0:          return "Open"
        case 1, 6:       return "WEP"
        case 2, 3:       return "WPA"
        case 4, 5:       return "WPA2"
        case 7, 8:       return "WPA Enterprise"
        case 9, 10:      return "WPA2 Enterprise"
        case 11:         return "WPA3"
        case 12:         return "WPA3 Enterprise"
        case 13:         return "WPA2/WPA3"
        case 14, 15:     return "Enhanced Open"
        default:         return nil
        }
    }
}

struct VPNAddress: Equatable {
    let interface: String
    let address: String
}

struct NetworkDetails: Equatable {
    var primaryInterface: String?
    /// Human name of the primary interface ("Wi-Fi", "Ethernet"…).
    var primaryLabel: String?
    var localIPv4: String?
    var localIPv6: String?
    var router: String?
    var dnsServers: [String] = []
    var vpn: [VPNAddress] = []
    /// Only filled in while the panel is open, and only when on Wi-Fi.
    var wifi: WiFiDetails?

    var isConnected: Bool { localIPv4 != nil || localIPv6 != nil }

    /// Changes whenever the route to the internet might: a different
    /// interface, LAN address, or VPN. The public IP is looked up again then.
    var routeKey: String {
        [primaryInterface ?? "-", localIPv4 ?? "-", localIPv6 ?? "-",
         vpn.map(\.address).joined(separator: ",")].joined(separator: "|")
    }
}

/// One address on one interface, as getifaddrs reports it.
struct InterfaceAddress: Equatable {
    let interface: String
    let address: String
    let isIPv6: Bool
}

enum NetworkDetailsReader {

    /// Every IPv4/IPv6 address on every interface except loopback.
    static func interfaceAddresses() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }

        var result: [InterfaceAddress] = []
        var cursor = head
        while let node = cursor {
            let entry = node.pointee
            cursor = entry.ifa_next
            guard let sa = entry.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            let name = String(cString: entry.ifa_name)
            guard !name.hasPrefix("lo") else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            var address = String(cString: host)
            if let scope = address.firstIndex(of: "%") { address = String(address[..<scope]) }
            result.append(InterfaceAddress(interface: name, address: address, isIPv6: family == AF_INET6))
        }
        return result
    }

    /// Primary interface, router, and DNS servers from the dynamic store.
    static func globalState(_ store: SCDynamicStore?) -> (primary: String?, router: String?, dns: [String]) {
        let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let ipv6 = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv6" as CFString) as? [String: Any]
        let dns  = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        let primary = (ipv4?["PrimaryInterface"] as? String) ?? (ipv6?["PrimaryInterface"] as? String)
        let router = (ipv4?["Router"] as? String) ?? (ipv6?["Router"] as? String)
        return (primary, router, dns?["ServerAddresses"] as? [String] ?? [])
    }

    /// Radio details for an associated Wi-Fi interface, or nil when it isn't
    /// joined to a network (off, or on Ethernet).
    static func wifiDetails(_ interface: CWInterface) -> WiFiDetails? {
        let rssi = interface.rssiValue()
        let rate = interface.transmitRate()
        guard rssi != 0, rate > 0 else { return nil }
        let channel = interface.wlanChannel()
        return WiFiDetails(rssi: rssi,
                           noise: interface.noiseMeasurement(),
                           channel: channel.map { $0.channelNumber },
                           band: channel.flatMap { WiFiDetails.bandLabel($0.channelBand.rawValue) },
                           widthMHz: channel.flatMap { WiFiDetails.widthMHz($0.channelWidth.rawValue) },
                           txRateMbps: rate,
                           generation: WiFiDetails.generation(interface.activePHYMode().rawValue),
                           security: WiFiDetails.securityLabel(interface.security().rawValue))
    }

    // MARK: - Pure assembly (unit tested)

    /// fe80::/10 — reachable only on the local link; not worth showing.
    static func isLinkLocalIPv6(_ address: String) -> Bool {
        address.lowercased().hasPrefix("fe8") || address.lowercased().hasPrefix("fe9")
            || address.lowercased().hasPrefix("fea") || address.lowercased().hasPrefix("feb")
    }

    /// 2000::/3 — a real, routable IPv6 address.
    static func isGlobalIPv6(_ address: String) -> Bool {
        guard let first = address.lowercased().first else { return false }
        return first == "2" || first == "3"
    }

    /// fc00::/7 — unique local addresses (private, like 192.168.x.x).
    static func isUniqueLocalIPv6(_ address: String) -> Bool {
        address.lowercased().hasPrefix("fc") || address.lowercased().hasPrefix("fd")
    }

    /// Picks what the panel shows from raw addresses and the dynamic store.
    ///
    /// The "local IP" is the LAN address: the primary interface's, unless the
    /// primary is a VPN tunnel (full-tunnel VPNs take over the default route),
    /// in which case the first physical interface with an address is used and
    /// the tunnel's address is listed under VPN instead.
    static func assemble(addresses: [InterfaceAddress], primary: String?, router: String?,
                         dns: [String], labels: [String: String] = [:],
                         wifi: WiFiDetails? = nil) -> NetworkDetails {
        func kind(_ name: String) -> InterfaceKind { InterfaceKind.classify(name: name, type: 0) }
        func isPhysicalName(_ name: String) -> Bool { name.hasPrefix("en") }

        var lan = primary
        if let primary, kind(primary) == .tunnel {
            lan = addresses.first { isPhysicalName($0.interface) && !$0.isIPv6 }?.interface
                ?? addresses.first { isPhysicalName($0.interface) && isGlobalIPv6($0.address) }?.interface
        }

        let onLAN = addresses.filter { $0.interface == lan }
        let ipv4 = onLAN.first { !$0.isIPv6 }?.address
        let ipv6 = onLAN.first { $0.isIPv6 && isGlobalIPv6($0.address) }?.address
            ?? onLAN.first { $0.isIPv6 && isUniqueLocalIPv6($0.address) }?.address

        var vpn: [VPNAddress] = []
        for entry in addresses where kind(entry.interface) == .tunnel {
            guard !entry.isIPv6 || (!isLinkLocalIPv6(entry.address)) else { continue }
            if !vpn.contains(where: { $0.interface == entry.interface }) {
                vpn.append(VPNAddress(interface: entry.interface, address: entry.address))
            }
        }

        return NetworkDetails(primaryInterface: lan,
                              primaryLabel: lan.flatMap { labels[$0] },
                              localIPv4: ipv4, localIPv6: ipv6,
                              router: router, dnsServers: dns, vpn: vpn, wifi: wifi)
    }
}
