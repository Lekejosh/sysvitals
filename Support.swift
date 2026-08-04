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
