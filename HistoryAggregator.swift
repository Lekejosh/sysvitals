//
//  HistoryAggregator.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Pure, I/O-free aggregation logic for long-term history:
//   - HistoryAggregator accumulates the current open 1-minute bucket in
//     memory as poll samples arrive, closing/returning it on rollover.
//   - HistoryRollup folds closed fine buckets into a coarse (15-min) bucket.
//   - HeatmapGrouping buckets by local weekday/hour for the 7×24 heatmap —
//     buckets themselves are stored as UTC epoch seconds, so DST/timezone
//     handling lives entirely here, at query time, via Calendar.
//   - PeakAnalysis merges adjacent over-threshold buckets into windows and
//     ranks them.
//   - DisplayDownsampler folds a bucket series down to a chart's pixel
//     width without ever averaging away a peak.
//
//  Kept dependency-free (no UserDefaults, no SQLite, no live syscalls) so
//  every rule here — bucket boundaries, rollup math, gap handling, peak
//  merging — is unit-testable in isolation.
//

import Foundation

// MARK: - Closed Bucket

/// Snapshot of one fully-closed fine (1-minute) bucket, ready to persist.
struct ClosedFineBucket {
    let bucketStart: Int64
    let scalars: [HistoryScalarMetric: ScalarBucket]
    let network: NetworkBucket
    let wifi: [WifiBucket]
}

// MARK: - HistoryAggregator (open-bucket accumulator)

/// Accumulates one open fine-resolution bucket in memory. Value type so
/// tests can drive it with a scripted sequence of samples/timestamps with no
/// clock or I/O involved. `SystemMonitor`/`HistoryRecorder` own the one live
/// instance and feed it every poll tick.
struct HistoryAggregator {
    private(set) var openBucketStart: Int64?

    private var scalarSum:   [HistoryScalarMetric: Double] = [:]
    private var scalarMax:   [HistoryScalarMetric: Double] = [:]
    private var scalarMin:   [HistoryScalarMetric: Double] = [:]
    private var scalarCount: [HistoryScalarMetric: Int]    = [:]

    private var netBytesDown:   UInt64 = 0
    private var netBytesUp:     UInt64 = 0
    private var netPeakDownBps: Double = 0
    private var netPeakUpBps:   Double = 0
    private var netSampleCount: Int    = 0

    private var wifiDown: [String: UInt64] = [:]
    private var wifiUp:   [String: UInt64] = [:]

    /// Floors `epoch` to the start of the bucket it belongs to. Always a
    /// plain UTC epoch calculation — no Calendar/timezone involved, so it is
    /// unaffected by DST. Handles negative epochs (pre-1970) correctly too,
    /// though that's not a case SysVitals will ever see in practice.
    static func bucketStart(for epoch: Int64, bucketSeconds: Int64) -> Int64 {
        let r = epoch % bucketSeconds
        return r >= 0 ? epoch - r : epoch - r - bucketSeconds
    }

    /// Records one poll sample. If it lands in a bucket after the currently
    /// open one, the open bucket is closed and returned for the caller to
    /// persist, then a fresh bucket starts and immediately absorbs this
    /// sample. Returns nil when the sample continues the still-open bucket.
    @discardableResult
    mutating func record(cpu: Double, gpu: Double? = nil, memory: Double, disk: Double,
                          downBytes: UInt64, upBytes: UInt64, elapsedSeconds: Double,
                          ssid: String?, ssidDownBytes: UInt64, ssidUpBytes: UInt64,
                          at timestamp: Date) -> ClosedFineBucket? {
        let epoch  = Int64(timestamp.timeIntervalSince1970)
        let bucket = Self.bucketStart(for: epoch, bucketSeconds: HistoryTier.fine.bucketSeconds)

        var closed: ClosedFineBucket? = nil
        if let open = openBucketStart, open != bucket {
            closed = snapshot(bucketStart: open)
            reset()
        }
        openBucketStart = bucket

        accumulateScalar(.cpu, cpu)
        if let gpu { accumulateScalar(.gpu, gpu) }
        accumulateScalar(.memory, memory)
        accumulateScalar(.disk, disk)

        netBytesDown &+= downBytes
        netBytesUp   &+= upBytes
        if elapsedSeconds > 0 {
            netPeakDownBps = Swift.max(netPeakDownBps, Double(downBytes) / elapsedSeconds)
            netPeakUpBps   = Swift.max(netPeakUpBps,   Double(upBytes)   / elapsedSeconds)
        }
        netSampleCount += 1

        if let ssid = ssid {
            wifiDown[ssid, default: 0] &+= ssidDownBytes
            wifiUp[ssid, default: 0]   &+= ssidUpBytes
        }

        return closed
    }

