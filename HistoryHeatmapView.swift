//
//  HistoryHeatmapView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  7×24 weekday × hour-of-day heatmap ("my machine spikes weekdays
//  9–11am"). Grouping is done against the local Calendar at render time —
//  see HeatmapGrouping — so DST/timezone changes never distort the grid.
//
//  Encoding: one hue, light → dark (more is darker), scaled from 0 to the
//  busiest cell in range, with a legend showing what the ends mean. Hours
//  with no recorded data are drawn as empty outlines, distinct from "low".
//  Rows start on the locale's first weekday.
//

import SwiftUI

struct HistoryHeatmapView: View {
    let buckets: [ScalarBucket]
    let color: Color
    let valueFormatter: (Double) -> String
    @Binding var showsPeak: Bool

    @State private var hovered: HeatmapCell?

    private let cells: [Int: HeatmapCell]   // key = weekday * 100 + hour
    private let maxValueAvg: Double
    private let maxValuePeak: Double

    init(buckets: [ScalarBucket], color: Color, valueFormatter: @escaping (Double) -> String,
         showsPeak: Binding<Bool>) {
        self.buckets = buckets
        self.color = color
        self.valueFormatter = valueFormatter
        self._showsPeak = showsPeak
        let list = HeatmapGrouping.heatmap(from: buckets, calendar: .current)
        self.cells = Dictionary(uniqueKeysWithValues: list.map { ($0.weekday * 100 + $0.hour, $0) })
        self.maxValueAvg = list.map(\.avg).max() ?? 0
        self.maxValuePeak = list.map(\.peak).max() ?? 0
    }

    private var maxValue: Double { showsPeak ? maxValuePeak : maxValueAvg }

    private static var orderedWeekdays: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    private static let weekdaySymbols = Calendar.current.shortWeekdaySymbols
    private static let fullWeekdaySymbols = Calendar.current.weekdaySymbols

    private static func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date()) ?? Date()
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("j")
        return f.string(from: date)
    }

    private static let labeledHours = [0, 6, 12, 18]
    private static let hourLabels: [Int: String] = Dictionary(uniqueKeysWithValues: labeledHours.map { ($0, hourLabel($0)) })

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Time of day").font(.system(size: 13, weight: .semibold))
                    Text("Each square is one hour of the week, averaged over the range.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Show", selection: $showsPeak) {
                    Text("Average").tag(false)
                    Text("Peak").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }

            if cells.isEmpty {
                Text("Not enough data yet for a time-of-day pattern.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                grid
                footer
            }
        }
    }

    private static let labelWidth: CGFloat = 32
    private static let spacing: CGFloat = 2
    private static let rowHeight: CGFloat = 18

    /// Laid out from the measured width (not a Grid) so the 24 columns always
    /// divide the card exactly and hour labels sit under their columns.
    private var grid: some View {
        GeometryReader { geo in
            let columnWidth = max((geo.size.width - Self.labelWidth - 23 * Self.spacing) / 24, 4)
            VStack(alignment: .leading, spacing: Self.spacing) {
                ForEach(Self.orderedWeekdays, id: \.self) { weekday in
                    HStack(spacing: Self.spacing) {
                        Text(Self.weekdaySymbols[weekday - 1])
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.labelWidth, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            cellView(weekday: weekday, hour: hour)
                                .frame(width: columnWidth, height: Self.rowHeight)
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    ForEach(Self.labeledHours, id: \.self) { hour in
                        Text(Self.hourLabels[hour] ?? "")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .offset(x: Self.labelWidth + Self.spacing + CGFloat(hour) * (columnWidth + Self.spacing))
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(height: 7 * Self.rowHeight + 6 * Self.spacing + 18)
    }

    private func cellView(weekday: Int, hour: Int) -> some View {
        let cell = cells[weekday * 100 + hour]
        let isHovered = hovered.map { $0.weekday == weekday && $0.hour == hour } ?? false
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(fill(for: cell))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(cell == nil ? Color.primary.opacity(0.08) : Color.primary.opacity(isHovered ? 0.6 : 0),
                              lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hovered = cell ?? HeatmapCell(weekday: weekday, hour: hour, avg: 0, peak: 0, sampleCount: 0) }
                else if isHovered { hovered = nil }
            }
    }

    private func fill(for cell: HeatmapCell?) -> Color {
        guard let cell, cell.sampleCount > 0 else { return .clear }
        let value = showsPeak ? cell.peak : cell.avg
        let t = maxValue > 0 ? min(max(value / maxValue, 0), 1) : 0
        return color.opacity(0.08 + 0.92 * t)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let hovered {
                Text(readout(hovered))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Text("Hover a square for details")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            HStack(spacing: 6) {
                Text(valueFormatter(0)).font(.system(size: 10)).foregroundStyle(.secondary)
                LinearGradient(colors: [color.opacity(0.08), color], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 90, height: 8)
                    .clipShape(Capsule())
                Text(valueFormatter(maxValue)).font(.system(size: 10)).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private func readout(_ cell: HeatmapCell) -> String {
        let day = Self.fullWeekdaySymbols[cell.weekday - 1]
        let hours = "\(Self.hourLabel(cell.hour))–\(Self.hourLabel((cell.hour + 1) % 24))"
        guard cell.sampleCount > 0 else { return "\(day) \(hours) · no data" }
        return "\(day) \(hours) · avg \(valueFormatter(cell.avg)) · peak \(valueFormatter(cell.peak))"
    }
}
