//
//  HistoryView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Root content of the History window (see HistoryWindowController).
//
//  Layout: one filter row (metric · range) scoping everything below it, then
//  a row of summary tiles, the main chart, and — for CPU/Memory/Network —
//  peak periods beside a time-of-day heatmap. Wi-Fi shows a ranked per-network
//  list instead.
//
//  Data freshness: the window is reused across opens, so the model reloads
//  every time it's shown, every minute while it stays open, and whenever the
//  history is cleared. Reloads keep the previous render on screen (dimmed)
//  rather than flashing to empty.
//

import SwiftUI
import Combine
import CoreLocation

// MARK: - View Model

@MainActor
final class HistoryViewModel: ObservableObject {
    @Published var range: HistoryRange = .day { didSet { if range != oldValue { load() } } }
    @Published var tab: HistoryMetricTab = .cpu { didSet { if tab != oldValue { load() } } }
    @Published var heatmapShowsPeak = false

    @Published private(set) var hasAnyData: Bool? = nil   // nil = still checking
    @Published private(set) var recordingSince: Date? = nil
    @Published private(set) var isLoading = false
    @Published private(set) var wifiAuthorized = true

    /// Everything the current render is based on, replaced atomically so the
    /// chart never mixes one range's buckets with another range's bucket width.
    @Published private(set) var data = Loaded.empty

    struct Loaded {
        var tab: HistoryMetricTab
        var range: HistoryRange
        var window: ClosedRange<Date>
        var scalar: [ScalarBucket] = []
        var network: [NetworkBucket] = []
        var wifi: [WifiBucket] = []

        static let empty = Loaded(tab: .cpu, range: .day, window: Date().addingTimeInterval(-86_400)...Date())

        var bucketSeconds: Int64 { range.tier.bucketSeconds }
    }

    private let historyRecorder: HistoryRecorder
    private let locationManager = CLLocationManager()
    private var loadToken = 0
    private var refreshTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    init(historyRecorder: HistoryRecorder) {
        self.historyRecorder = historyRecorder
        historyRecorder.didChange
            .sink { [weak self] in self?.refresh() }
            .store(in: &cancellables)
        refresh()
    }

    /// Re-checks whether any history exists and reloads the current view.
    func refresh() {
        refreshWifiAuthorization()
        historyRecorder.query({ store -> (Bool, Int64?) in
            (try store.hasAnyData(), try store.earliestBucketStart())
        }) { [weak self] result in
            guard let self else { return }
            let (hasData, earliest) = (try? result.get()) ?? (false, nil)
            self.hasAnyData = hasData
            self.recordingSince = earliest.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        }
        load()
    }

    /// Reload once a minute while the window is visible — fine buckets close
    /// every minute, so that's as fresh as the data gets.
    func startAutoRefresh() {
        stopAutoRefresh()
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func stopAutoRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func refreshWifiAuthorization() {
        wifiAuthorized = locationManager.authorizationStatus == .authorizedAlways
    }

    func load() {
        loadToken += 1
        let token = loadToken
        let range = self.range
        let tab = self.tab
        let nowDate = Date()
        let now  = Int64(nowDate.timeIntervalSince1970)
        let from = now - range.lookbackSeconds
        let resolution = range.tier
        isLoading = true

        historyRecorder.query({ store -> Loaded in
            var loaded = Loaded(tab: tab, range: range,
                                window: Date(timeIntervalSince1970: TimeInterval(from))...nowDate)
            switch tab {
            case .cpu:
                loaded.scalar = try store.scalarSeries(.cpu, resolution: resolution, from: from, to: now + 1)
            case .gpu:
                loaded.scalar = try store.scalarSeries(.gpu, resolution: resolution, from: from, to: now + 1)
            case .memory:
                loaded.scalar = try store.scalarSeries(.memory, resolution: resolution, from: from, to: now + 1)
            case .network:
                loaded.network = try store.networkSeries(resolution: resolution, from: from, to: now + 1)
            case .wifi:
                loaded.wifi = try store.wifiSeries(resolution: resolution, from: from, to: now + 1)
            }
            return loaded
        }) { [weak self] result in
            guard let self, self.loadToken == token else { return }
            if case .success(let loaded) = result { self.data = loaded }
            self.isLoading = false
        }
    }
}

// MARK: - Root View

struct HistoryView: View {
    @ObservedObject var model: HistoryViewModel

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            if model.hasAnyData == false {
                emptyState
            } else {
                ScrollView {
                    content
                        .padding(20)
                        .opacity(model.isLoading ? 0.55 : 1)
                        .animation(.easeInOut(duration: 0.15), value: model.isLoading)
                }
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .background(Theme.pageBackground)
    }

