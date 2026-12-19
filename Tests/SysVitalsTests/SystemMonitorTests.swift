//
//  SystemMonitorTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the pure logic factored out of SystemMonitor's live-syscall paths:
//  byte/speed formatting, the CPU delta math, and SMC temperature decoding —
//  none of which need real hardware to verify.
//

import XCTest
@testable import SysVitals

final class SystemMonitorTests: XCTestCase {

    // MARK: - formatBytes

    func testFormatBytes_belowOneKB() {
        XCTAssertEqual(SystemMonitor.formatBytes(512), "0.5 KB")
    }

    func testFormatBytes_kilobytes() {
        XCTAssertEqual(SystemMonitor.formatBytes(1_536), "1.5 KB")
    }

    func testFormatBytes_megabytes() {
        // 2 MB = 2 * 1024 * 1024 bytes
        XCTAssertEqual(SystemMonitor.formatBytes(2 * 1_048_576), "2.0 MB")
    }

    func testFormatBytes_gigabytes() {
        // 3 GB = 3 * 1024 * 1024 * 1024 bytes
        XCTAssertEqual(SystemMonitor.formatBytes(3 * 1_073_741_824), "3.00 GB")
    }

    func testFormatBytes_zero() {
        XCTAssertEqual(SystemMonitor.formatBytes(0), "0.0 KB")
    }

    func testFormatBytes_terabytes() {
        XCTAssertEqual(SystemMonitor.formatBytes(2 * 1_099_511_627_776), "2.00 TB")
    }

    // MARK: - fmtBps

    func testFmtBps_kilobytesPerSecond() {
        XCTAssertEqual(SystemMonitor.fmtBps(2_048), "2.0 KB/s")
    }

    func testFmtBps_belowOneKB() {
        XCTAssertEqual(SystemMonitor.fmtBps(0), "0.0 KB/s")
    }

    func testFmtBps_megabytesPerSecond() {
        // 5 MB/s = 5 * 1024 * 1024 bytes/s
        XCTAssertEqual(SystemMonitor.fmtBps(5 * 1_048_576), "5.00 MB/s")
    }

    func testFmtBps_boundaryJustUnderOneMB() {
        // Just under 1024 KB/s should still render as KB/s.
        XCTAssertEqual(SystemMonitor.fmtBps(1_023 * 1_024), "1023.0 KB/s")
    }

    func testFmtBps_gigabytesPerSecond() {
        XCTAssertEqual(SystemMonitor.fmtBps(1.5 * 1_073_741_824), "1.50 GB/s")
    }

    func testFmtBps_negativeClampsToZero() {
        XCTAssertEqual(SystemMonitor.fmtBps(-500), "0.0 KB/s")
    }

    // MARK: - cpuUsagePercent (pure delta math, no live syscall)

    func testCpuUsagePercent_fullyIdle() {
        // Single core, all time spent idle between samples.
        let states = 4 // matches CPU_STATE_MAX ordering assumed by fetchCPU
        var previous = [Int32](repeating: 0, count: states)
        var current  = [Int32](repeating: 0, count: states)
        // Indices follow Darwin's CPU_STATE_USER/SYSTEM/IDLE/NICE ordering (0,1,2,3).
        current[Int(CPU_STATE_IDLE)] = 100
        previous[Int(CPU_STATE_IDLE)] = 0

        let usage = SystemMonitor.cpuUsagePercent(current: current, previous: previous,
                                                   cores: 1, states: states)
        XCTAssertEqual(usage, 0.0, accuracy: 0.001)
    }

    func testCpuUsagePercent_fullyBusy() {
        let states = 4
        let previous = [Int32](repeating: 0, count: states)
        var current  = [Int32](repeating: 0, count: states)
        current[Int(CPU_STATE_USER)] = 100

        let usage = SystemMonitor.cpuUsagePercent(current: current, previous: previous,
                                                   cores: 1, states: states)
        XCTAssertEqual(usage, 100.0, accuracy: 0.001)
    }

