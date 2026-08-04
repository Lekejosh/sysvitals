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

    func testDecodeTemp_floatBigEndian() {
        let smc = SMCReader()
        // 60.0°C as big-endian IEEE-754 float: 0x42700000
        let bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0x42, 0x70, 0x00, 0x00, 0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)

        let temp = smc.decodeTemp(bytes: bytes, type: smc.fourCC("flt "))
        XCTAssertEqual(temp ?? -1, 60.0, accuracy: 0.01)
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
}
