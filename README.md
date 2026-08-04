# SysVitals — macOS Menu Bar SysVitals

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
| **Cumulative Data Usage** | Per-interface totals, persisted across restarts, resettable |
| **Menu Bar Display** | All key metrics visible at a glance without opening the panel |
| **System Accent Color** | Header badge and accent elements automatically follow your System Settings → General → Accent Color |
| **Custom Logo** | Your `logo.png` is used as the app icon and menu bar icon |
| **Auto-start at login** | Registered as a `launchd` LaunchAgent — zero config required |
| **History Sparklines** | Rolling ~2-minute CPU and Memory history rendered as mini charts in the panel |
| **Threshold Alerts** | Opt-in local notification when CPU, Memory, or Disk usage crosses a threshold you set |
| **Preferences** | Refresh interval, °C/°F, per-metric menu bar visibility, and alert thresholds — via the gear icon |

---

## Requirements

| Requirement | Version |
|---|---|
| macOS | **14.0 Sonoma or later** |
| Xcode Command Line Tools | **15 or later** |
| Architecture | Apple Silicon (arm64) or Intel (x86_64) |

> No third-party dependencies. Uses only Apple frameworks.

---

## Installation

### Step 1 — Install Xcode Command Line Tools

Open **Terminal** and run:

```bash
xcode-select --install
```

A dialog will appear. Click **Install** and wait for it to finish (~5 minutes).  
If you already have them installed, this command will say so — you can move on.

---

### Step 2 — Download the project

**Option A — Clone with Git:**
```bash
git clone https://github.com/lekejosh/sysvitals.git
cd sysvitals
```

**Option B — Download ZIP:**  
Click **Code → Download ZIP** on GitHub, then extract it and open Terminal in that folder:
```bash
cd ~/Downloads/sysvitals-main
```

---

### Step 3 — Build and install

```bash
./build.sh
```

That single command will:
1. Compile the Swift source code in release mode
2. Assemble a native `SysVitals.app` bundle
3. Install it to `~/Applications/SysVitals.app`
4. Register a **LaunchAgent** so it starts automatically at every login
5. Launch the app immediately — look for it in your menu bar

**Total time: ~10–15 seconds.**

---

## After Installation

- **Look in your menu bar** (top-right of screen) for the `cpu` icon and live stats
- **Click it** to open the metrics panel
- **Click "Reset"** in the Data Usage section to zero the network counters
- **Click "Quit SysVitals"** to stop it (it will restart at your next login)

---

## Updating

After editing any Swift file or pulling new changes, just run:

```bash
./build.sh
```

It will recompile, reinstall, and restart the app automatically.

---

## Uninstalling

To remove the app, the LaunchAgent, and all build files:

```bash
./build.sh --clean
```

This will:
- Stop the running process
- Remove `~/Applications/SysVitals.app`
- Unregister the LaunchAgent (so it no longer starts at login)
- Delete the `.build/` cache

---

## Project Structure

```
sysvitals/
├── build.sh                  # Build, install, and register LaunchAgent
├── Package.swift             # Swift Package Manager manifest
├── Info.plist                # App bundle metadata (LSUIElement, bundle ID)
├── SysVitals.entitlements   # Disables App Sandbox for system API access
│
├── SystemMonitor.swift       # Data engine — polls all metrics every 2s
├── DropdownView.swift        # SwiftUI panel UI
├── SysVitalsApp.swift       # @main entry, AppDelegate, NSStatusItem
│
└── Sources/SysVitals/       # Symlinks to the Swift files above (SPM target)
```

---

## Architecture Notes

- **No Dock icon** — `LSUIElement = YES` in `Info.plist` + `NSApp.setActivationPolicy(.accessory)` at runtime
- **No SwiftUI `MenuBarExtra`** — uses `NSStatusItem` + `NSPopover` directly for full AppKit control and no UI freezing
- **All system polling on a background serial queue** — the main thread is never blocked
- **Combine** debounces the menu bar title updates so all 5 metrics render in one pass
- **`UserDefaults`** persists cumulative network data across app restarts
- **Ad-hoc code signed** — works locally without an Apple Developer account

---

## Temperature Reading

| Mac Type | How temperature is read |
|---|---|
| **Apple Silicon** (M1/M2/M3/M4) | `ProcessInfo.thermalState` — shows `Nominal`, `Fair`, `Serious`, or `Critical` badge |
| **Intel Mac** | Direct °C via Apple SMC (`IOKit`) — shows numeric value and colour-coded zone badge |

Apple locks direct sensor access on Apple Silicon without a private entitlement. `ProcessInfo.thermalState` is the Apple-recommended API and is always accurate.

---

## Troubleshooting

**App doesn't appear in menu bar after `./build.sh`**  
→ Check `/tmp/sysvitals.err` for error output:
```bash
cat /tmp/sysvitals.err
```

**"Permission denied" when running `./build.sh`**  
→ Make the script executable:
```bash
chmod +x build.sh
```

**App doesn't start at login**  
→ Verify the LaunchAgent is loaded:
```bash
launchctl list com.sysvitals.app
```
If it's missing, re-run `./build.sh` to re-register it.

**Build error: `xcode-select: error`**  
→ Xcode Command Line Tools aren't installed or selected:
```bash
xcode-select --install
# or if Xcode.app is installed:
sudo xcode-select --switch /Applications/Xcode.app
```

---

## License

MIT — free to use, modify, and distribute.
