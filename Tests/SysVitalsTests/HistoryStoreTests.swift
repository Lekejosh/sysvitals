//
//  HistoryStoreTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers HistoryStore's SQLite-backed persistence: schema creation, write/
//  read round trips, fine→coarse rollup + retention pruning, the size-cap
//  eviction path, CSV export, and meta key/value storage. Always points at
//  a throwaway temp directory — never the real Application Support path.
//

import XCTest
@testable import SysVitals

final class HistoryStoreTests: XCTestCase {
    private var tempDir: URL!
    private var store: HistoryStore!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SysVitalsHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        store = try HistoryStore(directoryURL: tempDir)
    }

    override func tearDownWithError() throws {
        store = nil
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
        tempDir = nil
    }

    // MARK: - Helpers

    private func fineBucket(start: Int64, cpuAvg: Double = 50, sampleCount: Int = 1,
                            ssid: String? = nil, bytesDown: UInt64 = 0, bytesUp: UInt64 = 0) -> ClosedFineBucket {
        ClosedFineBucket(
            bucketStart: start,
            scalars: [.cpu: ScalarBucket(bucketStart: start, avg: cpuAvg, max: cpuAvg + 5, min: cpuAvg - 5, sampleCount: sampleCount)],
            network: NetworkBucket(bucketStart: start, bytesDown: bytesDown, bytesUp: bytesUp,
                                   peakDownBytesPerSec: Double(bytesDown), peakUpBytesPerSec: Double(bytesUp),
                                   sampleCount: sampleCount),
            wifi: ssid.map { [WifiBucket(bucketStart: start, ssid: $0, bytesDown: bytesDown, bytesUp: bytesUp)] } ?? [])
    }

    // MARK: - Init / schema

    func testInit_createsDirectoryAndDatabaseFile() {
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.databaseURL.path))
    }

    func testInit_isIdempotentOnExistingDirectory() throws {
        // Reopening the same directory (e.g. app relaunch) must not throw
        // or clobber the schema.
        let second = try HistoryStore(directoryURL: tempDir)
        XCTAssertEqual(second.databaseURL, store.databaseURL)
    }

    // MARK: - Write / read round trips

    func testInsertAndQueryScalarBucket_roundTrips() throws {
        try store.insertFineBucket(fineBucket(start: 1_000, cpuAvg: 42, sampleCount: 5))

        let results = try store.queryScalar(.cpu, tier: .fine, from: 0, to: 2_000)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.avg, 42)
        XCTAssertEqual(results.first?.max, 47)
        XCTAssertEqual(results.first?.min, 37)
        XCTAssertEqual(results.first?.sampleCount, 5)
    }

    func testInsertFineBucket_writesNetworkAndWifiToo() throws {
        try store.insertFineBucket(fineBucket(start: 1_000, ssid: "Home", bytesDown: 500, bytesUp: 100))

        let net = try store.queryNetwork(tier: .fine, from: 0, to: 2_000)
        XCTAssertEqual(net.first?.bytesDown, 500)
        XCTAssertEqual(net.first?.bytesUp, 100)

        let wifi = try store.queryWifi(tier: .fine, from: 0, to: 2_000)
        XCTAssertEqual(wifi.first?.ssid, "Home")
        XCTAssertEqual(wifi.first?.bytesDown, 500)
    }

    func testRepeatedWrite_mergesIntoOneRowRatherThanDuplicatingOrOverwriting() throws {
        // Two writes to the same minute happen when the app flushes on sleep
        // and the Mac wakes within the same minute. Each write is a disjoint
        // set of samples, so they must combine — not replace each other.
        try store.insertFineBucket(fineBucket(start: 1_020, cpuAvg: 10, sampleCount: 10, bytesDown: 100))
        try store.insertFineBucket(fineBucket(start: 1_020, cpuAvg: 90, sampleCount: 30, bytesDown: 50))

        let results = try store.queryScalar(.cpu, tier: .fine, from: 0, to: 2_000)
        XCTAssertEqual(results.count, 1, "same bucket_start+metric must merge, not duplicate")
        XCTAssertEqual(results.first?.avg ?? -1, 70, accuracy: 0.001)   // (10·10 + 90·30) / 40
        XCTAssertEqual(results.first?.max, 95)
        XCTAssertEqual(results.first?.min, 5)
        XCTAssertEqual(results.first?.sampleCount, 40)
        XCTAssertEqual(try store.queryNetwork(tier: .fine, from: 0, to: 2_000).first?.bytesDown, 150)
    }

    func testQueryScalar_filtersByTimeRangeAndTier() throws {
        for start in stride(from: Int64(0), to: 300, by: 60) {
            try store.insertFineBucket(fineBucket(start: start))
        }

        let inRange = try store.queryScalar(.cpu, tier: .fine, from: 60, to: 180)
        XCTAssertEqual(inRange.map(\.bucketStart).sorted(), [60, 120])

        let coarseRange = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 300)
        XCTAssertTrue(coarseRange.isEmpty, "fine-tier writes must not leak into coarse-tier queries")
    }

    func testHasAnyData_falseWhenEmpty_trueAfterInsert() throws {
        XCTAssertFalse(try store.hasAnyData())
        try store.insertFineBucket(fineBucket(start: 0))
        XCTAssertTrue(try store.hasAnyData())
    }

    // MARK: - Rollup + retention

    func testRollupAndPruneFine_movesDataToCoarseAndDeletesFine() throws {
        // Three fine buckets inside the same 15-min coarse window.
        try store.insertFineBucket(fineBucket(start: 0,   cpuAvg: 10, sampleCount: 30, bytesDown: 100, bytesUp: 10))
        try store.insertFineBucket(fineBucket(start: 60,  cpuAvg: 30, sampleCount: 30, bytesDown: 100, bytesUp: 10))
        try store.insertFineBucket(fineBucket(start: 120, cpuAvg: 50, sampleCount: 30, bytesDown: 100, bytesUp: 10))

        try store.rollupAndPruneFine(olderThan: 1_000)

        XCTAssertTrue(try store.queryScalar(.cpu, tier: .fine, from: 0, to: 1_000).isEmpty,
                      "source fine rows should be deleted after rollup")

        let coarse = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 1_000)
        XCTAssertEqual(coarse.count, 1)
        XCTAssertEqual(coarse.first?.bucketStart, 0)
        XCTAssertEqual(coarse.first?.avg ?? -1, 30, accuracy: 0.001)   // equal-weight mean of 10/30/50
        XCTAssertEqual(coarse.first?.sampleCount, 90)

        let coarseNet = try store.queryNetwork(tier: .coarse, from: 0, to: 1_000)
        XCTAssertEqual(coarseNet.first?.bytesDown, 300)
    }

    func testRollupAndPruneFine_onlyRollsBucketsOlderThanCutoff() throws {
        try store.insertFineBucket(fineBucket(start: 0,     cpuAvg: 10))   // eligible
        try store.insertFineBucket(fineBucket(start: 5_000, cpuAvg: 90))   // not yet eligible

        try store.rollupAndPruneFine(olderThan: 1_000)

        XCTAssertTrue(try store.queryScalar(.cpu, tier: .fine, from: 0, to: 1_000).isEmpty)
        XCTAssertEqual(try store.queryScalar(.cpu, tier: .fine, from: 1_000, to: 10_000).count, 1,
                       "buckets newer than the cutoff must be left in the fine tier")
    }

    func testPruneCoarse_deletesOlderThanRetention() throws {
        try store.insertFineBucket(fineBucket(start: 0))
        try store.rollupAndPruneFine(olderThan: 900)   // moves it into coarse
        XCTAssertFalse(try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 10).isEmpty)

        try store.pruneCoarse(retentionSeconds: 10 * 86_400, now: Date(timeIntervalSince1970: 1_000_000))
        XCTAssertTrue(try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 10).isEmpty)
    }

    func testPruneCoarse_keepsBucketsWithinRetention() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let recentStart = Int64(now.timeIntervalSince1970) - 3_600   // 1h ago
        try store.insertFineBucket(fineBucket(start: recentStart))
        try store.rollupAndPruneFine(olderThan: Int64(now.timeIntervalSince1970))

        try store.pruneCoarse(retentionSeconds: 7 * 86_400, now: now)
        XCTAssertFalse(try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max).isEmpty)
    }

    // MARK: - Size cap eviction

    func testEnforceSizeCap_dropsOldestCoarseFirstWhenOverCap() throws {
        for i in 0..<200 {
            try store.insertFineBucket(fineBucket(start: Int64(i) * 900))
        }
        try store.rollupAndPruneFine(olderThan: Int64(200) * 900 + 1)

        let before = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max).count
        XCTAssertGreaterThan(before, 0)

        try store.enforceSizeCap(maxBytes: 0)   // impossible cap forces eviction

        let after = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max).count
        XCTAssertLessThan(after, before, "an impossible size cap should evict the oldest coarse rows")

        // Whatever survives must be from the newer end of the range, never
        // the very oldest bucket we seeded.
        let remaining = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max)
        if let oldestRemaining = remaining.map(\.bucketStart).min() {
            XCTAssertGreaterThan(oldestRemaining, 0)
        }
    }

    func testEnforceSizeCap_noOpWhenUnderCap() throws {
        try store.insertFineBucket(fineBucket(start: 0))
        try store.rollupAndPruneFine(olderThan: 900)
        let before = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max).count

        try store.enforceSizeCap(maxBytes: 50 * 1_024 * 1_024)

        let after = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: Int64.max).count
        XCTAssertEqual(before, after)
    }

    // MARK: - Clear

    func testClearAll_removesEverything() throws {
        try store.insertFineBucket(fineBucket(start: 0, ssid: "Home", bytesDown: 10, bytesUp: 5))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 1_000))

        try store.clearAll()

        XCTAssertFalse(try store.hasAnyData())
        XCTAssertTrue(try store.queryWifi(tier: .coarse, from: 0, to: Int64.max).isEmpty)
    }

    // MARK: - Meta

    func testMeta_getReturnsNilWhenUnset() throws {
        XCTAssertNil(try store.getMeta("lastPrune"))
    }

    func testMeta_setThenGetRoundTrips() throws {
        try store.setMeta("lastPrune", "12345")
        XCTAssertEqual(try store.getMeta("lastPrune"), "12345")

        try store.setMeta("lastPrune", "67890")
        XCTAssertEqual(try store.getMeta("lastPrune"), "67890", "setting an existing key should upsert, not duplicate")
    }

    // MARK: - CSV export

    func testExportCSV_writesHeaderAndAllRowKinds() throws {
        try store.insertFineBucket(fineBucket(start: 0, cpuAvg: 42, sampleCount: 5,
                                              ssid: "Home", bytesDown: 100, bytesUp: 20))

        let csvURL = tempDir.appendingPathComponent("export.csv")
        try store.exportCSV(to: csvURL)

        let content = try String(contentsOf: csvURL, encoding: .utf8)
        let lines = content.split(separator: "\n").map(String.init)

        XCTAssertEqual(lines.first, "kind,tier,bucket_start_utc,metric_or_ssid,avg,max,min,bytes_down,bytes_up,peak_down_bps,peak_up_bps,sample_count")
        XCTAssertTrue(lines.contains { $0.hasPrefix("scalar,fine,") && $0.contains(",cpu,") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("network,fine,") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("wifi,fine,") && $0.contains("Home") })
    }

    func testExportCSV_includesBothTiersAfterRollup() throws {
        try store.insertFineBucket(fineBucket(start: 0))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 1_000))

        let csvURL = tempDir.appendingPathComponent("export.csv")
        try store.exportCSV(to: csvURL)
        let content = try String(contentsOf: csvURL, encoding: .utf8)

        XCTAssertTrue(content.contains("scalar,fine,"))
        XCTAssertTrue(content.contains("scalar,coarse,"))
    }

    // MARK: - Rollup alignment (regression: split coarse windows lost data)

    func testRollup_unalignedCutoffNeverSplitsACoarseWindow() throws {
        // 15 one-minute buckets in the coarse window [0, 900), with a 99%
        // spike in minute 2. Maintenance runs with a cutoff in the middle of
        // the window, then again a day later. Previously the second run
        // overwrote the first half of the window: the spike and 7 minutes of
        // samples vanished.
        for i in 0..<15 {
            try store.insertFineBucket(fineBucket(start: Int64(i) * 60, cpuAvg: i == 2 ? 94 : 10,
                                                  sampleCount: 30, bytesDown: 100))
        }
        try store.rollupAndPruneFine(olderThan: 420)
        try store.rollupAndPruneFine(olderThan: 10_000)

        let coarse = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 900)
        XCTAssertEqual(coarse.count, 1)
        XCTAssertEqual(coarse.first?.max, 99, "the spike must survive rollup")
        XCTAssertEqual(coarse.first?.sampleCount, 450, "every sample must survive rollup")
        XCTAssertEqual(try store.queryNetwork(tier: .coarse, from: 0, to: 900).first?.bytesDown, 1_500)
    }

    func testRollup_cutoffMidWindowLeavesThatWholeWindowInFineTier() throws {
        for i in 0..<15 { try store.insertFineBucket(fineBucket(start: Int64(i) * 60)) }
        try store.rollupAndPruneFine(olderThan: 420)
        XCTAssertEqual(try store.queryScalar(.cpu, tier: .fine, from: 0, to: 900).count, 15)
        XCTAssertTrue(try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 900).isEmpty)
    }

    func testRollup_intoExistingCoarseRowMerges() throws {
        // Even if a window was already partly rolled (by an older version),
        // rolling the rest merges instead of overwriting.
        try store.insertFineBucket(fineBucket(start: 0, cpuAvg: 80, sampleCount: 30))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 600, cpuAvg: 20, sampleCount: 30))
        try store.rollupAndPruneFine(olderThan: 900)

        let coarse = try store.queryScalar(.cpu, tier: .coarse, from: 0, to: 900)
        XCTAssertEqual(coarse.first?.sampleCount, 60)
        XCTAssertEqual(coarse.first?.avg ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(coarse.first?.max, 85)
    }

    // MARK: - Series across tiers (regression: 7/30-day views missed recent data)

    func testScalarSeries_coarseResolutionIncludesNotYetRolledFineData() throws {
        // Old data already in coarse, recent data still in fine (< 48h old).
        try store.insertFineBucket(fineBucket(start: 0, cpuAvg: 40))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 100_020, cpuAvg: 60))
        try store.insertFineBucket(fineBucket(start: 100_080, cpuAvg: 80))

        let series = try store.scalarSeries(.cpu, resolution: .coarse, from: 0, to: 200_000)
        XCTAssertEqual(series.map(\.bucketStart), [0, 99_900], "recent fine minutes fold into their 15-min window")
        XCTAssertEqual(series.last?.avg ?? -1, 70, accuracy: 0.001)
        XCTAssertEqual(series.last?.max, 85)
    }

    func testScalarSeries_mergesWindowPresentInBothTiers() throws {
        try store.insertFineBucket(fineBucket(start: 0, cpuAvg: 20, sampleCount: 10))
        try store.rollupAndPruneFine(olderThan: 900)
        // Pretend a late write landed in fine for the same window.
        try store.insertFineBucket(fineBucket(start: 300, cpuAvg: 80, sampleCount: 30))

        let series = try store.scalarSeries(.cpu, resolution: .coarse, from: 0, to: 900)
        XCTAssertEqual(series.count, 1)
        XCTAssertEqual(series.first?.sampleCount, 40)
        XCTAssertEqual(series.first?.avg ?? -1, 65, accuracy: 0.001)
    }

    func testScalarSeries_fineResolutionReadsFineTierOnly() throws {
        try store.insertFineBucket(fineBucket(start: 0))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 1_200))
        let series = try store.scalarSeries(.cpu, resolution: .fine, from: 0, to: 2_000)
        XCTAssertEqual(series.map(\.bucketStart), [1_200])
    }

    func testNetworkAndWifiSeries_coarseResolutionIncludeFineData() throws {
        try store.insertFineBucket(fineBucket(start: 0, ssid: "Home", bytesDown: 100, bytesUp: 10))
        try store.rollupAndPruneFine(olderThan: 900)
        try store.insertFineBucket(fineBucket(start: 60, ssid: "Home", bytesDown: 50, bytesUp: 5))

        let net = try store.networkSeries(resolution: .coarse, from: 0, to: 900)
        XCTAssertEqual(net.first?.bytesDown, 150)
        let wifi = try store.wifiSeries(resolution: .coarse, from: 0, to: 900)
        XCTAssertEqual(wifi.count, 1)
        XCTAssertEqual(wifi.first?.bytesUp, 15)
    }

    func testEarliestBucketStart_spansBothTiers() throws {
        XCTAssertNil(try store.earliestBucketStart())
        try store.insertFineBucket(fineBucket(start: 900))
        try store.rollupAndPruneFine(olderThan: 1_800)
        try store.insertFineBucket(fineBucket(start: 5_000))
        XCTAssertEqual(try store.earliestBucketStart(), 900)
    }

    // MARK: - CSV escaping

    func testCSVField_plainValueUnchanged() {
        XCTAssertEqual(HistoryStore.csvField("HomeWifi"), "HomeWifi")
    }

    func testCSVField_quotesCommasQuotesAndNewlines() {
        XCTAssertEqual(HistoryStore.csvField("Cafe, Upstairs"), "\"Cafe, Upstairs\"")
        XCTAssertEqual(HistoryStore.csvField("Bob's \"5G\""), "\"Bob's \"\"5G\"\"\"")
        XCTAssertEqual(HistoryStore.csvField("two\nlines"), "\"two\nlines\"")
    }

    func testCSVField_neutralizesFormulaPrefixes() {
        // Anyone can name a Wi-Fi network "=HYPERLINK(...)".
        XCTAssertEqual(HistoryStore.csvField("=1+1"), "'=1+1")
        XCTAssertEqual(HistoryStore.csvField("+cmd"), "'+cmd")
        XCTAssertEqual(HistoryStore.csvField("@SUM(A1)"), "'@SUM(A1)")
        XCTAssertEqual(HistoryStore.csvField("=HYPERLINK(\"x\",\"y\")"), "\"'=HYPERLINK(\"\"x\"\",\"\"y\"\")\"")
    }

    func testExportCSV_ssidWithCommaStaysInOneColumn() throws {
        try store.insertFineBucket(fineBucket(start: 0, ssid: "Cafe, Upstairs", bytesDown: 1, bytesUp: 1))
        let csvURL = tempDir.appendingPathComponent("export.csv")
        try store.exportCSV(to: csvURL)
        let content = try String(contentsOf: csvURL, encoding: .utf8)
        XCTAssertTrue(content.contains(",\"Cafe, Upstairs\","))
    }
}
