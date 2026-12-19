//
//  HistoryChartView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Time-series chart shared by the CPU, Memory, and Network tabs of the
//  History window.
//
//   - Each series is a 2pt line at the bucket average with a soft band
//     reaching up to the bucket's peak, so a spike stays visible even after a
//     30-day range is folded to fit the chart's width.
//   - Runs break at real gaps (machine asleep / app not running), and the
//     gap itself is shaded, so "no data" never looks like "0%".
//   - Throughput charts (`style: .volume`) drop the peak band and fill the
//     area under the average instead: bursts are short and would otherwise
//     set the scale and flatten the average to nothing. Peaks for those stay
//     in the tooltip, the stat tiles, and the peak list.
//   - Hover snaps a hairline crosshair to the nearest bucket and shows one
//     tooltip with every series' average and peak. The hover layer is its
//     own view, so moving the pointer never re-renders the chart itself.
//

import SwiftUI
import Charts

struct ChartSeries: Identifiable {
    enum Style {
        /// Average line + band up to each bucket's peak (CPU, Memory).
        case range
        /// Average line with a soft fill down to zero; scale fits the averages (throughput).
        case volume
    }

    let id: String
    let label: String
    let color: Color
    let buckets: [ScalarBucket]
    var style: Style = .range
}

struct HistoryChartView: View {
    let series: [ChartSeries]
    let bucketSeconds: Int64
    let domain: ClosedRange<Date>
    let valueFormatter: (Double) -> String
    let axisFormatter: (Double) -> String
    /// Fixed value scale (0...100 for percentages); nil derives a rounded
    /// scale from the data.
    let fixedScale: ClosedRange<Double>?
    let xAxisFormat: Date.FormatStyle
    var height: CGFloat = 240
    var showsXAxisLabels: Bool = true

    private static let targetColumns = 320

    private let runs: [String: [[DisplayPoint]]]
    /// Width of one plotted column — a source bucket, or several folded together.
    private let columnSeconds: Int64
    private let gaps: [(start: Date, end: Date)]
    private let yDomain: ClosedRange<Double>
    private let yTicks: [Double]

    init(series: [ChartSeries], bucketSeconds: Int64, domain: ClosedRange<Date>,
         valueFormatter: @escaping (Double) -> String,
         axisFormatter: @escaping (Double) -> String,
         fixedScale: ClosedRange<Double>?, xAxisFormat: Date.FormatStyle, height: CGFloat = 240,
         showsXAxisLabels: Bool = true) {
        self.series = series
        self.bucketSeconds = bucketSeconds
        self.domain = domain
        self.valueFormatter = valueFormatter
        self.axisFormatter = axisFormatter
        self.fixedScale = fixedScale
        self.xAxisFormat = xAxisFormat
        self.height = height
        self.showsXAxisLabels = showsXAxisLabels

        let span = max(Int64(domain.upperBound.timeIntervalSince(domain.lowerBound)), bucketSeconds)
        let columnBudget = max(Int(span / bucketSeconds), 1)
        let columns = min(Self.targetColumns, columnBudget)
        let rawColumn = max(span / Int64(columns), bucketSeconds)
        self.columnSeconds = ((rawColumn + bucketSeconds - 1) / bucketSeconds) * bucketSeconds
        var runs: [String: [[DisplayPoint]]] = [:]
        for s in series {
            runs[s.id] = Self.buildRuns(from: s.buckets, bucketSeconds: bucketSeconds, targetColumns: columns,
                                        totalSpan: span)
        }
        self.runs = runs
        self.gaps = Self.gaps(in: series.flatMap { $0.buckets.map(\.bucketStart) },
                              bucketSeconds: bucketSeconds, domain: domain)

        if let fixedScale {
            self.yDomain = fixedScale
            self.yTicks = stride(from: fixedScale.lowerBound, through: fixedScale.upperBound,
                                 by: (fixedScale.upperBound - fixedScale.lowerBound) / 4).map { $0 }
        } else {
            // Fit what's drawn: the band's peaks for range series, the
            // averages for volume series.
            let extent = series.flatMap { s in s.buckets.map { s.style == .range ? $0.max : $0.avg } }.max() ?? 0
            let top = ChartScale.niceCeiling(extent)
            self.yDomain = 0...top
            self.yTicks = [0, top / 2, top]
        }
    }

