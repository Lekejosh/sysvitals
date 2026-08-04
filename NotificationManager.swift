//
//  NotificationManager.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Watches CPU / memory / disk usage against user-set thresholds and posts a
//  local notification the moment each one is crossed. Uses ThresholdWatcher
//  (pure hysteresis state machine) so a metric sitting above its threshold
//  only fires once per crossing, not once per 2s poll.
//

import Foundation
import Combine
import UserNotifications

final class NotificationManager {
    private let center = UNUserNotificationCenter.current()
    private let preferences: Preferences

    private var cpuWatcher  = ThresholdWatcher()
    private var ramWatcher  = ThresholdWatcher()
    private var diskWatcher = ThresholdWatcher()

    private var cancellable: AnyCancellable?

    init(monitor: SystemMonitor, preferences: Preferences = .shared) {
        self.preferences = preferences
        requestAuthorization()

        cancellable = monitor.$cpuUsage
            .combineLatest(monitor.$memoryUsage, monitor.$diskUsage)
            .sink { [weak self] cpu, ram, disk in
                self?.evaluate(cpu: cpu, ram: ram, disk: disk)
            }
    }

    private func requestAuthorization() {
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func evaluate(cpu: Double, ram: Double, disk: Double) {
        guard preferences.notificationsEnabled else { return }

        if cpuWatcher.evaluate(value: cpu, threshold: preferences.cpuThreshold) {
            notify(title: "High CPU Usage",
                   body: String(format: "CPU usage reached %.0f%%.", cpu))
        }
        if ramWatcher.evaluate(value: ram, threshold: preferences.ramThreshold) {
            notify(title: "High Memory Usage",
                   body: String(format: "Memory usage reached %.0f%%.", ram))
        }
        if diskWatcher.evaluate(value: disk, threshold: preferences.diskThreshold) {
            notify(title: "Low Disk Space",
                   body: String(format: "Disk usage reached %.0f%%.", disk))
        }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body  = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        center.add(request)
    }
}
