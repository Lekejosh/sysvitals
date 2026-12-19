//
//  SMCReader.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Reads sensors from the System Management Controller via the AppleSMC
//  IOKit user client — CPU and GPU temperature, fan speeds, and total system
//  power. Works on both Intel and Apple Silicon:
//
//   - Intel exposes CPU/GPU die keys (TC0D, TG0D…) as `sp78` fixed point and
//     fan speeds as `fpe2`.
//   - Apple Silicon exposes one key per sensor as a little-endian `flt `. CPU
//     key names differ by chip generation (M1–M4…), so the reader probes a
//     list of known keys once, falls back to scanning every Tp*/Te* key the
//     SMC advertises (covers chips newer than this list), and reports the
//     average of the sensors that answer with plausible values. GPU sensors
//     are the Tg* keys; fans are F<n>Ac; system power is PSTR.
//
//  Discovery runs once per sensor kind, lazily, on whichever queue first asks
//  (SystemMonitor's fetch queue). After that each reading is one IOKit call
//  per sensor using cached key metadata. Not thread-safe: use from one queue.
//

import Foundation
import IOKit

struct FanReading: Equatable {
    let rpm: Double
    let minRPM: Double?
    let maxRPM: Double?

    var isStopped: Bool { rpm < 1 }

    /// Spinning within 10% of the fan's minimum speed — the quietest it runs
    /// short of stopping, and usually inaudible. (Fans don't hold exactly at
    /// the minimum: the controller's target and the tachometer both wander a
    /// little above it.)
    var isAtMinimum: Bool {
        guard !isStopped, let minRPM, minRPM > 0 else { return false }
        return rpm <= minRPM * 1.1
    }
}

/// How the panel describes the fans: "Off", "Min · 2,413 rpm", or "3,980 rpm".
enum FanStatus {
    /// Short text for the panel row, or nil on fanless Macs.
    static func summary(_ fans: [FanReading]) -> String? {
        guard !fans.isEmpty else { return nil }
        let spinning = fans.filter { !$0.isStopped }
        guard !spinning.isEmpty else { return "Off" }
        let average = Format.rpm(spinning.map(\.rpm).reduce(0, +) / Double(spinning.count))
        return spinning.allSatisfy(\.isAtMinimum) ? "Min · \(average)" : average
    }

    /// Tooltip with each fan's speed and what "Min" means.
    static func detail(_ fans: [FanReading]) -> String {
        guard !fans.isEmpty else { return "" }
        var lines = fans.enumerated().map { index, fan in
            "Fan \(index + 1): " + (fan.isStopped ? "off" : Format.rpm(fan.rpm))
        }
        let spinning = fans.filter { !$0.isStopped }
        if !spinning.isEmpty, spinning.allSatisfy(\.isAtMinimum) {
            let floor = spinning.compactMap(\.minRPM).min().map { " (\(Format.rpm($0)))" } ?? ""
            lines.append("Running at minimum speed\(floor), the quietest they go short of stopping.")
        } else if spinning.isEmpty {
            lines.append("Stopped: the Mac is cool enough not to need them.")
        }
        if let max = fans.compactMap(\.maxRPM).max() {
            lines.append("Maximum: \(Format.rpm(max))")
        }
        return lines.joined(separator: "\n")
    }
}

final class SMCReader {

    // 80-byte flat struct mirroring SMCParamStruct in the AppleSMC driver.
    // All padding fields are explicit so Swift's sequential layout is
    // identical to the C struct layout.
    private struct Params {             // offset  size
        var key:              UInt32 = 0  //  0       4
        var versMajor:        UInt8  = 0  //  4       1
        var versMinor:        UInt8  = 0  //  5       1
        var versBuild:        UInt8  = 0  //  6       1
        var versReserved:     UInt8  = 0  //  7       1
        var versRelease:      UInt16 = 0  //  8       2
        var pad0:             UInt16 = 0  // 10       2  (align pLimit to 4)
        var pLimitVersion:    UInt16 = 0  // 12       2
        var pLimitLength:     UInt16 = 0  // 14       2
        var pLimitCpu:        UInt32 = 0  // 16       4
        var pLimitGpu:        UInt32 = 0  // 20       4
        var pLimitMem:        UInt32 = 0  // 24       4
        var keyInfoDataSize:  UInt32 = 0  // 28       4
        var keyInfoDataType:  UInt32 = 0  // 32       4
        var keyInfoDataAttrs: UInt8  = 0  // 36       1
        var pad1:             UInt8  = 0  // 37       1  ─┐
        var pad2:             UInt16 = 0  // 38       2  ─┘ fill keyInfo stride to 12
        var result:           UInt8  = 0  // 40       1
        var status:           UInt8  = 0  // 41       1
        var data8:            UInt8  = 0  // 42       1
        var pad3:             UInt8  = 0  // 43       1  (align data32 to 4)
        var data32:           UInt32 = 0  // 44       4
        var bytes: SMCBytes = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,  // 48  32  → total = 80
                               0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    typealias SMCBytes = (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                          UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                          UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                          UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8)

