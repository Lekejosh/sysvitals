//
//  VitalsTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the parsing behind the extra vitals: GPU statistics, battery state
//  and health, memory pressure levels, per-process CPU ranking, SMC fan/power
//  value decoding, and their formatting. Everything here runs on plain
//  dictionaries and numbers — no live IOKit or syscalls.
//

import XCTest
import IOKit.ps
@testable import SysVitals

final class VitalsTests: XCTestCase {

    // MARK: - GPU

    func testGPUParse_appleSilicon() throws {
        let sample = try XCTUnwrap(GPUReader.parse([
            "Device Utilization %": 26, "Renderer Utilization %": 26, "Tiler Utilization %": 12,
            "In use system memory": 1_027_244_032, "Alloc system memory": 14_587_281_408,
        ]))
        XCTAssertEqual(sample.utilization, 26)
        XCTAssertEqual(sample.memoryInUseBytes, 1_027_244_032)
    }

    func testGPUParse_intelStyleKeys() throws {
        let sample = try XCTUnwrap(GPUReader.parse(["GPU Activity(%)": 40, "vramUsedBytes": 512_000_000]))
        XCTAssertEqual(sample.utilization, 40)
        XCTAssertEqual(sample.memoryInUseBytes, 512_000_000)
    }

    func testGPUParse_noUtilizationKeyIsNil() {
        XCTAssertNil(GPUReader.parse(["In use system memory": 1_000]))
    }

    func testGPUParse_clampsOutOfRange() throws {
        XCTAssertEqual(try XCTUnwrap(GPUReader.parse(["Device Utilization %": 140])).utilization, 100)
    }

    // MARK: - Battery

    private func powerSource(current: Int = 80, max: Int = 100, ac: Bool, charging: Bool = false,
                             charged: Bool = false, toEmpty: Int = 0, toFull: Int = 0) -> [String: Any] {
        [kIOPSIsPresentKey: true, kIOPSCurrentCapacityKey: current, kIOPSMaxCapacityKey: max,
         kIOPSPowerSourceStateKey: ac ? kIOPSACPowerValue : kIOPSBatteryPowerValue,
         kIOPSIsChargingKey: charging, kIOPSIsChargedKey: charged,
         kIOPSTimeToEmptyKey: toEmpty, kIOPSTimeToFullChargeKey: toFull]
    }

