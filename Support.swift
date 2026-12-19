//
//  Support.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Small, pure, framework-free helpers shared across the app. Kept separate
//  from SystemMonitor so they're trivially unit-testable without touching
//  any syscalls, UserDefaults, or SwiftUI state.
//

import Foundation

enum Support {
    /// Converts a Celsius temperature to Fahrenheit.
    static func celsiusToFahrenheit(_ celsius: Double) -> Double {
        celsius * 9.0 / 5.0 + 32.0
    }

    /// Appends `value` to `array`, dropping from the front so the result
    /// never exceeds `maxCount`. Used for the rolling metric history shown
    /// as sparklines.
    static func appendCapped<T>(_ value: T, to array: [T], maxCount: Int) -> [T] {
        guard maxCount > 0 else { return [] }
        var result = array
        result.append(value)
        if result.count > maxCount {
            result.removeFirst(result.count - maxCount)
        }
        return result
    }
}

/// The compact menu bar label, e.g. "  CPU:12%  GPU:8%  RAM:45%  ↓9.0KB/s ↑2.0KB/s  56°C".
/// Which sections appear is user-configurable; temperature honors °C/°F.
/// Without a readable sensor, temperature appears only as a thermal warning
/// when the system reports pressure, keeping the bar clean at nominal.
enum MenuBarTitle {
    static func build(cpu: Double, ram: Double,
                      temperature: Double?, thermalState: ProcessInfo.ThermalState,
                      downBps: Double, upBps: Double,
                      showCPU: Bool, showRAM: Bool, showNetwork: Bool, showTemperature: Bool,
                      unit: Preferences.TemperatureUnit,
                      gpu: Double? = nil, showGPU: Bool = false) -> String {
        var parts: [String] = []
        if showCPU { parts.append(String(format: "CPU:%.0f%%", cpu)) }
        if showGPU, let gpu { parts.append(String(format: "GPU:%.0f%%", gpu)) }
        if showRAM { parts.append(String(format: "RAM:%.0f%%", ram)) }
        if showNetwork {
            parts.append("↓\(Format.menuBarRate(downBps)) ↑\(Format.menuBarRate(upBps))")
        }
        if showTemperature {
            if let temperature {
                let value = unit == .celsius ? temperature : Support.celsiusToFahrenheit(temperature)
                parts.append(String(format: "%.0f%@", value, unit == .celsius ? "°C" : "°F"))
            } else {
                switch thermalState {
                case .nominal:              break
                case .fair:                 parts.append("⚠︎ Warm")
                case .serious:              parts.append("🔥 Hot")
                case .critical:             parts.append("🌡 Critical")
                @unknown default:           break
                }
            }
        }
        return parts.isEmpty ? "  SysVitals" : "  " + parts.joined(separator: "  ")
    }
}