    private enum Cmd: UInt8 { case readKey = 5; case readIndex = 8; case getKeyInfo = 9 }

    private struct Sensor { let key: UInt32; let size: UInt32; let type: UInt32 }
    private struct Fan { let actual: Sensor; let minRPM: Double?; let maxRPM: Double? }

    /// Intel CPU die / proximity keys (sp78).
    private static let intelKeys = ["TC0D", "TC0E", "TC0F", "TC0P"]

    /// Known Apple Silicon CPU core-cluster sensor keys across M1–M4
    /// (performance "Tp"/"Tf", efficiency "Te"). Keys a given chip doesn't
    /// have simply fail to read and are skipped.
    private static let appleSiliconKeys = [
        // M1
        "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0T", "Tp0X", "Tp0b",
        // M2
        "Tp0f", "Tp0j", "Tp1h", "Tp1l", "Tp1p", "Tp1t",
        // M3
        "Te05", "Te0L", "Te0P", "Te0S", "Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E",
        "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E",
        // M4
        "Te09", "Te0H", "Tp0V", "Tp0Y", "Tp0e",
    ]

    /// Accepted range for a CPU reading — rejects unpopulated sensors that
    /// report 0 and garbage decodes.
    private static let plausible: ClosedRange<Double> = 10...130

    /// Intel GPU die / proximity keys (sp78).
    private static let intelGPUKeys = ["TG0D", "TG0P", "TG0H"]

    private var conn: io_connect_t = IO_OBJECT_NULL
    // Each is nil until its discovery has run.
    private var sensors: [Sensor]?
    private var gpuSensors: [Sensor]?
    private var fans: [Fan]?
    private var powerSensor: Sensor??
    private var keyCache: [UInt32]?

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        IOServiceOpen(service, mach_task_self_, 0, &conn)
    }

    deinit {
        if conn != IO_OBJECT_NULL { IOServiceClose(conn); conn = IO_OBJECT_NULL }
    }

    /// Average CPU temperature in °C across the discovered sensors, or nil if
    /// this Mac exposes none.
    func readCPUTemperature() -> Double? {
        guard conn != IO_OBJECT_NULL else { return nil }
        if sensors == nil { sensors = discoverCPUSensors() }
        return averageTemperature(sensors ?? [])
    }

    /// Average GPU temperature in °C, or nil if this Mac exposes no GPU sensor.
    func readGPUTemperature() -> Double? {
        guard conn != IO_OBJECT_NULL else { return nil }
        if gpuSensors == nil { gpuSensors = discoverGPUSensors() }
        return averageTemperature(gpuSensors ?? [])
    }

    /// Current speed of each fan. Empty on fanless Macs.
    func readFans() -> [FanReading] {
        guard conn != IO_OBJECT_NULL else { return [] }
        if fans == nil { fans = discoverFans() }
        return (fans ?? []).compactMap { fan in
            guard let rpm = read(fan.actual), (0...20_000) ~= rpm else { return nil }
            return FanReading(rpm: rpm, minRPM: fan.minRPM, maxRPM: fan.maxRPM)
        }
    }

    /// Total system power draw in watts (Apple Silicon's PSTR), or nil.
    func readSystemPower() -> Double? {
        guard conn != IO_OBJECT_NULL else { return nil }
        if powerSensor == nil {
            powerSensor = .some(keyInfo(fourCC("PSTR")).map { Sensor(key: fourCC("PSTR"), size: $0.size, type: $0.type) })
        }
        guard let sensor = powerSensor ?? nil, let watts = read(sensor), (0...2_000) ~= watts else { return nil }
        return watts
    }

    private func averageTemperature(_ sensors: [Sensor]) -> Double? {
        let readings = sensors.compactMap(read).filter { (1...130) ~= $0 }
        guard !readings.isEmpty else { return nil }
        return readings.reduce(0, +) / Double(readings.count)
    }

    // MARK: - Discovery

    private func discoverCPUSensors() -> [Sensor] {
        let intel = Self.intelKeys.compactMap { sensorIfPlausible(fourCC($0)) }
        if let first = intel.first { return [first] }

        let known = Self.appleSiliconKeys.compactMap { sensorIfPlausible(fourCC($0)) }
        if !known.isEmpty { return known }

        // Unknown (newer) chip: scan everything the SMC advertises.
        return cachedKeys()
            .filter { hasPrefix($0, "Tp") || hasPrefix($0, "Te") }
            .compactMap(sensorIfPlausible)
    }

    private func discoverGPUSensors() -> [Sensor] {
        let intel = Self.intelGPUKeys.compactMap { sensorIfPlausible(fourCC($0)) }
        if let first = intel.first { return [first] }
        return cachedKeys().filter { hasPrefix($0, "Tg") }.compactMap(sensorIfPlausible)
    }

