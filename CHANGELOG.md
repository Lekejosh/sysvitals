# Changelog

All notable changes to SysVitals are documented here.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
Versioning follows [Semantic Versioning](https://semver.org/).

---

## [Unreleased]

### Added
- **GPU usage** — utilization and GPU memory in a new panel tile with a live sparkline, GPU
  temperature, an optional "GPU" item in the menu bar (Preferences → Show in menu bar), and a GPU
  tab in History
- **Memory pressure and swap** — the kernel's Normal / Elevated / Critical verdict, a better
  signal than "% used" (macOS deliberately fills RAM with cache)
- **Disk activity** — live read/write speed across all drives
- **Fans and power** — fan speeds and total system power draw from the SMC
- **Battery** — charge, state (charging / charged / not charging / on battery), time remaining,
  maximum capacity (matching System Settings), cycle count, charge/drain watts, and adapter wattage
- **Your top processes** — the five processes using the most CPU, with their memory footprint
  and app icons; sampled only while the panel is open. (Other users' system processes, like
  WindowServer, can't be measured without admin rights)
- Uptime and load average in the panel header
- The panel scrolls instead of overflowing on small screens, and remembers which sections you
  collapsed
- "Activity Monitor" shortcut in the panel footer
- Preferences shows how much space history uses, and confirms exports/clears
- Unit tests grew from 86 to 155, covering the fixes above, cross-tier series merging, range
  summaries, chart gap detection, axis scaling, the menu bar title, interface classification, and
  the new GPU / battery / memory-pressure / process / fan parsing

### Fixed
- **The open panel used ~40% CPU**: Swift Charts sparklines and per-tick number animations
  redrew the panel every refresh. Sparklines are now plain paths and nothing animates per tick —
  the open panel now costs ~0.4% CPU (measured with a 30-second benchmark at the default 2s refresh)
- **7-day and 30-day History views were missing the most recent 2–3 days** (and showed nothing
  at all for a new install's first two days): those ranges only read 15-minute rollups, which
  are made from data older than 48 hours. They now fold in the not-yet-rolled minute data
- **The daily rollup could lose data, including spikes**: its cutoff wasn't aligned to a
  15-minute boundary, so one window per day was rolled up in two passes and the second
  overwrote the first. The cutoff is now aligned, rollups are transactional, and every write
  merges (count-weighted average, max of maxima, summed bytes) instead of overwriting — which
  also fixes a minute being overwritten when the Mac wakes within the minute it went to sleep
- **The History window never refreshed**: it showed "Collecting data" forever if first opened
  in the first minute, and kept stale charts after Clear History. It now reloads when shown,
  every minute while open, and after clearing
- **`swift build` failed with only the Command Line Tools installed** (the README's stated
  requirement): `#Preview` macros need Xcode's previews plugin. Replaced with `PreviewProvider`s
- **Crash when a CPU tick counter crossed 2³¹** (~248 days of uptime): Int32 subtraction
  trapped. Deltas now use wrapping unsigned arithmetic
- **Network traffic undercounted at high speeds**: `getifaddrs` counters are 32-bit and wrap
  every 4 GiB (every ~34 s at gigabit), and each wrap dropped a tick. Now reads 64-bit
  counters via `sysctl(NET_RT_IFLIST2)`
- **VPN / iCloud Private Relay traffic was counted twice** — once on the tunnel and once on the
  physical interface beneath it. Totals, speeds, and history now sum physical interfaces only;
  tunnels and AirDrop links still get their own per-interface rows. (Totals recorded before
  this fix include the double count — Reset to start clean.)
- **No CPU temperature on Apple Silicon**: the SMC's float values are little-endian but were
  decoded big-endian, so every Apple Silicon sensor was rejected. Now decoded correctly and
  averaged across the CPU core sensors (verified on an M4 Pro)
- Network "Peak periods" printed raw bytes ("peak 12582912 B/s")
- CSV export didn't quote Wi-Fi names (a comma broke the row) or guard against spreadsheet
  formula injection from network names
- Data-race cleanups: the main thread no longer reads fetch-queue counters, and the history
  queue reads its own copies of the history preferences

### Changed
- **Redesigned menu bar panel**: CPU and Memory stat tiles with live sparklines, a Network tile
  with separate download/upload sparklines, a Disk meter that turns to warning/critical colors
  near full, a temperature status pill (icon + label + color), and a ranked Wi-Fi network list
  with download/upload split bars. The panel sizes itself to its content
- **Redesigned History window**: summary tiles above each chart; charts with hairline grids,
  shaded "no data" gaps, a hover crosshair + tooltip showing average and peak for the hovered
  span; Network split into download and upload charts on their own scales (upload is usually far
  smaller); a native heatmap with a scale legend and hover readout (7/30-day ranges); peak
  periods with comparison meters
- One color per metric everywhere — CPU blue, Memory aqua, Download violet, Upload orange —
  chosen so the pairs that appear together stay distinguishable with color blindness and in
  both light and dark mode. Status colors are reserved for state and always paired with icons
- Disk usage counts purgeable space as free (matching Finder) and uses decimal GB like Finder
- Data-usage counters are saved every 30 s and on sleep/quit instead of every tick
- Notification permission is requested when you turn alerts on, not at first launch
- Reset in the panel now takes a confirming second click

---

## [1.2.0] — 2026-08-20

### Added
- **Long-term history & peak analysis** — a new History window (opened via the clock icon in the
  panel header, or "Open History…" in Preferences) charts up to 30 days of CPU, memory, and
  network activity:
  - 24 hour / 7 day / 30 day range selector with CPU / Memory / Network / Wi-Fi tabs
  - Each chart plots the average as a line with the per-bucket max as a lighter band above it, so
    spikes stay visible even in a 30-day view — display downsampling never averages away a peak
  - A "Peak Periods" list surfaces the top 10 windows above threshold in the selected range,
    merging adjacent over-threshold buckets into one window
  - A 7×24 weekday × hour-of-day heatmap (average or peak) for spotting patterns like "spikes
    weekdays 9–11am" — grouped against the local calendar at render time, so DST/timezone changes
    never distort it
  - A Wi-Fi tab breaking down data usage per SSID over the selected range
  - Gaps (the machine asleep or the app not running) are detected and rendered as visible breaks,
    never interpolated across or averaged in as 0%
  - New Preferences → History section: enable/disable collection, retention (7/14/31 days), Open
    History, Export CSV…, and Clear History… (with confirmation)
- History is stored in a new SQLite database (`~/Library/Application Support/SysVitals/`, system
  `libsqlite3` — no new dependency) at two resolutions: 1-minute buckets for 48 hours, rolled up
  into 15-minute buckets retained for the configured period. Recording piggybacks on the existing
  poll tick and flushes to disk about once a minute, so idle CPU/memory use and the 2s poll budget
  are unaffected
- Unit tests covering bucket boundary/DST-aware grouping, sample aggregation, fine→coarse rollup
  (including partial/gappy coverage), gap exclusion from averages, peak-window merging and
  ranking, display downsampling, retention pruning, size-cap eviction, and network delta handling
  (counter resets, wraparound, disappearing interfaces)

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