    var body: some View {
        Chart {
            gapMarks
            ForEach(series) { s in
                seriesMarks(s)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.gridline.opacity(0.6))
                if showsXAxisLabels {
                    AxisValueLabel(format: xAxisFormat)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: yTicks) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.gridline)
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        // Fixed width so stacked charts' plot areas line up.
                        Text(axisFormatter(v))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .frame(width: 58, alignment: .trailing)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            ChartHoverLayer(proxy: proxy, series: series, runs: runs,
                            columnSeconds: columnSeconds,
                            valueFormatter: valueFormatter)
        }
        .frame(height: height)
        .accessibilityLabel(series.map(\.label).joined(separator: " and ") + " over time")
    }

    // MARK: - Marks

    @ChartContentBuilder
    private var gapMarks: some ChartContent {
        ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
            RectangleMark(xStart: .value("Gap start", gap.start), xEnd: .value("Gap end", gap.end))
                .foregroundStyle(Theme.gapFill)
        }
    }

    @ChartContentBuilder
    private func seriesMarks(_ s: ChartSeries) -> some ChartContent {
        ForEach(Array((runs[s.id] ?? []).enumerated()), id: \.offset) { runIndex, run in
            runMarks(s, runIndex: runIndex, run: run)
        }
    }

    @ChartContentBuilder
    private func runMarks(_ s: ChartSeries, runIndex: Int, run: [DisplayPoint]) -> some ChartContent {
        ForEach(run, id: \.bucketStart) { p in
            pointMarks(s, runIndex: runIndex, point: p)
        }
        if run.count == 1, let only = run.first {
            PointMark(x: .value("Time", Self.date(only.bucketStart)),
                      y: .value(s.label, only.avg))
                .foregroundStyle(s.color)
                .symbolSize(18)
        }
    }

    @ChartContentBuilder
    private func pointMarks(_ s: ChartSeries, runIndex: Int, point p: DisplayPoint) -> some ChartContent {
        let date = Self.date(p.bucketStart)
        AreaMark(x: .value("Time", date),
                 yStart: .value("Low", s.style == .range ? p.avg : 0),
                 yEnd: .value("High", s.style == .range ? p.max : p.avg),
                 series: .value("Band", "\(s.id)-band-\(runIndex)"))
            .foregroundStyle(s.color.opacity(s.style == .range ? 0.13 : 0.11))
            .interpolationMethod(.monotone)
        LineMark(x: .value("Time", date),
                 y: .value(s.label, p.avg),
                 series: .value("Line", "\(s.id)-line-\(runIndex)"))
            .foregroundStyle(s.color)
            .interpolationMethod(.monotone)
            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private static func date(_ epoch: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(epoch))
    }

    // MARK: - Data preparation (pure)

    /// Splits `buckets` into contiguous runs wherever consecutive bucket
    /// starts are more than one bucket-width apart (a real gap), then
    /// downsamples each run independently — columns are allocated in
    /// proportion to the run's share of the overall time span, so a peak on
    /// one side of a gap never bleeds into a column on the other side.
    static func buildRuns(from buckets: [ScalarBucket], bucketSeconds: Int64, targetColumns: Int,
                          totalSpan: Int64? = nil) -> [[DisplayPoint]] {
        guard !buckets.isEmpty else { return [] }
        let sorted = buckets.sorted { $0.bucketStart < $1.bucketStart }

        var runs: [[ScalarBucket]] = [[sorted[0]]]
        for b in sorted.dropFirst() {
            if b.bucketStart - runs[runs.count - 1].last!.bucketStart > bucketSeconds {
                runs.append([b])
            } else {
                runs[runs.count - 1].append(b)
            }
        }

        let span = Swift.max(totalSpan ?? (sorted.last!.bucketStart - sorted.first!.bucketStart), 1)
        return runs.map { run in
            let runSpan = Swift.max(run.last!.bucketStart - run.first!.bucketStart, bucketSeconds)
            let cols = Swift.max(Int(Double(targetColumns) * Double(runSpan) / Double(span)), 1)
            return DisplayDownsampler.downsample(run, targetColumns: cols, alignTo: bucketSeconds)
        }
    }

    /// Time ranges inside `domain` with no recorded bucket, longer than two
    /// bucket widths (shorter ones are just the still-open current bucket or
    /// a single missed write and would only add noise).
    static func gaps(in starts: [Int64], bucketSeconds: Int64,
                     domain: ClosedRange<Date>) -> [(start: Date, end: Date)] {
        let lower = Int64(domain.lowerBound.timeIntervalSince1970)
        let upper = Int64(domain.upperBound.timeIntervalSince1970)
        let sorted = Array(Set(starts.filter { $0 + bucketSeconds > lower && $0 < upper })).sorted()
        let minimum = bucketSeconds * 2

        var result: [(Int64, Int64)] = []
        var cursor = lower
        for start in sorted {
            if start - cursor > minimum { result.append((cursor, start)) }
            cursor = Swift.max(cursor, start + bucketSeconds)
        }
        if upper - cursor > minimum { result.append((cursor, upper)) }
        return result.map { (Date(timeIntervalSince1970: TimeInterval($0.0)),
                             Date(timeIntervalSince1970: TimeInterval($0.1))) }
    }
}

// MARK: - Scale helpers

enum ChartScale {
    /// Rounds `value` up to a clean axis maximum: 1, 2, 2.5 or 5 × a power of
    /// ten within the value's binary unit (so throughput axes read
    /// "5 MB/s", "500 KB/s"), rolling "1000 KB/s" over to "1 MB/s". Never returns 0.
    static func niceCeiling(_ value: Double) -> Double {
        guard value > 0 else { return 1_024 }
        var unit = 1.0
        while value / unit >= 1_024 { unit *= 1_024 }
        let scaled = value / unit
        let magnitude = pow(10, floor(log10(scaled)))
        let normalized = scaled / magnitude
        let step: Double
        switch normalized {
        case ...1:   step = 1
        case ...2:   step = 2
        case ...2.5: step = 2.5
        case ...5:   step = 5
        default:     step = 10
        }
        let ceiling = step * magnitude
        // 1000 of a unit reads worse than 1 of the next one up.
        if ceiling >= 1_000 { return unit * 1_024 }
        return ceiling * unit
    }
}