    /// Closes and returns whatever bucket is open right now, without
    /// starting a new one — used on quit/sleep so the last partial bucket
    /// isn't silently lost. Losing it entirely on a hard crash is accepted.
    mutating func finalize() -> ClosedFineBucket? {
        guard let open = openBucketStart else { return nil }
        let closed = snapshot(bucketStart: open)
        reset()
        openBucketStart = nil
        return closed
    }

    private mutating func accumulateScalar(_ metric: HistoryScalarMetric, _ value: Double) {
        scalarSum[metric, default: 0] += value
        scalarMax[metric] = Swift.max(scalarMax[metric] ?? value, value)
        scalarMin[metric] = Swift.min(scalarMin[metric] ?? value, value)
        scalarCount[metric, default: 0] += 1
    }

    private func snapshot(bucketStart: Int64) -> ClosedFineBucket {
        var scalars: [HistoryScalarMetric: ScalarBucket] = [:]
        for metric in HistoryScalarMetric.allCases {
            guard let count = scalarCount[metric], count > 0 else { continue }
            scalars[metric] = ScalarBucket(bucketStart: bucketStart,
                                           avg: (scalarSum[metric] ?? 0) / Double(count),
                                           max: scalarMax[metric] ?? 0,
                                           min: scalarMin[metric] ?? 0,
                                           sampleCount: count)
        }
        let network = NetworkBucket(bucketStart: bucketStart,
                                    bytesDown: netBytesDown, bytesUp: netBytesUp,
                                    peakDownBytesPerSec: netPeakDownBps,
                                    peakUpBytesPerSec: netPeakUpBps,
                                    sampleCount: netSampleCount)
        let wifi = Set(wifiDown.keys).union(wifiUp.keys).sorted().map { ssid in
            WifiBucket(bucketStart: bucketStart, ssid: ssid,
                      bytesDown: wifiDown[ssid] ?? 0, bytesUp: wifiUp[ssid] ?? 0)
        }
        return ClosedFineBucket(bucketStart: bucketStart, scalars: scalars,
                                network: network, wifi: wifi)
    }

    private mutating func reset() {
        scalarSum = [:]; scalarMax = [:]; scalarMin = [:]; scalarCount = [:]
        netBytesDown = 0; netBytesUp = 0; netPeakDownBps = 0; netPeakUpBps = 0; netSampleCount = 0
        wifiDown = [:]; wifiUp = [:]
    }
}

// MARK: - Fine → Coarse Rollup

enum HistoryRollup {
    /// Count-weighted merge of fine scalar buckets into one coarse bucket.
    /// Correct even when some fine buckets in the window are missing
    /// (gaps) — only buckets actually present contribute, so a gap never
    /// drags the average toward zero.
    static func rollupScalar(_ buckets: [ScalarBucket], coarseBucketStart: Int64) -> ScalarBucket? {
        guard !buckets.isEmpty else { return nil }
        let totalCount = buckets.reduce(0) { $0 + $1.sampleCount }
        guard totalCount > 0 else { return nil }
        let weightedSum = buckets.reduce(0.0) { $0 + $1.avg * Double($1.sampleCount) }
        return ScalarBucket(bucketStart: coarseBucketStart,
                            avg: weightedSum / Double(totalCount),
                            max: buckets.map(\.max).max() ?? 0,
                            min: buckets.map(\.min).min() ?? 0,
                            sampleCount: totalCount)
    }

    static func rollupNetwork(_ buckets: [NetworkBucket], coarseBucketStart: Int64) -> NetworkBucket? {
        guard !buckets.isEmpty else { return nil }
        return NetworkBucket(bucketStart: coarseBucketStart,
                             bytesDown: buckets.reduce(0) { $0 + $1.bytesDown },
                             bytesUp: buckets.reduce(0) { $0 + $1.bytesUp },
                             peakDownBytesPerSec: buckets.map(\.peakDownBytesPerSec).max() ?? 0,
                             peakUpBytesPerSec: buckets.map(\.peakUpBytesPerSec).max() ?? 0,
                             sampleCount: buckets.reduce(0) { $0 + $1.sampleCount })
    }

