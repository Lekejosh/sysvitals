//
//  HistoryModels.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Pure data types shared by HistoryAggregator, HistoryStore, and the History
//  UI. No Foundation I/O, no SQLite — kept trivially testable and reusable.
//

import Foundation

// MARK: - Retention Tiers

/// Long-term history is stored at two resolutions: `fine` buckets give
/// recent data (48h) minute-level detail; `coarse` buckets extend that
/// out to weeks/months at 15-minute resolution. Never raw 2s samples.
enum HistoryTier: String, CaseIterable {
    case fine, coarse

    var bucketSeconds: Int64 {
        switch self {
        case .fine:   return 60
        case .coarse: return 900
        }
    }
}

/// Metrics stored per-bucket in the `fine_buckets` / `coarse_buckets` tables
/// (CPU/GPU/Memory/Disk share a schema — avg/max/min/count; the metric name is
/// a column, so adding one needs no migration).
enum HistoryScalarMetric: String, CaseIterable {
    case cpu, gpu, memory, disk
}

/// User-facing tabs in the History window. Network and Wi-Fi have their own
/// table shapes (byte counters, not avg/max/min), so they're modeled
/// separately from `HistoryScalarMetric`.
enum HistoryMetricTab: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, network, wifi
    var id: String { rawValue }

    var label: String {
        switch self {
        case .cpu:     return "CPU"
        case .gpu:     return "GPU"
        case .memory:  return "Memory"
        case .network: return "Network"
        case .wifi:    return "Wi-Fi"
        }
    }
}

// MARK: - Query Range

/// The three ranges offered by the History window's top bar. Each maps to a
/// lookback window and the tier(s) that need to be queried to cover it.
enum HistoryRange: String, CaseIterable, Identifiable {
    case day, week, month
    var id: String { rawValue }

    var label: String {
        switch self {
        case .day:   return "24 Hours"
        case .week:  return "7 Days"
        case .month: return "30 Days"
        }
    }

    var lookbackSeconds: Int64 {
        switch self {
        case .day:   return 24 * 3_600
        case .week:  return 7 * 24 * 3_600
        case .month: return 30 * 24 * 3_600
        }
    }

    /// Coarse-only for week/month keeps row counts (and chart point counts)
    /// bounded; day range reads fine buckets for full minute-level detail.
    var tier: HistoryTier {
        self == .day ? .fine : .coarse
    }
}

// MARK: - Bucket Points

/// One bucket's worth of a scalar metric (CPU/Memory/Disk).
struct ScalarBucket: Equatable {
    let bucketStart: Int64   // UTC epoch seconds, floor-aligned to the tier's bucket size
    let avg: Double
    let max: Double
    let min: Double
    let sampleCount: Int
}

/// One bucket's worth of network throughput.
struct NetworkBucket: Equatable {
    let bucketStart: Int64
    let bytesDown: UInt64
    let bytesUp: UInt64
    let peakDownBytesPerSec: Double
    let peakUpBytesPerSec: Double
    let sampleCount: Int
}

/// One bucket's worth of usage for a single Wi-Fi SSID.
struct WifiBucket: Equatable {
    let bucketStart: Int64
    let ssid: String
    let bytesDown: UInt64
    let bytesUp: UInt64
}

// MARK: - Gap-Aware Series

/// Wraps a bucket series with the tier's expected spacing so callers (charts,
/// averages, peak detection) can tell a genuine gap — the machine was
/// asleep/quit — from a normal consecutive bucket. Never interpolate across
/// a gap.
struct GapAwareSeries<Point> {
    let points: [Point]
    let bucketSeconds: Int64
    let bucketStart: (Point) -> Int64

    /// Indices in `points` immediately *before* a gap (i.e. the next point's
    /// bucketStart is more than one bucket width away).
    var gapIndices: Set<Int> {
        guard points.count > 1 else { return [] }
        var result = Set<Int>()
        for i in 0..<(points.count - 1) {
            let delta = bucketStart(points[i + 1]) - bucketStart(points[i])
            if delta > bucketSeconds { result.insert(i) }
        }
        return result
    }
}

// MARK: - Peak Windows

/// A merged run of consecutive over-threshold buckets, reported in the
/// "Peak periods" list.
struct PeakWindow: Equatable, Identifiable {
    var id: Int64 { startBucket }
    let startBucket: Int64      // epoch seconds
    let durationSeconds: Int64
    let peakValue: Double
    let avgValue: Double
}

// MARK: - Heatmap

/// One cell of the 7×24 weekday × hour-of-day heatmap. `weekday` follows
/// `Calendar.Component.weekday` (1 = Sunday ... 7 = Saturday) so grouping is
/// always done against the *local* calendar at query time — buckets
/// themselves are stored as plain UTC epoch seconds, so DST/timezone shifts
/// only ever affect how a bucket is bucketed into a heatmap cell, never how
/// it was stored.
struct HeatmapCell: Equatable, Hashable {
    let weekday: Int   // 1...7
    let hour: Int      // 0...23
    let avg: Double
    let peak: Double
    let sampleCount: Int
}

// MARK: - Display Downsampling

/// A single plotted point after downsampling a bucket series to fit a
/// chart's pixel width. Max is preserved (never averaged away) even when
/// many source buckets are folded into one display column.
struct DisplayPoint: Equatable {
    let bucketStart: Int64
    let avg: Double
    let max: Double
    let min: Double
}
