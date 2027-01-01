//
//  DropdownView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  The menu bar panel. Layout, top to bottom:
//    header (uptime · load) · CPU / GPU / Memory tiles · Network ·
//    System (disk, memory pressure, temperatures, fans, power) · Battery ·
//    Your top processes · Data used · footer
//
//  Each metric keeps its series color everywhere (see Theme); text stays in
//  the system inks and a small colored key beside it carries identity.
//  Status colors appear only for state (a nearly full disk, memory or
//  thermal pressure, low battery), always with an icon and a label.
//
//  Rendering cost matters here — the panel redraws every refresh tick while
//  open — so nothing animates per tick and the mini charts are plain Paths.
//

import SwiftUI
import AppKit
import Combine

// MARK: - Root

struct DropdownView: View {
    @ObservedObject var monitor: SystemMonitor
    @ObservedObject var preferences: Preferences = .shared
    var updates: UpdateChecker? = nil
    var publicIP: PublicIPLookup? = nil
    var onPreferences: () -> Void = {}
    var onHistory: () -> Void = {}

    static let width: CGFloat = 340

    @State private var contentHeight: CGFloat = 760
    @State private var showUpdateCard = false
    /// The newest version the card has already opened itself for.
    @AppStorage("sv.update.announced") private var announcedVersion = ""

    /// Never taller than the screen: past that, the panel scrolls.
    private var maxHeight: CGFloat {
        max((NSScreen.main?.visibleFrame.height ?? 900) - 40, 400)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: contentHeight > maxHeight) {
            content
                .background(GeometryReader { geo in
                    Color.clear.preference(key: PanelHeightKey.self, value: geo.size.height)
                })
        }
        .frame(width: Self.width, height: min(contentHeight, maxHeight))
        .onPreferenceChange(PanelHeightKey.self) { contentHeight = $0 }
        .onAppear(perform: announceUpdateIfNew)
        .onReceive(updates?.$latest.map { _ in () }.eraseToAnyPublisher()
                   ?? Empty<Void, Never>().eraseToAnyPublisher()) { _ in
            DispatchQueue.main.async(execute: announceUpdateIfNew)
        }
    }

    /// The update card opens by itself once per new version; after that the
    /// header icon (and the menu bar dot) are the reminder.
    private func announceUpdateIfNew() {
        guard let version = updates?.availableUpdate?.version, version != announcedVersion else { return }
        announcedVersion = version
        showUpdateCard = true
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HeaderView(bootTime: monitor.bootTime, loadAverage: monitor.loadAverage,
                       refreshInterval: preferences.refreshInterval,
                       updates: updates, showUpdateCard: $showUpdateCard,
                       onPreferences: onPreferences, onHistory: onHistory)
                .padding(.horizontal, 4)
                .padding(.bottom, 2)

            if showUpdateCard, let updates {
                UpdateCard(updates: updates, isShown: $showUpdateCard)
            }

            HStack(spacing: 8) {
                StatTile(title: "CPU", color: Theme.cpu,
                         value: monitor.cpuUsage,
                         detail: "\(monitor.cpuCoreCount) cores",
                         history: monitor.cpuHistory)
                if let gpu = monitor.gpuUsage {
                    StatTile(title: "GPU", color: Theme.gpu,
                             value: gpu,
                             detail: monitor.gpuMemoryUsedGB.map { String(format: "%.1f GB used", $0) } ?? "Graphics",
                             history: monitor.gpuHistory)
                }
                StatTile(title: "Memory", color: Theme.memory,
                         value: monitor.memoryUsage,
                         detail: String(format: "%.1f of %.0f GB", monitor.memoryUsedGB, monitor.memoryTotalGB),
                         history: monitor.memoryHistory)
            }

            NetworkTile(monitor: monitor, publicIP: publicIP)

            SystemTile(monitor: monitor, unit: preferences.temperatureUnit)

            if let battery = monitor.battery {
                BatteryTile(battery: battery)
            }

            ProcessesTile(processes: monitor.topProcesses)

            DataUsageTile(monitor: monitor)

            FooterView()
                .padding(.horizontal, 4)
                .padding(.top, 2)
        }
        .padding(12)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Header

