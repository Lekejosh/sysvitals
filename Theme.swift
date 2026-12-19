//
//  Theme.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Design tokens shared by every SysVitals surface — the menu bar panel,
//  the History window, and Preferences — plus the value formatters they use.
//
//  Color rules (so the app reads as one system):
//   - Each metric owns one series color everywhere it appears. Colors that share
//     a chart (Download/Upload) or sit side by side (CPU/GPU/Memory) were
//     checked for color-blind separation and contrast in both light and dark
//     mode. Amber (GPU) is close to the warning status color, so status always
//     carries an icon + label and never relies on hue.
//   - Status colors are reserved for state (temperature, a nearly full disk)
//     and always appear with an icon and a text label, never color alone.
//   - Text never wears a series color — values and labels use the system's
//     primary/secondary inks; a colored dot or line beside them carries identity.
//

import SwiftUI
import AppKit

enum Theme {

    // MARK: - Series (one color per metric, light/dark steps of the same hue)

    static let cpu      = dynamic(light: 0x257DE0, dark: 0x338CED)   // blue
    static let gpu      = dynamic(light: 0xF2A600, dark: 0xD28E05)   // amber
    static let memory   = dynamic(light: 0x00B894, dark: 0x00A888)   // aqua
    static let download = dynamic(light: 0x6A4CE2, dark: 0x9887EF)   // violet
    static let upload   = dynamic(light: 0xF47230, dark: 0xE76624)   // orange

    // MARK: - Status (reserved; always paired with an icon + label)

    static let good     = Color(hex: 0x0AAC23)
    static let warning  = Color(hex: 0xFBB315)
    static let serious  = Color(hex: 0xF18A59)
    static let critical = Color(hex: 0xDC3C3D)

    // MARK: - Chart chrome

    /// Hairline gridlines — one step off the surface, solid, recessive.
    static let gridline = dynamic(light: 0xE7E7E7, dark: 0x3A3A3C)
    /// Zero line / axis baseline.
    static let baseline = dynamic(light: 0xC2C2C2, dark: 0x545456)
    /// Wash behind time ranges with no data (machine asleep / app not running).
    static let gapFill  = Color(nsColor: NSColor(name: nil) { appearance in
        isDark(appearance) ? NSColor(white: 1, alpha: 0.075) : NSColor(white: 0, alpha: 0.045)
    })

    // MARK: - Surfaces

    /// History window page background.
    static let pageBackground = dynamic(light: 0xF3F3F5, dark: 0x1C1C1E)
    /// Opaque card surface used in the History window (charts render on this).
    static let cardFill       = dynamic(light: 0xFFFFFF, dark: 0x2A2A2C)
    /// Hairline ring around cards.
    static let cardStroke     = Color.primary.opacity(0.08)
    /// Translucent tile fill for the menu bar panel, which sits on a vibrant material.
    static let tileFill       = Color.primary.opacity(0.055)

    // MARK: - Helpers

    /// A color that resolves to `light` or `dark` with the effective appearance.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: isDark(appearance) ? dark : light)
        })
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            .map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
    }

    /// Color for a usage meter: the metric's own tint until it crosses the
    /// warning/critical levels, which switch it to the reserved status colors.
    static func meterColor(percent: Double, tint: Color) -> Color {
        switch percent {
        case 95...:   return critical
        case 85..<95: return warning
        default:      return tint
        }
    }
}

// MARK: - Thermal status

extension ProcessInfo.ThermalState {
    /// Label + SF Symbol + status color — the three always travel together.
    var statusLabel: String {
        switch self {
        case .nominal:    return "Normal"
        case .fair:       return "Warm"
        case .serious:    return "Hot"
        case .critical:   return "Critical"
        @unknown default: return "Unknown"
        }
    }

    var statusSymbol: String {
        switch self {
        case .nominal:    return "checkmark.circle.fill"
        case .fair:       return "exclamationmark.circle.fill"
        case .serious:    return "exclamationmark.triangle.fill"
        case .critical:   return "flame.fill"
        @unknown default: return "questionmark.circle.fill"
        }
    }

    var statusColor: Color {
        switch self {
        case .nominal:    return Theme.good
        case .fair:       return Theme.warning
        case .serious:    return Theme.serious
        case .critical:   return Theme.critical
        @unknown default: return .secondary
        }
    }
}

extension MemoryPressure {
    var statusColor: Color {
        switch self {
        case .normal:   return Theme.good
        case .elevated: return Theme.warning
        case .critical: return Theme.critical
        }
    }
}

// MARK: - Card styling

struct CardBackground: ViewModifier {
    var padding: CGFloat = 16
    var fill: Color = Theme.cardFill
    var cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.cardStroke, lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = 16, fill: Color = Theme.cardFill, cornerRadius: CGFloat = 12) -> some View {
        modifier(CardBackground(padding: padding, fill: fill, cornerRadius: cornerRadius))
    }
}