    func testCpuUsagePercent_halfBusyAcrossTwoCores() {
        let states = 4
        // Core 0: fully busy (user=50). Core 1: fully idle (idle=50).
        let previous = [Int32](repeating: 0, count: states * 2)
        var current  = [Int32](repeating: 0, count: states * 2)
        current[Int(CPU_STATE_USER)] = 50
        current[states + Int(CPU_STATE_IDLE)] = 50

        let usage = SystemMonitor.cpuUsagePercent(current: current, previous: previous,
                                                   cores: 2, states: states)
        XCTAssertEqual(usage, 50.0, accuracy: 0.001)
    }

    func testCpuUsagePercent_zeroCoresReturnsZero() {
        let usage = SystemMonitor.cpuUsagePercent(current: [], previous: [], cores: 0, states: 4)
        XCTAssertEqual(usage, 0.0)
    }

    func testCpuUsagePercent_counterCrossingInt32MaxDoesNotTrap() {
        // Tick counters are unsigned 32-bit values handed back as Int32, so
        // after 2^31 ticks they turn negative. Plain Int32 subtraction used to
        // trap (crash) here; the delta must be the true 10 ticks.
        let states = 4
        var previous = [Int32](repeating: 0, count: states)
        var current  = [Int32](repeating: 0, count: states)
        previous[Int(CPU_STATE_IDLE)] = Int32.max - 4
        current[Int(CPU_STATE_IDLE)]  = Int32(bitPattern: UInt32(Int32.max) + 6)
        previous[Int(CPU_STATE_USER)] = 100
        current[Int(CPU_STATE_USER)]  = 110

        let usage = SystemMonitor.cpuUsagePercent(current: current, previous: previous,
                                                   cores: 1, states: states)
        XCTAssertEqual(usage, 50.0, accuracy: 0.001)   // 10 user ticks vs 10 idle ticks
    }

    func testCpuUsagePercent_counterWrappingPastUInt32MaxStillCorrect() {
        let states = 4
        var previous = [Int32](repeating: 0, count: states)
        var current  = [Int32](repeating: 0, count: states)
        previous[Int(CPU_STATE_IDLE)] = -5          // 0xFFFFFFFB
        current[Int(CPU_STATE_IDLE)]  = 15          // wrapped: 20 ticks later
        let usage = SystemMonitor.cpuUsagePercent(current: current, previous: previous,
                                                   cores: 1, states: states)
        XCTAssertEqual(usage, 0.0, accuracy: 0.001)
    }

    // MARK: - SMCReader.decodeTemp

    func testDecodeTemp_sp78FixedPoint() {
        let smc = SMCReader()
        // sp78: signed 7.8 fixed point, big-endian in bytes[0..1]. 45.5°C = 45.5 * 256 = 11648 = 0x2D80
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0x2D, 0x80, 0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        let temp = smc.decodeTemp(bytes: bytes, type: smc.fourCC("sp78"))
        XCTAssertEqual(temp ?? -1, 45.5, accuracy: 0.01)
    }

    func testDecodeTemp_sp78OutOfPlausibleRangeReturnsNil() {
        let smc = SMCReader()
        // 0.0°C is outside the accepted (1...130) range and should be rejected.
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0, 0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        let temp = smc.decodeTemp(bytes: bytes, type: smc.fourCC("sp78"))
        XCTAssertNil(temp)
    }

    func testDecodeTemp_floatLittleEndian() {
        let smc = SMCReader()
        // Apple Silicon SMC floats are little-endian: 60.0°C = 0x42700000,
        // stored as bytes 00 00 70 42. (Verified against an M4 Pro, where the
        // old big-endian decode rejected every sensor.)
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0x00, 0x00, 0x70, 0x42, 0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        let temp = smc.decodeTemp(bytes: bytes, type: smc.fourCC("flt "))
        XCTAssertEqual(temp ?? -1, 60.0, accuracy: 0.01)
    }