private struct HeaderView: View {
    let bootTime: Date?
    let loadAverage: [Double]
    let refreshInterval: Double
    let updates: UpdateChecker?
    @Binding var showUpdateCard: Bool
    let onPreferences: () -> Void
    let onHistory: () -> Void

    private var subtitle: String {
        var parts: [String] = []
        if let bootTime { parts.append("Up \(Format.uptime(since: bootTime))") }
        if let load = loadAverage.first { parts.append(String(format: "Load %.2f", load)) }
        return parts.isEmpty ? "Live · every \(Int(refreshInterval)) s" : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 10) {
            AppBadge()

            VStack(alignment: .leading, spacing: 1) {
                Text("SysVitals")
                    .font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .help(loadAverage.count == 3
                          ? String(format: "Load average (1, 5, 15 min): %.2f, %.2f, %.2f · refreshing every %d s",
                                   loadAverage[0], loadAverage[1], loadAverage[2], Int(refreshInterval))
                          : "Refreshing every \(Int(refreshInterval)) s")
            }

            Spacer()

            if let updates {
                UpdateIconButton(updates: updates, showUpdateCard: $showUpdateCard)
            }
            IconButton(symbol: "chart.xyaxis.line", help: "History…", action: onHistory)
            IconButton(symbol: "gearshape", help: "Preferences…", action: onPreferences)
        }
    }
}

/// The vitals-trace mark on an accent-tinted rounded square — follows
/// System Settings → Appearance → Accent color.
private struct AppBadge: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor],
                                     startPoint: .top, endPoint: .bottom))
            if let url = Bundle.main.url(forResource: "SysVitalsTemplate", withExtension: "svg"),
               let mark = NSImage(contentsOf: url) {
                Image(nsImage: mark)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .foregroundStyle(.white)
                    .frame(width: 17, height: 12)
            } else {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: 28, height: 28)
    }
}

// MARK: - Update available

/// Accent-colored download icon in the header, shown only while a newer
/// release is available. Toggles the update card.
private struct UpdateIconButton: View {
    @ObservedObject var updates: UpdateChecker
    @Binding var showUpdateCard: Bool
    @State private var isHovered = false

    var body: some View {
        if let release = updates.availableUpdate {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showUpdateCard.toggle() }
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.accentColor.opacity(isHovered ? 0.18 : 0.1)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help("SysVitals \(release.version) is available")
            .accessibilityLabel("Update available: version \(release.version)")
        }
    }
}

