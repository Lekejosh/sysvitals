//
//  ProcessSampler.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  "What's using my Mac?" — the processes using the most CPU since the last
//  sample, with their memory footprint (the same figure Activity Monitor
//  shows as "Memory").
//
//  Limits, by design of macOS rather than this code: without admin rights a
//  process can only read CPU time for processes owned by the same user, so
//  system daemons (WindowServer, kernel_task, …) aren't included. The panel
//  labels the list "Your top processes" for that reason.
//
//  Cost: one proc_pidinfo call per process (~2–3 ms for ~1,000 processes),
//  so SystemMonitor only samples while the menu bar panel is open.
//

import Foundation
import Darwin

struct ProcessUsage: Identifiable, Equatable {
    let pid: Int32
    let name: String
    /// Percent of one core, like Activity Monitor (a busy multithreaded app can exceed 100%).
    let cpuPercent: Double
    let memoryBytes: UInt64
    var id: Int32 { pid }
}

final class ProcessSampler {
    private var previousCPU: [Int32: UInt64] = [:]   // mach time units
    private var previousTime: UInt64 = 0             // mach_absolute_time
    private let timebase: (numer: UInt32, denom: UInt32)

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (info.numer, max(info.denom, 1))
    }

    /// Forgets the baseline, so the next `sample` only establishes a new one.
    func reset() {
        previousCPU = [:]
        previousTime = 0
    }

    /// Top `limit` processes by CPU since the previous call. The first call
    /// after `reset()` returns [] (there's no interval to measure yet).
    func sample(limit: Int) -> [ProcessUsage] {
        let now = mach_absolute_time()
        var current: [Int32: UInt64] = [:]
        for pid in Self.allPIDs() {
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            current[pid] = info.pti_total_user &+ info.pti_total_system
        }

        defer {
            previousCPU = current
            previousTime = now
        }
        guard previousTime > 0, now > previousTime else { return [] }

        let elapsedNs = Self.nanoseconds(now - previousTime, timebase)
        let ranked = Self.rank(current: current, previous: previousCPU,
                               elapsedNs: elapsedNs, timebase: timebase, limit: limit)
        return ranked.map { pid, percent in
            ProcessUsage(pid: pid, name: Self.name(of: pid), cpuPercent: percent,
                         memoryBytes: Self.footprint(of: pid))
        }
    }

    // MARK: - Pure helpers (unit tested)

    static func nanoseconds(_ machTicks: UInt64, _ timebase: (numer: UInt32, denom: UInt32)) -> Double {
        Double(machTicks) * Double(timebase.numer) / Double(timebase.denom)
    }

    /// Ranks processes by CPU used between two snapshots. Processes that
    /// started since the previous snapshot (no baseline) are skipped; a
    /// counter that went backwards (PID reuse) counts as 0.
    static func rank(current: [Int32: UInt64], previous: [Int32: UInt64], elapsedNs: Double,
                     timebase: (numer: UInt32, denom: UInt32), limit: Int) -> [(pid: Int32, percent: Double)] {
        guard elapsedNs > 0, limit > 0 else { return [] }
        var rows: [(pid: Int32, percent: Double)] = []
        for (pid, cpu) in current {
            guard let before = previous[pid], cpu >= before else { continue }
            let percent = nanoseconds(cpu - before, timebase) / elapsedNs * 100
            if percent >= 0.05 { rows.append((pid, percent)) }
        }
        return Array(rows.sorted { ($0.percent, $1.pid) > ($1.percent, $0.pid) }.prefix(limit))
    }

    // MARK: - Syscalls

    private static func allPIDs() -> [Int32] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<Int32>.size))
        }
        return pids.prefix(Int(max(count, 0))).filter { $0 > 0 }
    }

    private static func name(of pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : "PID \(pid)"
    }

    /// Physical footprint — what Activity Monitor shows as a process's "Memory".
    private static func footprint(of pid: Int32) -> UInt64 {
        var info = rusage_info_v2()
        let rc = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return rc == 0 ? info.ri_phys_footprint : 0
    }
}
