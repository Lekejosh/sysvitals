//
//  DropdownView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  SwiftUI popover panel — CPU, Memory, Disk, Temperature, live speeds,
//  cumulative data usage per-interface with a reset button.
//  Theme: follows the user's System Settings → General → Accent Color automatically.
//

import SwiftUI

// MARK: - Root

struct DropdownView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var preferences: Preferences = .shared
    var onPreferences: () -> Void = {}

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {

                HeaderView(onPreferences: onPreferences)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                Divider().padding(.horizontal, 8)

                // ── System metrics ────────────────────────────────────────────
                VStack(alignment: .leading, spacing: 14) {
                    MetricRow(icon: "cpu",           label: "CPU",
                              value: String(format: "%.1f%%", monitor.cpuUsage),
                              progress: monitor.cpuUsage / 100, color: .blue,
                              history: monitor.cpuHistory)

                    MetricRow(icon: "memorychip",    label: "Memory",
                              value: String(format: "%.1f / %.0f GB",
                                            monitor.memoryUsedGB, monitor.memoryTotalGB),
                              progress: monitor.memoryUsage / 100, color: .purple,
                              history: monitor.memoryHistory)

                    MetricRow(icon: "internaldrive", label: "Disk",
                              value: String(format: "%.0f / %.0f GB",
                                            monitor.diskUsedGB, monitor.diskTotalGB),
                              progress: monitor.diskUsage / 100, color: .orange)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Divider().padding(.horizontal, 8)

                TemperatureRow(celsius: monitor.cpuTemperature,
                               thermalState: monitor.thermalState,
                               unit: preferences.temperatureUnit)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                Divider().padding(.horizontal, 8)

                NetworkSpeedSection(download: monitor.downloadSpeed,
                                    upload:   monitor.uploadSpeed)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                Divider().padding(.horizontal, 8)

                DataUsageSection(monitor: monitor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                Divider().padding(.horizontal, 8)

                QuitButton()
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
            }
        }
        .frame(width: 280)
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - Header
// Uses the icon/SysVitalsTemplate.svg mark and Color.accentColor which follows
// System Settings → General → Accent Color automatically.

private struct HeaderView: View {
    let onPreferences: () -> Void
    @ObservedObject private var preferences = Preferences.shared

    var body: some View {
        HStack(spacing: 10) {
            // Logo badge — tinted with the system accent color
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.75), Color.accentColor],
                            startPoint: .topLeading,
                            endPoint:   .bottomTrailing
                        )
                    )
                    .frame(width: 36, height: 36)

                if let url = Bundle.main.url(forResource: "SysVitalsTemplate", withExtension: "svg"),
                   let mark = NSImage(contentsOf: url) {
                    Image(nsImage: mark)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .foregroundColor(.white)
                        .frame(width: 22, height: 16)
                } else {
                    // Fallback SF Symbol if the mark asset isn't found
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .shadow(color: Color.accentColor.opacity(0.35), radius: 4, x: 0, y: 2)

            VStack(alignment: .leading, spacing: 2) {
                Text("SysVitals")
                    .font(.system(size: 14, weight: .bold))

                Text("Live metrics · \(Int(preferences.refreshInterval))s refresh")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }

            Spacer()

            // Subtle accent pip — pulses on each refresh cycle as a live indicator
            Circle()
                .fill(Color.accentColor)
                .frame(width: 6, height: 6)
                .shadow(color: Color.accentColor.opacity(0.6), radius: 3)

            Button(action: onPreferences) {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Preferences…")
        }
    }
}

// MARK: - Metric Row (with progress bar)

struct MetricRow: View {
    let icon:     String
    let label:    String
    let value:    String
    let progress: Double   // 0–1
    let color:    Color
    var history:  [Double] = []   // when non-empty, renders a sparkline below the bar

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(color)
                    .frame(width: 14)
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(value)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            ProgressBar(progress: progress, color: color)

            if history.count > 1 {
                SparklineView(values: history, color: color)
            }
        }
    }
}

// MARK: - Progress Bar

private struct ProgressBar: View {
    let progress: Double
    let color:    Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.12)).frame(height: 7)
                Capsule()
                    .fill(LinearGradient(colors: [color.opacity(0.65), color],
                                        startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(geo.size.width * CGFloat(min(max(progress, 0), 1)), 0),
                           height: 7)
                    .animation(.easeInOut(duration: 0.45), value: progress)
            }
        }
        .frame(height: 7)
    }
}

// MARK: - Temperature Row

private struct TemperatureRow: View {
    let celsius:      Double
    let thermalState: ProcessInfo.ThermalState
    let unit:         Preferences.TemperatureUnit

    private var showExact: Bool { celsius > 1 }

    private var displayValue: String {
        unit == .celsius
            ? String(format: "%.0f °C", celsius)
            : String(format: "%.0f °F", Support.celsiusToFahrenheit(celsius))
    }

    private var stateColor: Color {
        if showExact {
            switch celsius {
            case ..<60:   return Color(red: 0.18, green: 0.72, blue: 0.42)
            case ..<75:   return .blue
            case ..<90:   return .orange
            default:      return .red
            }
        }
        switch thermalState {
        case .nominal:    return Color(red: 0.18, green: 0.72, blue: 0.42)
        case .fair:       return .blue
        case .serious:    return .orange
        case .critical:   return .red
        @unknown default: return .secondary
        }
    }