private struct UpdateCard: View {
    @ObservedObject var updates: UpdateChecker
    @Binding var isShown: Bool

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    var body: some View {
        if let release = updates.availableUpdate {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SysVitals \(release.version) is available")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(subtitle(release))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) { isShown = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Hide — the icon in the header brings this back")
                }
                HStack(spacing: 8) {
                    Button("Download") { NSWorkspace.shared.open(release.downloadURL ?? release.pageURL) }
                        .buttonStyle(.borderedProminent)
                    Button("Release Notes") { NSWorkspace.shared.open(release.pageURL) }
                        .buttonStyle(.bordered)
                    Spacer(minLength: 4)
                    Button("Skip This Version") {
                        updates.skip(release)
                        isShown = false
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private func subtitle(_ release: ReleaseInfo) -> String {
        var parts: [String] = []
        if let current = updates.currentVersion { parts.append("You have \(current)") }
        if let date = release.publishedAt { parts.append("released \(Self.dateFormatter.string(from: date))") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - CPU / Memory tile

private struct StatTile: View {
    let title: String
    let color: Color
    let value: Double
    let detail: String
    let history: [Double]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SeriesLabel(title: title, color: color)

            Text(Format.percent(value))
                .font(.system(size: 22, weight: .semibold))
                .padding(.top, 2)

            Text(detail)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            SparklineView(values: history, color: color, height: 30)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(Format.percent(value)), \(detail)")
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
    }
}

/// Small colored key + label in secondary ink — the label never wears the series color.
private struct SeriesLabel: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Network tile

private struct NetworkTile: View {
    @ObservedObject var monitor: SystemMonitor
    var publicIP: PublicIPLookup?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Network")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let ssid = monitor.currentSSID {
                    Label(ssid, systemImage: "wifi")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Two small multiples rather than one shared chart: upload is
            // usually a fraction of download and would flatten to nothing on
            // a shared scale. Each sparkline shows its own recent shape.
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    RateFigure(color: Theme.download, label: "Download", symbol: "arrow.down",
                               value: Format.rate(monitor.downloadBytesPerSec))
                    SparklineView(values: monitor.downloadHistory, color: Theme.download,
                                  scale: .auto(floor: 10 * 1_024), height: 30)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    RateFigure(color: Theme.upload, label: "Upload", symbol: "arrow.up",
                               value: Format.rate(monitor.uploadBytesPerSec))
                    SparklineView(values: monitor.uploadHistory, color: Theme.upload,
                                  scale: .auto(floor: 10 * 1_024), height: 30)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider().padding(.vertical, 2)

            NetworkAddresses(details: monitor.networkDetails, publicIP: publicIP)
        }
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
    }
}

// MARK: - IP addresses & connection details

/// Local and public IP (click to copy), with router, DNS, IPv6, VPN, and
/// Wi-Fi radio details behind "More details".
private struct NetworkAddresses: View {
    let details: NetworkDetails
    let publicIP: PublicIPLookup?
    @AppStorage("sv.panel.showNetworkDetails") private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if details.isConnected {
                AddressRow(title: "Local IP",
                           value: details.localIPv4 ?? details.localIPv6 ?? "",
                           note: details.primaryLabel)
                if let publicIP {
                    PublicIPRow(lookup: publicIP)
                }
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "wifi.slash").font(.system(size: 10.5))
                    Text("Not connected to a network").font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
            }

            if details.isConnected {
                DisclosureHeader(title: "More details", count: nil, isExpanded: $showDetails)
                if showDetails {
                    VStack(alignment: .leading, spacing: 5) {
                        if let router = details.router {
                            AddressRow(title: "Router", value: router)
                        }
                        if !details.dnsServers.isEmpty {
                            AddressRow(title: "DNS", value: details.dnsServers.prefix(3).joined(separator: ", "),
                                       copyValue: details.dnsServers.joined(separator: "\n"))
                        }
                        if details.localIPv4 != nil, let ipv6 = details.localIPv6 {
                            AddressRow(title: "IPv6", value: ipv6)
                        }
                        ForEach(details.vpn, id: \.interface) { tunnel in
                            AddressRow(title: "VPN", value: tunnel.address, note: tunnel.interface)
                        }
                        if let wifi = details.wifi {
                            WiFiRows(wifi: wifi)
                        }
                    }
                    .padding(.leading, 2)
                }
            }
        }
    }
}

/// Title, value (click to copy), optional note. A checkmark confirms the copy.
private struct AddressRow: View {
    let title: String
    let value: String
    var note: String? = nil
    var copyValue: String? = nil
    @State private var copied = false
    @State private var isHovered = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(copyValue ?? value, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 58, alignment: .leading)
                Text(value)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(copied ? AnyShapeStyle(Theme.good) : AnyShapeStyle(.secondary))
                    .opacity(copied || isHovered ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(copied ? "Copied" : "Click to copy \(copyValue ?? value)")
        .accessibilityLabel("\(title) \(value)")
        .accessibilityHint("Copies the address")
    }
}

private struct PublicIPRow: View {
    @ObservedObject var lookup: PublicIPLookup

