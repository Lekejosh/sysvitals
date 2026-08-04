// SysMonitorApp.swift
// @main entry point — NSStatusItem + NSPopover driven by AppDelegate.
//
// ─────────────────────────────────────────────────────────────────────────────
// Info.plist  (required — add to your target's Info tab in Xcode):
//
//   Key   : Application is agent (UIElement)   /  LSUIElement
//   Type  : Boolean
//   Value : YES
//
// This hides the Dock icon and app-switcher entry.
// NSApp.setActivationPolicy(.accessory) below is a runtime safety net in case
// the plist key is not yet set during development.
// ─────────────────────────────────────────────────────────────────────────────
//
// Menu bar shows live metrics using system accent color:
//   [logo] CPU:12%  RAM:45%  ↓9KB/s ↑2KB/s
//
// Clicking the item toggles the popover panel.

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

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem:          NSStatusItem!
    private var popover:             NSPopover!
    private let monitor            = SystemMonitor()
    private let preferences        = Preferences.shared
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stopMonitoring()
    }

    // MARK: - Status Item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let btn = statusItem.button else { return }

        // Use logo.png tinted with the system accent color.
        // Render as template so macOS handles dark/light mode and active state automatically.
        if let logo = NSImage(named: "logo") {
            let sized = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                logo.draw(in: rect)
                return true
            }
            sized.isTemplate = true   // lets the system tint it with accent color
            btn.image = sized
            btn.imagePosition = .imageLeft
        } else {
            // Fallback SF Symbol
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            btn.image = NSImage(systemSymbolName: "waveform.path.ecg",
                                accessibilityDescription: "SysVitals")?
                            .withSymbolConfiguration(cfg)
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
            onPreferences: { [weak self] in self?.openPreferences() }
        ))
        popover = NSPopover()
        popover.contentViewController = vc
        popover.contentSize = NSSize(width: 280, height: 640)
        popover.behavior    = .applicationDefined
        popover.animates    = true
    }

    // MARK: - Multi-metric Status Bar (Combine)

    private func subscribeToMetrics() {
        let group1 = monitor.$cpuUsage
            .combineLatest(monitor.$memoryUsage, monitor.$cpuTemperature)

        let group2 = monitor.$downloadSpeed
            .combineLatest(monitor.$uploadSpeed, monitor.$thermalState)

        let group3 = preferences.$showCPUInMenuBar
            .combineLatest(preferences.$showRAMInMenuBar,
                           preferences.$showNetworkInMenuBar,
                           preferences.$showTempInMenuBar)
            .combineLatest(preferences.$temperatureUnit)

        group1
            .combineLatest(group2, group3)
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] g1, g2, g3 in
                guard let self = self else { return }
                let (cpu, ram, temp)                    = g1
                let (dl, ul, thermal)                   = g2
                let ((showCPU, showRAM, showNet, showTemp), unit) = g3
                self.statusItem.button?.title = Self.buildTitle(
                    cpu: cpu, ram: ram, temp: temp, dl: dl, ul: ul, thermalState: thermal,
                    showCPU: showCPU, showRAM: showRAM, showNet: showNet, showTemp: showTemp,
                    unit: unit)
            }
            .store(in: &cancellables)
    }

    private func subscribeToPreferences() {
        preferences.$refreshInterval
            .removeDuplicates()
            .sink { [weak self] interval in self?.monitor.updateRefreshInterval(interval) }
            .store(in: &cancellables)
    }

    /// Compact menu-bar label. Which sections appear is user-configurable via
    /// Preferences; temperature honors the chosen °C/°F unit.
    /// On Apple Silicon (no SMC °C) shows a thermal warning only when state is elevated,
    /// keeping the bar clean at nominal temperature.
    private static func buildTitle(cpu: Double, ram: Double, temp: Double,
                                   dl: String, ul: String,
                                   thermalState: ProcessInfo.ThermalState,
                                   showCPU: Bool, showRAM: Bool, showNet: Bool, showTemp: Bool,
                                   unit: Preferences.TemperatureUnit) -> String {
        var parts: [String] = []
        if showCPU { parts.append(String(format: "CPU:%.0f%%", cpu)) }
        if showRAM { parts.append(String(format: "RAM:%.0f%%", ram)) }
        if showNet {
            parts.append("↓\(dl.replacingOccurrences(of: " ", with: "")) ↑\(ul.replacingOccurrences(of: " ", with: ""))")
        }
        if showTemp {
            if temp > 1 {
                let displayTemp = unit == .celsius ? temp : Support.celsiusToFahrenheit(temp)
                let suffix = unit == .celsius ? "°C" : "°F"
                parts.append(String(format: "%.0f%@", displayTemp, suffix))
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

    // MARK: - Preferences

    /// Opens (or focuses) a plain AppKit window hosting `PreferencesView`.
    /// Not routed through SwiftUI's `Settings` scene — that relies on an action
    /// (`showSettingsWindow:`) that macOS wires up via the app's main menu, which
    /// `.accessory`-policy menu-bar apps like this one don't reliably have.
    private func openPreferences() {
        closePopover()

        if preferencesWindowController == nil {
            let hosting = NSHostingController(rootView: PreferencesView(preferences: preferences))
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

    // MARK: - Toggle

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        popover.isShown ? closePopover() : openPopover(from: sender)
    }

    private func openPopover(from button: NSStatusBarButton) {
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in self?.closePopover() }
    }

    private func closePopover() {
        popover.performClose(nil)
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
    }
}
