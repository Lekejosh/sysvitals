//
//  HistoryAggregatorTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the pure long-term-history logic in HistoryAggregator.swift: bucket
//  boundary assignment (including DST/timezone grouping), sample→bucket
//  aggregation, fine→coarse rollup with partial coverage, gap exclusion from
//  averages, peak-window merging/ranking, and display downsampling that
//  never averages away a peak. None of this touches disk or a live clock.
//

import XCTest
@testable import SysVitals

final class HistoryAggregatorTests: XCTestCase {

    // MARK: - Bucket boundary assignment

    func testBucketStart_flooringToFineMinute() {
        // 2026-01-01 00:00:37 UTC → floors to :00:00
        let epoch: Int64 = 1_767_225_637
        let expected: Int64 = 1_767_225_600
        XCTAssertEqual(HistoryAggregator.bucketStart(for: epoch, bucketSeconds: HistoryTier.fine.bucketSeconds), expected)
    }

    func testBucketStart_flooringToCoarseFifteenMinutes() {
        let base: Int64 = 1_767_225_600   // exactly on a 15-min boundary
        let epoch = base + 601             // 10m01s into the window
        XCTAssertEqual(HistoryAggregator.bucketStart(for: epoch, bucketSeconds: HistoryTier.coarse.bucketSeconds), base)
    }

    func testBucketStart_exactlyOnBoundaryStaysPut() {
        let base: Int64 = 60 * 100
        XCTAssertEqual(HistoryAggregator.bucketStart(for: base, bucketSeconds: 60), base)
    }

