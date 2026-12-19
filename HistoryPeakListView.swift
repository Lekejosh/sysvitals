//
//  HistoryPeakListView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  The busiest windows in the selected range — adjacent over-threshold
//  buckets are merged into one window (see PeakAnalysis) rather than listing
//  ten consecutive minutes of the same spike. Each row: when, how long, and
//  the peak value as a figure plus a short meter for comparing rows.
//

import SwiftUI

struct HistoryPeakListView: View {
    let buckets: [ScalarBucket]
    let bucketSeconds: Int64
    let color: Color
    let valueFormatter: (Double) -> String
    /// Value the meters are scaled against (100 for percentages); nil uses the largest peak.
    let scaleMax: Double?
    /// Lowest value that can count as a peak, so idle machines don't report noise.
    let thresholdFloor: Double

    private let threshold: Double
    private let windows: [PeakWindow]

    init(buckets: [ScalarBucket], bucketSeconds: Int64, color: Color,
         valueFormatter: @escaping (Double) -> String, scaleMax: Double?, thresholdFloor: Double) {
        self.buckets = buckets
        self.bucketSeconds = bucketSeconds
        self.color = color
        self.valueFormatter = valueFormatter
        self.scaleMax = scaleMax
        self.thresholdFloor = thresholdFloor
        let threshold = PeakAnalysis.adaptiveThreshold(buckets, floor: thresholdFloor)
        self.threshold = threshold
        self.windows = PeakAnalysis.peakWindows(from: buckets, bucketSeconds: bucketSeconds,
                                                threshold: threshold, limit: 8)
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEE d MMM"); return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("jj:mm"); return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Peak periods").font(.system(size: 13, weight: .semibold))
                Text("Busiest stretches, where the peak reached \(valueFormatter(threshold)) or more.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if windows.isEmpty {
                Text(buckets.isEmpty ? "No data in this range yet." : "Nothing stood out — no stretch reached \(valueFormatter(threshold)).")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                let scale = scaleMax ?? (windows.map(\.peakValue).max() ?? 1)
                VStack(spacing: 0) {
                    ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                        row(window, scale: scale)
                        if index < windows.count - 1 { Divider() }
                    }
                }
            }
        }
    }

    private func row(_ w: PeakWindow, scale: Double) -> some View {
        let start = Date(timeIntervalSince1970: TimeInterval(w.startBucket))
        let end = start.addingTimeInterval(TimeInterval(w.durationSeconds))
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(Self.timeFormatter.string(from: start))–\(Self.timeFormatter.string(from: end))")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                Text("\(Self.dayFormatter.string(from: start)) · \(Format.duration(w.durationSeconds)) · avg \(valueFormatter(w.avgValue))")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            MeterBar(fraction: scale > 0 ? w.peakValue / scale : 0, color: color, height: 5)
                .frame(width: 48)
            Text(valueFormatter(w.peakValue))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.vertical, 7)
    }
}
