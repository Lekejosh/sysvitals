//
//  HistoryWindowController.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Plain AppKit window hosting HistoryView (same pattern AppDelegate uses
//  for the Preferences window). Singleton: reopening brings the existing
//  window to front instead of creating a duplicate — and reloads its data,
//  since the window (and its view model) outlive each open/close.
//

import AppKit
import SwiftUI

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    static let shared = HistoryWindowController()

    private var model: HistoryViewModel?

    private convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1_040, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.title = "SysVitals History"
        window.minSize = NSSize(width: 900, height: 620)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("SysVitalsHistoryWindow")
        if !window.setFrameUsingName("SysVitalsHistoryWindow") { window.center() }
        self.init(window: window)
        window.delegate = self
    }

    func show(historyRecorder: HistoryRecorder) {
        if let model {
            model.refresh()
        } else {
            let model = HistoryViewModel(historyRecorder: historyRecorder)
            self.model = model
            let hosting = NSHostingController(rootView: HistoryView(model: model))
            // Only enforce the minimum size; the window stays freely resizable
            // and keeps its saved frame instead of snapping to SwiftUI's ideal size.
            hosting.sizingOptions = [.minSize]
            let savedFrame = window?.frame
            window?.contentViewController = hosting
            if let savedFrame { window?.setFrame(savedFrame, display: false) }
        }
        model?.startAutoRefresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model?.stopAutoRefresh()
    }
}