    // MARK: Filter row

    private var filterBar: some View {
        HStack(spacing: 14) {
            Picker("Metric", selection: $model.tab) {
                ForEach(HistoryMetricTab.allCases) { t in Text(t.label).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 400)

            if let since = model.recordingSince {
                Text("Recording since \(since.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if model.isLoading {
                ProgressView().controlSize(.small)
            }

            Picker("Range", selection: $model.range) {
                ForEach(HistoryRange.allCases) { r in Text(r.label).tag(r) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let data = model.data
        VStack(alignment: .leading, spacing: 16) {
            switch data.tab {
            case .cpu, .gpu, .memory:
                scalarContent(data)
            case .network:
                networkContent(data)
            case .wifi:
                wifiContent(data)
            }
        }
    }

    private func scalarContent(_ data: HistoryViewModel.Loaded) -> some View {
        let color: Color = data.tab == .cpu ? Theme.cpu : data.tab == .gpu ? Theme.gpu : Theme.memory
        let label = data.tab.label
        let threshold = 80.0
        let summary = HistorySummary.scalar(data.scalar, bucketSeconds: data.bucketSeconds, threshold: threshold)

        return VStack(alignment: .leading, spacing: 16) {
            SummaryRow(tiles: [
                .init(label: "Average", value: summary.map { Format.percent($0.average) } ?? "—",
                      detail: "while recording"),
                .init(label: "Peak", value: summary.map { Format.percent($0.peak) } ?? "—",
                      detail: summary?.peakAt.map(Self.timestamp) ?? " "),
                .init(label: "At or above \(Int(threshold))%",
                      value: summary.map { Format.duration($0.secondsAbove) } ?? "—",
                      detail: "by \(Self.bucketPhrase(data)) average"),
                .init(label: "Recorded", value: summary.map { Format.duration($0.recordedSeconds) } ?? "—",
                      detail: "of \(Format.duration(data.range.lookbackSeconds)) in range"),
            ])

            ChartCard(title: "\(label) usage",
                      subtitle: Self.rangeSubtitle(data),
                      legend: []) {
                HistoryChartView(
                    series: [ChartSeries(id: data.tab.rawValue, label: label, color: color, buckets: data.scalar)],
                    bucketSeconds: data.bucketSeconds,
                    domain: data.window,
                    valueFormatter: Format.percent,
                    axisFormatter: Format.percent,
                    fixedScale: 0...100,
                    xAxisFormat: Self.axisFormat(data.range))
            }

            PeaksAndPattern(data: data, buckets: data.scalar, color: color,
                            valueFormatter: Format.percent, heatmapFormatter: Format.percent,
                            scaleMax: 100, thresholdFloor: 50, showsPeak: $model.heatmapShowsPeak)
        }
    }

    private func networkContent(_ data: HistoryViewModel.Loaded) -> some View {
        let now  = Int64(data.window.upperBound.timeIntervalSince1970)
        let down = HistorySummary.throughput(data.network, download: true, bucketSeconds: data.bucketSeconds, now: now)
        let up   = HistorySummary.throughput(data.network, download: false, bucketSeconds: data.bucketSeconds, now: now)
        let summary = HistorySummary.network(data.network, bucketSeconds: data.bucketSeconds)

        return VStack(alignment: .leading, spacing: 16) {
            SummaryRow(tiles: [
                .init(label: "Downloaded", value: summary.map { Format.bytes($0.bytesDown) } ?? "—",
                      detail: "in range", key: Theme.download),
                .init(label: "Uploaded", value: summary.map { Format.bytes($0.bytesUp) } ?? "—",
                      detail: "in range", key: Theme.upload),
                .init(label: "Fastest download", value: summary.map { Format.rate($0.peakDownBps) } ?? "—",
                      detail: summary?.peakDownAt.map(Self.timestamp) ?? " "),
                .init(label: "Fastest upload", value: summary.map { Format.rate($0.peakUpBps) } ?? "—",
                      detail: "over one refresh interval"),
            ])

            ChartCard(title: "Network throughput",
                      subtitle: "Average speed per \(Self.bucketPhrase(data)) window. Each direction has its own scale — upload is usually far smaller.",
                      legend: []) {
                VStack(alignment: .leading, spacing: 10) {
                    ChartRowLabel(title: "Download", color: Theme.download)
                    HistoryChartView(
                        series: [ChartSeries(id: "down", label: "Download", color: Theme.download,
                                             buckets: down, style: .volume)],
                        bucketSeconds: data.bucketSeconds, domain: data.window,
                        valueFormatter: Format.rate, axisFormatter: Format.axisRate,
                        fixedScale: nil, xAxisFormat: Self.axisFormat(data.range),
                        height: 170, showsXAxisLabels: false)
                    ChartRowLabel(title: "Upload", color: Theme.upload)
                        .padding(.top, 8)
                    HistoryChartView(
                        series: [ChartSeries(id: "up", label: "Upload", color: Theme.upload,
                                             buckets: up, style: .volume)],
                        bucketSeconds: data.bucketSeconds, domain: data.window,
                        valueFormatter: Format.rate, axisFormatter: Format.axisRate,
                        fixedScale: nil, xAxisFormat: Self.axisFormat(data.range),
                        height: 130)
                }
            }

            PeaksAndPattern(data: data, buckets: down, color: Theme.download,
                            valueFormatter: Format.rate, heatmapFormatter: Format.axisRate,
                            scaleMax: nil, thresholdFloor: 256 * 1_024, showsPeak: $model.heatmapShowsPeak)
        }
    }

    private func wifiContent(_ data: HistoryViewModel.Loaded) -> some View {
        let totals = HistorySummary.wifiTotals(data.wifi)
        let grand = totals.reduce(UInt64(0)) { $0 &+ $1.down &+ $1.up }
        return VStack(alignment: .leading, spacing: 16) {
            SummaryRow(tiles: [
                .init(label: "Networks used", value: "\(totals.count)", detail: "in range"),
                .init(label: "Total over Wi-Fi", value: totals.isEmpty ? "—" : Format.bytes(grand), detail: "download + upload"),
                .init(label: "Most used", value: totals.first?.ssid ?? "—",
                      detail: totals.first.map { Format.bytes($0.down + $0.up) } ?? " "),
            ])
            HistoryWifiView(totals: totals, authorized: model.wifiAuthorized)
                .card()
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("Collecting data")
                .font(.system(size: 17, weight: .semibold))
            Text("SysVitals records CPU, GPU, memory, network, and Wi-Fi history in the background, once a minute. The first points appear here within a couple of minutes.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Helpers

    private static func bucketPhrase(_ data: HistoryViewModel.Loaded) -> String {
        data.range.tier == .fine ? "minute" : "15-minute"
    }

    private static func rangeSubtitle(_ data: HistoryViewModel.Loaded) -> String {
        data.range.tier == .fine
            ? "Line: average per minute. Shaded: up to each minute's peak."
            : "Line: average per 15 minutes. Shaded: up to the peak within each 15 minutes."
    }

    private static func axisFormat(_ range: HistoryRange) -> Date.FormatStyle {
        switch range {
        case .day:   return .dateTime.hour()
        case .week:  return .dateTime.weekday(.abbreviated).day()
        case .month: return .dateTime.month(.abbreviated).day()
        }
    }

    private static func timestamp(_ epoch: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(epoch))
            .formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}

// MARK: - Building blocks

private struct SummaryTile {
    let label: String
    let value: String
    let detail: String
    var key: Color? = nil
}

private struct SummaryRow: View {
    let tiles: [SummaryTile]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if let key = tile.key { LineKey(color: key) }
                        Text(tile.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(tile.value)
                        .font(.system(size: 21, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(tile.detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(padding: 14)
            }
        }
    }
}

/// Peak list beside the time-of-day heatmap. The heatmap needs at least a
/// week to show a weekly pattern, so the 24-hour range shows the peak list
/// alone, full width.
private struct PeaksAndPattern: View {
    let data: HistoryViewModel.Loaded
    let buckets: [ScalarBucket]
    let color: Color
    let valueFormatter: (Double) -> String
    let heatmapFormatter: (Double) -> String
    let scaleMax: Double?
    let thresholdFloor: Double
    @Binding var showsPeak: Bool

    var body: some View {
        let peaks = HistoryPeakListView(buckets: buckets, bucketSeconds: data.bucketSeconds, color: color,
                                        valueFormatter: valueFormatter, scaleMax: scaleMax,
                                        thresholdFloor: thresholdFloor)
            .card()
        if data.range == .day {
            peaks
        } else {
            HStack(alignment: .top, spacing: 16) {
                peaks.frame(width: 380)
                HistoryHeatmapView(buckets: buckets, color: color, valueFormatter: heatmapFormatter,
                                   showsPeak: $showsPeak)
                    .card()
            }
        }
    }
}

private struct ChartRowLabel: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            LineKey(color: color)
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}

private struct ChartCard<Content: View>: View {
    let title: String
    let subtitle: String
    let legend: [(String, Color)]
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 14) {
                    ForEach(Array(legend.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 5) {
                            LineKey(color: item.1)
                            Text(item.0).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            content()
        }
        .card()
    }
}
