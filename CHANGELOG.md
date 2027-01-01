# Changelog

All notable changes to SysVitals are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning follows [Semantic Versioning](https://semver.org/).

---

## [Unreleased]

### Fixed
- `./build.sh` could package a stale binary: newer Swift toolchains write builds to
  `.build/out/Products/Release` (shared by every architecture), but the script assumed the older
  per-architecture folders and only checked that a file existed there. The 1.2.1 download was
  built from 1.2.0's code this way. The script now asks SwiftPM where the product is, copies each
  architecture out before the next build, checks each binary's architecture, and stops when a
  build fails instead of continuing with whatever binary was left behind

## [1.3.0] — 2027-01-01

### Added
- **IP addresses and connection details** in the panel's Network tile: your local (LAN) IP and
  the interface it's on, and your public IP with its country. Click any address to copy it.
  "More details" adds the router, DNS servers, IPv6 (when the network provides a real one),
  VPN tunnel addresses, and Wi-Fi signal (dBm and quality), channel, band, width, link speed,
  Wi-Fi standard, and security. With a full-tunnel VPN, "Local IP" stays the LAN address and the
  tunnel's is listed under VPN
- The public IP comes from Cloudflare's trace endpoint, looked up when your network or VPN
  changes and every 30 minutes; Preferences → Network turns it off. Everything else is read
  locally, and Wi-Fi radio details only while the panel is open
- A Privacy section in the README listing every outside request SysVitals makes

---

## [1.2.1] — 2027-01-01

### Changed
- **Fans at their lowest speed now read "Min · 2,413 rpm"** instead of a bare speed. On some
  Macs the fans keep turning at their minimum (on a 14" M4 Pro MacBook Pro, about 2,300 rpm)
  rather than stopping, which is practically silent and easy to mistake for "off". Stopped fans
  still read "Off". The tooltip lists each fan's speed and explains the minimum

---

## [1.2.0] — 2026-12-19

### Added
- **Long-term History** — a new History window (chart icon in the panel header, or "Open
  History…" in Preferences) with up to 30 days of CPU, GPU, memory, network, and Wi-Fi history:
  - 24 hour / 7 day / 30 day ranges, with summary tiles (average, peak, time above 80%, time
    recorded) above each chart
  - Charts plot the average as a line with a band up to each period's peak, so a spike stays
    visible even in a 30-day view; a hover crosshair and tooltip show both for any moment
  - Gaps (the Mac asleep or SysVitals not running) are shaded as "no data", never averaged in
    as idle time
  - Network shows download and upload on separate charts, each on its own scale
  - "Peak periods" lists the busiest stretches; a weekday × hour heatmap (7 and 30 days) shows
    patterns like "busy weekdays 9–11am"
  - Wi-Fi usage per network over the selected range
  - Preferences → History: turn recording on/off, keep 7/14/31 days, export CSV, clear history
  - Stored locally in `~/Library/Application Support/SysVitals/` (SQLite, no new dependency):
    1-minute detail for 48 hours, 15-minute detail after that
- **GPU** — usage, GPU memory, and GPU temperature, with a live panel tile, a History tab, and an
  optional "GPU" item in the menu bar (Preferences → Show in menu bar)
- **Memory pressure and swap** — macOS's own Normal / Elevated / Critical rating, a better signal
  than "% used" (macOS deliberately fills RAM with cache)
- **Disk activity** — live read and write speed across all drives
- **Fans and power** — fan speeds and total system power draw
- **Battery** — charge, state (charging / charged / not charging / on battery), time remaining,
  maximum capacity (the same figure as System Settings), cycle count, charge/drain watts, and
  adapter wattage
- **Your top processes** — the five processes using the most CPU, with memory and app icons,
  sampled only while the panel is open (other users' system processes, like WindowServer, need
  admin rights to measure)
- **Update notifications** — once a day SysVitals checks GitHub for a newer release; when there
  is one, a dot appears on the menu bar icon and a download button in the panel header, with
  Download, Release Notes, and Skip This Version. The request includes only the app's version.
  Preferences → Updates turns it off and has Check Now
- Uptime and load average in the panel header, and an "Activity Monitor" shortcut in the footer
- Live sparklines for Download and Upload alongside CPU, GPU, and Memory
- The release download is now a universal app, running natively on both Apple Silicon and Intel
  Macs (`./build.sh --release` builds both architectures and merges them)
- Unit tests grew from 86 to 168

### Changed
- **Redesigned panel**: stat tiles with sparklines for CPU / GPU / Memory, a Network tile, a
  System card (disk, memory pressure, temperatures, fans, power), Battery, top processes, and
  data usage with per-network split bars. It sizes itself to its content, scrolls instead of
  overflowing small screens, and remembers which sections you collapsed
- One color per metric everywhere (CPU blue, GPU amber, Memory aqua, Download violet, Upload
  orange), checked for color-blind separation in light and dark mode. Status colors are kept
  for state — a nearly full disk, memory or thermal pressure, low battery — and always come
  with an icon and a label
- The open panel is much cheaper to draw: sparklines are plain paths and nothing animates on
  each refresh (under 1% CPU in a benchmark at the default 2-second refresh)
- Disk usage counts purgeable space as free and uses decimal GB, matching Finder
- Data-usage counters are saved every 30 seconds and on sleep/quit instead of every refresh
- Notification permission is requested when you turn alerts on, not at first launch
- Reset in the panel takes a confirming second click

### Fixed
- **VPN / iCloud Private Relay traffic was counted twice** — once on the tunnel and again on
  the Wi-Fi or Ethernet interface beneath it. Totals, speeds, and history now count physical
  interfaces only; tunnels still get their own rows. *Totals recorded by earlier versions
  include the double count — use Reset to start clean*
- **Network traffic was undercounted at high speeds**: 32-bit interface counters wrap every
  4 GiB (every ~34 s at gigabit) and each wrap dropped a refresh. Now reads 64-bit counters
- **No CPU temperature on Apple Silicon**: sensor values were decoded with the wrong byte order
  and all rejected. Now averaged across the CPU core sensors (verified on an M4 Pro)
- **Crash after ~248 days of uptime**, when a CPU tick counter crossed 2³¹
- **`swift build` failed with only the Command Line Tools installed**, the README's stated
  requirement, because of Xcode-only `#Preview` macros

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
