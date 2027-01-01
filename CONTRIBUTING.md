# Contributing to SysVitals

Thank you for your interest in contributing! Here's everything you need to get started.

---

## Getting Started

1. **Fork** the repository on GitHub
2. **Clone** your fork:
   ```bash
   git clone https://github.com/lekejosh/sysvitals.git
   cd sysvitals
   ```
3. **Build** to confirm everything compiles:
   ```bash
   ./build.sh
   ```

---

## Making Changes

### Branch naming
```
feature/short-description    # New features
fix/short-description        # Bug fixes
docs/short-description       # Documentation only
chore/short-description      # Maintenance, deps, refactors
```

### Code style
- Follow Swift API design guidelines
- No third-party dependencies — standard library and Apple frameworks only
- Keep all metrics fetching on the background `fetchQueue` serial queue, and hand the main
  thread a value snapshot — main never reads `fetchQueue` state
- Published properties must be set on `DispatchQueue.main`
- Use `defer` for all `vm_deallocate` and `freeifaddrs` calls
- Colors and value formatting come from `Theme.swift` (`Theme.cpu`, `Format.rate`, …) — don't
  hardcode hex values or format strings in views. Each metric keeps one series color
  everywhere; status colors are only for state and always ship with an icon and a label
- The panel redraws every tick while it's open, so keep it cheap: no per-tick animations, and
  draw small charts with `Path`s rather than Swift Charts (which cost ~40% CPU there)
- Use `#if DEBUG` `PreviewProvider`s, not the `#Preview` macro — the macro needs Xcode's
  previews plugin and breaks `swift build` with only the Command Line Tools installed

### Tests
`swift test` runs the `SysVitalsTests` target. It needs full Xcode (XCTest isn't part of the
Command Line Tools); CI runs it on every push and PR. Keep logic that can be tested out of views
and syscalls — e.g. `HistoryAggregator`, `HistoryRollup`, `HistorySummary`, `MenuBarTitle`,
`InterfaceKind.classify`, `GPUReader.parse`, `BatteryReader.parse`, `ProcessSampler.rank`, and the
static helpers on `SystemMonitor`.

### Commit messages
Use [Conventional Commits](https://www.conventionalcommits.org/):
```
feat: add GPU usage metric
fix: correct memory calculation on M3 Ultra
docs: update README installation steps
chore: update .gitignore
```

---

## Submitting a Pull Request

1. Ensure `./build.sh` completes with no errors
2. Test the running app manually (menu bar appears, popover opens, metrics update)
3. Push your branch and open a PR against `main`
4. Fill in the PR template — describe what changed and why

---

## Reporting Bugs

Open an issue and include:
- macOS version (`sw_vers`)
- Mac model and chip (`system_profiler SPHardwareDataType | grep -E "Model|Chip"`)
- Steps to reproduce
- Contents of `/tmp/sysvitals.err` if the app crashes

---

## Feature Requests

Open an issue with the label `enhancement` and describe:
- What metric or feature you'd like added
- Which macOS API you'd suggest using (if you know it)
- Why it's useful for users

---

## Project Structure

```
sysvitals/
├── SystemMonitor.swift       # All data polling — add new metrics here
├── NetworkCounters.swift     # 64-bit per-interface byte counters + interface classification
├── SMCReader.swift           # SMC sensors: CPU/GPU temperature, fans, system power
├── GPUReader.swift           # GPU utilization + memory from IOAccelerator statistics
├── BatteryReader.swift       # Battery charge/state/health (IOPowerSources + AppleSmartBattery)
├── SystemInfo.swift          # Memory pressure, swap, disk activity, load average, boot time
├── ProcessSampler.swift      # Top processes by CPU (only while the panel is open)
├── UpdateChecker.swift       # Daily GitHub release check behind the update badge/card
├── NetworkDetails.swift      # LAN/IPv6/VPN addresses, router, DNS, Wi-Fi radio details
├── PublicIPLookup.swift      # Public IP + country via Cloudflare's trace endpoint
├── Theme.swift               # Design tokens (series/status colors, cards) + value formatters
├── DropdownView.swift        # Menu bar panel UI — add new panel sections here
├── SparklineView.swift       # The panel's mini charts
├── SysMonitorApp.swift       # Entry point and menu bar — minimal changes needed
├── HistoryStore.swift        # Long-term history persistence (SQLite)
├── HistoryAggregator.swift   # Pure bucket/rollup/peak/downsample logic — no I/O
├── HistoryRecorder.swift     # Glue between SystemMonitor's poll loop and HistoryStore
├── HistoryView.swift         # History window UI (+ HistoryChartView/HeatmapView/etc.)
├── build.sh                  # Build + install script
├── Package.swift             # SPM manifest
├── Info.plist                # App bundle config
└── Sources/SysVitals/        # SPM source root (symlinks to above Swift files — add one per new file)
```

---

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).
