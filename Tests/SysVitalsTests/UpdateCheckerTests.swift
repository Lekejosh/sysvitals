//
//  UpdateCheckerTests.swift
//  SysVitalsTests
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Covers update detection without touching the network: version
//  comparison, parsing GitHub's latest-release JSON, the "is there an update
//  to show?" decision (including skipped versions), and what persists across
//  launches.
//

import XCTest
import AppKit
@testable import SysVitals

final class UpdateCheckerTests: XCTestCase {

    // MARK: - Version comparison

    func testCompare_numericNotLexical() {
        XCTAssertTrue(AppVersion.isNewer("1.10.0", than: "1.9.2"))
        XCTAssertTrue(AppVersion.isNewer("2.0", than: "1.99.99"))
        XCTAssertFalse(AppVersion.isNewer("1.2.0", than: "1.10.0"))
    }

    func testCompare_leadingVAndMissingPartsAreEqual() {
        XCTAssertEqual(AppVersion.compare("v1.2.0", "1.2"), .orderedSame)
        XCTAssertFalse(AppVersion.isNewer("1.2", than: "1.2.0"))
    }

    func testCompare_preReleaseSortsBeforeRelease() {
        XCTAssertTrue(AppVersion.isNewer("1.3.0", than: "1.3.0-beta.2"))
        XCTAssertTrue(AppVersion.isNewer("1.3.0-beta.1", than: "1.2.0"))
        XCTAssertEqual(AppVersion.compare("1.3.0-beta.1", "1.3.0-beta.2"), .orderedAscending)
    }

    // MARK: - Parsing GitHub's response

    private func releaseJSON(tag: String = "v1.3.0", draft: Bool = false, prerelease: Bool = false,
                             assets: [[String: Any]]? = nil) -> Data {
        let json: [String: Any] = [
            "tag_name": tag,
            "name": tag,
            "html_url": "https://github.com/Lekejosh/sysvitals/releases/tag/\(tag)",
            "draft": draft,
            "prerelease": prerelease,
            "published_at": "2027-01-15T10:30:00Z",
            "body": "### Added\n- Things",
            "assets": assets ?? [
                ["name": "checksums.txt", "browser_download_url": "https://example.com/checksums.txt"],
                ["name": "SysVitals-1.3.0-macOS.zip",
                 "browser_download_url": "https://github.com/Lekejosh/sysvitals/releases/download/v1.3.0/SysVitals-1.3.0-macOS.zip"],
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }

    func testParse_realisticRelease() throws {
        let release = try XCTUnwrap(ReleaseInfo.parse(releaseJSON()))
        XCTAssertEqual(release.version, "1.3.0")
        XCTAssertEqual(release.pageURL.absoluteString, "https://github.com/Lekejosh/sysvitals/releases/tag/v1.3.0")
        XCTAssertEqual(release.downloadURL?.lastPathComponent, "SysVitals-1.3.0-macOS.zip",
                       "picks the macOS zip, not other assets")
        XCTAssertEqual(release.publishedAt, ISO8601DateFormatter().date(from: "2027-01-15T10:30:00Z"))
        XCTAssertEqual(release.notes, "### Added\n- Things")
    }

    func testParse_noZipAttachedFallsBackToNoDownloadURL() throws {
        let release = try XCTUnwrap(ReleaseInfo.parse(releaseJSON(assets: [])))
        XCTAssertNil(release.downloadURL)
    }

    func testParse_ignoresDraftsPreReleasesAndNonVersionTags() {
        XCTAssertNil(ReleaseInfo.parse(releaseJSON(draft: true)))
        XCTAssertNil(ReleaseInfo.parse(releaseJSON(prerelease: true)))
        XCTAssertNil(ReleaseInfo.parse(releaseJSON(tag: "nightly")))
        XCTAssertNil(ReleaseInfo.parse(Data("not json".utf8)))
    }

    // MARK: - Should an update be shown?

    private func release(_ version: String) -> ReleaseInfo {
        ReleaseInfo(version: version, pageURL: URL(string: "https://example.com/\(version)")!,
                    downloadURL: nil, publishedAt: nil, notes: "")
    }

    func testAvailableUpdate_onlyWhenNewerThanInstalled() {
        XCTAssertEqual(UpdateChecker.availableUpdate(latest: release("1.3.0"), current: "1.2.0", skipped: nil)?.version, "1.3.0")
        XCTAssertNil(UpdateChecker.availableUpdate(latest: release("1.2.0"), current: "1.2.0", skipped: nil))
        XCTAssertNil(UpdateChecker.availableUpdate(latest: release("1.1.0"), current: "1.2.0", skipped: nil),
                     "a build newer than the latest release (e.g. from source) isn't nagged")
        XCTAssertNil(UpdateChecker.availableUpdate(latest: nil, current: "1.2.0", skipped: nil))
        XCTAssertNil(UpdateChecker.availableUpdate(latest: release("1.3.0"), current: nil, skipped: nil),
                     "development builds without a bundle version never show updates")
    }

    func testAvailableUpdate_skipHidesThatVersionButNotANewerOne() {
        XCTAssertNil(UpdateChecker.availableUpdate(latest: release("1.3.0"), current: "1.2.0", skipped: "1.3.0"))
        XCTAssertEqual(UpdateChecker.availableUpdate(latest: release("1.4.0"), current: "1.2.0", skipped: "1.3.0")?.version,
                       "1.4.0")
    }

    // MARK: - Persistence

    private func isolatedDefaults() -> UserDefaults {
        let name = "SysVitalsUpdateTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testCachedReleaseAndSkipSurviveRelaunch() throws {
        let defaults = isolatedDefaults()
        defaults.set(try JSONEncoder().encode(release("1.3.0")), forKey: "sv.update.latest")
        let prefs = Preferences(userDefaults: defaults)

        let first = UpdateChecker(currentVersion: "1.2.0", preferences: prefs, defaults: defaults)
        XCTAssertEqual(first.availableUpdate?.version, "1.3.0", "cached release shows the badge before any check")

        first.skip(try XCTUnwrap(first.availableUpdate))
        XCTAssertNil(first.availableUpdate)

        let relaunched = UpdateChecker(currentVersion: "1.2.0", preferences: prefs, defaults: defaults)
        XCTAssertNil(relaunched.availableUpdate, "a skipped version stays skipped after relaunch")
    }

    func testCheckForUpdatesDefaultsOn() {
        XCTAssertTrue(Preferences(userDefaults: isolatedDefaults()).checkForUpdates)
    }

    // MARK: - Menu bar badge

    func testBadgedMarkStaysATemplateWithRoomForTheBadge() {
        let base = NSImage(size: NSSize(width: 22, height: 16))
        base.isTemplate = true
        let badged = MenuBarMark.badged(base)
        XCTAssertTrue(badged.isTemplate, "must stay a template so macOS tints it")
        XCTAssertEqual(badged.size, NSSize(width: 25, height: 16))
    }
}
