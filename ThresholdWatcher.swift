//
//  ThresholdWatcher.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Pure hysteresis state machine: fires once when a value crosses up through
//  a threshold, then stays quiet until the value drops back below it and
//  crosses again. Kept dependency-free (no UserNotifications) so it can be
//  unit-tested in isolation from the notification-center plumbing.
//

struct ThresholdWatcher {
    private var armed = true

    /// Returns `true` exactly on the sample where `value` first reaches or
    /// exceeds `threshold` after having been below it (or on the very first
    /// call, if already at/above threshold).
    mutating func evaluate(value: Double, threshold: Double) -> Bool {
        if value >= threshold {
            guard armed else { return false }
            armed = false
            return true
        } else {
            armed = true
            return false
        }
    }
}