/// A short stroke of a series color — the legend/tooltip key for line marks.
struct LineKey: View {
    let color: Color
    var body: some View {
        Capsule().fill(color).frame(width: 12, height: 3)
    }
}

// MARK: - Formatting

enum Format {
    /// "23%"
    static func percent(_ value: Double) -> String {
        String(format: "%.0f%%", value)
    }

    /// Data amounts, binary units: "512 KB", "1.5 MB", "3.24 GB".
    static func bytes(_ bytes: UInt64) -> String {
        SystemMonitor.formatBytes(bytes)
    }

    /// Throughput: "2.0 KB/s", "5.00 MB/s", "1.20 GB/s".
    static func rate(_ bytesPerSecond: Double) -> String {
        SystemMonitor.fmtBps(bytesPerSecond)
    }

    /// Compact throughput for the menu bar (no inner space): "9.0KB/s".
    static func menuBarRate(_ bytesPerSecond: Double) -> String {
        rate(bytesPerSecond).replacingOccurrences(of: " ", with: "")
    }

    /// Axis tick labels for throughput: clean round numbers, short units.
    static func axisRate(_ bytesPerSecond: Double) -> String {
        let v = abs(bytesPerSecond)
        if v < 1 { return "0" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s"]
        var scaled = v
        var unit = 0
        while scaled >= 1_024, unit < units.count - 1 { scaled /= 1_024; unit += 1 }
        let number = scaled >= 10 || scaled == scaled.rounded()
            ? String(format: "%.0f", scaled) : String(format: "%.1f", scaled)
        return "\(number) \(units[unit])"
    }

    /// "2h 15m", "45m", "3d 4h".
    static func duration(_ seconds: Int64) -> String {
        let minutes = max(seconds, 0) / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 48 {
            let m = minutes % 60
            return m > 0 ? "\(hours)h \(m)m" : "\(hours)h"
        }
        let days = hours / 24
        let h = hours % 24
        return h > 0 ? "\(days)d \(h)h" : "\(days)d"
    }

    /// "2,320 rpm"
    static func rpm(_ value: Double) -> String {
        value.rounded().formatted(.number.precision(.fractionLength(0))) + " rpm"
    }

    /// "11.5 W" / "96 W"
    static func watts(_ value: Double) -> String {
        abs(value) >= 100 || abs(value) == abs(value).rounded()
            ? String(format: "%.0f W", value) : String(format: "%.1f W", value)
    }

    /// Uptime as "18d 8h" / "3h 12m" / "5m".
    static func uptime(since boot: Date, now: Date = Date()) -> String {
        duration(Int64(max(now.timeIntervalSince(boot), 0)))
    }

    /// Short temperature for dense rows: "56°" in the chosen unit.
    static func shortTemperature(_ celsius: Double, unit: Preferences.TemperatureUnit) -> String {
        String(format: "%.0f°", unit == .celsius ? celsius : Support.celsiusToFahrenheit(celsius))
    }

    /// Temperature in the user's chosen unit: "56 °C" / "133 °F".
    static func temperature(_ celsius: Double, unit: Preferences.TemperatureUnit) -> String {
        unit == .celsius
            ? String(format: "%.0f °C", celsius)
            : String(format: "%.0f °F", Support.celsiusToFahrenheit(celsius))
    }
}

// MARK: - Menu bar mark

enum MenuBarMark {
    /// The mark with an "update available" dot at its top-right, like a
    /// notification badge. The trace already ends in a dot at mid-height, so
    /// the badge sits up and to the right of it (the image grows 3pt) rather
    /// than directly above it, where the pair would read as a colon. A thin
    /// gap is cut around it, and it stays a template image so macOS still
    /// tints it for light/dark menu bars and the pressed state.
    static func badged(_ base: NSImage) -> NSImage {
        let extra: CGFloat = 3
        let size = NSSize(width: base.size.width + extra, height: base.size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            base.draw(in: NSRect(origin: .zero, size: base.size))
            let diameter: CGFloat = 4.4
            let dot = NSRect(x: size.width - diameter - 0.3, y: size.height - diameter - 0.3,
                             width: diameter, height: diameter)
            if let context = NSGraphicsContext.current {
                context.compositingOperation = .destinationOut
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.2, dy: -1.2)).fill()
                context.compositingOperation = .sourceOver
            }
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Hex colors

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green:   CGFloat((hex >> 8) & 0xFF) / 255,
                  blue:    CGFloat(hex & 0xFF) / 255,
                  alpha:   alpha)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(nsColor: NSColor(hex: hex))
    }
}