    var body: some View {
        switch (lookup.address, lookup.state) {
        case (let address?, _):
            HStack(spacing: 0) {
                AddressRow(title: "Public IP", value: address, note: lookup.countryName)
                RefreshButton(lookup: lookup)
            }
        case (nil, .disabled):
            EmptyView()
        case (nil, .loading), (nil, .idle):
            statusRow("Looking up…", help: "Asking Cloudflare which address your connection appears from")
        case (nil, .offline):
            statusRow("Offline", help: "No internet connection")
        case (nil, .failed(let message)):
            HStack(spacing: 0) {
                statusRow("Unavailable", help: message)
                RefreshButton(lookup: lookup)
            }
        }
    }

    private func statusRow(_ text: String, help: String) -> some View {
        HStack(spacing: 6) {
            Text("Public IP")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
        }
        .help(help)
    }
}

private struct RefreshButton: View {
    @ObservedObject var lookup: PublicIPLookup

    var body: some View {
        Button { lookup.refresh() } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(lookup.state == .loading ? 180 : 0))
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(lookup.state == .loading)
        .help(lookup.updatedAt.map { "Look up again (last checked \(Self.relative.localizedString(for: $0, relativeTo: Date())))" }
              ?? "Look up again")
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f
    }()
}

/// Signal, channel, and link rows for the Wi-Fi radio.
private struct WiFiRows: View {
    let wifi: WiFiDetails

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            detail("Signal", "\(Self.dBm(wifi.rssi)) · \(wifi.quality.rawValue)",
                   help: "Signal \(Self.dBm(wifi.rssi)), noise \(Self.dBm(wifi.noise)) (signal-to-noise \(wifi.rssi - wifi.noise) dB)")
            let channel = [wifi.channel.map { "Ch \($0)" }, wifi.band, wifi.widthMHz.map { "\($0) MHz" }]
                .compactMap { $0 }.joined(separator: " · ")
            if !channel.isEmpty { detail("Channel", channel) }
            let link = [String(format: "%.0f Mbps", wifi.txRateMbps), wifi.generation, wifi.security]
                .compactMap { $0 }.joined(separator: " · ")
            detail("Link", link)
        }
    }

    /// "−53 dBm", with a real minus sign.
    private static func dBm(_ value: Int) -> String {
        "\(value)".replacingOccurrences(of: "-", with: "\u{2212}") + " dBm"
    }

    private func detail(_ title: String, _ value: String, help: String? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .help(help ?? "")
    }
}

private struct RateFigure: View {
    let color: Color
    let label: String
    let symbol: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                LineKey(color: color)
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(value)")
    }
}

// MARK: - System: disk, memory pressure, temperatures, fans, power

private struct SystemTile: View {
    @ObservedObject var monitor: SystemMonitor
    let unit: Preferences.TemperatureUnit

    private var diskFree: Double { max(monitor.diskTotalGB - monitor.diskUsedGB, 0) }

