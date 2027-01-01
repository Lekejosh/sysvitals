//
//  PreferencesView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Settings window content. Hosted in a plain AppKit window opened from the
//  gear icon in the menu bar panel (see AppDelegate.openPreferences) — not
//  the SwiftUI `Settings` scene, which menu-bar-only apps can't open reliably.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct PreferencesView: View {
    @ObservedObject var preferences: Preferences
    var historyRecorder: HistoryRecorder?
    var updates: UpdateChecker? = nil
    var onOpenHistory: () -> Void = {}

    @State private var showClearHistoryConfirmation = false
    @State private var storageSize: Int64?
    @State private var historyStatus: String?

    var body: some View {
        Form {
            Section("General") {
                LabeledContent("Refresh every") {
                    HStack(spacing: 10) {
                        Slider(value: $preferences.refreshInterval,
                               in: Preferences.refreshIntervalRange, step: 1)
                            .frame(width: 160)
                        Text("\(Int(preferences.refreshInterval)) s")
                            .monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                    }
                }

                Picker("Temperature unit", selection: $preferences.temperatureUnit) {
                    ForEach(Preferences.TemperatureUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
            }

            Section {
                Toggle("CPU", isOn: $preferences.showCPUInMenuBar)
                Toggle("GPU", isOn: $preferences.showGPUInMenuBar)
                Toggle("Memory", isOn: $preferences.showRAMInMenuBar)
                Toggle("Network speed", isOn: $preferences.showNetworkInMenuBar)
                Toggle("Temperature", isOn: $preferences.showTempInMenuBar)
            } header: {
                Text("Show in menu bar")
            } footer: {
                Text("On Macs without a readable sensor, temperature appears only when the system reports thermal pressure.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Look up public IP address", isOn: $preferences.lookUpPublicIP)
            } header: {
                Text("Network")
            } footer: {
                Text("Your public IP is the address websites see. Only an outside server can tell you what it is, so SysVitals asks Cloudflare (cloudflare.com/cdn-cgi/trace) when your network changes and every 30 minutes. Local addresses, router, and DNS are read from your Mac.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Alerts") {
                Toggle("Notify when usage is high", isOn: $preferences.notificationsEnabled)

                if preferences.notificationsEnabled {
                    ThresholdSlider(label: "CPU",    value: $preferences.cpuThreshold)
                    ThresholdSlider(label: "Memory", value: $preferences.ramThreshold)
                    ThresholdSlider(label: "Disk",   value: $preferences.diskThreshold)
                }
            }

            Section {
                Toggle("Record history", isOn: $preferences.historyEnabled)

                Picker("Keep history for", selection: $preferences.historyRetentionDays) {
                    ForEach(Preferences.historyRetentionOptions, id: \.self) { days in
                        Text("\(days) days").tag(days)
                    }
                }
                .disabled(!preferences.historyEnabled)

                HStack {
                    Button("Open History…") { onOpenHistory() }
                    Button("Export CSV…") { exportCSV() }
                    Spacer()
                    Button("Clear History…", role: .destructive) { showClearHistoryConfirmation = true }
                }
            } header: {
                Text("History")
            } footer: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(storageLine)
                    if let historyStatus { Text(historyStatus) }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            if let updates {
                UpdatesSection(preferences: preferences, updates: updates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 500, idealHeight: 780, maxHeight: .infinity)
        .onAppear(perform: refreshStorageSize)
        .alert("Clear all history?", isPresented: $showClearHistoryConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                historyRecorder?.clearHistory { result in
                    switch result {
                    case .success:
                        historyStatus = "History cleared."
                    case .failure(let error):
                        historyStatus = "Couldn't clear history."
                        NSLog("[SysVitals] Failed to clear history: %@", String(describing: error))
                    }
                    refreshStorageSize()
                }
            }
        } message: {
            Text("This permanently deletes all recorded CPU, memory, network, and Wi-Fi history. It can't be undone.")
        }
    }

    private var storageLine: String {
        let size = storageSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "Stored only on this Mac" + (size.map { " · \($0)" } ?? "") + "."
    }

    private func refreshStorageSize() {
        historyRecorder?.query({ $0.totalSizeBytes }) { result in
            storageSize = try? result.get()
        }
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SysVitals-History.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            historyRecorder?.exportCSV(to: url) { result in
                switch result {
                case .success:
                    historyStatus = "Exported to \(url.lastPathComponent)."
                case .failure(let error):
                    historyStatus = "Couldn't export history."
                    NSLog("[SysVitals] CSV export failed: %@", String(describing: error))
                }
            }
        }
    }
}

private struct UpdatesSection: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var updates: UpdateChecker

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; return f
    }()

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $preferences.checkForUpdates)

            LabeledContent("Installed version", value: updates.currentVersion ?? "Development build")

            HStack(spacing: 8) {
                status
                Spacer()
                if let release = updates.availableUpdate {
                    Button("Download") { NSWorkspace.shared.open(release.downloadURL ?? release.pageURL) }
                }
                Button("Check Now") { updates.checkNow() }
                    .disabled(updates.state == .checking || updates.currentVersion == nil)
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Once a day, SysVitals asks GitHub whether a newer release exists. The request includes only the app's version — nothing about your Mac or how you use it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch updates.state {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label("Couldn't check: \(message)", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .lineLimit(2)
        default:
            if let release = updates.availableUpdate {
                Label("Version \(release.version) is available", systemImage: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
            } else if let checked = updates.lastChecked {
                Text("Up to date · checked \(Self.relative.localizedString(for: checked, relativeTo: Date()))")
                    .foregroundStyle(.secondary)
            } else {
                Text("Not checked yet").foregroundStyle(.secondary)
            }
        }
    }
}

private struct ThresholdSlider: View {
    let label: String
    @Binding var value: Double

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 10) {
                Slider(value: $value, in: Preferences.thresholdRange, step: 5)
                    .frame(width: 160)
                Text("\(Int(value))%")
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }
}

#if DEBUG
struct PreferencesView_Previews: PreviewProvider {
    static var previews: some View {
        PreferencesView(preferences: .shared)
    }
}
#endif
