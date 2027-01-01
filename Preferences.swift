//
//  Preferences.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  User-configurable settings, persisted in UserDefaults. Single shared
//  instance so SystemMonitor (data engine), the menu bar title builder, and
//  the SwiftUI settings window all observe the same state.
//

import Foundation
import Combine

final class Preferences: ObservableObject {
    static let shared = Preferences()

    enum TemperatureUnit: String, CaseIterable, Identifiable {
        case celsius, fahrenheit
        var id: String { rawValue }
        var label: String { self == .celsius ? "Celsius (°C)" : "Fahrenheit (°F)" }
    }

    // Range enforced by the settings UI; kept here too as a defensive default.
    static let refreshIntervalRange: ClosedRange<Double> = 1...10
    static let thresholdRange: ClosedRange<Double> = 50...100
    /// Allowed coarse-tier retention windows, in days — see HistoryStore.
    static let historyRetentionOptions: [Int] = [7, 14, 31]

    @Published var refreshInterval:      Double
    @Published var temperatureUnit:      TemperatureUnit
    @Published var showCPUInMenuBar:     Bool
    @Published var showGPUInMenuBar:     Bool
    @Published var showRAMInMenuBar:     Bool
    @Published var showNetworkInMenuBar: Bool
    @Published var showTempInMenuBar:    Bool
    @Published var notificationsEnabled: Bool
    @Published var cpuThreshold:         Double
    @Published var ramThreshold:         Double
    @Published var diskThreshold:        Double
    @Published var historyEnabled:       Bool
    @Published var historyRetentionDays: Int
    @Published var checkForUpdates:      Bool
    @Published var lookUpPublicIP:       Bool

    private var persistCancellable: AnyCancellable?

    private enum DK {
        static let refreshInterval      = "sv.pref.refreshInterval"
        static let temperatureUnit      = "sv.pref.temperatureUnit"
        static let showCPUInMenuBar     = "sv.pref.showCPUInMenuBar"
        static let showGPUInMenuBar     = "sv.pref.showGPUInMenuBar"
        static let showRAMInMenuBar     = "sv.pref.showRAMInMenuBar"
        static let showNetworkInMenuBar = "sv.pref.showNetworkInMenuBar"
        static let showTempInMenuBar    = "sv.pref.showTempInMenuBar"
        static let notificationsEnabled = "sv.pref.notificationsEnabled"
        static let cpuThreshold         = "sv.pref.cpuThreshold"
        static let ramThreshold         = "sv.pref.ramThreshold"
        static let diskThreshold        = "sv.pref.diskThreshold"
        static let historyEnabled       = "sv.pref.historyEnabled"
        static let historyRetentionDays = "sv.pref.historyRetentionDays"
        static let checkForUpdates      = "sv.pref.checkForUpdates"
        static let lookUpPublicIP       = "sv.pref.lookUpPublicIP"
    }

    init(userDefaults: UserDefaults = .standard) {
        let ud = userDefaults

        refreshInterval = ud.object(forKey: DK.refreshInterval) as? Double ?? 2.0
        temperatureUnit = (ud.string(forKey: DK.temperatureUnit)
            .flatMap(TemperatureUnit.init(rawValue:))) ?? .celsius
        showCPUInMenuBar     = ud.object(forKey: DK.showCPUInMenuBar)     as? Bool ?? true
        showGPUInMenuBar     = ud.object(forKey: DK.showGPUInMenuBar)     as? Bool ?? false
        showRAMInMenuBar     = ud.object(forKey: DK.showRAMInMenuBar)     as? Bool ?? true
        showNetworkInMenuBar = ud.object(forKey: DK.showNetworkInMenuBar) as? Bool ?? true
        showTempInMenuBar    = ud.object(forKey: DK.showTempInMenuBar)    as? Bool ?? true
        notificationsEnabled = ud.object(forKey: DK.notificationsEnabled) as? Bool ?? false
        cpuThreshold  = ud.object(forKey: DK.cpuThreshold)  as? Double ?? 90.0
        ramThreshold  = ud.object(forKey: DK.ramThreshold)  as? Double ?? 90.0
        diskThreshold = ud.object(forKey: DK.diskThreshold) as? Double ?? 90.0
        historyEnabled = ud.object(forKey: DK.historyEnabled) as? Bool ?? true
        let storedRetention = ud.object(forKey: DK.historyRetentionDays) as? Int ?? 31
        historyRetentionDays = Preferences.historyRetentionOptions.contains(storedRetention) ? storedRetention : 31
        checkForUpdates = ud.object(forKey: DK.checkForUpdates) as? Bool ?? true
        lookUpPublicIP  = ud.object(forKey: DK.lookUpPublicIP)  as? Bool ?? true

        persistCancellable = objectWillChange
            .debounce(for: .milliseconds(250), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.persist(to: ud) }
    }

    private func persist(to ud: UserDefaults) {
        ud.set(refreshInterval,      forKey: DK.refreshInterval)
        ud.set(temperatureUnit.rawValue, forKey: DK.temperatureUnit)
        ud.set(showCPUInMenuBar,     forKey: DK.showCPUInMenuBar)
        ud.set(showGPUInMenuBar,     forKey: DK.showGPUInMenuBar)
        ud.set(showRAMInMenuBar,     forKey: DK.showRAMInMenuBar)
        ud.set(showNetworkInMenuBar, forKey: DK.showNetworkInMenuBar)
        ud.set(showTempInMenuBar,    forKey: DK.showTempInMenuBar)
        ud.set(notificationsEnabled, forKey: DK.notificationsEnabled)
        ud.set(cpuThreshold,  forKey: DK.cpuThreshold)
        ud.set(ramThreshold,  forKey: DK.ramThreshold)
        ud.set(diskThreshold, forKey: DK.diskThreshold)
        ud.set(historyEnabled,       forKey: DK.historyEnabled)
        ud.set(historyRetentionDays, forKey: DK.historyRetentionDays)
        ud.set(checkForUpdates,      forKey: DK.checkForUpdates)
        ud.set(lookUpPublicIP,       forKey: DK.lookUpPublicIP)
    }
}