    func testBattery_chargingWithTimeToFullAndPositiveWatts() throws {
        let info = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(current: 62, ac: true, charging: true, toFull: 75),
            registry: ["Voltage": 12_600, "InstantAmperage": 3_000]))
        XCTAssertEqual(info.state, .charging)
        XCTAssertEqual(info.percent, 62)
        XCTAssertEqual(info.minutesRemaining, 75)
        XCTAssertEqual(info.watts ?? 0, 37.8, accuracy: 0.01)
    }

    func testBattery_onBatteryDecodesNegativeCurrentStoredAsUnsigned() throws {
        // Some firmware publishes −1500 mA as the unsigned 64-bit pattern.
        let unsignedMinus1500 = NSNumber(value: UInt64(bitPattern: -1_500))
        let info = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(current: 45, ac: false, toEmpty: 190),
            registry: ["Voltage": 11_800, "InstantAmperage": unsignedMinus1500]))
        XCTAssertEqual(info.state, .onBattery)
        XCTAssertEqual(info.minutesRemaining, 190)
        XCTAssertEqual(info.watts ?? 0, -17.7, accuracy: 0.01)
    }

    func testBattery_chargedAndNotChargingOnAC() throws {
        let charged = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(current: 100, ac: true, charged: true),
            registry: ["AdapterDetails": ["Watts": 94]]))
        XCTAssertEqual(charged.state, .charged)
        XCTAssertEqual(charged.adapterWatts, 94)
        XCTAssertNil(charged.minutesRemaining)

        // Optimized Battery Charging holds at 80% while plugged in.
        let holding = try XCTUnwrap(BatteryReader.parse(powerSource: powerSource(current: 80, ac: true), registry: [:]))
        XCTAssertEqual(holding.state, .notCharging)
    }

    func testBattery_stillEstimatingTimeIsNil() throws {
        let info = try XCTUnwrap(BatteryReader.parse(powerSource: powerSource(ac: false, toEmpty: -1), registry: [:]))
        XCTAssertNil(info.minutesRemaining)
    }

    func testBattery_appleSiliconUsesApplesOwnPercentage() throws {
        // Real M4 Pro values: System Settings shows Maximum Capacity 100%,
        // while nominal/design would compute 98% and raw/design 96%.
        let info = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(ac: true, charged: true),
            registry: ["MaxCapacity": 100,
                       "BatteryData": ["MaxCapacity": 100, "DesignCapacity": 6_249,
                                       "NominalChargeCapacity": 6_153, "AppleRawMaxCapacity": 6_001]]))
        XCTAssertEqual(info.healthPercent, 100)
    }

    func testBattery_intelMaxCapacityIsMilliampHours() throws {
        let info = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(ac: true),
            registry: ["MaxCapacity": 4_500, "DesignCapacity": 5_000]))
        XCTAssertEqual(info.healthPercent, 90)
    }

    func testBattery_healthFromDesignVsFullChargeCapacity() throws {
        let info = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(ac: true, charged: true),
            registry: ["BatteryData": ["DesignCapacity": 6_249, "NominalChargeCapacity": 6_124], "CycleCount": 27]))
        XCTAssertEqual(info.healthPercent, 98)
        XCTAssertEqual(info.cycleCount, 27)
    }

    func testBattery_healthCapsAt100AndNeedsBothCapacities() throws {
        let fresh = try XCTUnwrap(BatteryReader.parse(
            powerSource: powerSource(ac: true),
            registry: ["DesignCapacity": 5_000, "AppleRawMaxCapacity": 5_200]))
        XCTAssertEqual(fresh.healthPercent, 100)
        let unknown = try XCTUnwrap(BatteryReader.parse(powerSource: powerSource(ac: true), registry: ["DesignCapacity": 5_000]))
        XCTAssertNil(unknown.healthPercent)
    }

    func testBattery_percentUsesMaxCapacityAndMissingBatteryIsNil() throws {
        let info = try XCTUnwrap(BatteryReader.parse(powerSource: powerSource(current: 3_000, max: 6_000, ac: false),
                                                     registry: [:]))
        XCTAssertEqual(info.percent, 50)
        var absent = powerSource(ac: true)
        absent[kIOPSIsPresentKey] = false
        XCTAssertNil(BatteryReader.parse(powerSource: absent, registry: [:]))
    }

    // MARK: - Memory pressure

    func testMemoryPressureLevels() {
        XCTAssertEqual(MemoryPressure(kernelLevel: 1), .normal)
        XCTAssertEqual(MemoryPressure(kernelLevel: 2), .elevated)
        XCTAssertEqual(MemoryPressure(kernelLevel: 4), .critical)
        XCTAssertEqual(MemoryPressure(kernelLevel: 0), .normal)
    }

    // MARK: - Process ranking

    func testRank_ordersByCPUAndConvertsMachTime() {
        // Apple Silicon timebase: 125/3 ns per tick. 2 s elapsed.
        let timebase: (numer: UInt32, denom: UInt32) = (125, 3)
        let oneSecondOfTicks: UInt64 = 24_000_000   // 24M ticks × 125/3 = 1e9 ns
        let previous: [Int32: UInt64] = [10: 0, 20: 0, 30: 0]
        let current: [Int32: UInt64] = [10: oneSecondOfTicks, 20: oneSecondOfTicks * 3, 30: oneSecondOfTicks / 2]
        let ranked = ProcessSampler.rank(current: current, previous: previous, elapsedNs: 2e9,
                                         timebase: timebase, limit: 2)
        XCTAssertEqual(ranked.map(\.pid), [20, 10])
        XCTAssertEqual(ranked[0].percent, 150, accuracy: 0.01, "multithreaded processes can exceed 100%")
        XCTAssertEqual(ranked[1].percent, 50, accuracy: 0.01)
    }

    func testRank_skipsNewProcessesAndPIDReuse() {
        let ranked = ProcessSampler.rank(current: [1: 500, 2: 100, 3: 900], previous: [1: 0, 2: 400],
                                         elapsedNs: 1_000, timebase: (1, 1), limit: 5)
        // pid 3 has no baseline; pid 2's counter went backwards (a new process reused the PID).
        XCTAssertEqual(ranked.map(\.pid), [1])
    }

    func testRank_idleProcessesAreDropped() {
        let ranked = ProcessSampler.rank(current: [1: 0, 2: 1], previous: [1: 0, 2: 0],
                                         elapsedNs: 1e9, timebase: (1, 1), limit: 5)
        XCTAssertTrue(ranked.isEmpty)
    }

    // MARK: - SMC value decoding

    private func smcBytes(_ b: [UInt8]) -> SMCReader.SMCBytes {
        var t: SMCReader.SMCBytes = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        withUnsafeMutableBytes(of: &t) { raw in for (i, v) in b.enumerated() { raw[i] = v } }
        return t
    }

    func testDecodeNumber_appleSiliconFanIsLittleEndianFloat() {
        let smc = SMCReader()
        // F0Ac on an M4 Pro: bytes 1c 1c 11 45 → 2321.76 rpm.
        XCTAssertEqual(smc.decodeNumber(bytes: smcBytes([0x1C, 0x1C, 0x11, 0x45]), type: smc.fourCC("flt ")) ?? -1,
                       2321.76, accuracy: 0.01)
    }

    func testDecodeNumber_intelFanIsFpe2() {
        let smc = SMCReader()
        // 1200 rpm × 4 = 4800 = 0x12C0, big-endian.
        XCTAssertEqual(smc.decodeNumber(bytes: smcBytes([0x12, 0xC0]), type: smc.fourCC("fpe2")), 1_200)
    }

    func testDecodeNumber_ui8FanCount() {
        let smc = SMCReader()
        XCTAssertEqual(smc.decodeNumber(bytes: smcBytes([2]), type: smc.fourCC("ui8 ")), 2)
    }

    func testDecodeTemp_rejectsNonTemperatureTypes() {
        let smc = SMCReader()
        XCTAssertNil(smc.decodeTemp(bytes: smcBytes([0x12, 0xC0]), type: smc.fourCC("fpe2")))
    }

    // MARK: - Formatting & menu bar

    func testFormatRPMWattsUptime() {
        XCTAssertEqual(Format.watts(11.06), "11.1 W")
        XCTAssertEqual(Format.watts(94), "94 W")
        XCTAssertEqual(Format.uptime(since: Date(timeIntervalSince1970: 0),
                                     now: Date(timeIntervalSince1970: 18 * 86_400 + 8 * 3_600 + 120)), "18d 8h")
        XCTAssertEqual(Format.shortTemperature(50, unit: .fahrenheit), "122°")
        XCTAssertTrue(Format.rpm(2_319.6).hasSuffix("rpm"))
        XCTAssertTrue(Format.rpm(2_319.6).contains("320"))
    }

    func testMenuBarTitle_includesGPUOnlyWhenEnabledAndAvailable() {
        func title(gpu: Double?, show: Bool) -> String {
            MenuBarTitle.build(cpu: 12, ram: 45, temperature: nil, thermalState: .nominal, downBps: 0, upBps: 0,
                               showCPU: true, showRAM: true, showNetwork: false, showTemperature: false,
                               unit: .celsius, gpu: gpu, showGPU: show)
        }
        XCTAssertEqual(title(gpu: 8.4, show: true), "  CPU:12%  GPU:8%  RAM:45%")
        XCTAssertEqual(title(gpu: 8.4, show: false), "  CPU:12%  RAM:45%")
        XCTAssertEqual(title(gpu: nil, show: true), "  CPU:12%  RAM:45%")
    }

    // MARK: - GPU history

    func testAggregator_recordsGPUOnlyWhenAvailable() {
        var agg = HistoryAggregator()
        let t0 = Date(timeIntervalSince1970: 1_767_225_600)
        agg.record(cpu: 10, gpu: 30, memory: 50, disk: 60, downBytes: 0, upBytes: 0, elapsedSeconds: 2,
                   ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: t0)
        agg.record(cpu: 10, gpu: 50, memory: 50, disk: 60, downBytes: 0, upBytes: 0, elapsedSeconds: 2,
                   ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: t0.addingTimeInterval(2))
        let closed = agg.finalize()
        XCTAssertEqual(closed?.scalars[.gpu]?.avg, 40)
        XCTAssertEqual(closed?.scalars[.gpu]?.max, 50)

        var noGPU = HistoryAggregator()
        noGPU.record(cpu: 10, memory: 50, disk: 60, downBytes: 0, upBytes: 0, elapsedSeconds: 2,
                     ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: t0)
        XCTAssertNil(noGPU.finalize()?.scalars[.gpu], "no GPU samples → no GPU row, not a 0%")
    }

    // MARK: - Fan status

    func testFanStatus_bothFansNearMinimumReadAsMin() throws {
        // Real M4 Pro readings: minimum 2,317 rpm; fan 2 sits ~8% above it.
        let fans = [FanReading(rpm: 2_321, minRPM: 2_317, maxRPM: 7_826),
                    FanReading(rpm: 2_510, minRPM: 2_317, maxRPM: 7_826)]
        let summary = try XCTUnwrap(FanStatus.summary(fans))
        XCTAssertTrue(summary.hasPrefix("Min · "), summary)
        XCTAssertTrue(summary.hasSuffix(" rpm"), summary)
        XCTAssertTrue(FanStatus.detail(fans).contains("minimum speed"))
    }

    func testFanStatus_abovePlainlyMinimumShowsJustTheSpeed() throws {
        let fans = [FanReading(rpm: 3_980, minRPM: 2_317, maxRPM: 7_826),
                    FanReading(rpm: 4_020, minRPM: 2_317, maxRPM: 7_826)]
        let summary = try XCTUnwrap(FanStatus.summary(fans))
        XCTAssertFalse(summary.hasPrefix("Min"), summary)
        XCTAssertTrue(summary.hasSuffix(" rpm"))
    }

    func testFanStatus_stoppedFansReadOff() {
        let fans = [FanReading(rpm: 0, minRPM: 1_200, maxRPM: 6_000)]
        XCTAssertEqual(FanStatus.summary(fans), "Off")
        XCTAssertTrue(FanStatus.detail(fans).contains("Stopped"))
    }

    func testFanStatus_oneStoppedOneAtMinimumAveragesOnlyTheSpinningFan() throws {
        let fans = [FanReading(rpm: 0, minRPM: 2_317, maxRPM: 7_826),
                    FanReading(rpm: 2_320, minRPM: 2_317, maxRPM: 7_826)]
        let summary = try XCTUnwrap(FanStatus.summary(fans))
        XCTAssertTrue(summary.hasPrefix("Min · "), summary)
        XCTAssertTrue(summary.contains("320"), "averages the spinning fan only, not 1,160: \(summary)")
    }

    func testFanStatus_unknownMinimumNeverClaimsMin() throws {
        let summary = try XCTUnwrap(FanStatus.summary([FanReading(rpm: 1_200, minRPM: nil, maxRPM: nil)]))
        XCTAssertFalse(summary.hasPrefix("Min"), summary)
    }

    func testFanStatus_fanlessMacHasNoRow() {
        XCTAssertNil(FanStatus.summary([]))
    }
}
