//
//  BatteryReader.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Battery state from two sources:
//   - IOPowerSources (public API): charge %, charging state, time remaining.
//   - The AppleSmartBattery registry entry: cycle count, maximum capacity,
//     voltage × current (→ watts), and the connected adapter's wattage.
//
//  Maximum capacity matches System Settings → Battery → Battery Health: on
//  Apple Silicon the battery publishes Apple's own figure as a percentage
//  (`MaxCapacity`), which is used as-is. Dividing raw mAh values instead gives
//  a different number (e.g. 98% where Settings shows 100%), so a mAh ratio is
//  only the fallback for Intel Macs, where `MaxCapacity` is itself in mAh.
//
//  Returns nil on Macs without a battery. Parsing is split from I/O so every
//  rule (state, health, signed current) is unit-testable with plain dictionaries.
//

import Foundation
import IOKit
import IOKit.ps

struct BatteryInfo: Equatable {
    enum State: Equatable {
        case charging
        /// On power and full.
        case charged
        /// On power but holding (e.g. Optimized Battery Charging, or limited by heat).
        case notCharging
        case onBattery
    }

    let percent: Int
    let state: State
    /// Minutes to empty (on battery) or to full (charging); nil while macOS is still estimating.
    let minutesRemaining: Int?
    /// Maximum capacity as macOS reports it (System Settings → Battery Health).
    let healthPercent: Int?
    let cycleCount: Int?
    /// Power flowing into (+, charging) or out of (−, discharging) the battery, in watts.
    let watts: Double?
    let adapterWatts: Int?
}

enum BatteryReader {
    static func read() -> BatteryInfo? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let internalBattery = list.lazy
            .compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { ($0[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType }
        guard let powerSource = internalBattery else { return nil }
        return parse(powerSource: powerSource, registry: registryProperties())
    }

    private static let registryKeys = ["CycleCount", "Voltage", "InstantAmperage", "Amperage", "BatteryData",
                                       "AdapterDetails", "DesignCapacity", "MaxCapacity",
                                       "NominalChargeCapacity", "AppleRawMaxCapacity"]

    private static func registryProperties() -> [String: Any] {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard entry != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(entry) }
        var result: [String: Any] = [:]
        for key in registryKeys {
            if let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                result[key] = value
            }
        }
        return result
    }

    /// Pure: builds a BatteryInfo from an IOPowerSources description and
    /// selected AppleSmartBattery registry properties.
    static func parse(powerSource ps: [String: Any], registry: [String: Any]) -> BatteryInfo? {
        guard (ps[kIOPSIsPresentKey] as? Bool) ?? true,
              let current = int(ps[kIOPSCurrentCapacityKey]) else { return nil }
        let maxCapacity = max(int(ps[kIOPSMaxCapacityKey]) ?? 100, 1)
        let percent = min(max(Int((Double(current) / Double(maxCapacity) * 100).rounded()), 0), 100)

        let onAC = (ps[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        let isCharging = (ps[kIOPSIsChargingKey] as? Bool) ?? false
        let isCharged = (ps[kIOPSIsChargedKey] as? Bool) ?? false
        let state: BatteryInfo.State
        if isCharging { state = .charging }
        else if onAC { state = (isCharged || percent >= 100) ? .charged : .notCharging }
        else { state = .onBattery }

        // IOPS reports -1 while estimating and 0 when not applicable.
        let minutes: Int?
        switch state {
        case .onBattery: minutes = int(ps[kIOPSTimeToEmptyKey]).flatMap { $0 > 0 ? $0 : nil }
        case .charging:  minutes = int(ps[kIOPSTimeToFullChargeKey]).flatMap { $0 > 0 ? $0 : nil }
        default:         minutes = nil
        }

        let batteryData = registry["BatteryData"] as? [String: Any] ?? [:]
        let design = int(batteryData["DesignCapacity"]) ?? int(registry["DesignCapacity"])
        let registryMax = int(batteryData["MaxCapacity"]) ?? int(registry["MaxCapacity"])
        var health: Int?
        if let registryMax, (1...100).contains(registryMax), (design ?? 0) > 100 {
            // Apple Silicon: already Apple's percentage — the System Settings figure.
            health = registryMax
        } else if let design, design > 0 {
            // Intel: MaxCapacity is the current full-charge capacity in mAh.
            let candidates: [Int?] = [
                registryMax.flatMap { $0 > 100 ? $0 : nil },
                int(batteryData["NominalChargeCapacity"]), int(registry["NominalChargeCapacity"]),
                int(batteryData["AppleRawMaxCapacity"]), int(registry["AppleRawMaxCapacity"]),
            ]
            if let fullCharge = candidates.compactMap({ $0 }).first, fullCharge > 0 {
                health = min(Int((Double(fullCharge) / Double(design) * 100).rounded()), 100)
            }
        }

        // Current is signed (negative while discharging) but some firmware
        // publishes it as an unsigned 64-bit pattern; int64Value recovers the sign.
        let millivolts = (registry["Voltage"] as? NSNumber)?.int64Value
        let milliamps = (registry["InstantAmperage"] as? NSNumber)?.int64Value
            ?? (registry["Amperage"] as? NSNumber)?.int64Value
        var watts: Double?
        if let millivolts, let milliamps, millivolts > 0 {
            watts = Double(millivolts) * Double(milliamps) / 1_000_000
        }

        let adapter = (registry["AdapterDetails"] as? [String: Any]).flatMap { int($0["Watts"]) }

        return BatteryInfo(percent: percent, state: state, minutesRemaining: minutes,
                           healthPercent: health, cycleCount: int(registry["CycleCount"]),
                           watts: watts, adapterWatts: (adapter ?? 0) > 0 ? adapter : nil)
    }

    private static func int(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue
    }
}