    /// Sums bytes per SSID across the fine buckets that fall in the coarse
    /// window.
    static func rollupWifi(_ buckets: [WifiBucket], coarseBucketStart: Int64) -> [WifiBucket] {
        var down: [String: UInt64] = [:]
        var up:   [String: UInt64] = [:]
        for b in buckets {
            down[b.ssid, default: 0] &+= b.bytesDown
            up[b.ssid, default: 0]   &+= b.bytesUp
        }
        return Set(down.keys).union(up.keys).sorted().map {
            WifiBucket(bucketStart: coarseBucketStart, ssid: $0,
                      bytesDown: down[$0] ?? 0, bytesUp: up[$0] ?? 0)
        }
    }

    // MARK: Cross-tier series merging
    //
    // A coarse-resolution view is stored coarse rows plus fine rows that
    // haven't been rolled up yet. These fold the fine rows into their
    // 15-minute windows and merge them with any stored coarse row for the
    // same window, using the same count-weighted / max-of-maxima / summed-bytes
    // rules as the rollup itself.

    static func mergeScalarSeries(coarse: [ScalarBucket], fine: [ScalarBucket]) -> [ScalarBucket] {
        let groups = groupByCoarseWindow(coarse + fine, start: \.bucketStart)
        return groups.keys.sorted().compactMap { rollupScalar(groups[$0]!, coarseBucketStart: $0) }
    }

    static func mergeNetworkSeries(coarse: [NetworkBucket], fine: [NetworkBucket]) -> [NetworkBucket] {
        let groups = groupByCoarseWindow(coarse + fine, start: \.bucketStart)
        return groups.keys.sorted().compactMap { rollupNetwork(groups[$0]!, coarseBucketStart: $0) }
    }

    static func mergeWifiSeries(coarse: [WifiBucket], fine: [WifiBucket]) -> [WifiBucket] {
        let groups = groupByCoarseWindow(coarse + fine, start: \.bucketStart)
        return groups.keys.sorted().flatMap { rollupWifi(groups[$0]!, coarseBucketStart: $0) }
    }

    private static func groupByCoarseWindow<T>(_ items: [T], start: KeyPath<T, Int64>) -> [Int64: [T]] {
        Dictionary(grouping: items) {
            HistoryAggregator.bucketStart(for: $0[keyPath: start], bucketSeconds: HistoryTier.coarse.bucketSeconds)
        }
    }
}

// MARK: - Range Summaries (the stat tiles above each History chart)

struct ScalarSummary: Equatable {
    /// Sample-weighted mean over every recorded bucket — gaps don't count as 0.
    let average: Double
    let peak: Double
    let peakAt: Int64?
    /// Seconds of recorded buckets whose average was at or above the threshold.
    let secondsAbove: Int64
    /// Seconds actually recorded (bucket count × bucket width).
    let recordedSeconds: Int64
}

struct NetworkSummary: Equatable {
    let bytesDown: UInt64
    let bytesUp: UInt64
    let peakDownBps: Double
    let peakDownAt: Int64?
    let peakUpBps: Double
    let recordedSeconds: Int64
}

enum HistorySummary {
    static func scalar(_ buckets: [ScalarBucket], bucketSeconds: Int64, threshold: Double) -> ScalarSummary? {
        guard !buckets.isEmpty else { return nil }
        let count = buckets.reduce(0) { $0 + $1.sampleCount }
        let average = count > 0
            ? buckets.reduce(0.0) { $0 + $1.avg * Double($1.sampleCount) } / Double(count)
            : buckets.reduce(0.0) { $0 + $1.avg } / Double(buckets.count)
        let peakBucket = buckets.max { $0.max < $1.max }
        let above = buckets.filter { $0.avg >= threshold }.count
        return ScalarSummary(average: average,
                             peak: peakBucket?.max ?? 0,
                             peakAt: peakBucket?.bucketStart,
                             secondsAbove: Int64(above) * bucketSeconds,
                             recordedSeconds: Int64(buckets.count) * bucketSeconds)
    }

