//
//  UpdateChecker.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Tells the user when a newer SysVitals release is on GitHub.
//
//  Once a day (and on demand from Preferences) it asks GitHub's public
//  "latest release" endpoint for this repository and compares the release's
//  version with the running app's. The request carries only the app's version
//  in its User-Agent — nothing about the Mac or its usage — and uses an ETag
//  so an unchanged answer costs almost nothing. Turned off with Preferences →
//  Updates → "Check for updates automatically".
//
//  It never downloads or installs anything: SysVitals is ad-hoc signed, so the
//  UI points the user at the release page / zip instead. The latest release
//  seen is cached, so the menu bar badge survives a relaunch without a check.
//

import Foundation
import Combine

/// A published SysVitals release.
struct ReleaseInfo: Equatable, Codable {
    /// Version without the tag's leading "v", e.g. "1.3.0".
    let version: String
    let pageURL: URL
    /// The macOS zip attached to the release, if any.
    let downloadURL: URL?
    let publishedAt: Date?
    let notes: String

    /// Parses GitHub's `GET /repos/{owner}/{repo}/releases/latest` response.
    /// Drafts and pre-releases are ignored.
    static func parse(_ data: Data) -> ReleaseInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              (json["draft"] as? Bool) != true,
              (json["prerelease"] as? Bool) != true else { return nil }

        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        guard !version.isEmpty, version.first?.isNumber == true else { return nil }

        let assets = json["assets"] as? [[String: Any]] ?? []
        let zip = assets.first { ($0["name"] as? String)?.hasSuffix("-macOS.zip") == true }
            ?? assets.first { ($0["name"] as? String)?.hasSuffix(".zip") == true }
        let download = (zip?["browser_download_url"] as? String).flatMap(URL.init(string:))

        let published = (json["published_at"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }

        return ReleaseInfo(version: version, pageURL: page, downloadURL: download,
                           publishedAt: published, notes: json["body"] as? String ?? "")
    }
}

enum AppVersion {
    /// This build's version (CFBundleShortVersionString), or nil when not
    /// running from an app bundle — then update checks are skipped.
    static var current: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// Compares dotted versions numerically ("1.10.0" > "1.9.2"). A leading
    /// "v" is ignored, missing parts count as 0 ("1.2" == "1.2.0"), and a
    /// pre-release suffix sorts before the plain version ("1.3.0-beta" < "1.3.0").
    static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let (aParts, aSuffix) = split(a)
        let (bParts, bSuffix) = split(b)
        for i in 0..<max(aParts.count, bParts.count) {
            let x = i < aParts.count ? aParts[i] : 0
            let y = i < bParts.count ? bParts[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (aSuffix.isEmpty, bSuffix.isEmpty) {
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        default:            return aSuffix == bSuffix ? .orderedSame
                                 : (aSuffix < bSuffix ? .orderedAscending : .orderedDescending)
        }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == .orderedDescending
    }

    private static func split(_ version: String) -> ([Int], String) {
        var v = version.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("v") || v.hasPrefix("V") { v.removeFirst() }
        let pieces = v.split(separator: "-", maxSplits: 1)
        let numbers = (pieces.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
        return (numbers, pieces.count > 1 ? String(pieces[1]) : "")
    }
}

final class UpdateChecker: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case checked
        case failed(String)
    }

    /// GitHub repository the releases are published to.
    static let repository = "Lekejosh/sysvitals"
    static let checkInterval: TimeInterval = 86_400

    @Published private(set) var state: State = .idle
    @Published private(set) var latest: ReleaseInfo?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var skippedVersion: String?

    let currentVersion: String?

    /// The release to tell the user about: newer than this build and not skipped.
    var availableUpdate: ReleaseInfo? {
        Self.availableUpdate(latest: latest, current: currentVersion, skipped: skippedVersion)
    }

    /// Pure decision behind `availableUpdate` — unit tested.
    static func availableUpdate(latest: ReleaseInfo?, current: String?, skipped: String?) -> ReleaseInfo? {
        guard let latest, let current, AppVersion.isNewer(latest.version, than: current) else { return nil }
        if let skipped, AppVersion.compare(latest.version, skipped) != .orderedDescending { return nil }
        return latest
    }

    private let preferences: Preferences
    private let defaults: UserDefaults
    private let session: URLSession
    private var timer: Timer?
    private var etag: String?
    private var cancellables = Set<AnyCancellable>()

    private enum DK {
        static let latest      = "sv.update.latest"
        static let lastChecked = "sv.update.lastChecked"
        static let skipped     = "sv.update.skipped"
        static let etag        = "sv.update.etag"
    }

    init(currentVersion: String? = AppVersion.current,
         preferences: Preferences = .shared,
         defaults: UserDefaults = .standard,
         session: URLSession = .shared) {
        self.currentVersion = currentVersion
        self.preferences = preferences
        self.defaults = defaults
        self.session = session
        latest = defaults.data(forKey: DK.latest).flatMap { try? JSONDecoder().decode(ReleaseInfo.self, from: $0) }
        lastChecked = defaults.object(forKey: DK.lastChecked) as? Date
        skippedVersion = defaults.string(forKey: DK.skipped)
        etag = defaults.string(forKey: DK.etag)
    }

    /// Starts automatic checking: a first check shortly after launch if one is
    /// due, then hourly looks at whether a day has passed (timers don't fire
    /// during sleep, so this catches up after wake).
    func start() {
        guard currentVersion != nil else { return }
        preferences.$checkForUpdates
            .removeDuplicates()
            .sink { [weak self] enabled in
                if enabled { DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.checkIfDue() } }
            }
            .store(in: &cancellables)
        let timer = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in self?.checkIfDue() }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// User-initiated check (Preferences → Check Now). Runs even when
    /// automatic checks are off.
    func checkNow() {
        fetch()
    }

    /// Hides this version (and older ones); a newer release shows again.
    func skip(_ release: ReleaseInfo) {
        skippedVersion = release.version
        defaults.set(release.version, forKey: DK.skipped)
    }

    private func checkIfDue() {
        guard preferences.checkForUpdates, state != .checking else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < Self.checkInterval { return }
        fetch()
    }

    private func fetch() {
        guard let currentVersion, state != .checking,
              let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else { return }
        state = .checking

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("SysVitals/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if latest != nil, let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async { self?.handle(data: data, response: response, error: error) }
        }.resume()
    }

    private func handle(data: Data?, response: URLResponse?, error: Error?) {
        let now = Date()
        guard let http = response as? HTTPURLResponse else {
            state = .failed(error?.localizedDescription ?? "No response from GitHub.")
            return
        }
        switch http.statusCode {
        case 200:
            guard let data, let release = ReleaseInfo.parse(data) else {
                state = .failed("GitHub sent an unexpected response.")
                return
            }
            latest = release
            defaults.set(try? JSONEncoder().encode(release), forKey: DK.latest)
            etag = http.value(forHTTPHeaderField: "ETag")
            defaults.set(etag, forKey: DK.etag)
        case 304:
            break   // unchanged since the cached release
        case 404:
            // No published releases yet.
            latest = nil
            defaults.removeObject(forKey: DK.latest)
        default:
            state = .failed("GitHub returned HTTP \(http.statusCode).")
            return
        }
        lastChecked = now
        defaults.set(now, forKey: DK.lastChecked)
        state = .checked
    }
}
