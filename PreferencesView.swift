//
//  PreferencesView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  SwiftUI settings window content, hosted by the app's `Settings` scene and
//  opened from the gear icon in the dropdown panel (see AppDelegate.openPreferences).
//

import SwiftUI

struct PreferencesView: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            Section("General") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Refresh Interval: \(Int(preferences.refreshInterval))s")
                    Slider(value: $preferences.refreshInterval,
                           in: Preferences.refreshIntervalRange, step: 1)
                }

                Picker("Temperature Unit", selection: $preferences.temperatureUnit) {
                    ForEach(Preferences.TemperatureUnit.allCases) { unit in
                        Text(unit.label).tag(unit)
                    }
                }
            }

            Section("Menu Bar") {
                Toggle("Show CPU", isOn: $preferences.showCPUInMenuBar)
                Toggle("Show Memory", isOn: $preferences.showRAMInMenuBar)
                Toggle("Show Network Speed", isOn: $preferences.showNetworkInMenuBar)
                Toggle("Show Temperature", isOn: $preferences.showTempInMenuBar)
            }

            Section("Threshold Alerts") {
                Toggle("Notify when usage is high", isOn: $preferences.notificationsEnabled)

                if preferences.notificationsEnabled {
                    ThresholdSlider(label: "CPU",    value: $preferences.cpuThreshold)
                    ThresholdSlider(label: "Memory", value: $preferences.ramThreshold)
                    ThresholdSlider(label: "Disk",   value: $preferences.diskThreshold)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 380, height: 420)
    }
}

private struct ThresholdSlider: View {
    let label: String
    @Binding var value: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(label): \(Int(value))%")
            Slider(value: $value, in: Preferences.thresholdRange, step: 5)
        }
    }
}

#Preview {
    PreferencesView(preferences: .shared)
}