    func testDecodeTemp_floatInBigEndianOrderIsRejected() {
        let smc = SMCReader()
        // The same 60.0°C in big-endian order decodes as a denormal ~4e-41 —
        // outside the plausible range, so it must be rejected, not reported.
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0x42, 0x70, 0x00, 0x00, 0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        XCTAssertNil(smc.decodeTemp(bytes: bytes, type: smc.fourCC("flt ")))
    }

    func testDecodeTemp_unknownTypeReturnsNil() {
        let smc = SMCReader()
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        let temp = smc.decodeTemp(bytes: bytes, type: smc.fourCC("xxxx"))
        XCTAssertNil(temp)
    }

    // MARK: - Model equality

    func testNetworkInterfaceDataEquatable() {
        let a = NetworkInterfaceData(name: "en0", label: "Wi-Fi", totalIn: 100, totalOut: 50)
        let b = NetworkInterfaceData(name: "en0", label: "Wi-Fi", totalIn: 100, totalOut: 50)
        XCTAssertEqual(a, b) // note: `id` is excluded from equality by design
    }

    // MARK: - networkDelta (counter reset / wraparound guard)

    func testNetworkDelta_normalIncrease() {
        XCTAssertEqual(SystemMonitor.networkDelta(current: 1_500, previous: 1_000), 500)
    }

    func testNetworkDelta_noChange() {
        XCTAssertEqual(SystemMonitor.networkDelta(current: 1_000, previous: 1_000), 0)
    }

    func testNetworkDelta_counterResetGuardsToZero() {
        // Interface went down/up (or the machine rebooted): the counter
        // restarted lower than last seen. Must contribute 0, never wrap to
        // a huge UInt64 value from the underflowing subtraction.
        XCTAssertEqual(SystemMonitor.networkDelta(current: 100, previous: 50_000), 0)
    }

    func testNetworkDelta_wraparoundGuardsToZero() {
        XCTAssertEqual(SystemMonitor.networkDelta(current: 0, previous: UInt64.max), 0)
    }

    // MARK: - interfaceDeltas (per-interface, across a snapshot pair)

