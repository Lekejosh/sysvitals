//
//  SupportTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the pure helpers in Support.swift: temperature conversion and the
//  capped-history array used for the sparklines.
//

import XCTest
@testable import SysVitals

final class SupportTests: XCTestCase {

    // MARK: - celsiusToFahrenheit

    func testCelsiusToFahrenheit_freezing() {
        XCTAssertEqual(Support.celsiusToFahrenheit(0), 32, accuracy: 0.001)
    }

    func testCelsiusToFahrenheit_boiling() {
        XCTAssertEqual(Support.celsiusToFahrenheit(100), 212, accuracy: 0.001)
    }

    func testCelsiusToFahrenheit_negative() {
        XCTAssertEqual(Support.celsiusToFahrenheit(-40), -40, accuracy: 0.001)
    }

    // MARK: - appendCapped

    func testAppendCapped_underLimitGrows() {
        let result = Support.appendCapped(3, to: [1, 2], maxCount: 5)
        XCTAssertEqual(result, [1, 2, 3])
    }

    func testAppendCapped_atLimitDropsOldest() {
        let result = Support.appendCapped(4, to: [1, 2, 3], maxCount: 3)
        XCTAssertEqual(result, [2, 3, 4])
    }

    func testAppendCapped_zeroMaxCountReturnsEmpty() {
        let result = Support.appendCapped(1, to: [1, 2, 3], maxCount: 0)
        XCTAssertEqual(result, [])
    }

    func testAppendCapped_farOverLimitTrimsToOne() {
        // Simulates maxCount shrinking after already having a longer history.
        let result = Support.appendCapped(99, to: [1, 2, 3, 4, 5], maxCount: 1)
        XCTAssertEqual(result, [99])
    }

    // MARK: - MenuBarTitle

    private func title(temperature: Double? = nil, thermal: ProcessInfo.ThermalState = .nominal,
                       cpu: Bool = true, ram: Bool = true, net: Bool = true, temp: Bool = true,
                       unit: Preferences.TemperatureUnit = .celsius) -> String {
        MenuBarTitle.build(cpu: 12.4, ram: 45.6, temperature: temperature, thermalState: thermal,
                           downBps: 9 * 1_024, upBps: 2 * 1_024,
                           showCPU: cpu, showRAM: ram, showNetwork: net, showTemperature: temp, unit: unit)
    }

    func testMenuBarTitle_allSections() {
        XCTAssertEqual(title(temperature: 56.2), "  CPU:12%  RAM:46%  ↓9.0KB/s ↑2.0KB/s  56°C")
    }

    func testMenuBarTitle_fahrenheit() {
        XCTAssertEqual(title(temperature: 50, cpu: false, ram: false, net: false, unit: .fahrenheit), "  122°F")
    }

    func testMenuBarTitle_noSensorShowsThermalWarningOnlyWhenElevated() {
        XCTAssertEqual(title(cpu: false, ram: false, net: false), "  SysVitals")
        XCTAssertEqual(title(thermal: .serious, cpu: false, ram: false, net: false), "  🔥 Hot")
    }

    func testMenuBarTitle_everythingHiddenFallsBackToName() {
        XCTAssertEqual(title(temperature: 60, cpu: false, ram: false, net: false, temp: false), "  SysVitals")
    }
}
