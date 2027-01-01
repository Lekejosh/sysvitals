//
//  NetworkDetailsTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the IP address and connection details logic without live
//  networking: which addresses the panel shows (including when a full-tunnel
//  VPN owns the default route), IPv6 classification, Wi-Fi labels and signal
//  bands, parsing Cloudflare's trace reply, and when the public IP is looked
//  up again.
//

import XCTest
@testable import SysVitals

final class NetworkDetailsTests: XCTestCase {

    private func v4(_ iface: String, _ address: String) -> InterfaceAddress {
        InterfaceAddress(interface: iface, address: address, isIPv6: false)
    }
    private func v6(_ iface: String, _ address: String) -> InterfaceAddress {
        InterfaceAddress(interface: iface, address: address, isIPv6: true)
    }

    // MARK: - Which addresses are shown

    func testAssemble_typicalWiFi() {
        // Real shape of this Mac's addresses: LAN IPv4 + link-local IPv6 on en0,
        // and a dozen utun interfaces with only link-local IPv6.
        let details = NetworkDetailsReader.assemble(
            addresses: [v6("en0", "fe80::4ff:c17c:73d6:4056"), v4("en0", "192.168.1.23"),
                        v6("awdl0", "fe80::a4b4:f8ff:fe29:91b6"),
                        v6("utun0", "fe80::7b63:6ae3:e51:7357"), v6("utun4", "fe80::7c21:598c:a2f2:233f")],
            primary: "en0", router: "192.168.1.1", dns: ["1.1.1.1", "8.8.8.8"], labels: ["en0": "Wi-Fi"])

        XCTAssertEqual(details.primaryInterface, "en0")
        XCTAssertEqual(details.primaryLabel, "Wi-Fi")
        XCTAssertEqual(details.localIPv4, "192.168.1.23")
        XCTAssertNil(details.localIPv6, "link-local fe80:: addresses are never shown")
        XCTAssertEqual(details.router, "192.168.1.1")
        XCTAssertEqual(details.dnsServers, ["1.1.1.1", "8.8.8.8"])
        XCTAssertTrue(details.vpn.isEmpty, "tunnels with only link-local addresses aren't a connected VPN")
        XCTAssertTrue(details.isConnected)
    }

    func testAssemble_prefersGlobalIPv6OverUniqueLocal() {
        let details = NetworkDetailsReader.assemble(
            addresses: [v4("en0", "10.0.0.5"), v6("en0", "fd12:3456::1"), v6("en0", "2a02:c7f:1234::abcd")],
            primary: "en0", router: nil, dns: [])
        XCTAssertEqual(details.localIPv6, "2a02:c7f:1234::abcd")
    }

    func testAssemble_fallsBackToUniqueLocalIPv6() {
        let details = NetworkDetailsReader.assemble(
            addresses: [v4("en0", "10.0.0.5"), v6("en0", "fd12:3456::1")], primary: "en0", router: nil, dns: [])
        XCTAssertEqual(details.localIPv6, "fd12:3456::1")
    }

    func testAssemble_fullTunnelVPNKeepsLANAddressAsLocalAndListsTunnel() {
        // A full-tunnel VPN becomes the primary interface; "Local IP" should
        // still be the LAN address, with the tunnel's under VPN.
        let details = NetworkDetailsReader.assemble(
            addresses: [v4("en0", "192.168.1.23"), v4("utun4", "10.8.0.2"), v6("utun4", "fe80::1")],
            primary: "utun4", router: "10.8.0.1", dns: ["10.8.0.1"], labels: ["en0": "Wi-Fi"])
        XCTAssertEqual(details.primaryInterface, "en0")
        XCTAssertEqual(details.primaryLabel, "Wi-Fi")
        XCTAssertEqual(details.localIPv4, "192.168.1.23")
        XCTAssertEqual(details.vpn, [VPNAddress(interface: "utun4", address: "10.8.0.2")])
    }

    func testAssemble_splitTunnelVPNIsListedToo() {
        let details = NetworkDetailsReader.assemble(
            addresses: [v4("en0", "192.168.1.23"), v4("utun7", "100.64.0.9")],
            primary: "en0", router: "192.168.1.1", dns: [])
        XCTAssertEqual(details.vpn.map(\.address), ["100.64.0.9"])
    }

    func testAssemble_noAddressesMeansNotConnected() {
        let details = NetworkDetailsReader.assemble(addresses: [v6("en0", "fe80::1")], primary: nil, router: nil, dns: [])
        XCTAssertFalse(details.isConnected)
    }

    // MARK: - IPv6 classification