    func testInterfaceDeltas_computesPerInterfaceDeltas() {
        let previous: [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_000, 500), "utun1": (200, 100)]
        let current:  [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_600, 700), "utun1": (250, 150)]

        let deltas = SystemMonitor.interfaceDeltas(current: current, previous: previous)

        XCTAssertEqual(deltas["en0"]?.bytesIn, 600)
        XCTAssertEqual(deltas["en0"]?.bytesOut, 200)
        XCTAssertEqual(deltas["utun1"]?.bytesIn, 50)
        XCTAssertEqual(deltas["utun1"]?.bytesOut, 50)
    }

    func testInterfaceDeltas_newInterfaceWithNoBaselineIsSkipped() {
        // "en1" just appeared (e.g. a USB adapter plugged in) — no previous
        // snapshot to diff against, so it must be silently skipped this
        // tick rather than treated as a delta from zero.
        let previous: [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_000, 500)]
        let current:  [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_100, 600), "en1": (300, 300)]

        let deltas = SystemMonitor.interfaceDeltas(current: current, previous: previous)

        XCTAssertEqual(deltas.count, 1)
        XCTAssertNil(deltas["en1"])
        XCTAssertEqual(deltas["en0"]?.bytesIn, 100)
    }

    func testInterfaceDeltas_disappearedInterfaceIsSkippedWithoutCrashing() {
        // "utun1" (a VPN interface) dropped between polls — present in
        // `previous`, absent from `current`. Must not appear in the result
        // and must not crash.
        let previous: [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_000, 500), "utun1": (200, 100)]
        let current:  [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (1_100, 600)]

        let deltas = SystemMonitor.interfaceDeltas(current: current, previous: previous)

        XCTAssertEqual(deltas.count, 1)
        XCTAssertNil(deltas["utun1"])
    }

    func testInterfaceDeltas_resetInterfaceGuardsToZero() {
        // "en0" reports a lower counter than last seen (interface was
        // toggled down/up between polls) — its delta must be 0, not a
        // spurious huge value.
        let previous: [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (50_000, 20_000)]
        let current:  [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (100, 50)]

        let deltas = SystemMonitor.interfaceDeltas(current: current, previous: previous)

        XCTAssertEqual(deltas["en0"]?.bytesIn, 0)
        XCTAssertEqual(deltas["en0"]?.bytesOut, 0)
    }

    // MARK: - physicalTotals (no double counting through tunnels)

    func testPhysicalTotals_excludeTunnelsAndPeerToPeerLinks() {
        // A VPN: 1 MB arrives on utun (decrypted) and ~1 MB on en0 (encrypted).
        // Counting both would report ~2 MB for 1 MB of real traffic.
        let deltas: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [
            "en0": (1_050_000, 20_000), "utun3": (1_000_000, 18_000),
            "awdl0": (500, 500), "lo0": (9_999, 9_999),
        ]
        let kinds: [String: InterfaceKind] = [
            "en0": .physical, "utun3": .tunnel, "awdl0": .peerToPeer, "lo0": .loopback,
        ]
        let totals = SystemMonitor.physicalTotals(deltas: deltas, kinds: kinds)
        XCTAssertEqual(totals.bytesIn, 1_050_000)
        XCTAssertEqual(totals.bytesOut, 20_000)
    }

    func testPhysicalTotals_sumsMultiplePhysicalInterfaces() {
        let deltas: [String: (bytesIn: UInt64, bytesOut: UInt64)] = ["en0": (100, 10), "en7": (40, 4)]
        let kinds: [String: InterfaceKind] = ["en0": .physical, "en7": .physical]
        let totals = SystemMonitor.physicalTotals(deltas: deltas, kinds: kinds)
        XCTAssertEqual(totals.bytesIn, 140)
        XCTAssertEqual(totals.bytesOut, 14)
    }

    func testPhysicalTotals_unclassifiedInterfaceIsExcluded() {
        let totals = SystemMonitor.physicalTotals(deltas: ["mystery0": (100, 100)], kinds: [:])
        XCTAssertEqual(totals.bytesIn, 0)
    }

    // MARK: - InterfaceKind.classify

    func testClassify_wifiAndEthernetArePhysical() {
        XCTAssertEqual(InterfaceKind.classify(name: "en0", type: InterfaceKind.typeEthernet), .physical)
        XCTAssertEqual(InterfaceKind.classify(name: "en7", type: InterfaceKind.typeEthernet), .physical)
    }

    func testClassify_tunnelsByNameOrPPPType() {
        XCTAssertEqual(InterfaceKind.classify(name: "utun4", type: 0x01), .tunnel)
        XCTAssertEqual(InterfaceKind.classify(name: "ipsec0", type: 0x01), .tunnel)
        XCTAssertEqual(InterfaceKind.classify(name: "ppp0", type: InterfaceKind.typePPP), .tunnel)
    }

    func testClassify_peerToPeerLinksAreNotPhysicalEvenWithEthernetType() {
        // awdl0/llw0 report IFT_ETHER, but carry AirDrop/Sidecar traffic, not internet.
        XCTAssertEqual(InterfaceKind.classify(name: "awdl0", type: InterfaceKind.typeEthernet), .peerToPeer)
        XCTAssertEqual(InterfaceKind.classify(name: "llw0", type: InterfaceKind.typeEthernet), .peerToPeer)
        XCTAssertEqual(InterfaceKind.classify(name: "nan0", type: InterfaceKind.typeEthernet), .peerToPeer)
    }

    func testClassify_loopbackAndBridge() {
        XCTAssertEqual(InterfaceKind.classify(name: "lo0", type: InterfaceKind.typeLoopback), .loopback)
        // A bridge (0xd1) aggregates member interfaces that are already counted.
        XCTAssertEqual(InterfaceKind.classify(name: "bridge0", type: 0xD1), .other)
        XCTAssertFalse(InterfaceKind.other.countsTowardTotals)
    }
}
