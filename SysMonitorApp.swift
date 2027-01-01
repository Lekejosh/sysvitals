//
//  SysMonitorApp.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  @main entry point — NSStatusItem + NSPopover driven by AppDelegate.
//
//  No Dock icon or app-switcher entry: `LSUIElement = YES` in Info.plist hides
//  both, and NSApp.setActivationPolicy(.accessory) below is a runtime safety
//  net in case the plist key is ever missing.
//
//  Menu bar shows live metrics using the system accent color, e.g.
//  "[mark] CPU:12%  RAM:45%  ↓9KB/s ↑2KB/s" — clicking it toggles the popover panel.
//

import SwiftUI
import AppKit
import Combine

// MARK: - App Entry Point

@main
struct SysVitalsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // Satisfies the SwiftUI compiler (every App needs ≥1 Scene) without
        // creating any visible window. Preferences is a plain AppKit window
        // managed by AppDelegate — see openPreferences() — because the SwiftUI
        // `Settings` scene's `showSettingsWindow:` action isn't reliably wired
        // into the responder chain for `.accessory`-policy (menu-bar-only) apps.
        Settings { EmptyView() }
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem:          NSStatusItem!
    private var popover:             NSPopover!
    private let monitor            = SystemMonitor()
    private let preferences        = Preferences.shared
    private let updateChecker      = UpdateChecker()
    private let publicIP           = PublicIPLookup()
    private var markImage:           NSImage?
    private var badgedMarkImage:     NSImage?
    private var notificationManager: NotificationManager?
    private var outsideClickMonitor: Any?
    private var cancellables        = Set<AnyCancellable>()
    private var preferencesWindowController: NSWindowController?

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildStatusItem()
        buildPopover()
        subscribeToMetrics()
        subscribeToPreferences()
        notificationManager = NotificationManager(monitor: monitor, preferences: preferences)
        observeSleep()
        subscribeToUpdates()
        updateChecker.start()
        subscribeToNetworkChanges()
        publicIP.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.flushNow()
        monitor.stopMonitoring()
    }

    /// A machine that's asleep isn't polling, but the currently-open history
    /// bucket and the data-usage counters should still be saved at the moment
    /// sleep begins rather than lost if the app doesn't wake again first.
    private func observeSleep() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue (queue: .main above).
            MainActor.assumeIsolated { self?.monitor.flushNow() }
        }
    }

    // MARK: - Status Item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let btn = statusItem.button else { return }

        // Vitals-trace mark (icon/SysVitalsTemplate.svg), rendered as a template
        // image so macOS handles dark/light mode and accent-color tinting.
        if let url = Bundle.main.url(forResource: "SysVitalsTemplate", withExtension: "svg"),
           let mark = NSImage(contentsOf: url) {
            mark.size = NSSize(width: 22, height: 16)
            mark.isTemplate = true
            markImage = mark
            badgedMarkImage = MenuBarMark.badged(mark)
            btn.image = mark
            btn.imagePosition = .imageLeft
        } else {
            // Fallback SF Symbol
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            let symbol = NSImage(systemSymbolName: "waveform.path.ecg",
                                 accessibilityDescription: "SysVitals")?
                             .withSymbolConfiguration(cfg)
            markImage = symbol
            badgedMarkImage = symbol.map(MenuBarMark.badged)
            btn.image = symbol
            btn.imagePosition = .imageLeft
        }

        // Monospaced digits prevent the button width from jumping on every tick
        btn.font  = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        btn.title = "  Loading…"

        btn.action = #selector(handleClick(_:))
        btn.target = self
    }

    // MARK: - Popover

    private func buildPopover() {
        let vc = NSHostingController(rootView: DropdownView(
            monitor: monitor,
            updates: updateChecker,
            publicIP: publicIP,
            onPreferences: { [weak self] in self?.openPreferences() },
            onHistory: { [weak self] in self?.openHistory() }
        ))
        // The panel sizes itself to its content (sections expand/collapse).
        vc.sizingOptions = .preferredContentSize
        popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior    = .applicationDefined
        popover.animates    = true
    }

    // MARK: - Public IP

    /// Looks the public IP up again whenever the route to the internet
    /// changes (network, LAN address, or VPN).
    private func subscribeToNetworkChanges() {
        monitor.$networkDetails
            .sink { [weak self] details in
                self?.publicIP.networkChanged(routeKey: details.routeKey, connected: details.isConnected)
            }
            .store(in: &cancellables)
    }

    // MARK: - Update badge

    /// Puts a dot on the menu bar mark while a newer release is available
    /// (and not skipped), so it's noticeable without opening the panel.
    private func subscribeToUpdates() {
        updateChecker.objectWillChange
            .receive(on: RunLoop.main)   // objectWillChange fires before the new value is set
            .sink { [weak self] in self?.refreshUpdateBadge() }
            .store(in: &cancellables)
        refreshUpdateBadge()
    }

    private func refreshUpdateBadge() {
        guard let button = statusItem.button else { return }
        let update = updateChecker.availableUpdate
        button.image = update == nil ? markImage : badgedMarkImage
        button.setAccessibilityLabel(update.map { "SysVitals — version \($0.version) available" } ?? "SysVitals")
        button.toolTip = update.map { "SysVitals \($0.version) is available" }
    }

    // MARK: - Menu bar title

    /// Rebuilds the title once per tick (after every metric has updated) and
    /// whenever a menu-bar preference changes.
    private func subscribeToMetrics() {
        monitor.didUpdate
            .merge(with: preferences.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] in self?.updateTitle() }
            .store(in: &cancellables)
    }

    private func updateTitle() {
        statusItem.button?.title = MenuBarTitle.build(
            cpu: monitor.cpuUsage, ram: monitor.memoryUsage,
            temperature: monitor.cpuTemperature, thermalState: monitor.thermalState,
            downBps: monitor.downloadBytesPerSec, upBps: monitor.uploadBytesPerSec,
            showCPU: preferences.showCPUInMenuBar, showRAM: preferences.showRAMInMenuBar,
            showNetwork: preferences.showNetworkInMenuBar, showTemperature: preferences.showTempInMenuBar,
            unit: preferences.temperatureUnit,
            gpu: monitor.gpuUsage, showGPU: preferences.showGPUInMenuBar)
    }

    private func subscribeToPreferences() {
        preferences.$refreshInterval
            .removeDuplicates()
            .sink { [weak self] interval in self?.monitor.updateRefreshInterval(interval) }
            .store(in: &cancellables)
    }

    // MARK: - Preferences

    /// Opens (or focuses) a plain AppKit window hosting `PreferencesView`.
    /// Not routed through SwiftUI's `Settings` scene — that relies on an action
    /// (`showSettingsWindow:`) that macOS wires up via the app's main menu, which
    /// `.accessory`-policy menu-bar apps like this one don't reliably have.
    private func openPreferences() {
        closePopover()

        if preferencesWindowController == nil {
            let hosting = NSHostingController(rootView: PreferencesView(
                preferences: preferences,
                historyRecorder: monitor.historyRecorder,
                updates: updateChecker,
                onOpenHistory: { [weak self] in self?.openHistory() }
            ))
            let window = NSWindow(contentViewController: hosting)
            window.title = "SysVitals Preferences"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            preferencesWindowController = NSWindowController(window: window)
        }

        NSApp.activate(ignoringOtherApps: true)
        preferencesWindowController?.showWindow(nil)
        preferencesWindowController?.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - History

    private func openHistory() {
        closePopover()
        HistoryWindowController.shared.show(historyRecorder: monitor.historyRecorder)
    }

    // MARK: - Toggle

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        popover.isShown ? closePopover() : openPopover(from: sender)
    }

    private func openPopover(from button: NSStatusBarButton) {
        monitor.setPanelVisible(true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in self?.closePopover() }
    }

    private func closePopover() {
        monitor.setPanelVisible(false)
        popover.performClose(nil)
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
    }
}
