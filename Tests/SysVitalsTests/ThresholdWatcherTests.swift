//
//  ThresholdWatcherTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers the hysteresis state machine behind threshold alerts: fires once on
//  crossing, stays quiet while above, and re-arms after dropping back below.
//

import XCTest
@testable import SysVitals

final class ThresholdWatcherTests: XCTestCase {

    func testFiresOnceWhenCrossingUp() {
        var watcher = ThresholdWatcher()
        XCTAssertFalse(watcher.evaluate(value: 50, threshold: 90))
        XCTAssertTrue(watcher.evaluate(value: 91, threshold: 90))
    }

    func testDoesNotRefireWhileStayingAboveThreshold() {
        var watcher = ThresholdWatcher()
        XCTAssertTrue(watcher.evaluate(value: 95, threshold: 90))
        XCTAssertFalse(watcher.evaluate(value: 96, threshold: 90))
        XCTAssertFalse(watcher.evaluate(value: 99, threshold: 90))
    }

    func testRefiresAfterDroppingBelowAndCrossingAgain() {
        var watcher = ThresholdWatcher()
        XCTAssertTrue(watcher.evaluate(value: 95, threshold: 90))
        XCTAssertFalse(watcher.evaluate(value: 80, threshold: 90))  // drops below, re-arms
        XCTAssertTrue(watcher.evaluate(value: 92, threshold: 90))   // crosses again, fires
    }

    func testFiresImmediatelyIfAlreadyAtOrAboveThresholdOnFirstCall() {
        var watcher = ThresholdWatcher()
        XCTAssertTrue(watcher.evaluate(value: 90, threshold: 90))
    }

    func testStaysQuietWhileBelowThreshold() {
        var watcher = ThresholdWatcher()
        XCTAssertFalse(watcher.evaluate(value: 10, threshold: 90))
        XCTAssertFalse(watcher.evaluate(value: 50, threshold: 90))
        XCTAssertFalse(watcher.evaluate(value: 89, threshold: 90))
    }
}
