//
//  HistoryWifiView.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Per-SSID data usage over the selected range, as a ranked meter list: one
//  row per network, largest first, each with a bar split into download and
//  upload. Respects the same Location Services gate the menu bar panel does
//  (see WifiLocationAuthorizer in SystemMonitor.swift) — if SSID resolution
//  was never authorized, it explains why rather than showing an empty list.
//

import SwiftUI

struct HistoryWifiView: View {
    let totals: [(ssid: String, down: UInt64, up: UInt64)]
    let authorized: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Usage by Wi-Fi network").font(.system(size: 13, weight: .semibold))
                    Text("Traffic over Wi-Fi, attributed to the network the Mac was joined to.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 12) {
                    legendItem(Theme.download, "Download")
                    legendItem(Theme.upload, "Upload")
                }
            }

            if !authorized && totals.isEmpty {
                explanation
            } else if totals.isEmpty {
                Text("No Wi-Fi usage recorded in this range.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                let maxTotal = totals.map { $0.down + $0.up }.max() ?? 1
                VStack(spacing: 14) {
                    ForEach(totals, id: \.ssid) { entry in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: "wifi")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                Text(entry.ssid)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text("↓ \(Format.bytes(entry.down))   ↑ \(Format.bytes(entry.up))")
                                    .font(.system(size: 11))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(Format.bytes(entry.down + entry.up))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .monospacedDigit()
                                    .frame(minWidth: 72, alignment: .trailing)
                            }
                            SplitBar(down: entry.down, up: entry.up, scaleMax: maxTotal, height: 8)
                        }
                    }
                }
                if !authorized {
                    Label("Location Services is off for SysVitals, so new Wi-Fi usage can't be attributed to a network.",
                          systemImage: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func legendItem(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 8)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private var explanation: some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Wi-Fi network names unavailable")
                .font(.system(size: 13, weight: .semibold))
            Text("""
                macOS requires Location Services authorization to report which Wi-Fi \
                network you're connected to. SysVitals never reads your location. Grant access in \
                System Settings → Privacy & Security → Location Services to track usage per network.
                """)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}
