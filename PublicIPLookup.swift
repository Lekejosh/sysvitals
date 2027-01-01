//
//  PublicIPLookup.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  The address the internet sees this Mac as (its router's, or a VPN's exit
//  address) — which only an outside server can tell you.
//
//  Asks Cloudflare's trace endpoint, which answers in plain text with the
//  caller's IP and country. It's looked up when the route to the internet
//  changes (a different network, LAN address, or VPN — see
//  NetworkDetails.routeKey), every 30 minutes otherwise, and on demand.
//  Cloudflare sees the request, as any website would. Turned off with
//  Preferences → Network → "Look up public IP address".
//

import Foundation
import Combine
import Darwin

final class PublicIPLookup: ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case failed(String)
        case offline
        case disabled
    }

    @Published private(set) var address: String?
    /// ISO country code reported for the address ("NG").
    @Published private(set) var countryCode: String?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var state: State = .idle

    static let endpoint = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    static let refreshInterval: TimeInterval = 30 * 60

    /// "Nigeria", or the code itself when the system has no name for it.
    var countryName: String? {
        countryCode.map { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
    }

    private let preferences: Preferences
    private let session: URLSession
    private var routeKey: String?
    private var connected = true
    private var timer: Timer?
    private var pending: DispatchWorkItem?
    private var cancellables = Set<AnyCancellable>()

    init(preferences: Preferences = .shared, session: URLSession = .shared) {
        self.preferences = preferences
        self.session = session
    }

    func start() {
        preferences.$lookUpPublicIP
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                if enabled {
                    self.state = .idle
                    self.scheduleRefresh(after: 0.5)
                } else {
                    self.pending?.cancel()
                    self.address = nil
                    self.countryCode = nil
                    self.state = .disabled
                }
            }
            .store(in: &cancellables)

        let timer = Timer(timeInterval: 5 * 60, repeats: true) { [weak self] _ in self?.refreshIfStale() }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Called whenever the local network picture updates (every tick is fine —
    /// only a changed route triggers a lookup). Waits a moment so a network
    /// that's still coming up has settled.
    func networkChanged(routeKey: String, connected: Bool) {
        self.connected = connected
        guard routeKey != self.routeKey else { return }
        self.routeKey = routeKey
        guard connected else {
            pending?.cancel()
            address = nil
            countryCode = nil
            if preferences.lookUpPublicIP { state = .offline }
            return
        }
        scheduleRefresh(after: 2)
    }

    /// User-initiated refresh (the ↻ button).
    func refresh() {
        scheduleRefresh(after: 0)
    }

    private func refreshIfStale() {
        guard let updatedAt else { scheduleRefresh(after: 0); return }
        if Date().timeIntervalSince(updatedAt) >= Self.refreshInterval { scheduleRefresh(after: 0) }
    }

    private func scheduleRefresh(after delay: TimeInterval) {
        guard preferences.lookUpPublicIP, connected else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fetch() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func fetch() {
        guard preferences.lookUpPublicIP, connected, state != .loading else { return }
        state = .loading
        var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        let version = AppVersion.current ?? "dev"
        request.setValue("SysVitals/\(version)", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async { self?.handle(data: data, response: response, error: error) }
        }.resume()
    }

    private func handle(data: Data?, response: URLResponse?, error: Error?) {
        guard preferences.lookUpPublicIP else { state = .disabled; return }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let data, let body = String(data: data, encoding: .utf8),
              let result = Self.parseTrace(body) else {
            state = .failed(error?.localizedDescription ?? "The lookup service didn't answer as expected.")
            return
        }
        address = result.ip
        countryCode = result.country
        updatedAt = Date()
        state = .idle
    }

    // MARK: - Parsing (pure — unit tested)

    /// Parses Cloudflare's `key=value` trace lines. Returns nil unless `ip`
    /// is a valid IPv4 or IPv6 address. Country is dropped when it's not a
    /// two-letter code (Cloudflare uses "XX" for unknown and "T1" for Tor).
    static func parseTrace(_ body: String) -> (ip: String, country: String?)? {
        var fields: [String: String] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            guard let eq = line.firstIndex(of: "=") else { continue }
            fields[String(line[..<eq])] = String(line[line.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
        }
        guard let ip = fields["ip"], isValidIP(ip) else { return nil }
        var country = fields["loc"]?.uppercased()
        if let code = country, code.count != 2 || code == "XX" || !code.allSatisfy(\.isLetter) { country = nil }
        return (ip, country)
    }

    static func isValidIP(_ text: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }
}

#if DEBUG
extension PublicIPLookup {
    /// A fixed answer for SwiftUI previews and snapshot renders (debug builds only).
    func setPreviewValue(address: String?, country: String?, state: State = .idle) {
        self.address = address
        self.countryCode = country
        self.updatedAt = address == nil ? nil : Date()
        self.state = state
    }
}
#endif
