//
//  HistoryStore.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Long-term history persistence, backed by the system libsqlite3 (no SPM
//  dependency — see Package.swift). One connection per instance, WAL mode.
//
//  Not internally synchronized: callers must serialize all access to a given
//  instance (HistoryRecorder does this via a single dedicated DispatchQueue,
//  used for both writes and UI-driven reads — see HistoryRecorder.swift).
//
//  Schema: two retention tiers (fine = 1-min buckets / 48h, coarse = 15-min
//  buckets / 7-31 days, user-configurable), each with three tables — scalar
//  metrics (cpu/memory/disk share a shape), network throughput, and per-SSID
//  Wi-Fi usage. Raw 2s samples are never persisted, only closed buckets.
//
//  Writes MERGE rather than overwrite: every bucket written is a disjoint set
//  of samples (a closed minute, the remainder of a minute after a sleep flush,
//  or fine minutes rolled into a 15-minute window), so a second write to the
//  same key combines with the first — count-weighted average, max of maxima,
//  summed bytes — instead of replacing it. Multi-statement writes run in a
//  transaction so a rollup is never half-applied.
//

import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum HistoryStoreError: Error {
    case openFailed(String)
    case sqlError(String)
}

final class HistoryStore {
    private var db: OpaquePointer?
    let directoryURL: URL
    let databaseURL: URL

