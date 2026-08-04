# Changelog

All notable changes to SysVitals are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning follows [Semantic Versioning](https://semver.org/).

---

## [Unreleased]

---

## [1.1.0] — 2026-08-04

### Added
- **Preferences window** (gear icon in the panel) — refresh interval (1–10s), °C/°F unit,
  per-metric menu bar visibility, and threshold alert toggles/values, persisted via `UserDefaults`
- **History sparklines** — rolling ~2-minute CPU and Memory history rendered as mini charts
  under each metric row (Swift Charts)
- **Threshold alerts** — opt-in local notification (`UserNotifications`) when CPU, Memory,
  or Disk usage crosses a user-set threshold; fires once per crossing via a hysteresis watcher,
  not once per poll
- Unit test target (`SysVitalsTests`) covering byte/speed formatting, CPU delta math, SMC
  temperature decoding, threshold-crossing logic, and preferences persistence
- Redesigned app icon and menu bar mark (`icon/` — see `icon/README.md` for the design
  rationale): a vitals-trace glyph replaces the old stock microchip/heartbeat `logo.png`,
  with a dedicated small-size reduced mark so the menu bar icon and header badge stay legible
- GitHub Actions CI (`swift build` + `swift test` on every push/PR), issue and PR templates

### Changed
- README trimmed to focus on install/use; contributor-facing detail (project structure,
  architecture notes) now lives only in `CONTRIBUTING.md` to avoid the two drifting apart

### Fixed
- `currentSSID` no longer stays `nil` until Wi-Fi traffic has accumulated since the last reset —
  it now always reflects the live connection
- Location Services authorization was never requested, so `CWInterface.ssid()` always returned
  `nil` and per-network Wi-Fi data usage never appeared — now requested once at launch
- `build.sh` now builds for the host's actual architecture (`uname -m`) instead of hardcoding
  `arm64`, so Intel Macs get a working build
- `build.sh` launched two processes on every run (LaunchAgent `RunAtLoad` plus a redundant
  `open` call); removed the redundant call and added `LSMultipleInstancesProhibited`

---

## [1.0.0] — 2026-06-09

### Added
- Menu bar app with live **CPU**, **RAM**, **Disk**, and **Network** metrics
- Dynamic menu bar label showing all key stats at a glance — no need to open the panel
- Clean SwiftUI popover panel (280pt wide) with animated progress bars
- **CPU temperature** — exact °C via IOKit SMC on Intel; thermal state badge on Apple Silicon
- **Live network speeds** — Download / Upload in KB/s or MB/s via `getifaddrs`
- **Cumulative data usage** — per-interface totals persisted across restarts via `UserDefaults`
- **Reset** button to zero all network counters
- Collapsible "By Interface" breakdown showing per-adapter download and upload totals
- **System accent color** theming — header badge and accent elements follow  
  System Settings → General → Accent Color automatically
- **Logo.png** used as the app icon and menu bar icon (template rendering for dark/light mode)
- `build.sh` — one-command build, bundle assembly, ad-hoc signing, and LaunchAgent registration
- **Auto-start at login** via `launchd` LaunchAgent with crash recovery
- **No Dock icon / no app-switcher entry** — pure background agent (`LSUIElement = YES`)
- Safe memory management: `vm_deallocate` for all `host_processor_info` buffers;  
  `freeifaddrs` for all `getifaddrs` allocations
- MIT License, `.gitignore`, `CONTRIBUTING.md`

### Technical
- AppKit `NSStatusItem` + `NSPopover` bridge (no SwiftUI `MenuBarExtra`)
- All system polling on a private serial `DispatchQueue`
- Combine `combineLatest` + 60ms debounce for menu bar title updates
- `ProcessInfo.thermalState` for Apple Silicon temperature (M-series chips)
- `SCNetworkInterfaceCopyAll` for human-readable interface names (Wi-Fi, VPN, Ethernet)
