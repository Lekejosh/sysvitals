//
//  GPUReader.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  GPU utilization and memory, from the "PerformanceStatistics" dictionary
//  each IOAccelerator (GPU driver) publishes in the I/O Registry. Readable
//  without privileges on Apple Silicon and Intel/AMD alike; key names differ
//  between drivers, so parsing tries each known spelling.
//
//  Only the one property is fetched per accelerator (not the whole property
//  table), so a read costs well under a millisecond.
//

import Foundation
import IOKit

struct GPUSample: Equatable {
    /// 0–100 %. Highest across GPUs when a Mac has more than one.
    let utilization: Double
    /// Memory the GPU is using. On Apple Silicon this is unified (system) memory.
    let memoryInUseBytes: UInt64?
}

enum GPUReader {
    private static let utilizationKeys = ["Device Utilization %", "GPU Activity(%)", "Renderer Utilization %"]
    private static let memoryKeys = ["In use system memory", "vramUsedBytes", "inUseVidMemoryBytes", "gartUsedBytes"]

    static func read() -> GPUSample? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }

        var best: GPUSample?
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            guard let value = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString,
                                                               kCFAllocatorDefault, 0)?.takeRetainedValue(),
                  let stats = value as? [String: Any],
                  let sample = parse(stats) else { continue }
            if best == nil || sample.utilization > best!.utilization { best = sample }
        }
        return best
    }

    /// Pure parsing of one accelerator's PerformanceStatistics — unit tested.
    static func parse(_ stats: [String: Any]) -> GPUSample? {
        guard let utilization = utilizationKeys.lazy.compactMap({ number(stats[$0]) }).first else { return nil }
        let memory = memoryKeys.lazy.compactMap { number(stats[$0]) }.first.map { UInt64(max($0, 0)) }
        return GPUSample(utilization: min(max(utilization, 0), 100), memoryInUseBytes: memory)
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}