    static func network(_ buckets: [NetworkBucket], bucketSeconds: Int64) -> NetworkSummary? {
        guard !buckets.isEmpty else { return nil }
        let peakDown = buckets.max { $0.peakDownBytesPerSec < $1.peakDownBytesPerSec }
        return NetworkSummary(bytesDown: buckets.reduce(0) { $0 &+ $1.bytesDown },
                              bytesUp: buckets.reduce(0) { $0 &+ $1.bytesUp },
                              peakDownBps: peakDown?.peakDownBytesPerSec ?? 0,
                              peakDownAt: peakDown?.bucketStart,
                              peakUpBps: buckets.map(\.peakUpBytesPerSec).max() ?? 0,
                              recordedSeconds: Int64(buckets.count) * bucketSeconds)
    }

    /// Per-SSID totals over a range, largest first.
    static func wifiTotals(_ buckets: [WifiBucket]) -> [(ssid: String, down: UInt64, up: UInt64)] {
        var down: [String: UInt64] = [:]
        var up:   [String: UInt64] = [:]
        for b in buckets {
            down[b.ssid, default: 0] &+= b.bytesDown
            up[b.ssid, default: 0]   &+= b.bytesUp
        }
        return Set(down.keys).union(up.keys)
            .map { (ssid: $0, down: down[$0] ?? 0, up: up[$0] ?? 0) }
            .sorted { ($0.down + $0.up, $1.ssid) > ($1.down + $1.up, $0.ssid) }
    }

    /// Network buckets reframed as throughput (bytes/sec) so the shared
    /// chart and peak list can treat them like any scalar metric. The peak
    /// is the fastest single poll interval in the bucket, never below its average.
    ///
    /// A window still in progress at `now` is divided by the time elapsed so
    /// far rather than its full width — otherwise the newest point always
    /// dips toward zero.
    static func throughput(_ buckets: [NetworkBucket], download: Bool,
                           bucketSeconds: Int64, now: Int64 = .max) -> [ScalarBucket] {
        buckets.map { b in
            let bytes = download ? b.bytesDown : b.bytesUp
            let peak  = download ? b.peakDownBytesPerSec : b.peakUpBytesPerSec
            let elapsed = now == .max ? bucketSeconds : Swift.min(bucketSeconds, Swift.max(now - b.bucketStart, 60))
            let avg   = Double(bytes) / Double(elapsed)
            return ScalarBucket(bucketStart: b.bucketStart, avg: avg,
                                max: Swift.max(peak, avg), min: 0, sampleCount: b.sampleCount)
        }
    }
}

// MARK: - Heatmap Grouping (DST/timezone-aware, at query time only)

enum HeatmapGrouping {
    static func heatmap(from buckets: [ScalarBucket], calendar: Calendar) -> [HeatmapCell] {
        struct Acc { var sum = 0.0; var peak = 0.0; var count = 0 }
        var accum: [Int: Acc] = [:]   // key = weekday * 100 + hour

        for b in buckets {
            let date  = Date(timeIntervalSince1970: TimeInterval(b.bucketStart))
            let comps = calendar.dateComponents([.weekday, .hour], from: date)
            guard let weekday = comps.weekday, let hour = comps.hour else { continue }
            let key = weekday * 100 + hour
            var a = accum[key] ?? Acc()
            a.sum  += b.avg * Double(b.sampleCount)
            a.peak  = Swift.max(a.peak, b.max)
            a.count += b.sampleCount
            accum[key] = a
        }

        return accum.map { key, a in
            HeatmapCell(weekday: key / 100, hour: key % 100,
                       avg: a.count > 0 ? a.sum / Double(a.count) : 0,
                       peak: a.peak, sampleCount: a.count)
        }
    }
}

// MARK: - Peak Window Analysis

