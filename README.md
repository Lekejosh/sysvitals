# SysVitals

A lightweight, native macOS menu bar app that shows real-time CPU, RAM, Disk, Temperature, and Network stats — built with Swift and SwiftUI. Runs silently in the background with no Dock icon, and launches automatically at login.

---

## Screenshot

```
cpu  CPU:12%  RAM:74%  ↓9.0KB/s ↑0.5KB/s   ← always visible in your menu bar
```

Clicking it opens a clean dropdown panel:

```
┌─────────────────────────────────┐
│  ⬡  SysVitals              │
│     Live metrics · 2s refresh   │
├─────────────────────────────────┤
│  CPU           9.3%  ████░░░░░  │
│  Memory  11.8 / 16 GB  ███████  │
│  Disk   364 / 460 GB  ████████  │
├─────────────────────────────────┤
│  🌡  CPU Temp         Nominal   │
├─────────────────────────────────┤
│  Live Speeds                    │
│  ↓ Download          9.0 KB/s   │
│  ↑ Upload            0.5 KB/s   │
├─────────────────────────────────┤
│  Data Usage             Reset   │
│  Since 6/9/26, 4:48 PM          │
│  ↓ Total Downloaded   18.6 MB   │
│  ↑ Total Uploaded    748.0 KB   │
│  › By Interface (1)             │
├─────────────────────────────────┤
│        ⏻  Quit SysVitals       │
└─────────────────────────────────┘
```

---

## Features

| Metric | Detail |
|---|---|
| **CPU Usage** | Per-core delta sampling via `host_processor_info` |
| **RAM Usage** | Active + Wired + Compressed pages via `host_statistics64` |
| **Disk Usage** | Used vs total space via `statfs` on `/` |
| **CPU Temperature** | Exact °C on Intel (SMC) · Thermal state badge on Apple Silicon |
| **Live Network Speed** | Download / Upload KB/s or MB/s via `getifaddrs` |
| **Cumulative Data Usage** | Per-interface and per-Wi-Fi-network totals, persisted across restarts, resettable |
| **History Sparklines** | Rolling ~2-minute CPU and Memory history rendered as mini charts in the panel |
| **Threshold Alerts** | Opt-in local notification when CPU, Memory, or Disk usage crosses a threshold you set |
| **Preferences** | Refresh interval, °C/°F, per-metric menu bar visibility, and alert thresholds — via the gear icon |
| **System Accent Color** | Header badge and accent elements automatically follow your System Settings → General → Accent Color |
| **Auto-start at login** | Registered as a `launchd` LaunchAgent — zero config required |

---

## Requirements

| Requirement | Version |
|---|---|
| macOS | **14.0 Sonoma or later** |
| Architecture | Apple Silicon (arm64) or Intel (x86_64) |

Building from source additionally requires Xcode Command Line Tools 15+. No third-party dependencies either way — Apple frameworks only.

---

## Installation

### Option A — Download the app (recommended)

1. Grab the latest `SysVitals-*-macOS.zip` from [Releases](https://github.com/lekejosh/sysvitals/releases), unzip it, and drag `SysVitals.app` to `/Applications`.
2. **First launch only** — this build is ad-hoc signed (no paid Apple Developer account behind it), so Gatekeeper will refuse to open it as downloaded. Clear the quarantine flag once:
   ```bash
   xattr -cr /Applications/SysVitals.app
   ```
3. Open the app. It won't auto-start at login this way — see Option B if you want that, or add it yourself in System Settings → General → Login Items.

### Option B — Build from source

```bash
xcode-select --install                                   # if not already installed
git clone https://github.com/lekejosh/sysvitals.git
cd sysvitals
./build.sh
```

`build.sh` compiles the app, installs it to `~/Applications/SysVitals.app`, registers a LaunchAgent so it starts at login, and launches it — look for it in your menu bar. Takes about 10–15 seconds.

Re-run `./build.sh` any time after pulling changes to rebuild, reinstall, and restart the app.

To remove everything it installed (the app, the LaunchAgent, and the `.build/` cache):

```bash
./build.sh --clean
```

---

## Troubleshooting

**App doesn't appear in menu bar after `./build.sh`** — check `/tmp/sysvitals.err`:
```bash
cat /tmp/sysvitals.err
```

**App doesn't start at login** — verify the LaunchAgent is loaded:
```bash
launchctl list com.sysvitals.app
```

If it's missing, re-run `./build.sh` to re-register it.

**Build error: `xcode-select: error`** — Xcode Command Line Tools aren't installed or selected:
```bash
xcode-select --install
```

---

## Contributing

Bug reports, feature requests, and PRs are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) for the workflow, code style, and project structure. Changing the app icon or menu bar mark? See [icon/README.md](icon/README.md) for the design source and how to regenerate it.

---

## License

MIT — free to use, modify, and distribute.