    private var temperatureText: String? {
        var parts: [String] = []
        if let cpu = monitor.cpuTemperature { parts.append("CPU \(Format.shortTemperature(cpu, unit: unit))") }
        if let gpu = monitor.gpuTemperature { parts.append("GPU \(Format.shortTemperature(gpu, unit: unit))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Off", "Min · 2,413 rpm", or the average speed; each fan is in the tooltip.
    private var fanText: String? { FanStatus.summary(monitor.fans) }

    private var fanHelp: String { FanStatus.detail(monitor.fans) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 6) {
                RowHeader(symbol: "internaldrive", title: "Disk") {
                    Text("\(Format.percent(monitor.diskUsage)) used · \(Self.gb(diskFree)) free")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                MeterBar(fraction: monitor.diskUsage / 100,
                         color: Theme.meterColor(percent: monitor.diskUsage, tint: .accentColor))
                HStack(spacing: 10) {
                    if monitor.diskUsage >= 85 {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.meterColor(percent: monitor.diskUsage, tint: .accentColor))
                            Text(monitor.diskUsage >= 95 ? "Almost full" : "Getting full")
                        }
                        .font(.system(size: 10.5, weight: .medium))
                    }
                    Spacer()
                    Text("Read \(Format.rate(monitor.diskReadBytesPerSec)) · Write \(Format.rate(monitor.diskWriteBytesPerSec))")
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            RowHeader(symbol: "memorychip", title: "Memory pressure") {
                if monitor.swapUsedBytes > 0 {
                    Text("Swap \(Format.bytes(monitor.swapUsedBytes))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                StatusPill(symbol: monitor.memoryPressure.symbol, label: monitor.memoryPressure.label,
                           color: monitor.memoryPressure.statusColor)
                    .help("How hard macOS is working to find free memory. Elevated or Critical means apps are being slowed by compression and swapping.")
            }

            Divider()

            RowHeader(symbol: "thermometer.medium", title: "Temperature") {
                if let temperatureText {
                    Text(temperatureText)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                StatusPill(symbol: monitor.thermalState.statusSymbol, label: monitor.thermalState.statusLabel,
                           color: monitor.thermalState.statusColor)
            }

            if fanText != nil || monitor.systemPowerWatts != nil {
                Divider()
                HStack(spacing: 12) {
                    if let fanText {
                        RowHeader(symbol: "fan", title: monitor.fans.count > 1 ? "Fans" : "Fan") {
                            Text(fanText)
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .help(fanHelp)
                    }
                    if let watts = monitor.systemPowerWatts {
                        let value = Text(Format.watts(watts))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if fanText == nil {
                            RowHeader(symbol: "bolt", title: "Power") { value }
                                .help("Total power the Mac is drawing right now")
                        } else {
                            // Beside the fans, take only the width needed so
                            // "Min · 2,413 rpm" isn't truncated.
                            HStack(spacing: 6) {
                                Image(systemName: "bolt")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text("Power").font(.system(size: 12, weight: .medium))
                                value
                            }
                            .fixedSize()
                            .help("Total power the Mac is drawing right now")
                        }
                    }
                }
            }
        }
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
    }

    private static func gb(_ value: Double) -> String {
        value >= 1_000 ? String(format: "%.1f TB", value / 1_000) : String(format: "%.0f GB", value)
    }
}

/// Icon + title on the left, trailing content on the right.
private struct RowHeader<Trailing: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
            Spacer(minLength: 6)
            trailing()
        }
    }
}

// MARK: - Battery

private struct BatteryTile: View {
    let battery: BatteryInfo

    private var symbol: String {
        if battery.state == .charging { return "battery.100percent.bolt" }
        switch battery.percent {
        case 88...: return "battery.100percent"
        case 63..<88: return "battery.75percent"
        case 38..<63: return "battery.50percent"
        case 13..<38: return "battery.25percent"
        default:      return "battery.0percent"
        }
    }

    /// Neutral like the macOS battery icon; green while charging; status
    /// colors (with a label) when low.
    private var meterColor: Color {
        if battery.state == .charging { return Theme.good }
        if battery.state == .onBattery && battery.percent <= 10 { return Theme.critical }
        if battery.state == .onBattery && battery.percent <= 20 { return Theme.warning }
        return Color.primary.opacity(0.55)
    }

    private var stateText: String {
        let time = battery.minutesRemaining.map { Format.duration(Int64($0) * 60) }
        switch battery.state {
        case .charging:
            var text = "Charging"
            if let time { text += " · \(time) to full" }
            if let w = battery.watts, w > 0.5 { text += " · \(Format.watts(w))" }
            return text
        case .charged:
            return "Charged" + (battery.adapterWatts.map { " · \($0) W adapter" } ?? " · on power adapter")
        case .notCharging:
            return "On power adapter · not charging"
        case .onBattery:
            var text = "On battery"
            if let time { text += " · \(time) left" }
            if let w = battery.watts, w < -0.5 { text += " · using \(Format.watts(-w))" }
            return text
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RowHeader(symbol: symbol, title: "Battery") {
                if battery.state == .onBattery && battery.percent <= 20 {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(meterColor)
                        Text("Low")
                    }
                    .font(.system(size: 10.5, weight: .medium))
                }
                Text("\(battery.percent)%")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
            }
            MeterBar(fraction: Double(battery.percent) / 100, color: meterColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(stateText)
                if !healthText.isEmpty { Text(healthText).foregroundStyle(.tertiary) }
            }
            .lineLimit(1)
            .font(.system(size: 10.5))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
        .accessibilityElement(children: .combine)
    }

    private var healthText: String {
        var parts: [String] = []
        // Same wording and figure as System Settings → Battery → Battery Health.
        if let health = battery.healthPercent { parts.append("Max capacity \(health)%") }
        if let cycles = battery.cycleCount { parts.append("\(cycles) cycles") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Top processes

private struct ProcessesTile: View {
    let processes: [ProcessUsage]
    @AppStorage("sv.panel.showProcesses") private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureHeader(title: "Your top processes", count: nil, isExpanded: $isExpanded)
                .help("Your own apps and processes, by CPU. System processes owned by other users need admin rights to measure.")
            if isExpanded {
                if processes.isEmpty {
                    Text("Measuring…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        HStack {
                            Spacer()
                            Text("CPU").frame(width: 52, alignment: .trailing)
                            Text("Memory").frame(width: 62, alignment: .trailing)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        ForEach(processes) { process in
                            ProcessRow(process: process)
                        }
                    }
                }
            }
        }
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
    }
}

private struct ProcessRow: View {
    let process: ProcessUsage

    var body: some View {
        let app = NSRunningApplication(processIdentifier: process.pid)
        HStack(spacing: 6) {
            Group {
                if let icon = app?.icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "gearshape").foregroundStyle(.secondary)
                }
            }
            .frame(width: 14, height: 14)
            Text(app?.localizedName ?? process.name)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(String(format: "%.1f%%", process.cpuPercent))
                .frame(width: 52, alignment: .trailing)
            Text(Format.bytes(process.memoryBytes))
                .frame(width: 62, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .help("\(process.name) · PID \(process.pid)")
    }
}

/// Meter: the fill carries the value; the unfilled track is a lighter step of the same color.
struct MeterBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.18))
                Capsule()
                    .fill(color)
                    .frame(width: max(geo.size.width * CGFloat(min(max(fraction, 0), 1)), height))
                    .animation(.easeInOut(duration: 0.45), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// Status: icon + label + status color, never color alone.
private struct StatusPill: View {
    let symbol: String
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(color)
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(color.opacity(0.16)))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Data used

private struct DataUsageTile: View {
    @ObservedObject var monitor: SystemMonitor
    @AppStorage("sv.panel.showNetworks") private var showNetworks = false
    @AppStorage("sv.panel.showInterfaces") private var showInterfaces = false

    private static let maxNetworkRows = 3

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .none
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("Data used")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("since \(Self.dateFmt.string(from: monitor.dataResetDate))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                ConfirmingResetButton { monitor.resetDataUsage() }
            }

            HStack(spacing: 0) {
                DataFigure(color: Theme.download, label: "Downloaded", value: Format.bytes(monitor.totalDataIn))
                    .frame(maxWidth: .infinity, alignment: .leading)
                DataFigure(color: Theme.upload, label: "Uploaded", value: Format.bytes(monitor.totalDataOut))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !monitor.ssidUsageRecords.isEmpty {
                DisclosureHeader(title: "Wi-Fi networks", count: monitor.ssidUsageRecords.count,
                                 isExpanded: $showNetworks)
                if showNetworks {
                    let records = Array(monitor.ssidUsageRecords.prefix(Self.maxNetworkRows))
                    let maxTotal = records.map { $0.totalIn + $0.totalOut }.max() ?? 1
                    VStack(spacing: 8) {
                        ForEach(records) { record in
                            UsageRow(title: record.ssid,
                                     note: record.ssid == monitor.currentSSID ? "Connected" : nil,
                                     down: record.totalIn, up: record.totalOut, scaleMax: maxTotal)
                        }
                        if monitor.ssidUsageRecords.count > Self.maxNetworkRows {
                            Text("+\(monitor.ssidUsageRecords.count - Self.maxNetworkRows) more")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            if !monitor.networkInterfaces.isEmpty {
                DisclosureHeader(title: "Interfaces", count: monitor.networkInterfaces.count,
                                 isExpanded: $showInterfaces)
                if showInterfaces {
                    let maxTotal = monitor.networkInterfaces.map { $0.totalIn + $0.totalOut }.max() ?? 1
                    VStack(spacing: 8) {
                        ForEach(monitor.networkInterfaces) { iface in
                            UsageRow(title: iface.label, note: Self.note(for: iface.kind),
                                     down: iface.totalIn, up: iface.totalOut, scaleMax: maxTotal)
                        }
                    }
                }
            }
        }
        .card(padding: 10, fill: Theme.tileFill, cornerRadius: 10)
    }

    private static func note(for kind: InterfaceKind) -> String? {
        switch kind {
        case .tunnel:     return "Tunnel · not added to totals"
        case .peerToPeer: return "Local link · not added to totals"
        case .other:      return "Not added to totals"
        case .physical, .loopback: return nil
        }
    }
}

private struct DataFigure: View {
    let color: Color
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                LineKey(color: color)
                Text(label).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 14, weight: .semibold))
        }
    }
}

private struct DisclosureHeader: View {
    let title: String
    let count: Int?
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { isExpanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8.5, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text(title).font(.system(size: 11, weight: .medium))
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
                Spacer()
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }
}

/// One row of a meter list: name, total, and a thin bar split into
/// download/upload, scaled against the largest row so rows compare.
private struct UsageRow: View {
    let title: String
    let note: String?
    let down: UInt64
    let up: UInt64
    let scaleMax: UInt64

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note {
                    Text(note)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(Format.bytes(down + up))
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            SplitBar(down: down, up: up, scaleMax: scaleMax)
        }
        .help("↓ \(Format.bytes(down))   ↑ \(Format.bytes(up))")
    }
}

