//
//  SystemInfo.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Small, cheap system vitals read once per tick:
//   - Memory pressure — the kernel's own verdict on whether memory is tight.
//     A better signal than "% used": macOS deliberately fills RAM with cache,
//     so high usage is normal; high *pressure* is not.
//   - Swap in use.
//   - Disk activity — cumulative bytes read/written by every block-storage
//     driver (internal SSD, external drives), diffed per tick into speeds.
//   - Load average and boot time.
//

import Foundation
import Darwin
import IOKit

enum MemoryPressure: Equatable {
    case normal, elevated, critical

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    init(kernelLevel: Int32) {
        switch kernelLevel {
        case 4...:  self = .critical
        case 2...3: self = .elevated
        default:    self = .normal
        }
    }

    static func read() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(kernelLevel: level)
    }

    var label: String {
        switch self {
        case .normal:   return "Normal"
        case .elevated: return "Elevated"
        case .critical: return "Critical"
        }
    }

    var symbol: String {
        switch self {
        case .normal:   return "checkmark.circle.fill"
        case .elevated: return "exclamationmark.circle.fill"
        case .critical: return "exclamationmark.triangle.fill"
        }
    }
}

enum SystemInfo {
    /// Bytes of swap in use, or nil if unavailable.
    static func swapUsedBytes() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    /// 1-, 5-, and 15-minute load averages.
    static func loadAverage() -> [Double] {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) == 3 ? loads : []
    }

    static func bootTime() -> Date? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1e6)
    }

    /// Cumulative bytes read and written across all block-storage drivers since boot.
    static func diskIOTotals() -> (read: UInt64, write: UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var read: UInt64 = 0, write: UInt64 = 0, found = false
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            guard let value = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue(),
                  let stats = value as? [String: Any] else { continue }
            read  &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            found = true
        }
        return found ? (read, write) : nil
    }
}
