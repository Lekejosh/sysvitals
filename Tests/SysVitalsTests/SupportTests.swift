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
}