    static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("SysVitals", isDirectory: true)
    }

    init(directoryURL: URL = HistoryStore.defaultDirectoryURL()) throws {
        self.directoryURL = directoryURL
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        self.databaseURL = directoryURL.appendingPathComponent("history.sqlite3")

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(databaseURL.path, &handle,
                                 SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let handle = handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown open failure"
            if let handle { sqlite3_close(handle) }
            throw HistoryStoreError.openFailed(msg)
        }
        self.db = handle

        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try exec(Self.schemaSQL)
    }

    deinit {
        if let db = db { sqlite3_close(db) }
    }

    // MARK: - Schema

    private static let scalarTableSQL: (String) -> String = { table in
        """
        CREATE TABLE IF NOT EXISTS \(table) (
            bucket_start INTEGER NOT NULL,
            metric TEXT NOT NULL,
            avg REAL NOT NULL,
            max REAL NOT NULL,
            min REAL NOT NULL,
            sample_count INTEGER NOT NULL,
            PRIMARY KEY (bucket_start, metric)
        );
        CREATE INDEX IF NOT EXISTS idx_\(table)_start ON \(table)(bucket_start);
        """
    }

    private static let networkTableSQL: (String) -> String = { table in
        """
        CREATE TABLE IF NOT EXISTS \(table) (
            bucket_start INTEGER PRIMARY KEY,
            bytes_down INTEGER NOT NULL,
            bytes_up INTEGER NOT NULL,
            peak_down_bps REAL NOT NULL,
            peak_up_bps REAL NOT NULL,
            sample_count INTEGER NOT NULL
        );
        """
    }

    private static let wifiTableSQL: (String) -> String = { table in
        """
        CREATE TABLE IF NOT EXISTS \(table) (
            bucket_start INTEGER NOT NULL,
            ssid TEXT NOT NULL,
            bytes_down INTEGER NOT NULL,
            bytes_up INTEGER NOT NULL,
            PRIMARY KEY (bucket_start, ssid)
        );
        CREATE INDEX IF NOT EXISTS idx_\(table)_start ON \(table)(bucket_start);
        """
    }

    private static let schemaSQL: String = [
        scalarTableSQL("fine_buckets"),
        networkTableSQL("fine_network"),
        wifiTableSQL("fine_wifi"),
        scalarTableSQL("coarse_buckets"),
        networkTableSQL("coarse_network"),
        wifiTableSQL("coarse_wifi"),
        "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);",
    ].joined(separator: "\n")

    private static let allTables = [
        "fine_buckets", "fine_network", "fine_wifi",
        "coarse_buckets", "coarse_network", "coarse_wifi",
    ]

    // MARK: - Low-level SQLite helpers

    private func exec(_ sql: String) throws {
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            throw HistoryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            throw HistoryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    private func runWrite(_ sql: String, _ binder: (OpaquePointer) -> Void = { _ in }) throws {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        binder(stmt)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            throw HistoryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func runQuery(_ sql: String, _ binder: (OpaquePointer) -> Void = { _ in },
                          row: (OpaquePointer) -> Void) throws {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        binder(stmt)
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw HistoryStoreError.sqlError(String(cString: sqlite3_errmsg(db)))
            }
            row(stmt)
        }
    }

    /// Runs `body` atomically: either every write in it lands, or none do.
    private func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE;")
        do {
            try body()
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    private static func table(_ kind: String, _ tier: HistoryTier) -> String {
        "\(tier.rawValue)_\(kind)"
    }

    // MARK: - Writes

    /// Persists one closed fine bucket, merging with any row already stored
    /// for the same minute. Table names interpolated into SQL here and below
    /// are always our own hardcoded constants, never user input.
    func insertFineBucket(_ bucket: ClosedFineBucket) throws {
        try transaction {
            for (metric, scalar) in bucket.scalars {
                try mergeScalar(table: "fine_buckets", metric: metric.rawValue, scalar: scalar)
            }
            try mergeNetwork(table: "fine_network", network: bucket.network)
            for w in bucket.wifi {
                try mergeWifi(table: "fine_wifi", wifi: w)
            }
        }
    }

    private func mergeScalar(table: String, metric: String, scalar: ScalarBucket) throws {
        try runWrite("""
        INSERT INTO \(table) (bucket_start, metric, avg, max, min, sample_count)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(bucket_start, metric) DO UPDATE SET
            avg = (avg * sample_count + excluded.avg * excluded.sample_count)
                  / MAX(sample_count + excluded.sample_count, 1),
            max = MAX(max, excluded.max),
            min = MIN(min, excluded.min),
            sample_count = sample_count + excluded.sample_count
        """) { stmt in
            sqlite3_bind_int64(stmt, 1, scalar.bucketStart)
            sqlite3_bind_text(stmt, 2, metric, -1, SQLITE_TRANSIENT)
            sqlite3_bind_double(stmt, 3, scalar.avg)
            sqlite3_bind_double(stmt, 4, scalar.max)
            sqlite3_bind_double(stmt, 5, scalar.min)
            sqlite3_bind_int64(stmt, 6, Int64(scalar.sampleCount))
        }
    }

    private func mergeNetwork(table: String, network: NetworkBucket) throws {
        try runWrite("""
        INSERT INTO \(table) (bucket_start, bytes_down, bytes_up, peak_down_bps, peak_up_bps, sample_count)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(bucket_start) DO UPDATE SET
            bytes_down = bytes_down + excluded.bytes_down,
            bytes_up = bytes_up + excluded.bytes_up,
            peak_down_bps = MAX(peak_down_bps, excluded.peak_down_bps),
            peak_up_bps = MAX(peak_up_bps, excluded.peak_up_bps),
            sample_count = sample_count + excluded.sample_count
        """) { stmt in
            sqlite3_bind_int64(stmt, 1, network.bucketStart)
            sqlite3_bind_int64(stmt, 2, Int64(bitPattern: network.bytesDown))
            sqlite3_bind_int64(stmt, 3, Int64(bitPattern: network.bytesUp))
            sqlite3_bind_double(stmt, 4, network.peakDownBytesPerSec)
            sqlite3_bind_double(stmt, 5, network.peakUpBytesPerSec)
            sqlite3_bind_int64(stmt, 6, Int64(network.sampleCount))
        }
    }

    private func mergeWifi(table: String, wifi: WifiBucket) throws {
        try runWrite("""
        INSERT INTO \(table) (bucket_start, ssid, bytes_down, bytes_up)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(bucket_start, ssid) DO UPDATE SET
            bytes_down = bytes_down + excluded.bytes_down,
            bytes_up = bytes_up + excluded.bytes_up
        """) { stmt in
            sqlite3_bind_int64(stmt, 1, wifi.bucketStart)
            sqlite3_bind_text(stmt, 2, wifi.ssid, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 3, Int64(bitPattern: wifi.bytesDown))
            sqlite3_bind_int64(stmt, 4, Int64(bitPattern: wifi.bytesUp))
        }
    }

    // MARK: - Reads (single tier)

    private func fetchScalarRows(table: String, metric: HistoryScalarMetric? = nil,
                                 from: Int64, to: Int64) throws -> [(HistoryScalarMetric, ScalarBucket)] {
        var results: [(HistoryScalarMetric, ScalarBucket)] = []
        let metricFilter = metric == nil ? "" : " AND metric = ?"
        try runQuery("""
        SELECT bucket_start, metric, avg, max, min, sample_count FROM \(table)
        WHERE bucket_start >= ? AND bucket_start < ?\(metricFilter)
        ORDER BY bucket_start
        """, { stmt in
            sqlite3_bind_int64(stmt, 1, from)
            sqlite3_bind_int64(stmt, 2, to)
            if let metric { sqlite3_bind_text(stmt, 3, metric.rawValue, -1, SQLITE_TRANSIENT) }
        }, row: { stmt in
            let bucketStart = sqlite3_column_int64(stmt, 0)
            guard let metricCStr = sqlite3_column_text(stmt, 1),
                  let metric = HistoryScalarMetric(rawValue: String(cString: metricCStr)) else { return }
            results.append((metric, ScalarBucket(
                bucketStart: bucketStart,
                avg: sqlite3_column_double(stmt, 2),
                max: sqlite3_column_double(stmt, 3),
                min: sqlite3_column_double(stmt, 4),
                sampleCount: Int(sqlite3_column_int64(stmt, 5)))))
        })
        return results
    }

    private func fetchNetworkRows(table: String, from: Int64, to: Int64) throws -> [NetworkBucket] {
        var results: [NetworkBucket] = []
        try runQuery("""
        SELECT bucket_start, bytes_down, bytes_up, peak_down_bps, peak_up_bps, sample_count FROM \(table)
        WHERE bucket_start >= ? AND bucket_start < ?
        ORDER BY bucket_start
        """, { stmt in
            sqlite3_bind_int64(stmt, 1, from)
            sqlite3_bind_int64(stmt, 2, to)
        }, row: { stmt in
            results.append(NetworkBucket(
                bucketStart: sqlite3_column_int64(stmt, 0),
                bytesDown: UInt64(bitPattern: sqlite3_column_int64(stmt, 1)),
                bytesUp: UInt64(bitPattern: sqlite3_column_int64(stmt, 2)),
                peakDownBytesPerSec: sqlite3_column_double(stmt, 3),
                peakUpBytesPerSec: sqlite3_column_double(stmt, 4),
                sampleCount: Int(sqlite3_column_int64(stmt, 5))))
        })
        return results
    }

    private func fetchWifiRows(table: String, from: Int64, to: Int64) throws -> [WifiBucket] {
        var results: [WifiBucket] = []
        try runQuery("""
        SELECT bucket_start, ssid, bytes_down, bytes_up FROM \(table)
        WHERE bucket_start >= ? AND bucket_start < ?
        ORDER BY bucket_start
        """, { stmt in
            sqlite3_bind_int64(stmt, 1, from)
            sqlite3_bind_int64(stmt, 2, to)
        }, row: { stmt in
            guard let ssidCStr = sqlite3_column_text(stmt, 1) else { return }
            results.append(WifiBucket(
                bucketStart: sqlite3_column_int64(stmt, 0),
                ssid: String(cString: ssidCStr),
                bytesDown: UInt64(bitPattern: sqlite3_column_int64(stmt, 2)),
                bytesUp: UInt64(bitPattern: sqlite3_column_int64(stmt, 3))))
        })
        return results
    }

    /// Raw rows from exactly one tier. The History window uses the
    /// `…Series(resolution:)` reads below, which combine tiers.
    func queryScalar(_ metric: HistoryScalarMetric, tier: HistoryTier, from: Int64, to: Int64) throws -> [ScalarBucket] {
        try fetchScalarRows(table: Self.table("buckets", tier), metric: metric, from: from, to: to).map { $0.1 }
    }

    func queryNetwork(tier: HistoryTier, from: Int64, to: Int64) throws -> [NetworkBucket] {
        try fetchNetworkRows(table: Self.table("network", tier), from: from, to: to)
    }

    func queryWifi(tier: HistoryTier, from: Int64, to: Int64) throws -> [WifiBucket] {
        try fetchWifiRows(table: Self.table("wifi", tier), from: from, to: to)
    }

    // MARK: - Reads (complete series at a resolution)
    //
    // Fine buckets are only rolled into the coarse tier once they're older
    // than 48h, so a coarse-only read would be missing the most recent two to
    // three days. At coarse resolution these reads fold the not-yet-rolled
    // fine buckets into 15-minute windows on the fly and merge them with the
    // stored coarse rows. Fine resolution reads the fine tier alone — it holds
    // 48h, more than the 24h range that uses it.

    func scalarSeries(_ metric: HistoryScalarMetric, resolution: HistoryTier,
                      from: Int64, to: Int64) throws -> [ScalarBucket] {
        let fine = try queryScalar(metric, tier: .fine, from: from, to: to)
        guard resolution == .coarse else { return fine }
        let coarse = try queryScalar(metric, tier: .coarse, from: from, to: to)
        return HistoryRollup.mergeScalarSeries(coarse: coarse, fine: fine)
    }

    func networkSeries(resolution: HistoryTier, from: Int64, to: Int64) throws -> [NetworkBucket] {
        let fine = try queryNetwork(tier: .fine, from: from, to: to)
        guard resolution == .coarse else { return fine }
        let coarse = try queryNetwork(tier: .coarse, from: from, to: to)
        return HistoryRollup.mergeNetworkSeries(coarse: coarse, fine: fine)
    }

    func wifiSeries(resolution: HistoryTier, from: Int64, to: Int64) throws -> [WifiBucket] {
        let fine = try queryWifi(tier: .fine, from: from, to: to)
        guard resolution == .coarse else { return fine }
        let coarse = try queryWifi(tier: .coarse, from: from, to: to)
        return HistoryRollup.mergeWifiSeries(coarse: coarse, fine: fine)
    }

    func hasAnyData() throws -> Bool {
        var found = false
        try runQuery("SELECT 1 FROM fine_buckets LIMIT 1", row: { _ in found = true })
        if found { return true }
        try runQuery("SELECT 1 FROM coarse_buckets LIMIT 1", row: { _ in found = true })
        return found
    }

    /// Start of the oldest stored bucket in either tier, or nil if empty.
    func earliestBucketStart() throws -> Int64? {
        let candidates = [try extreme(table: "fine_buckets", function: "MIN"),
                          try extreme(table: "coarse_buckets", function: "MIN")]
        return candidates.compactMap { $0 }.min()
    }

    // MARK: - Rollup + Retention

    /// Rolls every fine bucket older than `cutoffEpoch` into its coarse
    /// (15-min) window, then deletes the source fine rows — atomically.
    ///
    /// The cutoff is floored to a 15-minute boundary first, so a coarse window
    /// is always rolled up in one pass rather than split across two daily
    /// maintenance runs. The coarse write merges with any existing row, so
    /// even a window that was split (by older versions, or a clock change)
    /// keeps every sample, its max, and its bytes.
    func rollupAndPruneFine(olderThan cutoffEpoch: Int64) throws {
        let coarseSeconds = HistoryTier.coarse.bucketSeconds
        let cutoff = HistoryAggregator.bucketStart(for: cutoffEpoch, bucketSeconds: coarseSeconds)

        try transaction {
            let metrics  = try fetchScalarRows(table: "fine_buckets", from: Int64.min, to: cutoff)
            let networks = try fetchNetworkRows(table: "fine_network", from: Int64.min, to: cutoff)
            let wifis    = try fetchWifiRows(table: "fine_wifi", from: Int64.min, to: cutoff)

            var byMetricWindow: [Int64: [HistoryScalarMetric: [ScalarBucket]]] = [:]
            for (metric, bucket) in metrics {
                let coarseStart = HistoryAggregator.bucketStart(for: bucket.bucketStart, bucketSeconds: coarseSeconds)
                byMetricWindow[coarseStart, default: [:]][metric, default: []].append(bucket)
            }
            for (coarseStart, byMetric) in byMetricWindow {
                for (metric, buckets) in byMetric {
                    if let rolled = HistoryRollup.rollupScalar(buckets, coarseBucketStart: coarseStart) {
                        try mergeScalar(table: "coarse_buckets", metric: metric.rawValue, scalar: rolled)
                    }
                }
            }

            var byNetWindow: [Int64: [NetworkBucket]] = [:]
            for bucket in networks {
                let coarseStart = HistoryAggregator.bucketStart(for: bucket.bucketStart, bucketSeconds: coarseSeconds)
                byNetWindow[coarseStart, default: []].append(bucket)
            }
            for (coarseStart, buckets) in byNetWindow {
                if let rolled = HistoryRollup.rollupNetwork(buckets, coarseBucketStart: coarseStart) {
                    try mergeNetwork(table: "coarse_network", network: rolled)
                }
            }

            var byWifiWindow: [Int64: [WifiBucket]] = [:]
            for bucket in wifis {
                let coarseStart = HistoryAggregator.bucketStart(for: bucket.bucketStart, bucketSeconds: coarseSeconds)
                byWifiWindow[coarseStart, default: []].append(bucket)
            }
            for (coarseStart, buckets) in byWifiWindow {
                for rolled in HistoryRollup.rollupWifi(buckets, coarseBucketStart: coarseStart) {
                    try mergeWifi(table: "coarse_wifi", wifi: rolled)
                }
            }

            try runWrite("DELETE FROM fine_buckets WHERE bucket_start < ?")  { sqlite3_bind_int64($0, 1, cutoff) }
            try runWrite("DELETE FROM fine_network WHERE bucket_start < ?") { sqlite3_bind_int64($0, 1, cutoff) }
            try runWrite("DELETE FROM fine_wifi WHERE bucket_start < ?")    { sqlite3_bind_int64($0, 1, cutoff) }
        }
    }

    func pruneCoarse(retentionSeconds: Int64, now: Date = Date()) throws {
        let cutoff = Int64(now.timeIntervalSince1970) - retentionSeconds
        try transaction {
            try runWrite("DELETE FROM coarse_buckets WHERE bucket_start < ?") { sqlite3_bind_int64($0, 1, cutoff) }
            try runWrite("DELETE FROM coarse_network WHERE bucket_start < ?") { sqlite3_bind_int64($0, 1, cutoff) }
            try runWrite("DELETE FROM coarse_wifi WHERE bucket_start < ?")    { sqlite3_bind_int64($0, 1, cutoff) }
        }
    }

    private func extreme(table: String, function: String) throws -> Int64? {
        var result: Int64? = nil
        try runQuery("SELECT \(function)(bucket_start) FROM \(table)", row: { stmt in
            if sqlite3_column_type(stmt, 0) != SQLITE_NULL {
                result = sqlite3_column_int64(stmt, 0)
            }
        })
        return result
    }

    var fileSizeBytes: Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: databaseURL.path)
        return (attrs?[.size] as? Int64) ?? 0
    }

    /// Database plus its write-ahead log — what the history actually occupies on disk.
    var totalSizeBytes: Int64 {
        let wal = databaseURL.path + "-wal"
        let walSize = (try? FileManager.default.attributesOfItem(atPath: wal))?[.size] as? Int64 ?? 0
        return fileSizeBytes + walSize
    }

    /// If the DB file exceeds `maxBytes`, drops the oldest 10% (by time
    /// span) of coarse history at a time until back under the cap. Fine
    /// data (≤48h) is never touched by this — only long-term coarse history
    /// is sacrificed, oldest first.
    func enforceSizeCap(maxBytes: Int64) throws {
        var iterations = 0
        while iterations < 20, fileSizeBytes > maxBytes {
            guard let oldest = try extreme(table: "coarse_buckets", function: "MIN"),
                  let newest = try extreme(table: "coarse_buckets", function: "MAX"),
                  oldest < newest else { break }
            let cutoff = oldest + max((newest - oldest) / 10, HistoryTier.coarse.bucketSeconds)
            try transaction {
                try runWrite("DELETE FROM coarse_buckets WHERE bucket_start < ?")  { sqlite3_bind_int64($0, 1, cutoff) }
                try runWrite("DELETE FROM coarse_network WHERE bucket_start < ?") { sqlite3_bind_int64($0, 1, cutoff) }
                try runWrite("DELETE FROM coarse_wifi WHERE bucket_start < ?")    { sqlite3_bind_int64($0, 1, cutoff) }
            }
            try exec("VACUUM;")
            NSLog("[SysVitals] History DB exceeded size cap (%lld bytes) — dropped coarse history before epoch %lld",
                  maxBytes, cutoff)
            iterations += 1
        }
    }

    func clearAll() throws {
        try transaction {
            for table in Self.allTables {
                try exec("DELETE FROM \(table);")
            }
        }
        try exec("VACUUM;")
    }

    // MARK: - Meta

    func getMeta(_ key: String) throws -> String? {
        var value: String? = nil
        try runQuery("SELECT value FROM meta WHERE key = ?", { stmt in
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
        }, row: { stmt in
            if let c = sqlite3_column_text(stmt, 0) { value = String(cString: c) }
        })
        return value
    }

    func setMeta(_ key: String, _ value: String) throws {
        try runWrite("""
        INSERT INTO meta (key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        """) { stmt in
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, value, -1, SQLITE_TRANSIENT)
        }
    }

    // MARK: - Export

    /// Dumps every stored bucket (both tiers, all metrics) as a single flat
    /// CSV. Different row "kinds" leave the columns that don't apply blank
    /// rather than producing three separate files.
    func exportCSV(to url: URL) throws {
        var lines = ["kind,tier,bucket_start_utc,metric_or_ssid,avg,max,min,bytes_down,bytes_up,peak_down_bps,peak_up_bps,sample_count"]
        let iso = ISO8601DateFormatter()

        func ts(_ epoch: Int64) -> String { iso.string(from: Date(timeIntervalSince1970: TimeInterval(epoch))) }

        for tier in HistoryTier.allCases {
            for (metric, b) in try fetchScalarRows(table: Self.table("buckets", tier), from: Int64.min, to: Int64.max) {
                lines.append("scalar,\(tier.rawValue),\(ts(b.bucketStart)),\(metric.rawValue),\(b.avg),\(b.max),\(b.min),,,,,\(b.sampleCount)")
            }
        }
        for tier in HistoryTier.allCases {
            for b in try fetchNetworkRows(table: Self.table("network", tier), from: Int64.min, to: Int64.max) {
                lines.append("network,\(tier.rawValue),\(ts(b.bucketStart)),,,,,\(b.bytesDown),\(b.bytesUp),\(b.peakDownBytesPerSec),\(b.peakUpBytesPerSec),\(b.sampleCount)")
            }
        }
        for tier in HistoryTier.allCases {
            for b in try fetchWifiRows(table: Self.table("wifi", tier), from: Int64.min, to: Int64.max) {
                lines.append("wifi,\(tier.rawValue),\(ts(b.bucketStart)),\(Self.csvField(b.ssid)),,,,\(b.bytesDown),\(b.bytesUp),,,")
            }
        }

        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Escapes one CSV field. SSIDs are chosen by whoever runs the network, so
    /// they're treated as untrusted: quoted when they contain a delimiter,
    /// quote, or newline (RFC 4180), and prefixed with `'` when they start
    /// with a character a spreadsheet would evaluate as a formula.
    static func csvField(_ raw: String) -> String {
        var value = raw
        if let first = value.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) {
            value = "'" + value
        }
        let needsQuoting = value.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard needsQuoting else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