    private func discoverFans() -> [Fan] {
        guard let countInfo = keyInfo(fourCC("FNum")),
              let count = read(Sensor(key: fourCC("FNum"), size: countInfo.size, type: countInfo.type)),
              count >= 1, count <= 8 else { return [] }
        return (0..<Int(count)).compactMap { i in
            func sensor(_ suffix: String) -> Sensor? {
                let key = fourCC("F\(i)\(suffix)")
                return keyInfo(key).map { Sensor(key: key, size: $0.size, type: $0.type) }
            }
            guard let actual = sensor("Ac") else { return nil }
            return Fan(actual: actual,
                       minRPM: sensor("Mn").flatMap(read),
                       maxRPM: sensor("Mx").flatMap(read).flatMap { $0 > 0 ? $0 : nil })
        }
    }

    private func sensorIfPlausible(_ key: UInt32) -> Sensor? {
        guard let info = keyInfo(key) else { return nil }
        let sensor = Sensor(key: key, size: info.size, type: info.type)
        guard let value = read(sensor), Self.plausible ~= value else { return nil }
        return sensor
    }

    private func hasPrefix(_ key: UInt32, _ prefix: String) -> Bool {
        key >> 16 == fourCC(prefix) >> 16
    }

    private func cachedKeys() -> [UInt32] {
        if keyCache == nil { keyCache = allKeys() }
        return keyCache ?? []
    }

    private func allKeys() -> [UInt32] {
        var countRequest = Params()
        countRequest.key = fourCC("#KEY")
        countRequest.keyInfoDataSize = 4
        countRequest.data8 = Cmd.readKey.rawValue
        guard let countReply = call(&countRequest) else { return [] }
        let b = countReply.bytes
        let count = UInt32(b.0) << 24 | UInt32(b.1) << 16 | UInt32(b.2) << 8 | UInt32(b.3)

        var keys: [UInt32] = []
        keys.reserveCapacity(Int(min(count, 10_000)))
        for index in 0..<min(count, 10_000) {
            var request = Params()
            request.data8 = Cmd.readIndex.rawValue
            request.data32 = index
            if let reply = call(&request) { keys.append(reply.key) }
        }
        return keys
    }

    // MARK: - Low-level reads

    private func keyInfo(_ key: UInt32) -> (size: UInt32, type: UInt32)? {
        var request = Params()
        request.key = key
        request.data8 = Cmd.getKeyInfo.rawValue
        guard let reply = call(&request), reply.keyInfoDataSize > 0 else { return nil }
        return (reply.keyInfoDataSize, reply.keyInfoDataType)
    }

    private func read(_ sensor: Sensor) -> Double? {
        var request = Params()
        request.key = sensor.key
        request.keyInfoDataSize = sensor.size
        request.data8 = Cmd.readKey.rawValue
        guard let reply = call(&request) else { return nil }
        return decodeNumber(bytes: reply.bytes, type: sensor.type)
    }

    private func call(_ input: inout Params) -> Params? {
        var output = Params()
        var outputSize = MemoryLayout<Params>.size
        let rc = IOConnectCallStructMethod(conn, 2, &input, MemoryLayout<Params>.size, &output, &outputSize)
        return rc == KERN_SUCCESS ? output : nil
    }

    // MARK: - Decoding (pure — unit tested)

    /// Decodes an SMC value of the types SysVitals reads; nil for other types.
    func decodeNumber(bytes: SMCBytes, type: UInt32) -> Double? {
        switch type {
        case fourCC("sp78"):
            // Signed 7.8 fixed point, big-endian: (int16) / 256. Intel temperatures.
            return Double(Int16(bitPattern: UInt16(bytes.0) << 8 | UInt16(bytes.1))) / 256.0
        case fourCC("fpe2"):
            // Unsigned 14.2 fixed point, big-endian. Intel fan speeds.
            return Double(UInt16(bytes.0) << 8 | UInt16(bytes.1)) / 4.0
        case fourCC("flt "):
            // IEEE-754 float in the SMC's native little-endian byte order.
            // Every Apple Silicon sensor (temperatures, fans, power).
            let bits = UInt32(bytes.3) << 24 | UInt32(bytes.2) << 16
                     | UInt32(bytes.1) << 8  | UInt32(bytes.0)
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case fourCC("ui8 "):
            return Double(bytes.0)
        default:
            return nil
        }
    }

    /// A temperature in °C, or nil if the value isn't a plausible reading.
    func decodeTemp(bytes: SMCBytes, type: UInt32) -> Double? {
        guard type == fourCC("sp78") || type == fourCC("flt "),
              let t = decodeNumber(bytes: bytes, type: type), (1...130) ~= t else { return nil }
        return t
    }

    @inline(__always)
    func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for u in s.unicodeScalars.prefix(4) { v = v << 8 | u.value }
        // Left-align keys shorter than 4 chars (e.g. "Tp" prefixes) so their
        // top bytes compare against full keys.
        return v << (8 * UInt32(max(0, 4 - s.unicodeScalars.prefix(4).count)))
    }
}