// MARK: - Hover

/// Pre-positions the hover crosshair at a fraction of the plot width, so
/// previews and snapshot renders can show the tooltip without a pointer.
private struct ChartHoverPreviewKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var chartHoverPreview: CGFloat? {
        get { self[ChartHoverPreviewKey.self] }
        set { self[ChartHoverPreviewKey.self] = newValue }
    }
}

private struct ChartHoverLayer: View {
    let proxy: ChartProxy
    let series: [ChartSeries]
    let runs: [String: [[DisplayPoint]]]
    let columnSeconds: Int64
    let valueFormatter: (Double) -> String

    @State private var hoverX: CGFloat?
    @Environment(\.chartHoverPreview) private var hoverPreview

    private static let tooltipWidth: CGFloat = 210

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return f
    }()
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("jj:mm")
        return f
    }()

    /// "Tue, Dec 15 · 8:30–9:15 AM" — the span the hovered column covers.
    private func spanLabel(_ start: Date) -> String {
        let end = start.addingTimeInterval(TimeInterval(columnSeconds))
        return "\(Self.dayFormatter.string(from: start)) · \(Self.clockFormatter.string(from: start))–\(Self.clockFormatter.string(from: end))"
    }

    private struct Hit {
        let date: Date
        let rows: [(series: ChartSeries, point: DisplayPoint?)]
    }

    var body: some View {
        GeometryReader { geo in
            let plot = proxy.plotFrame.map { geo[$0] } ?? .zero
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .frame(width: plot.width, height: plot.height)
                    .offset(x: plot.minX, y: plot.minY)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): hoverX = location.x
                        case .ended:                hoverX = nil
                        }
                    }
                    .onAppear {
                        if let hoverPreview { hoverX = plot.width * hoverPreview }
                    }

                if let hoverX, let hit = hit(atPlotX: hoverX) {
                    let x = (proxy.position(forX: hit.date) ?? hoverX) + plot.minX
                    Rectangle()
                        .fill(Color.secondary.opacity(0.55))
                        .frame(width: 1, height: plot.height)
                        .offset(x: x - 0.5, y: plot.minY)
                        .allowsHitTesting(false)

                    ForEach(Array(hit.rows.enumerated()), id: \.offset) { _, row in
                        if let p = row.point, let y = proxy.position(forY: p.avg) {
                            Circle()
                                .fill(row.series.color)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().strokeBorder(Theme.cardFill, lineWidth: 2))
                                .frame(width: 12, height: 12)
                                .background(Circle().fill(Theme.cardFill))
                                .offset(x: x - 6, y: plot.minY + y - 6)
                                .allowsHitTesting(false)
                        }
                    }

                    tooltip(hit)
                        .frame(width: Self.tooltipWidth, alignment: .leading)
                        .offset(x: x > plot.midX ? x - Self.tooltipWidth - 12 : x + 12,
                                y: plot.minY + 6)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func hit(atPlotX x: CGFloat) -> Hit? {
        guard let date: Date = proxy.value(atX: x) else { return nil }
        let epoch = Int64(date.timeIntervalSince1970)
        let tolerance = Double(columnSeconds) * 1.01

        var nearestOverall: Int64?
        let rows: [(series: ChartSeries, point: DisplayPoint?)] = series.map { s in
            let nearest = (runs[s.id] ?? []).joined().min {
                abs($0.bucketStart - epoch) < abs($1.bucketStart - epoch)
            }
            guard let nearest, Double(abs(nearest.bucketStart - epoch)) <= tolerance else { return (s, nil) }
            if nearestOverall.map({ abs(nearest.bucketStart - epoch) < abs($0 - epoch) }) ?? true {
                nearestOverall = nearest.bucketStart
            }
            return (s, nearest)
        }
        let snapped = nearestOverall.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? date
        return Hit(date: snapped, rows: rows)
    }

    private func tooltip(_ hit: Hit) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(spanLabel(hit.date))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if hit.rows.allSatisfy({ $0.point == nil }) {
                Text("No data recorded")
                    .font(.system(size: 11.5, weight: .medium))
                Text("The Mac was asleep or SysVitals wasn't running.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(hit.rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 6) {
                        LineKey(color: row.series.color)
                            .padding(.top, 7)
                        if let p = row.point {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(valueFormatter(p.avg))
                                    .font(.system(size: 13, weight: .semibold))
                                    .monospacedDigit()
                                + Text("  average")
                                    .font(.system(size: 10.5))
                                    .foregroundColor(.secondary)
                                Text("peak \(valueFormatter(p.max))")
                                    .font(.system(size: 10.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("\(row.series.label): no data")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.regularMaterial)
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Theme.cardStroke, lineWidth: 1))
    }
}