/// Thin segmented bar: download then upload, separated by a 2pt gap.
struct SplitBar: View {
    let down: UInt64
    let up: UInt64
    let scaleMax: UInt64
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let total = Double(down + up)
            let length = scaleMax > 0 ? geo.size.width * CGFloat(total / Double(scaleMax)) : 0
            let gap: CGFloat = (down > 0 && up > 0) ? 2 : 0
            let downWidth = total > 0 ? max((length - gap) * CGFloat(Double(down) / total), 0) : 0
            let upWidth = total > 0 ? max(length - gap - downWidth, 0) : 0
            HStack(spacing: gap) {
                if down > 0 { Capsule().fill(Theme.download).frame(width: max(downWidth, height)) }
                if up > 0 { Capsule().fill(Theme.upload).frame(width: max(upWidth, height)) }
            }
        }
        .frame(height: height)
    }
}

/// Reset is destructive, so it takes two clicks: the first arms it for a
/// few seconds and relabels it, the second confirms.
private struct ConfirmingResetButton: View {
    let action: () -> Void
    @State private var armed = false
    @State private var isHovered = false

    var body: some View {
        Button {
            if armed {
                armed = false
                action()
            } else {
                withAnimation(.easeInOut(duration: 0.15)) { armed = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    withAnimation(.easeInOut(duration: 0.15)) { armed = false }
                }
            }
        } label: {
            Text(armed ? "Confirm reset" : "Reset")
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(armed ? Theme.critical.opacity(0.16)
                                                 : Color.primary.opacity(isHovered ? 0.1 : 0.06)))
                .foregroundStyle(armed ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(armed ? "Click again to zero all data-usage counters" : "Reset data-usage counters")
    }
}

// MARK: - Footer

private struct FooterView: View {
    var body: some View {
        HStack {
            PanelTextButton(title: "Activity Monitor", symbol: "arrow.up.forward.app") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                }
            }
            Spacer()
            PanelTextButton(title: "Quit", symbol: "power") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

// MARK: - Buttons

private struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct PanelTextButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