    private var stateLabel: String {
        if showExact {
            switch celsius {
            case ..<60:   return "Cool"
            case ..<75:   return "Normal"
            case ..<90:   return "Warm"
            default:      return "Hot"
            }
        }
        switch thermalState {
        case .nominal:    return "Nominal"
        case .fair:       return "Fair"
        case .serious:    return "Serious"
        case .critical:   return "Critical"
        @unknown default: return "Unknown"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "thermometer.medium")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(stateColor)
                .frame(width: 14)

            Text("CPU Temp")
                .font(.system(size: 12, weight: .semibold))

            Spacer()

            Text(stateLabel)
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(stateColor.opacity(0.12))
                .clipShape(Capsule())
                .foregroundColor(stateColor)

            if showExact {
                Text(displayValue)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
    }
}

// MARK: - Network Speed Section

private struct NetworkSpeedSection: View {
    let download: String
    let upload:   String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel(icon: "network", title: "Live Speeds")

            SpeedRow(icon: "arrow.down.circle.fill",
                     color: Color(red: 0.18, green: 0.72, blue: 0.42),
                     label: "Download", value: download)

            SpeedRow(icon: "arrow.up.circle.fill",
                     color: Color(red: 1.0, green: 0.27, blue: 0.23),
                     label: "Upload",   value: upload)
        }
    }
}

private struct SpeedRow: View {
    let icon: String; let color: Color; let label: String; let value: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 13)).foregroundColor(color)
            Text(label).font(.system(size: 12))
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
        }
    }
}

// MARK: - Data Usage Section

private struct DataUsageSection: View {
    @ObservedObject var monitor: SystemMonitor
    @State private var isExpanded     = false
    @State private var isWifiExpanded = true  // Wi-Fi SSIDs open by default

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short; f.timeStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                SectionLabel(icon: "chart.bar.xaxis", title: "Data Usage")
                Spacer()
                ResetButton { monitor.resetDataUsage() }
            }

            Text("Since \(Self.dateFmt.string(from: monitor.dataResetDate))")
                .font(.system(size: 10))
                .foregroundColor(.secondary)

            DataTotalRow(icon: "arrow.down.circle.fill",
                         color: Color(red: 0.18, green: 0.72, blue: 0.42),
                         label: "Total Downloaded",
                         value: SystemMonitor.formatBytes(monitor.totalDataIn))

            DataTotalRow(icon: "arrow.up.circle.fill",
                         color: Color(red: 1.0, green: 0.27, blue: 0.23),
                         label: "Total Uploaded",
                         value: SystemMonitor.formatBytes(monitor.totalDataOut))

            // ── Wi-Fi SSIDs ────────────────────────────────────────────────
            if !monitor.ssidUsageRecords.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isWifiExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isWifiExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                        Image(systemName: "wifi")
                            .font(.system(size: 10))
                        Text("Wi-Fi Networks (\(monitor.ssidUsageRecords.count))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)

                if isWifiExpanded {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(monitor.ssidUsageRecords) { record in
                            SSIDRow(record: record,
                                    isCurrent: record.ssid == monitor.currentSSID)
                        }
                    }
                    .padding(.leading, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }

            // ── By Interface ───────────────────────────────────────────────
            if !monitor.networkInterfaces.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                        Text("By Interface (\(monitor.networkInterfaces.count))")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)

                if isExpanded {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(monitor.networkInterfaces) { iface in
                            InterfaceRow(iface: iface)
                        }
                    }
                    .padding(.leading, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

private struct DataTotalRow: View {
    let icon: String; let color: Color; let label: String; let value: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11)).foregroundColor(color)
            Text(label).font(.system(size: 11))
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
        }
    }
}

private struct SSIDRow: View {
    let record:    SSIDUsageRecord
    let isCurrent: Bool

    private static let lastSeenFmt: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "wifi")
                    .font(.system(size: 10))
                    .foregroundColor(isCurrent ? .accentColor : .secondary)
                Text(record.ssid)
                    .font(.system(size: 11, weight: .semibold))
                if isCurrent {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                }
                Spacer()
                Text(Self.lastSeenFmt.localizedString(for: record.lastSeen, relativeTo: Date()))
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
            }
            HStack(spacing: 8) {
                Text("↓ \(SystemMonitor.formatBytes(record.totalIn))")
                Text("↑ \(SystemMonitor.formatBytes(record.totalOut))")
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(.secondary)
        }
    }
}

private struct InterfaceRow: View {
    let iface: NetworkInterfaceData
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: iconFor(iface.name))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(iface.label)
                    .font(.system(size: 11, weight: .semibold))
            }
            HStack(spacing: 8) {
                Text("↓ \(SystemMonitor.formatBytes(iface.totalIn))")
                Text("↑ \(SystemMonitor.formatBytes(iface.totalOut))")
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(.secondary)
        }
    }

    private func iconFor(_ name: String) -> String {
        if name.hasPrefix("en")   { return "wifi" }
        if name.hasPrefix("utun") { return "lock.shield" }
        return "cable.connector"
    }
}

// MARK: - Shared sub-components

private struct SectionLabel: View {
    let icon: String; let title: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
        }
    }
}

private struct ResetButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 9, weight: .semibold))
                Text("Reset")
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovered ? Color.accentColor.opacity(0.18)
                                    : Color.accentColor.opacity(0.08))
            )
            .foregroundColor(.accentColor)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeInOut(duration: 0.12)) { isHovered = h } }
    }
}

// MARK: - Quit Button

private struct QuitButton: View {
    @State private var isHovered = false

    var body: some View {
        Button { NSApplication.shared.terminate(nil) } label: {
            HStack(spacing: 6) {
                Spacer()
                Image(systemName: "power").font(.system(size: 11, weight: .semibold))
                Text("Quit SysVitals").font(.system(size: 12, weight: .semibold))
                Spacer()
            }
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? Color.red.opacity(0.12) : Color.red.opacity(0.07))
            )
            .foregroundColor(.red)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeInOut(duration: 0.15)) { isHovered = h } }
    }
}

// MARK: - Preview

#Preview {
    DropdownView(monitor: SystemMonitor())
        .frame(width: 280)
}

