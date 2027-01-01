# SysVitals

A lightweight, native macOS menu bar app that shows real-time CPU, RAM, Disk, Temperature, and Network stats — built with Swift and SwiftUI. Runs silently in the background with no Dock icon, and launches automatically at login.

---

## Screenshot

```
[mark]  CPU:23%  RAM:64%  ↓1.2MB/s ↑84.0KB/s  56°C     ← always visible in your menu bar
```

Clicking it opens the panel:

```
┌──────────────────────────────────────────┐
│ [■] SysVitals                     📈  ⚙  │
│     Up 18d 8h · Load 4.45                │
│ ┌───────────┐ ┌───────────┐ ┌──────────┐ │
│ │ ● CPU     │ │ ● GPU     │ │ ● Memory │ │
│ │ 23%       │ │ 11%       │ │ 64%      │ │
│ │ 12 cores  │ │ 0.9 GB    │ │ 15 of 24 │ │
│ │ _╱╲_╱‾●   │ │ __╱‾‾●    │ │ ‾‾‾‾‾●   │ │
│ └───────────┘ └───────────┘ └──────────┘ │
│ Network        ↓ 1.20 MB/s  ↑ 84.0 KB/s  │
│ Disk   ████████████░░░  78% · 219 GB free│
│        Read 4.1 MB/s · Write 1.1 MB/s    │
│ Memory pressure   Swap 3.0 GB  ! Elevated│
│ Temperature  CPU 56° · GPU 50°  ✓ Normal │
│ Fans 2,413 rpm            Power 11.1 W   │
│ Battery 100% · Charged · Max cap. 100%   │
│ Your top processes        CPU    Memory  │
│   Safari                 87.6%   520 MB  │
│ Data used since Dec 10            Reset  │
│ ↗ Activity Monitor                ⏻ Quit │
└──────────────────────────────────────────┘
```

---

## Features

| Metric | Detail |
|---|---|
| **CPU Usage** | Per-core delta sampling via `host_processor_info`, plus load average and uptime |
| **GPU Usage** | Utilization and GPU memory in use from the GPU driver's statistics (Apple Silicon and Intel/AMD); optional in the menu bar; recorded in History |
| **RAM Usage** | Active + Wired + Compressed pages via `host_statistics64` |
| **Memory Pressure** | The kernel's own Normal / Elevated / Critical verdict — the real sign memory is tight — plus swap in use |
| **Disk Activity** | Live read and write speed across all drives |
| **Fans & Power** | Fan speeds and total system power draw (watts) from the SMC |
| **Battery** | Charge, charging state, time remaining, maximum capacity (the same figure as System Settings), cycle count, charge/drain watts, adapter wattage |
| **Top Processes** | Your apps and processes using the most CPU right now, with their memory — sampled only while the panel is open |
| **Disk Usage** | Used vs total space on the startup disk, counting purgeable space as free — matches Finder |
| **Temperatures** | Average CPU and GPU temperature from the SMC on Intel and Apple Silicon (M1–M4), plus the system's thermal state (Normal / Warm / Hot / Critical) |
| **Live Network Speed** | Download / Upload from 64-bit interface counters; VPN and Private Relay tunnels aren't double-counted |
| **IP Addresses & Connection** | Local (LAN) and public IP with its country — click any address to copy it — plus router, DNS servers, IPv6, VPN tunnel addresses, and Wi-Fi signal, channel, band, link speed, standard, and security |
| **Cumulative Data Usage** | Per-interface and per-Wi-Fi-network totals, persisted across restarts, resettable |
| **Live Mini Charts** | Rolling ~2-minute CPU, GPU, Memory, Download, and Upload sparklines in the panel |
| **Long-Term History** | Up to 30 days of CPU/Memory/Network/Wi-Fi trends in a dedicated window — peak periods, a weekday × hour heatmap, and gap-aware charts that never hide a spike. See below |
| **Threshold Alerts** | Opt-in local notification when CPU, Memory, or Disk usage crosses a threshold you set |
| **Update Notifications** | A dot on the menu bar icon and an update button in the panel when a newer release is on GitHub — with Download, Release Notes, and Skip This Version. See [Updates](#updates) |
| **Preferences** | Refresh interval, °C/°F, per-metric menu bar visibility, alert thresholds, and history collection/retention — via the gear icon |
| **System Accent Color** | Header badge and accent elements automatically follow your System Settings → General → Accent Color |
| **Auto-start at login** | Registered as a `launchd` LaunchAgent — zero config required |

---

## History

Click the chart icon in the panel header (or **Open History…** in Preferences) to see up to 30
days of trends: a range selector (24h / 7d / 30d), CPU / GPU / Memory / Network / Wi-Fi tabs, summary
tiles (average, peak, time above 80%, time recorded), a chart showing both the average and the
peak per time window with a hover tooltip, a "Peak periods" list of your machine's busiest
stretches, and — for 7 and 30 days — a weekday × hour heatmap for spotting patterns like "spikes
weekdays 9–11am". Gaps — the machine asleep, or SysVitals not running — are shaded as "no data"
rather than averaged in as idle time. The window refreshes itself every minute while it's open.

History is stored locally in `~/Library/Application Support/SysVitals/` and never leaves your
Mac. Preferences → History lets you disable collection, change how long detailed history is kept
(7/14/31 days), export everything as CSV, or clear it.

---

## Updates

Once a day SysVitals asks GitHub whether a newer release exists. When one does, a small dot
appears on the menu bar icon and a download button appears in the panel header; the first time a
new version is found, the panel shows a card with **Download**, **Release Notes**, and **Skip This
Version**. Preferences → Updates shows your installed version and has **Check Now**.

The check is a single request to GitHub's public releases API that includes only the app's
version — nothing about your Mac or how you use it. Turn it off with Preferences → Updates →
"Check for updates automatically". SysVitals never downloads or installs anything on its own.

To update: download the new zip and replace the app in Applications (run
`xattr -cr /Applications/SysVitals.app` again), or, if you built from source, `git pull` and
`./build.sh`.

---

## Privacy

Everything SysVitals measures stays on your Mac. It makes only two kinds of outside request,
and you can turn off either one in Preferences:

- **Update check** — once a day, to GitHub's public releases API, carrying only the app's version
  (Preferences → Updates).
- **Public IP lookup** — your public IP is, by definition, what the outside world sees, so only an
  outside server can report it. SysVitals asks Cloudflare (`cloudflare.com/cdn-cgi/trace`) when
  your network or VPN changes and every 30 minutes (Preferences → Network). Local addresses,
  router, DNS, and Wi-Fi details are read from your Mac.

---

## Requirements

| Requirement | Version |
|---|---|
| macOS | **14.0 Sonoma or later** |
| Architecture | Apple Silicon (arm64) or Intel (x86_64) |

Building from source additionally requires Xcode Command Line Tools 15+ (running the unit tests needs full Xcode, which ships XCTest). No third-party dependencies either way — Apple frameworks only.

---

## Installation

### Option A — Download the app (recommended)

1. Grab the latest `SysVitals-*-macOS.zip` from [Releases](https://github.com/lekejosh/sysvitals/releases), unzip it, and drag `SysVitals.app` to `/Applications`. It's a universal app — the same download runs natively on Apple Silicon and Intel Macs.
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