    func testBucketStart_isDSTAgnostic() {
        // Bucketing is plain UTC-epoch floor division — a DST transition
        // never shifts an epoch second, so the same instant floors to the
        // same bucket start regardless of what local wall clock says.
        var nyCalendar = Calendar(identifier: .gregorian)
        nyCalendar.timeZone = TimeZone(identifier: "America/New_York")!
        let beforeSpringForward = nyCalendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30))!
        let epoch = Int64(beforeSpringForward.timeIntervalSince1970)
        // Bucket-flooring math doesn't need a calendar/timezone at all.
        XCTAssertEqual(HistoryAggregator.bucketStart(for: epoch, bucketSeconds: 60), epoch)
    }

    // MARK: - Heatmap grouping (local Calendar at query time — DST/timezone live here)

    func testHeatmapGrouping_springForwardJumpsLocalHourCorrectly() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!

        // 2026-03-08 is the US spring-forward date: 01:30 EST is followed,
        // one real hour later, by 03:30 EDT (02:xx never happens locally).
        let before = ny.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 1, minute: 30))!
        let after  = ny.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 3, minute: 30))!
        XCTAssertEqual(after.timeIntervalSince(before), 3_600, accuracy: 1,
                       "only one hour of real time should separate these two local instants")

        let buckets = [
            ScalarBucket(bucketStart: Int64(before.timeIntervalSince1970), avg: 10, max: 10, min: 10, sampleCount: 1),
            ScalarBucket(bucketStart: Int64(after.timeIntervalSince1970),  avg: 90, max: 90, min: 90, sampleCount: 1),
        ]

        let cells = HeatmapGrouping.heatmap(from: buckets, calendar: ny)
        let hours = Set(cells.map(\.hour))
        XCTAssertEqual(hours, [1, 3], "grouping must reflect local wall-clock hours 1 and 3, not a naive +1h step producing 1 and 2")
    }

    func testHeatmapGrouping_sameEpochDifferentTimezonesGroupDifferently() {
        let epoch: Int64 = 1_767_243_600   // an arbitrary fixed instant

        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!

        let bucket = ScalarBucket(bucketStart: epoch, avg: 50, max: 50, min: 50, sampleCount: 1)

        let utcHour   = HeatmapGrouping.heatmap(from: [bucket], calendar: utc).first?.hour
        let tokyoHour = HeatmapGrouping.heatmap(from: [bucket], calendar: tokyo).first?.hour

        XCTAssertNotNil(utcHour)
        XCTAssertNotNil(tokyoHour)
        XCTAssertNotEqual(utcHour, tokyoHour,
                          "the same stored instant must group into different local hours depending on the calendar used at query time")
    }

    // MARK: - Sample → bucket aggregation

    func testAggregator_accumulatesAvgMaxMinCountWithinOneBucket() throws {
        var agg = HistoryAggregator()
        let base = Date(timeIntervalSince1970: 1_767_225_600)

        XCTAssertNil(agg.record(cpu: 10, memory: 20, disk: 30, downBytes: 0, upBytes: 0,
                                elapsedSeconds: 2, ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: base))
        XCTAssertNil(agg.record(cpu: 50, memory: 40, disk: 30, downBytes: 0, upBytes: 0,
                                elapsedSeconds: 2, ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: base.addingTimeInterval(2)))
        XCTAssertNil(agg.record(cpu: 90, memory: 60, disk: 30, downBytes: 0, upBytes: 0,
                                elapsedSeconds: 2, ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: base.addingTimeInterval(4)))

        let closed = agg.finalize()
        let cpu = try XCTUnwrap(closed?.scalars[.cpu])
        XCTAssertEqual(cpu.avg, 50, accuracy: 0.001)
        XCTAssertEqual(cpu.max, 90, accuracy: 0.001)
        XCTAssertEqual(cpu.min, 10, accuracy: 0.001)
        XCTAssertEqual(cpu.sampleCount, 3)
    }

    func testAggregator_rolloverClosesPreviousBucketAndStartsNew() {
        var agg = HistoryAggregator()
        let minuteA = Date(timeIntervalSince1970: 1_767_225_600)       // :00
        let minuteB = minuteA.addingTimeInterval(61)                   // next minute

        XCTAssertNil(agg.record(cpu: 20, memory: 0, disk: 0, downBytes: 0, upBytes: 0,
                                elapsedSeconds: 2, ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: minuteA))

        let closed = agg.record(cpu: 80, memory: 0, disk: 0, downBytes: 0, upBytes: 0,
                                elapsedSeconds: 2, ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: minuteB)

        let closedCPU = try? XCTUnwrap(closed?.scalars[.cpu])
        XCTAssertEqual(closedCPU?.sampleCount, 1)
        XCTAssertEqual(closedCPU?.avg ?? -1, 20, accuracy: 0.001)

        // The sample at minuteB should now be accumulating in the *new*
        // open bucket, not lost.
        let stillOpen = agg.finalize()
        XCTAssertEqual(stillOpen?.scalars[.cpu]?.avg ?? -1, 80, accuracy: 0.001)
    }

    func testAggregator_networkAndPeakBps() {
        var agg = HistoryAggregator()
        let t = Date(timeIntervalSince1970: 1_767_225_600)

        _ = agg.record(cpu: 0, memory: 0, disk: 0, downBytes: 1_000, upBytes: 200, elapsedSeconds: 2,
                       ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: t)
        _ = agg.record(cpu: 0, memory: 0, disk: 0, downBytes: 4_000, upBytes: 100, elapsedSeconds: 2,
                       ssid: nil, ssidDownBytes: 0, ssidUpBytes: 0, at: t.addingTimeInterval(2))

        let closed = try? XCTUnwrap(agg.finalize())
        XCTAssertEqual(closed?.network.bytesDown, 5_000)
        XCTAssertEqual(closed?.network.bytesUp, 300)
        XCTAssertEqual(closed?.network.peakDownBytesPerSec ?? 0, 2_000, accuracy: 0.001)   // max(1000/2, 4000/2)
        XCTAssertEqual(closed?.network.peakUpBytesPerSec ?? 0, 100, accuracy: 0.001)       // max(200/2, 100/2)
    }

    func testAggregator_perSSIDAccumulationOnlyWhenSSIDKnown() {
        var agg = HistoryAggregator()
        let t = Date(timeIntervalSince1970: 1_767_225_600)

        _ = agg.record(cpu: 0, memory: 0, disk: 0, downBytes: 500, upBytes: 0, elapsedSeconds: 2,
                       ssid: "HomeWifi", ssidDownBytes: 500, ssidUpBytes: 0, at: t)
        // No SSID resolved this tick (e.g. Location Services not yet
        // authorized) — must not silently attribute traffic anywhere.
        _ = agg.record(cpu: 0, memory: 0, disk: 0, downBytes: 300, upBytes: 0, elapsedSeconds: 2,
                       ssid: nil, ssidDownBytes: 300, ssidUpBytes: 0, at: t.addingTimeInterval(2))

        let closed = try? XCTUnwrap(agg.finalize())
        XCTAssertEqual(closed?.wifi.count, 1)
        XCTAssertEqual(closed?.wifi.first?.ssid, "HomeWifi")
        XCTAssertEqual(closed?.wifi.first?.bytesDown, 500)
    }

    func testAggregator_finalizeWithNoOpenBucketReturnsNil() {
        var agg = HistoryAggregator()
        XCTAssertNil(agg.finalize())
    }

    // MARK: - Fine → coarse rollup (incl. partial buckets / gaps)

    func testRollupScalar_countWeightedAverage() {
        let buckets = [
            ScalarBucket(bucketStart: 0,  avg: 10, max: 20, min: 5,  sampleCount: 30),
            ScalarBucket(bucketStart: 60, avg: 90, max: 95, min: 85, sampleCount: 30),
        ]
        let rolled = try? XCTUnwrap(HistoryRollup.rollupScalar(buckets, coarseBucketStart: 0))
        XCTAssertEqual(rolled?.avg ?? -1, 50, accuracy: 0.001)   // equal weight → simple mean
        XCTAssertEqual(rolled?.max, 95)
        XCTAssertEqual(rolled?.min, 5)
        XCTAssertEqual(rolled?.sampleCount, 60)
    }

    func testRollupScalar_unequalSampleCountsWeightCorrectly() {
        // One bucket has far more samples than the other — a plain mean of
        // the two averages would be wrong; the rollup must weight by count.
        let buckets = [
            ScalarBucket(bucketStart: 0,  avg: 0,   max: 5,  min: 0, sampleCount: 58),
            ScalarBucket(bucketStart: 60, avg: 100, max: 100, min: 100, sampleCount: 2),
        ]
        let rolled = try? XCTUnwrap(HistoryRollup.rollupScalar(buckets, coarseBucketStart: 0))
        // (0*58 + 100*2) / 60 ≈ 3.33 — much closer to the heavily-sampled bucket.
        XCTAssertEqual(rolled?.avg ?? -1, 3.333, accuracy: 0.01)
    }

    func testRollupScalar_partialCoverageOnlyUsesPresentBuckets() {
        // A 15-min coarse window where only 3 of the expected fine buckets
        // exist (the rest were never recorded — a gap). The rollup must be
        // built purely from what's present, never padded with zeros.
        let buckets = [
            ScalarBucket(bucketStart: 0,   avg: 80, max: 80, min: 80, sampleCount: 30),
            ScalarBucket(bucketStart: 60,  avg: 80, max: 80, min: 80, sampleCount: 30),
            ScalarBucket(bucketStart: 120, avg: 80, max: 80, min: 80, sampleCount: 30),
        ]
        let rolled = try? XCTUnwrap(HistoryRollup.rollupScalar(buckets, coarseBucketStart: 0))
        XCTAssertEqual(rolled?.avg ?? -1, 80, accuracy: 0.001,
                       "a gap must never drag the average toward zero")
        XCTAssertEqual(rolled?.sampleCount, 90)
    }

    func testRollupScalar_emptyInputReturnsNil() {
        XCTAssertNil(HistoryRollup.rollupScalar([], coarseBucketStart: 0))
    }

    func testRollupNetwork_summedBytesAndPeakOfPeaks() {
        let buckets = [
            NetworkBucket(bucketStart: 0,  bytesDown: 1_000, bytesUp: 200, peakDownBytesPerSec: 500, peakUpBytesPerSec: 80, sampleCount: 30),
            NetworkBucket(bucketStart: 60, bytesDown: 2_000, bytesUp: 300, peakDownBytesPerSec: 900, peakUpBytesPerSec: 40, sampleCount: 30),
        ]
        let rolled = try? XCTUnwrap(HistoryRollup.rollupNetwork(buckets, coarseBucketStart: 0))
        XCTAssertEqual(rolled?.bytesDown, 3_000)
        XCTAssertEqual(rolled?.bytesUp, 500)
        XCTAssertEqual(rolled?.peakDownBytesPerSec, 900)
        XCTAssertEqual(rolled?.peakUpBytesPerSec, 80)
    }

    func testRollupWifi_sumsPerSSID() {
        let buckets = [
            WifiBucket(bucketStart: 0,  ssid: "Home", bytesDown: 100, bytesUp: 10),
            WifiBucket(bucketStart: 60, ssid: "Home", bytesDown: 200, bytesUp: 20),
            WifiBucket(bucketStart: 60, ssid: "Cafe", bytesDown: 50,  bytesUp: 5),
        ]
        let rolled = HistoryRollup.rollupWifi(buckets, coarseBucketStart: 0)
        XCTAssertEqual(rolled.first { $0.ssid == "Home" }?.bytesDown, 300)
        XCTAssertEqual(rolled.first { $0.ssid == "Cafe" }?.bytesDown, 50)
    }

    // MARK: - Gap detection

    func testGapAwareSeries_detectsGapBetweenNonConsecutiveBuckets() {
        let points = [
            ScalarBucket(bucketStart: 0,   avg: 1, max: 1, min: 1, sampleCount: 1),
            ScalarBucket(bucketStart: 60,  avg: 1, max: 1, min: 1, sampleCount: 1),
            // gap: bucket at 120 is missing entirely
            ScalarBucket(bucketStart: 180, avg: 1, max: 1, min: 1, sampleCount: 1),
        ]
        let series = GapAwareSeries(points: points, bucketSeconds: 60, bucketStart: { $0.bucketStart })
        XCTAssertEqual(series.gapIndices, [1])   // the gap starts right after index 1 (bucketStart 60)
    }

    func testGapAwareSeries_noGapsWhenFullyContiguous() {
        let points = (0..<5).map { ScalarBucket(bucketStart: Int64($0) * 60, avg: 1, max: 1, min: 1, sampleCount: 1) }
        let series = GapAwareSeries(points: points, bucketSeconds: 60, bucketStart: { $0.bucketStart })
        XCTAssertTrue(series.gapIndices.isEmpty)
    }

    // MARK: - Peak window merging + top-N ranking

    func testPeakWindows_mergesAdjacentOverThresholdBuckets() {
        let buckets = (0..<10).map { i -> ScalarBucket in
            let isSpike = (2...4).contains(i)
            return ScalarBucket(bucketStart: Int64(i) * 60, avg: isSpike ? 92 : 40,
                                max: isSpike ? 95 : 50, min: 30, sampleCount: 30)
        }
        let windows = PeakAnalysis.peakWindows(from: buckets, bucketSeconds: 60, threshold: 90, limit: 10)
        XCTAssertEqual(windows.count, 1, "three consecutive over-threshold buckets should merge into one window")
        XCTAssertEqual(windows.first?.startBucket, 120)
        XCTAssertEqual(windows.first?.durationSeconds, 180)
    }

    func testPeakWindows_gapBreaksAMergeEvenIfBothSidesAreOverThreshold() {
        // Two isolated spikes separated by a large real time gap must never
        // be reported as one continuous window just because they're
        // array-adjacent.
        let buckets = [
            ScalarBucket(bucketStart: 0,     avg: 95, max: 95, min: 95, sampleCount: 30),
            ScalarBucket(bucketStart: 6_000, avg: 95, max: 95, min: 95, sampleCount: 30),
        ]
        let windows = PeakAnalysis.peakWindows(from: buckets, bucketSeconds: 60, threshold: 90, limit: 10)
        XCTAssertEqual(windows.count, 2)
    }

    func testPeakWindows_topNRankedByPeakDescending() {
        let buckets = (0..<24).map { i in
            ScalarBucket(bucketStart: Int64(i) * 120, avg: 91, max: Double(91 + i), min: 85, sampleCount: 30)
        }
        // Each bucket is isolated (bucketSeconds=60 but spacing=120) so
        // every one of the 24 over-threshold buckets is its own window.
        let windows = PeakAnalysis.peakWindows(from: buckets, bucketSeconds: 60, threshold: 90, limit: 10)
        XCTAssertEqual(windows.count, 10)
        XCTAssertEqual(windows.first?.peakValue, 114)   // 91 + 23, the highest
        XCTAssertEqual(windows.map(\.peakValue), windows.map(\.peakValue).sorted(by: >))
    }

    func testPeakWindows_belowThresholdProducesNoWindows() {
        let buckets = (0..<5).map { ScalarBucket(bucketStart: Int64($0) * 60, avg: 10, max: 20, min: 5, sampleCount: 30) }
        XCTAssertTrue(PeakAnalysis.peakWindows(from: buckets, bucketSeconds: 60, threshold: 90).isEmpty)
    }

    // MARK: - Display downsampling preserves maxima

    func testDownsample_returnsSourceUnchangedWhenUnderTargetColumns() {
        let points = (0..<5).map { ScalarBucket(bucketStart: Int64($0) * 60, avg: 10, max: 20, min: 5, sampleCount: 30) }
        let result = DisplayDownsampler.downsample(points, targetColumns: 300)
        XCTAssertEqual(result.count, 5)
    }

    func testDownsample_neverAveragesAwayASpike() {
        // 1000 fine buckets, all quiet except one huge spike in the middle.
        // Downsampled to a handful of display columns, the column
        // containing the spike must still report the spike's true max.
        var buckets: [ScalarBucket] = (0..<1_000).map {
            ScalarBucket(bucketStart: Int64($0) * 60, avg: 5, max: 8, min: 2, sampleCount: 30)
        }
        buckets[500] = ScalarBucket(bucketStart: 500 * 60, avg: 5, max: 100, min: 2, sampleCount: 30)

        let result = DisplayDownsampler.downsample(buckets, targetColumns: 50)
        let overallMax = result.map(\.max).max() ?? 0
        XCTAssertEqual(overallMax, 100, "the spike's true max must survive downsampling even though it's averaged with hundreds of quiet buckets")
    }

    func testDownsample_columnCountIsBoundedByTarget() {
        let buckets = (0..<1_000).map { ScalarBucket(bucketStart: Int64($0) * 60, avg: 10, max: 10, min: 10, sampleCount: 30) }
        let result = DisplayDownsampler.downsample(buckets, targetColumns: 40)
        XCTAssertLessThanOrEqual(result.count, 41)   // +1 tolerance for boundary rounding
    }

    func testDownsample_emptyInputReturnsEmpty() {
        XCTAssertTrue(DisplayDownsampler.downsample([], targetColumns: 100).isEmpty)
    }

    // MARK: - Cross-tier series merging

    private func scalar(_ start: Int64, avg: Double, max: Double? = nil, count: Int = 1) -> ScalarBucket {
        ScalarBucket(bucketStart: start, avg: avg, max: max ?? avg, min: avg, sampleCount: count)
    }

    func testMergeScalarSeries_foldsFineIntoCoarseWindowsCountWeighted() {
        let coarse = [scalar(0, avg: 20, count: 450)]
        let fine = [scalar(960, avg: 50, max: 90, count: 30), scalar(1_020, avg: 70, count: 30)]
        let merged = HistoryRollup.mergeScalarSeries(coarse: coarse, fine: fine)
        XCTAssertEqual(merged.map(\.bucketStart), [0, 900])
        XCTAssertEqual(merged[1].avg, 60, accuracy: 0.001)
        XCTAssertEqual(merged[1].max, 90)
        XCTAssertEqual(merged[1].sampleCount, 60)
    }

    func testMergeScalarSeries_sameWindowInBothTiersCombines() {
        let merged = HistoryRollup.mergeScalarSeries(coarse: [scalar(0, avg: 10, count: 10)],
                                                     fine: [scalar(840, avg: 50, max: 99, count: 30)])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].avg, 40, accuracy: 0.001)
        XCTAssertEqual(merged[0].max, 99)
    }

    func testMergeNetworkAndWifiSeries_sumBytes() {
        let net = HistoryRollup.mergeNetworkSeries(
            coarse: [NetworkBucket(bucketStart: 0, bytesDown: 100, bytesUp: 1, peakDownBytesPerSec: 5, peakUpBytesPerSec: 1, sampleCount: 2)],
            fine: [NetworkBucket(bucketStart: 60, bytesDown: 50, bytesUp: 2, peakDownBytesPerSec: 9, peakUpBytesPerSec: 0, sampleCount: 1)])
        XCTAssertEqual(net.count, 1)
        XCTAssertEqual(net[0].bytesDown, 150)
        XCTAssertEqual(net[0].peakDownBytesPerSec, 9)
        XCTAssertEqual(net[0].sampleCount, 3)

        let wifi = HistoryRollup.mergeWifiSeries(
            coarse: [WifiBucket(bucketStart: 0, ssid: "A", bytesDown: 10, bytesUp: 1)],
            fine: [WifiBucket(bucketStart: 120, ssid: "A", bytesDown: 5, bytesUp: 1),
                   WifiBucket(bucketStart: 120, ssid: "B", bytesDown: 7, bytesUp: 0)])
        XCTAssertEqual(wifi.map(\.ssid), ["A", "B"])
        XCTAssertEqual(wifi[0].bytesDown, 15)
    }

    // MARK: - Summaries

    func testScalarSummary_weightedAveragePeakAndTimeAbove() throws {
        let buckets = [scalar(0, avg: 10, count: 10), scalar(60, avg: 90, max: 97, count: 30), scalar(120, avg: 50, count: 10)]
        let summary = try XCTUnwrap(HistorySummary.scalar(buckets, bucketSeconds: 60, threshold: 80))
        XCTAssertEqual(summary.average, (100 + 2_700 + 500) / 50.0, accuracy: 0.001)
        XCTAssertEqual(summary.peak, 97)
        XCTAssertEqual(summary.peakAt, 60)
        XCTAssertEqual(summary.secondsAbove, 60)
        XCTAssertEqual(summary.recordedSeconds, 180)
    }

    func testScalarSummary_emptyIsNil() {
        XCTAssertNil(HistorySummary.scalar([], bucketSeconds: 60, threshold: 80))
    }

    func testNetworkSummary_totalsAndPeaks() throws {
        let buckets = [
            NetworkBucket(bucketStart: 0, bytesDown: 1_000, bytesUp: 100, peakDownBytesPerSec: 50, peakUpBytesPerSec: 9, sampleCount: 30),
            NetworkBucket(bucketStart: 60, bytesDown: 3_000, bytesUp: 300, peakDownBytesPerSec: 400, peakUpBytesPerSec: 4, sampleCount: 30),
        ]
        let summary = try XCTUnwrap(HistorySummary.network(buckets, bucketSeconds: 60))
        XCTAssertEqual(summary.bytesDown, 4_000)
        XCTAssertEqual(summary.bytesUp, 400)
        XCTAssertEqual(summary.peakDownBps, 400)
        XCTAssertEqual(summary.peakDownAt, 60)
        XCTAssertEqual(summary.peakUpBps, 9)
    }

    func testWifiTotals_rankedLargestFirst() {
        let totals = HistorySummary.wifiTotals([
            WifiBucket(bucketStart: 0, ssid: "Small", bytesDown: 1, bytesUp: 1),
            WifiBucket(bucketStart: 0, ssid: "Big", bytesDown: 50, bytesUp: 5),
            WifiBucket(bucketStart: 60, ssid: "Small", bytesDown: 2, bytesUp: 0),
        ])
        XCTAssertEqual(totals.map(\.ssid), ["Big", "Small"])
        XCTAssertEqual(totals[1].down, 3)
    }

    func testThroughput_averageIsBytesPerSecondAndPeakNeverBelowAverage() {
        let b = NetworkBucket(bucketStart: 0, bytesDown: 6_000, bytesUp: 600,
                              peakDownBytesPerSec: 50, peakUpBytesPerSec: 30, sampleCount: 30)
        let down = HistorySummary.throughput([b], download: true, bucketSeconds: 60)
        XCTAssertEqual(down[0].avg, 100)
        XCTAssertEqual(down[0].max, 100, "a peak lower than the average is impossible; clamp up")
        let up = HistorySummary.throughput([b], download: false, bucketSeconds: 60)
        XCTAssertEqual(up[0].avg, 10)
        XCTAssertEqual(up[0].max, 30)
    }

    func testThroughput_windowStillInProgressDividesByElapsedTime() {
        // 15-minute window that started 5 minutes ago with 300 KB moved so far.
        let b = NetworkBucket(bucketStart: 9_000, bytesDown: 300_000, bytesUp: 0,
                              peakDownBytesPerSec: 0, peakUpBytesPerSec: 0, sampleCount: 150)
        let down = HistorySummary.throughput([b], download: true, bucketSeconds: 900, now: 9_300)
        XCTAssertEqual(down[0].avg, 1_000, accuracy: 0.001)   // 300 KB / 300 s, not / 900 s
        let finished = HistorySummary.throughput([b], download: true, bucketSeconds: 900, now: 20_000)
        XCTAssertEqual(finished[0].avg, 300_000.0 / 900, accuracy: 0.001)
    }

    func testDownsample_alignedColumnsAreWholeBucketMultiples() {
        let buckets = (0..<672).map { ScalarBucket(bucketStart: Int64($0) * 900, avg: 10, max: 10, min: 10, sampleCount: 1) }
        let result = DisplayDownsampler.downsample(buckets, targetColumns: 320, alignTo: 900)
        let starts = result.map(\.bucketStart)
        XCTAssertTrue(starts.allSatisfy { $0 % 900 == 0 }, "columns start on window boundaries")
        XCTAssertEqual(starts[1] - starts[0], 2_700)   // 7 days ÷ 320 columns ≈ 31.5 min → three 15-min windows
    }

    // MARK: - Peak threshold

    func testAdaptiveThreshold_usesUpperQuartileAboveFloor() {
        let buckets = (0..<100).map { scalar(Int64($0) * 60, avg: Double($0)) }
        XCTAssertEqual(PeakAnalysis.adaptiveThreshold(buckets, floor: 50), 75)
    }

    func testAdaptiveThreshold_idleMachineFallsBackToFloor() {
        let buckets = (0..<100).map { scalar(Int64($0) * 60, avg: 3) }
        XCTAssertEqual(PeakAnalysis.adaptiveThreshold(buckets, floor: 50), 50)
        XCTAssertTrue(PeakAnalysis.peakWindows(from: buckets, bucketSeconds: 60, threshold: 50).isEmpty)
    }

    // MARK: - Chart gaps & scale

    func testChartGaps_leadingInteriorAndTrailingGapsLongerThanTwoBuckets() {
        let domain = Date(timeIntervalSince1970: 0)...Date(timeIntervalSince1970: 1_200)
        // Data at 300–420 and 840–1080 (60s buckets): gaps 0–300, 480–840.
        let starts: [Int64] = [300, 360, 420, 840, 900, 960, 1_020, 1_080]
        let gaps = HistoryChartView.gaps(in: starts, bucketSeconds: 60, domain: domain)
        XCTAssertEqual(gaps.map { Int($0.start.timeIntervalSince1970) }, [0, 480])
        XCTAssertEqual(gaps.map { Int($0.end.timeIntervalSince1970) }, [300, 840])
    }

    func testChartGaps_shortGapsAreIgnored() {
        let domain = Date(timeIntervalSince1970: 0)...Date(timeIntervalSince1970: 300)
        let gaps = HistoryChartView.gaps(in: [0, 60, 180, 240], bucketSeconds: 60, domain: domain)
        XCTAssertTrue(gaps.isEmpty, "one missing bucket isn't worth shading")
    }

    func testChartGaps_noDataMeansOneGapAcrossTheDomain() {
        let domain = Date(timeIntervalSince1970: 0)...Date(timeIntervalSince1970: 3_600)
        let gaps = HistoryChartView.gaps(in: [], bucketSeconds: 60, domain: domain)
        XCTAssertEqual(gaps.count, 1)
    }

    func testNiceCeiling_roundsToCleanAxisMaxima() {
        XCTAssertEqual(ChartScale.niceCeiling(0), 1_024)
        XCTAssertEqual(ChartScale.niceCeiling(730 * 1_024), 1_048_576)          // 730 KB/s → 1 MB/s, not "1000 KB/s"
        XCTAssertEqual(ChartScale.niceCeiling(430 * 1_024), 500 * 1_024)        // 430 KB/s → 500 KB/s
        XCTAssertEqual(ChartScale.niceCeiling(3.4 * 1_048_576), 5 * 1_048_576)    // 3.4 MB/s → 5 MB/s
        XCTAssertEqual(ChartScale.niceCeiling(2.2 * 1_048_576), 2.5 * 1_048_576)
        XCTAssertEqual(ChartScale.niceCeiling(80), 100)
    }

    func testFormatAxisRate() {
        XCTAssertEqual(Format.axisRate(0), "0")
        XCTAssertEqual(Format.axisRate(512 * 1_024), "512 KB/s")
        XCTAssertEqual(Format.axisRate(2.5 * 1_048_576), "2.5 MB/s")
        XCTAssertEqual(Format.axisRate(-5 * 1_048_576), "5 MB/s")
    }

    func testFormatDuration() {
        XCTAssertEqual(Format.duration(45 * 60), "45m")
        XCTAssertEqual(Format.duration(2 * 3_600 + 15 * 60), "2h 15m")
        XCTAssertEqual(Format.duration(30 * 3_600), "30h")
        XCTAssertEqual(Format.duration(3 * 86_400 + 4 * 3_600), "3d 4h")
    }
}