    func testIPv6Classification() {
        XCTAssertTrue(NetworkDetailsReader.isLinkLocalIPv6("fe80::1"))
        XCTAssertTrue(NetworkDetailsReader.isLinkLocalIPv6("FEBF::1"))
        XCTAssertFalse(NetworkDetailsReader.isLinkLocalIPv6("fec0::1"))
        XCTAssertTrue(NetworkDetailsReader.isGlobalIPv6("2001:db8::1"))
        XCTAssertFalse(NetworkDetailsReader.isGlobalIPv6("fd00::1"))
        XCTAssertTrue(NetworkDetailsReader.isUniqueLocalIPv6("fd00::1"))
    }

    // MARK: - Route changes trigger a new public IP lookup

    func testRouteKeyChangesWithNetworkOrVPN() {
        let home = NetworkDetails(primaryInterface: "en0", localIPv4: "192.168.1.23")
        var sameHomeNewRadioReading = home
        sameHomeNewRadioReading.wifi = WiFiDetails(rssi: -60, noise: -90, channel: 36, band: "5 GHz", widthMHz: 80,
                                                   txRateMbps: 866, generation: "Wi-Fi 6", security: "WPA3")
        XCTAssertEqual(home.routeKey, sameHomeNewRadioReading.routeKey, "signal changes don't trigger a lookup")

        var office = home
        office.localIPv4 = "10.20.0.14"
        XCTAssertNotEqual(home.routeKey, office.routeKey)

        var withVPN = home
        withVPN.vpn = [VPNAddress(interface: "utun4", address: "10.8.0.2")]
        XCTAssertNotEqual(home.routeKey, withVPN.routeKey, "connecting a VPN changes the public IP")
    }

    // MARK: - Wi-Fi labels

    func testWiFiSignalQualityBands() {
        XCTAssertEqual(WiFiDetails.quality(rssi: -53), .excellent)
        XCTAssertEqual(WiFiDetails.quality(rssi: -65), .good)
        XCTAssertEqual(WiFiDetails.quality(rssi: -72), .fair)
        XCTAssertEqual(WiFiDetails.quality(rssi: -82), .weak)
    }

    func testWiFiEnumLabels() {
        XCTAssertEqual(WiFiDetails.bandLabel(1), "2.4 GHz")
        XCTAssertEqual(WiFiDetails.bandLabel(3), "6 GHz")
        XCTAssertNil(WiFiDetails.bandLabel(0))
        XCTAssertEqual(WiFiDetails.widthMHz(3), 80)
        XCTAssertEqual(WiFiDetails.generation(6), "Wi-Fi 6")
        XCTAssertEqual(WiFiDetails.generation(7), "Wi-Fi 7")
        XCTAssertEqual(WiFiDetails.securityLabel(4), "WPA2")
        XCTAssertEqual(WiFiDetails.securityLabel(11), "WPA3")
        XCTAssertEqual(WiFiDetails.securityLabel(0), "Open")
        XCTAssertNil(WiFiDetails.securityLabel(Int.max))
    }

    // MARK: - Public IP parsing

    func testParseTrace_ipv4AndCountry() throws {
        let body = "fl=28f123\nh=www.cloudflare.com\nip=102.88.34.12\nts=1767270633.5\nvisit_scheme=https\nloc=NG\ntls=TLSv1.3\nwarp=off\n"
        let result = try XCTUnwrap(PublicIPLookup.parseTrace(body))
        XCTAssertEqual(result.ip, "102.88.34.12")
        XCTAssertEqual(result.country, "NG")
    }

    func testParseTrace_ipv6() throws {
        let result = try XCTUnwrap(PublicIPLookup.parseTrace("ip=2a02:c7f:1234::abcd\nloc=gb\n"))
        XCTAssertEqual(result.ip, "2a02:c7f:1234::abcd")
        XCTAssertEqual(result.country, "GB")
    }

    func testParseTrace_rejectsMissingOrInvalidIP() {
        XCTAssertNil(PublicIPLookup.parseTrace("loc=NG\n"))
        XCTAssertNil(PublicIPLookup.parseTrace("ip=not-an-ip\nloc=NG\n"))
        XCTAssertNil(PublicIPLookup.parseTrace("<html>blocked</html>"))
    }

    func testParseTrace_dropsUnknownAndTorCountryCodes() throws {
        XCTAssertNil(try XCTUnwrap(PublicIPLookup.parseTrace("ip=1.2.3.4\nloc=XX\n")).country)
        XCTAssertNil(try XCTUnwrap(PublicIPLookup.parseTrace("ip=1.2.3.4\nloc=T1\n")).country)
    }

    func testIsValidIP() {
        XCTAssertTrue(PublicIPLookup.isValidIP("8.8.8.8"))
        XCTAssertTrue(PublicIPLookup.isValidIP("::1"))
        XCTAssertFalse(PublicIPLookup.isValidIP("256.1.1.1"))
        XCTAssertFalse(PublicIPLookup.isValidIP(""))
    }

    func testPublicIPLookupDefaultsOn() {
        let name = "SysVitalsNetworkTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(Preferences(userDefaults: defaults).lookUpPublicIP)
    }
}
