//
//  SparklineView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  The menu bar panel's mini charts: one metric over the last ~2 minutes,
//  no axes or labels (the tile around it carries the numbers).
//
//   - Percentages use a fixed 0–100% scale so 5% looks like 5%; throughput
//     scales to its own recent maximum, with a floor so an idle link reads as
//     flat rather than as amplified noise.
//   - Fills in from the right edge like a strip chart: a 1.75pt line over a
//     soft wash, with a ringed end-dot marking "now".
//
//  Drawn with plain Paths rather than Swift Charts on purpose: these redraw
//  on every refresh tick while the panel is open, and Charts' layout
//  machinery made the open panel cost ~40% CPU. A Path of 60 points is cheap.
//

import SwiftUI

struct SparklineView: View {
    enum Scale {
        case percent
        /// 0 … the largest value shown, but never less than `floor`.
        case auto(floor: Double)
    }

    let values: [Double]
    let color: Color
    var scale: Scale = .percent
    var capacity: Int = SystemMonitor.historyCapacity
    var height: CGFloat = 34

    /// Points normalized to 0…1 on both axes (x: position in the window, y: value / top).
    static func normalizedPoints(_ values: [Double], capacity: Int, scale: Scale) -> [CGPoint] {
        let shown = Array(values.suffix(capacity))
        guard !shown.isEmpty, capacity > 1 else { return [] }
        let top: Double
        switch scale {
        case .percent:         top = 100
        case .auto(let floor): top = max(shown.max() ?? 0, floor) * 1.05
        }
        let offset = capacity - shown.count
        return shown.enumerated().map { i, v in
            CGPoint(x: CGFloat(offset + i) / CGFloat(capacity - 1),
                    y: CGFloat(min(max(v, 0), top) / top))
        }
    }

    var body: some View {
        let points = Self.normalizedPoints(values, capacity: capacity, scale: scale)
        GeometryReader { geo in
            // Inset so the end-dot and a line at 100% aren't clipped.
            let plot = CGRect(x: 0, y: 4, width: max(geo.size.width - 4, 1), height: max(geo.size.height - 5, 1))
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: geo.size.width, height: 1)
                    .offset(y: geo.size.height - 1)

                SparkShape(points: points, plot: plot, closed: true)
                    .fill(LinearGradient(colors: [color.opacity(0.22), color.opacity(0.02)],
                                         startPoint: .top, endPoint: .bottom))
                SparkShape(points: points, plot: plot, closed: false)
                    .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                if let last = points.last {
                    Circle()
                        .fill(color)
                        .frame(width: 6, height: 6)
                        .padding(2)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                        .position(SparkShape.map(last, in: plot))
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// The sparkline as a line (open) or as the area under it (closed).
private struct SparkShape: Shape {
    let points: [CGPoint]
    let plot: CGRect
    let closed: Bool

    static func map(_ p: CGPoint, in plot: CGRect) -> CGPoint {
        CGPoint(x: plot.minX + p.x * plot.width, y: plot.maxY - p.y * plot.height)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        let mapped = points.map { Self.map($0, in: plot) }
        // addLine per point — Path.addLines would start a new subpath and
        // detach the fill from its baseline.
        if closed {
            path.move(to: CGPoint(x: mapped[0].x, y: plot.maxY))
            for p in mapped { path.addLine(to: p) }
            path.addLine(to: CGPoint(x: mapped[mapped.count - 1].x, y: plot.maxY))
            path.closeSubpath()
        } else {
            path.move(to: Self.map(first, in: plot))
            for p in mapped.dropFirst() { path.addLine(to: p) }
        }
        return path
    }
}

#if DEBUG
struct SparklineView_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: 16) {
            SparklineView(values: (0..<40).map { _ in Double.random(in: 10...60) }, color: Theme.cpu)
            SparklineView(values: (0..<60).map { _ in Double.random(in: 0...2_000_000) },
                          color: Theme.download, scale: .auto(floor: 10 * 1_024))
        }
        .frame(width: 260)
        .padding()
    }
}
#endif
