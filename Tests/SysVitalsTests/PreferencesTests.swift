//
//  PreferencesTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers Preferences' UserDefaults load/persist round-trip, using an isolated
//  suite per test so nothing touches the real user defaults domain.
//

import XCTest
@testable import SysVitals

final class PreferencesTests: XCTestCase {

    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.sysvitals.tests.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { ud.removePersistentDomain(forName: suiteName) }
        return ud
    }

    func testDefaultsWhenNothingPersisted() {
        let prefs = Preferences(userDefaults: makeIsolatedDefaults())
        XCTAssertEqual(prefs.refreshInterval, 2.0)
        XCTAssertEqual(prefs.temperatureUnit, .celsius)
        XCTAssertTrue(prefs.showCPUInMenuBar)
        XCTAssertTrue(prefs.showRAMInMenuBar)
        XCTAssertTrue(prefs.showNetworkInMenuBar)
        XCTAssertTrue(prefs.showTempInMenuBar)
        XCTAssertFalse(prefs.notificationsEnabled)
        XCTAssertEqual(prefs.cpuThreshold, 90.0)
        XCTAssertEqual(prefs.ramThreshold, 90.0)
        XCTAssertEqual(prefs.diskThreshold, 90.0)
    }

    func testLoadsPreviouslyPersistedValues() {
        let ud = makeIsolatedDefaults()
        // Seed the store as if a prior run had persisted custom settings.
        ud.set(5.0, forKey: "sv.pref.refreshInterval")
        ud.set("fahrenheit", forKey: "sv.pref.temperatureUnit")
        ud.set(false, forKey: "sv.pref.showCPUInMenuBar")
        ud.set(true, forKey: "sv.pref.notificationsEnabled")
        ud.set(75.0, forKey: "sv.pref.cpuThreshold")

        let prefs = Preferences(userDefaults: ud)

        XCTAssertEqual(prefs.refreshInterval, 5.0)
        XCTAssertEqual(prefs.temperatureUnit, .fahrenheit)
        XCTAssertFalse(prefs.showCPUInMenuBar)
        XCTAssertTrue(prefs.notificationsEnabled)
        XCTAssertEqual(prefs.cpuThreshold, 75.0)
        // Untouched keys still fall back to defaults.
        XCTAssertTrue(prefs.showRAMInMenuBar)
        XCTAssertEqual(prefs.ramThreshold, 90.0)
    }

    func testChangesArePersistedToUserDefaultsAfterDebounce() {
        let ud = makeIsolatedDefaults()
        let prefs = Preferences(userDefaults: ud)
        prefs.refreshInterval = 7.0
        prefs.notificationsEnabled = true

        let settled = expectation(description: "debounced persist fires")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settled.fulfill() }
        wait(for: [settled], timeout: 2.0)

        XCTAssertEqual(ud.double(forKey: "sv.pref.refreshInterval"), 7.0)
        XCTAssertTrue(ud.bool(forKey: "sv.pref.notificationsEnabled"))
    }
}
