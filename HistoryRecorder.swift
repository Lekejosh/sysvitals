//
//  HistoryRecorder.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Glue between SystemMonitor's live poll loop and long-term history
//  storage. Owns the one live HistoryAggregator + HistoryStore and confines
//  all access to both — and to its own copies of the history preferences —
//  to a single dedicated queue, so recording, flushing, maintenance, and
//  UI-driven reads never race each other or the main thread.
//
//  Everything here is cheap in-memory bookkeeping except the once-a-minute
//  bucket flush and the once-a-day maintenance pass — the poll budget is
//  never blocked on disk I/O.
//

import Foundation
import Combine

final class HistoryRecorder {
    private let historyQueue = DispatchQueue(label: "com.sysvitals.history", qos: .utility)
    private var aggregator = HistoryAggregator()
    let store: HistoryStore?

    /// Fires on main after the stored history changes outside normal
    /// recording (cleared), so an open History window can reload.
    let didChange = PassthroughSubject<Void, Never>()

    // historyQueue-confined mirrors of the preferences this class reads.
    private var enabled: Bool
    private var retentionDays: Int

    private var maintenanceTimer: DispatchSourceTimer?
    private var cancellables = Set<AnyCancellable>()

    private static let sizeCapBytes: Int64 = 50 * 1_024 * 1_024       // 50 MB
    private static let fineRetentionSeconds: Int64 = 48 * 3_600       // never store fine data past 48h
    private static let maintenanceIntervalSeconds: TimeInterval = 86_400

    static func openDefaultStore() -> HistoryStore? {
        do {
            return try HistoryStore()
        } catch {
            NSLog("[SysVitals] Failed to open history store: %@", String(describing: error))
            return nil
        }
    }

    /// - Parameters:
    ///   - store: the database to record into; nil disables history.
    ///   - scheduleMaintenance: pass false for previews/snapshots.
    init(preferences: Preferences = .shared,
         store: HistoryStore? = HistoryRecorder.openDefaultStore(),
         scheduleMaintenance: Bool = true) {
        self.store = store
        self.enabled = preferences.historyEnabled
        self.retentionDays = preferences.historyRetentionDays

        if scheduleMaintenance { self.scheduleMaintenance() }

        preferences.$historyEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] isOn in
                self?.historyQueue.async {
                    guard let self else { return }
                    self.enabled = isOn
                    // Pausing: keep what's been gathered for the current minute.
                    if !isOn, let closed = self.aggregator.finalize() { self.persist(closed) }
                }
            }
            .store(in: &cancellables)

        preferences.$historyRetentionDays
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] days in
                self?.historyQueue.async {
                    guard let self else { return }
                    self.retentionDays = days
                    self.runMaintenance()
                }
            }
            .store(in: &cancellables)
    }

    deinit { maintenanceTimer?.cancel() }

    // MARK: - Recording (called every poll tick from SystemMonitor.fetchAll)

    func record(cpu: Double, gpu: Double? = nil, memory: Double, disk: Double,
                downBytes: UInt64, upBytes: UInt64, elapsedSeconds: Double,
                ssid: String?, ssidDownBytes: UInt64, ssidUpBytes: UInt64,
                at timestamp: Date = Date()) {
        guard store != nil else { return }
        historyQueue.async { [weak self] in
            guard let self, self.enabled else { return }
            let closed = self.aggregator.record(
                cpu: cpu, gpu: gpu, memory: memory, disk: disk,
                downBytes: downBytes, upBytes: upBytes, elapsedSeconds: elapsedSeconds,
                ssid: ssid, ssidDownBytes: ssidDownBytes, ssidUpBytes: ssidUpBytes,
                at: timestamp)
            if let closed = closed {
                self.persist(closed)
            }
        }
    }

    private func persist(_ bucket: ClosedFineBucket) {
        guard let store else { return }
        do {
            try store.insertFineBucket(bucket)
        } catch {
            NSLog("[SysVitals] Failed to write history bucket: %@", String(describing: error))
        }
    }

    /// Closes whatever bucket is currently open and writes it immediately.
    /// Called on app termination and on sleep so at most one partial bucket
    /// is ever lost. If recording resumes within the same minute, the next
    /// write merges into this one (see HistoryStore). Synchronous so it
    /// completes before the caller (an AppDelegate handler) returns.
    func flushNow() {
        historyQueue.sync {
            if let closed = aggregator.finalize() {
                persist(closed)
            }
        }
    }

    // MARK: - Maintenance (rollup, retention, size cap)

    private func scheduleMaintenance() {
        historyQueue.async { [weak self] in self?.runMaintenance() }
        let timer = DispatchSource.makeTimerSource(queue: historyQueue)
        timer.schedule(deadline: .now() + Self.maintenanceIntervalSeconds,
                       repeating: Self.maintenanceIntervalSeconds,
                       leeway: .seconds(60))
        timer.setEventHandler { [weak self] in self?.runMaintenance() }
        timer.resume()
        maintenanceTimer = timer
    }

    /// Must only run on `historyQueue`.
    private func runMaintenance() {
        guard let store else { return }
        do {
            let now = Date()
            let cutoff = Int64(now.timeIntervalSince1970) - Self.fineRetentionSeconds
            try store.rollupAndPruneFine(olderThan: cutoff)

            let retentionSeconds = Int64(retentionDays) * 86_400
            try store.pruneCoarse(retentionSeconds: retentionSeconds, now: now)

            try store.enforceSizeCap(maxBytes: Self.sizeCapBytes)
        } catch {
            NSLog("[SysVitals] History maintenance failed: %@", String(describing: error))
        }
    }

    // MARK: - Reads (used by the History window and Preferences)

    /// Runs `work` against the store on `historyQueue` — the same queue
    /// recording and maintenance use — and delivers the result on main.
    func query<T>(_ work: @escaping (HistoryStore) throws -> T,
                  completion: @escaping (Result<T, Error>) -> Void) {
        historyQueue.async { [weak self] in
            guard let store = self?.store else {
                DispatchQueue.main.async {
                    completion(.failure(HistoryStoreError.openFailed("history store unavailable")))
                }
                return
            }
            let result = Result { try work(store) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func clearHistory(completion: @escaping (Result<Void, Error>) -> Void) {
        historyQueue.async { [weak self] in
            guard let self else { return }
            // Drop the in-progress minute too, or it would reappear after clearing.
            self.aggregator = HistoryAggregator()
            let result = Result { try self.store?.clearAll() ?? () }
            DispatchQueue.main.async {
                completion(result)
                self.didChange.send()
            }
        }
    }

    func exportCSV(to url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        query({ try $0.exportCSV(to: url) }, completion: completion)
    }
}