enum PeakAnalysis {
    /// Merges consecutive (no gap) over-threshold buckets into windows, then
    /// returns the top `limit` windows ranked by peak value. A run breaks
    /// whenever the next bucket isn't exactly one bucket-width after the
    /// last, so a real gap (machine asleep) never merges two separate
    /// spikes into one window.
    static func peakWindows(from buckets: [ScalarBucket], bucketSeconds: Int64,
                            threshold: Double, limit: Int = 10) -> [PeakWindow] {
        let sorted = buckets.sorted { $0.bucketStart < $1.bucketStart }

        var windows: [PeakWindow] = []
        var runStart: Int64? = nil
        var runBuckets: [ScalarBucket] = []
        var previousStart: Int64? = nil

        func flushRun() {
            guard let start = runStart, let last = runBuckets.last else { return }
            let peak = runBuckets.map(\.max).max() ?? 0
            let avg  = runBuckets.reduce(0.0) { $0 + $1.avg } / Double(runBuckets.count)
            windows.append(PeakWindow(startBucket: start,
                                      durationSeconds: (last.bucketStart - start) + bucketSeconds,
                                      peakValue: peak, avgValue: avg))
            runStart = nil
            runBuckets = []
        }

        for bucket in sorted {
            let isOver     = bucket.max >= threshold
            let isAdjacent = previousStart.map { bucket.bucketStart - $0 == bucketSeconds } ?? false

            if isOver {
                if runStart != nil, isAdjacent {
                    runBuckets.append(bucket)
                } else {
                    flushRun()
                    runStart = bucket.bucketStart
                    runBuckets = [bucket]
                }
            } else {
                flushRun()
            }
            previousStart = bucket.bucketStart
        }
        flushRun()

        return Array(windows.sorted { $0.peakValue > $1.peakValue }.prefix(limit))
    }

    /// Threshold for the "Peak Periods" list: the 75th percentile of
    /// per-bucket maxima, so peaks adapt to how busy this machine gets — but
    /// never below `floor`, so an idle machine doesn't report 4% CPU as a peak.
    static func adaptiveThreshold(_ buckets: [ScalarBucket], floor: Double) -> Double {
        guard !buckets.isEmpty else { return floor }
        let sortedMax = buckets.map(\.max).sorted()
        let idx = Swift.min(Int(Double(sortedMax.count) * 0.75), sortedMax.count - 1)
        return Swift.max(sortedMax[idx], floor)
    }
}

// MARK: - Display Downsampling

enum DisplayDownsampler {
    /// Folds `points` into at most `targetColumns` columns spanning the full
    /// time range. Averages are sample-count-weighted; each column's `max`
    /// is the true max of the source maxima, never an average of them, so a
    /// spike stays visible even when a 30-day view folds hundreds of
    /// buckets into one pixel column.
    ///
    /// `alignTo` rounds the column width up to a whole number of source
    /// buckets, so each column covers clean wall-clock boundaries (e.g. 45
    /// minutes of 15-minute buckets, not 31.5 minutes).
    static func downsample(_ points: [ScalarBucket], targetColumns: Int, alignTo: Int64 = 1) -> [DisplayPoint] {
        guard !points.isEmpty, targetColumns > 0 else { return [] }
        let sorted = points.sorted { $0.bucketStart < $1.bucketStart }
        guard sorted.count > targetColumns else {
            return sorted.map { DisplayPoint(bucketStart: $0.bucketStart, avg: $0.avg, max: $0.max, min: $0.min) }
        }

        let first = sorted.first!.bucketStart
        let last  = sorted.last!.bucketStart
        let span  = Swift.max(last - first, 1)
        let unit  = Swift.max(alignTo, 1)
        let rawWidth = Swift.max(span / Int64(targetColumns), 1)
        let columnWidth = ((rawWidth + unit - 1) / unit) * unit

        var columns: [Int64: [ScalarBucket]] = [:]
        for p in sorted {
            let col = first + ((p.bucketStart - first) / columnWidth) * columnWidth
            columns[col, default: []].append(p)
        }

        return columns.keys.sorted().map { col in
            let group = columns[col]!
            let totalCount = group.reduce(0) { $0 + $1.sampleCount }
            let avg = totalCount > 0
                ? group.reduce(0.0) { $0 + $1.avg * Double($1.sampleCount) } / Double(totalCount)
                : group.reduce(0.0) { $0 + $1.avg } / Double(group.count)
            return DisplayPoint(bucketStart: col, avg: avg,
                                max: group.map(\.max).max() ?? 0,
                                min: group.map(\.min).min() ?? 0)
        }
    }
}
