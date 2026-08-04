//
//  SparklineView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Minimal rolling-history mini chart (no axes/labels) shown under CPU and
//  Memory in the dropdown panel.
//

import SwiftUI
import Charts

struct SparklineView: View {
    let values: [Double]
    let color:  Color

    var body: some View {
        Chart(Array(values.enumerated()), id: \.offset) { point in
            LineMark(x: .value("Sample", point.offset), y: .value("Usage", point.element))
                .foregroundStyle(color)
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 1.5))

            AreaMark(x: .value("Sample", point.offset), y: .value("Usage", point.element))
                .foregroundStyle(color.opacity(0.12))
                .interpolationMethod(.catmullRom)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...100)
        .frame(height: 24)
    }
}

#Preview {
    SparklineView(values: (0..<60).map { _ in Double.random(in: 10...90) }, color: .blue)
        .frame(width: 240)
        .padding()
}
