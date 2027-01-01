//
//  SystemMonitor.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Polls CPU, GPU, Memory, Disk, Network, sensors (temperatures, fans,
//  power), battery, and — while the menu bar panel is open — the top
//  processes, on a configurable interval (Preferences.refreshInterval, 2s by
//  default). Cumulative network data
//  (per-interface and per-SSID) is persisted in UserDefaults and survives app
//  restarts until the user explicitly resets it.
//
//  Threading: every syscall and all accumulator state live on the private
//  serial `fetchQueue`. Each tick computes a value snapshot there and hands
//  only that snapshot to the main thread, where the @Published properties are
//  set — main never reads fetchQueue state directly.
//
//  Required frameworks are declared once, in Package.swift's linkerSettings —
//  not repeated here to avoid the two drifting out of sync.
//

import Foundation
import Darwin
import CoreWLAN
import CoreLocation
import SystemConfiguration
import Combine

// MARK: - Public Models

/// Cumulative data-usage record for one network interface.
struct NetworkInterfaceData: Identifiable, Equatable {
    var id: String { name }
    let name:  String    // BSD name  — "en0", "utun1", …
    let label: String    // Friendly  — "Wi-Fi", "VPN", …
    var totalIn:  UInt64 // bytes downloaded since last reset
    var totalOut: UInt64 // bytes uploaded   since last reset
    var kind: InterfaceKind = .physical
}

/// Cumulative data-usage record for one Wi-Fi SSID.
struct SSIDUsageRecord: Identifiable, Equatable {
    var id: String { ssid }
    let ssid:    String    // Network name e.g. "HomeWifi"
    var totalIn:  UInt64   // bytes downloaded while connected to this SSID
    var totalOut: UInt64   // bytes uploaded
    var lastSeen: Date     // last time traffic was recorded on this SSID
}

// MARK: - SystemMonitor

final class SystemMonitor: ObservableObject {

    // ── Real-time metrics (main thread) ───────────────────────────────────────
    @Published var cpuUsage:       Double = 0.0   // 0–100 %
    @Published var memoryUsage:    Double = 0.0   // 0–100 %
    @Published var memoryUsedGB:   Double = 0.0
    @Published var memoryTotalGB:  Double = 0.0
    @Published var diskUsage:      Double = 0.0   // 0–100 %
    @Published var diskUsedGB:     Double = 0.0
    @Published var diskTotalGB:    Double = 0.0
    @Published var downloadBytesPerSec: Double = 0
    @Published var uploadBytesPerSec:   Double = 0
    /// Average CPU core temperature in °C, or nil when this Mac exposes no
    /// readable sensor.
    @Published var cpuTemperature: Double? = nil
    /// Always-available qualitative thermal state from ProcessInfo — the
    /// system's own judgment of whether the machine is under thermal pressure.
    @Published var thermalState: ProcessInfo.ThermalState = .nominal

    // ── GPU ──────────────────────────────────────────────────────────────────
    /// 0–100 %, or nil when no GPU statistics are available (e.g. in a VM).
    @Published var gpuUsage:         Double? = nil
    @Published var gpuMemoryUsedGB:  Double? = nil
    @Published var gpuTemperature:   Double? = nil

    // ── More vitals ──────────────────────────────────────────────────────────
    @Published var memoryPressure:   MemoryPressure = .normal
    @Published var swapUsedBytes:    UInt64 = 0
    @Published var diskReadBytesPerSec:  Double = 0
    @Published var diskWriteBytesPerSec: Double = 0
    /// One reading per fan; empty on fanless Macs.
    @Published var fans:             [FanReading] = []
    /// Total system power draw in watts (Apple Silicon), or nil.
    @Published var systemPowerWatts: Double? = nil
    /// nil on Macs without a battery.
    @Published var battery:          BatteryInfo? = nil
    /// 1-, 5-, 15-minute load averages.
    @Published var loadAverage:      [Double] = []
    @Published var bootTime:         Date? = nil
    /// Updated only while the panel is open (see `setPanelVisible`).
    @Published var topProcesses:     [ProcessUsage] = []
    /// LAN address, router, DNS, VPN, and (while the panel is open) Wi-Fi radio details.
    @Published var networkDetails:   NetworkDetails = NetworkDetails()

    // ── Rolling history for the panel's mini charts (most recent last) ───────
    @Published var cpuHistory:      [Double] = []
    @Published var gpuHistory:      [Double] = []
    @Published var memoryHistory:   [Double] = []
    @Published var downloadHistory: [Double] = []   // bytes/sec
    @Published var uploadHistory:   [Double] = []   // bytes/sec
    static let historyCapacity = 60                 // ~2 min at the default 2s refresh

    // ── Cumulative data usage (persisted via UserDefaults) ────────────────────
    @Published var totalDataIn:       UInt64 = 0
    @Published var totalDataOut:      UInt64 = 0
    @Published var dataResetDate:     Date   = Date()
    @Published var networkInterfaces: [NetworkInterfaceData] = []

    // ── Wi-Fi SSID tracking ───────────────────────────────────────────────────
    /// The SSID the Mac is currently connected to, or nil if not on Wi-Fi.
    @Published var currentSSID:       String? = nil
    /// Cumulative per-SSID data usage, sorted by total bytes descending.
    @Published var ssidUsageRecords:  [SSIDUsageRecord] = []

    /// Fires on main once per tick, after every property above has been
    /// updated — subscribe here instead of combining several @Published
    /// streams, which fire once per property with half-updated values.
    let didUpdate = PassthroughSubject<Void, Never>()

    /// Number of logical CPUs, for display.
    let cpuCoreCount = ProcessInfo.processInfo.activeProcessorCount

    /// Long-term history (SQLite-backed). Owns its own queue — recording a
    /// sample is fire-and-forget from fetchQueue's perspective.
    let historyRecorder: HistoryRecorder

    // MARK: Private — fetchQueue-only state

    private var timer: Timer?
    private var currentInterval: TimeInterval = 2.0
    private let fetchQueue = DispatchQueue(label: "com.sysvitals.fetch", qos: .utility)

    private var previousCPUInfo: [Int32] = []

    private var previousIfaceRaw: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var previousNetTime: Date?
    private var ifaceKinds: [String: InterfaceKind] = [:]

    private var accIn:    UInt64 = 0
    private var accOut:   UInt64 = 0
    private var ifaceAccIn:  [String: UInt64] = [:]
    private var ifaceAccOut: [String: UInt64] = [:]
    private var privateResetDate: Date = Date()
    private var lastPersist: Date = .distantPast
    private static let persistInterval: TimeInterval = 30

    private var lastDisk: DiskResult = DiskResult(pct: 0, usedGB: 0, totalGB: 0)
    private var lastDiskRead: Date = .distantPast
    private static let diskInterval: TimeInterval = 30

    private let smc = SMCReader()

    private var previousDiskIO: (read: UInt64, write: UInt64, time: Date)?
    private var lastBattery: BatteryInfo?
    private var lastBatteryRead: Date = .distantPast
    private static let batteryInterval: TimeInterval = 10

    private let dynamicStore = SCDynamicStoreCreate(nil, "SysVitals" as CFString, nil, nil)

    private let processSampler = ProcessSampler()
    private var panelVisible = false
    static let topProcessCount = 5

    private var ifaceNames: [String: String] = [:]

    // CWInterface.ssid() returns nil unless the process is authorized for
    // Location Services (macOS 10.15+ privacy gate on Wi-Fi info), so
    // authorization is requested once when monitoring starts.
    private let wifiClient = CWWiFiClient.shared()
    private var locationAuthorizer: WifiLocationAuthorizer?
    private var ssidAccIn:   [String: UInt64] = [:]
    private var ssidAccOut:  [String: UInt64] = [:]
    private var ssidSeen:    [String: Date]   = [:]

    // MARK: UserDefaults Keys
    private enum DK {
        static let totalIn   = "sv.totalIn"
        static let totalOut  = "sv.totalOut"
        static let resetDate = "sv.resetDate"
        static let ifaceIn   = "sv.ifaceIn"
        static let ifaceOut  = "sv.ifaceOut"
        static let ssidIn    = "sv.ssidIn"
        static let ssidOut   = "sv.ssidOut"
        static let ssidSeen  = "sv.ssidSeen"
    }

    // MARK: - Lifecycle

    /// - Parameters:
    ///   - historyRecorder: where per-tick samples are recorded for long-term history.
    ///   - startImmediately: pass false for previews/snapshots — nothing is
    ///     polled, persisted, or authorized until `startMonitoring()`.
    init(historyRecorder: HistoryRecorder = HistoryRecorder(), startImmediately: Bool = true) {
        self.historyRecorder = historyRecorder
        loadDefaults()
        cacheIfaceNames()
        if startImmediately { startMonitoring() }
    }

    deinit { stopMonitoring() }

    // MARK: - Public API

    func startMonitoring() {
        if locationAuthorizer == nil { locationAuthorizer = WifiLocationAuthorizer() }
        fetchAll()
        let timer = Timer(timeInterval: currentInterval, repeats: true) { [weak self] _ in
            self?.fetchAll()
        }
        timer.tolerance = currentInterval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }

    /// Closes and persists the open history bucket and the data-usage
    /// counters. Called on app termination and system sleep — see AppDelegate.
    func flushNow() {
        historyRecorder.flushNow()
        fetchQueue.sync { persistDefaults() }
    }

    /// Reschedules the polling timer at a new interval (e.g. from a settings change).
    /// Takes effect immediately; the next tick fires `seconds` from now.
    func updateRefreshInterval(_ seconds: TimeInterval) {
        guard seconds > 0, seconds != currentInterval else { return }
        currentInterval = seconds
        guard timer != nil else { return }   // not started yet — startMonitoring() will pick it up
        stopMonitoring()
        startMonitoring()
    }

    /// Per-process sampling costs a few milliseconds per tick, so it only runs
    /// while the panel is on screen. Opening the panel takes a baseline right
    /// away so the list fills in on the next tick.
    func setPanelVisible(_ visible: Bool) {
        fetchQueue.async { [weak self] in
            guard let self, self.panelVisible != visible else { return }
            self.panelVisible = visible
            self.processSampler.reset()
            if visible { _ = self.processSampler.sample(limit: Self.topProcessCount) }
        }
    }

    /// Zeros all cumulative counters and persists the new baseline immediately.
    func resetDataUsage() {
        fetchQueue.async { [weak self] in
            guard let self = self else { return }
            self.accIn  = 0;  self.accOut  = 0
            self.ifaceAccIn  = [:];  self.ifaceAccOut = [:]
            self.ssidAccIn   = [:];  self.ssidAccOut  = [:]
            self.ssidSeen    = [:]
            self.privateResetDate = Date()
            self.persistDefaults()
            let d = self.privateResetDate
            DispatchQueue.main.async {
                self.totalDataIn       = 0;  self.totalDataOut = 0
                self.dataResetDate     = d
                self.networkInterfaces = []
                self.ssidUsageRecords  = []
            }
        }
    }

    // MARK: - Tick

    private struct TickSnapshot {
        let cpu: Double
        let gpu: GPUSample?
        let gpuTemperature: Double?
        let mem: MemResult
        let pressure: MemoryPressure?
        let swapUsed: UInt64?
        let disk: DiskResult
        let diskIO: (read: Double, write: Double)
        let net: NetResult
        let temperature: Double?
        let fans: [FanReading]
        let power: Double?
        let battery: BatteryInfo?
        let load: [Double]
        let processes: [ProcessUsage]?
        let networkDetails: NetworkDetails
        let totalIn: UInt64
        let totalOut: UInt64
        let resetDate: Date
        let interfaces: [NetworkInterfaceData]
        let ssids: [SSIDUsageRecord]
        let currentSSID: String?
    }

    private func fetchAll() {
        fetchQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()

            let wifi = self.wifiClient.interface()
            let ssid = wifi?.ssid()
            let cpu  = self.fetchCPU()
            let mem  = self.fetchMemory()
            let disk = self.fetchDiskThrottled(now: now)
            let net  = self.fetchNetwork(now: now, wifiInterface: wifi?.interfaceName, ssid: ssid)
            let temp = self.smc.readCPUTemperature()
            let gpu  = GPUReader.read()
            let diskIO = self.fetchDiskIO(now: now)
            let battery = self.fetchBatteryThrottled(now: now)
            let processes = self.panelVisible ? self.processSampler.sample(limit: Self.topProcessCount) : nil
            let details = self.readNetworkDetails(wifi: self.panelVisible ? wifi : nil)

            if now.timeIntervalSince(self.lastPersist) >= Self.persistInterval {
                self.persistDefaults()
            }

            self.historyRecorder.record(
                cpu: cpu, gpu: gpu?.utilization, memory: mem.pct, disk: disk.pct,
                downBytes: net.deltaIn, upBytes: net.deltaOut, elapsedSeconds: net.elapsed,
                ssid: net.ssid, ssidDownBytes: net.ssidDeltaIn, ssidUpBytes: net.ssidDeltaOut,
                at: now)

            let snapshot = TickSnapshot(
                cpu: cpu, gpu: gpu, gpuTemperature: self.smc.readGPUTemperature(),
                mem: mem, pressure: MemoryPressure.read(), swapUsed: SystemInfo.swapUsedBytes(),
                disk: disk, diskIO: diskIO, net: net, temperature: temp,
                fans: self.smc.readFans(), power: self.smc.readSystemPower(), battery: battery,
                load: SystemInfo.loadAverage(), processes: processes, networkDetails: details,
                totalIn: self.accIn, totalOut: self.accOut, resetDate: self.privateResetDate,
                interfaces: self.buildIfaceList(), ssids: self.buildSSIDList(), currentSSID: ssid)

            DispatchQueue.main.async { self.apply(snapshot) }
        }
    }

    /// Main thread only.
    private func apply(_ s: TickSnapshot) {
        let cap = Self.historyCapacity
        cpuUsage        = s.cpu
        gpuUsage        = s.gpu?.utilization
        gpuMemoryUsedGB = s.gpu?.memoryInUseBytes.map { Double($0) / 1_073_741_824 }
        gpuTemperature  = s.gpuTemperature
        if let gpu = s.gpu {
            gpuHistory  = Support.appendCapped(gpu.utilization, to: gpuHistory, maxCount: cap)
        }
        memoryUsage     = s.mem.pct
        if let pressure = s.pressure { memoryPressure = pressure }
        if let swap = s.swapUsed { swapUsedBytes = swap }
        diskReadBytesPerSec  = s.diskIO.read
        diskWriteBytesPerSec = s.diskIO.write
        fans             = s.fans
        systemPowerWatts = s.power
        battery          = s.battery
        loadAverage      = s.load
        if bootTime == nil { bootTime = SystemInfo.bootTime() }
        if let processes = s.processes { topProcesses = processes }
        if networkDetails != s.networkDetails { networkDetails = s.networkDetails }
        memoryUsedGB    = s.mem.usedGB
        memoryTotalGB   = s.mem.totalGB
        diskUsage       = s.disk.pct
        diskUsedGB      = s.disk.usedGB
        diskTotalGB     = s.disk.totalGB
        downloadBytesPerSec = s.net.downBps
        uploadBytesPerSec   = s.net.upBps
        cpuHistory      = Support.appendCapped(s.cpu,         to: cpuHistory,      maxCount: cap)
        memoryHistory   = Support.appendCapped(s.mem.pct,     to: memoryHistory,   maxCount: cap)
        downloadHistory = Support.appendCapped(s.net.downBps, to: downloadHistory, maxCount: cap)
        uploadHistory   = Support.appendCapped(s.net.upBps,   to: uploadHistory,   maxCount: cap)
        cpuTemperature  = s.temperature
        // thermalState must be read on the main thread per Apple docs.
        thermalState    = ProcessInfo.processInfo.thermalState
        totalDataIn     = s.totalIn
        totalDataOut    = s.totalOut
        dataResetDate   = s.resetDate
        networkInterfaces = s.interfaces
        ssidUsageRecords  = s.ssids
        currentSSID       = s.currentSSID
        didUpdate.send()
    }

    // MARK: - CPU  (host_processor_info delta)

    private func fetchCPU() -> Double {
        var numCPUs:  natural_t               = 0
        var arr:      processor_info_array_t? = nil
        var arrCount: mach_msg_type_number_t  = 0

        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO,
                                  &numCPUs, &arr, &arrCount) == KERN_SUCCESS,
              let arr = arr else { return 0 }

        defer {
            vm_deallocate(mach_task_self_,
                          vm_address_t(UInt(bitPattern: arr)),
                          vm_size_t(arrCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let cores   = Int(numCPUs)
        let states  = Int(CPU_STATE_MAX)
        let current = Array(UnsafeBufferPointer(start: arr, count: cores * states))
        let usage   = Self.cpuUsagePercent(current: current, previous: previousCPUInfo,
                                           cores: cores, states: states)

        previousCPUInfo = current
        return usage
    }

    /// Pure delta computation, factored out of `fetchCPU` so it can be unit-tested
    /// without a live `host_processor_info` call. `current`/`previous` are flat
    /// arrays laid out as `cores * states`, per-core CPU_STATE_* counters.
    ///
    /// The kernel's tick counters are unsigned 32-bit values handed back as
    /// `Int32`, so they go negative after 2³¹ ticks (~248 days of one core's
    /// idle time) and wrap after 2³². Deltas are therefore taken with wrapping
    /// unsigned arithmetic — plain `Int32` subtraction would trap.
    static func cpuUsagePercent(current: [Int32], previous: [Int32],
                                cores: Int, states: Int) -> Double {
        guard cores > 0 else { return 0 }
        var sum = 0.0

        for c in 0..<cores {
            let b = states * c
            func d(_ s: Int32) -> Double {
                let i = b + Int(s)
                let cur = UInt32(bitPattern: current[i])
                guard previous.count > i else { return Double(cur) }
                return Double(cur &- UInt32(bitPattern: previous[i]))
            }
            let user = d(CPU_STATE_USER), sys = d(CPU_STATE_SYSTEM)
            let idle = d(CPU_STATE_IDLE), nice = d(CPU_STATE_NICE)
            let total = user + sys + idle + nice
            if total > 0 { sum += (user + sys + nice) / total }
        }

        return (sum / Double(cores)) * 100.0
    }

    // MARK: - Memory  (host_statistics64)

    private struct MemResult { let pct, usedGB, totalGB: Double }

    private func fetchMemory() -> MemResult {
        var s = vm_statistics64_data_t()
        var c = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &s) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c)
            }
        }
        guard ok == KERN_SUCCESS else { return MemResult(pct: 0, usedGB: 0, totalGB: 0) }
        // host_statistics64 counts the kernel's pages. vm_page_size is the
        // *process's* page size, which differs under Rosetta (4 KB vs the
        // kernel's 16 KB on Apple Silicon) and would understate memory 4×.
        let page  = Double(vm_kernel_page_size)
        let used  = (Double(s.active_count) + Double(s.wire_count) +
                     Double(s.compressor_page_count)) * page
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        return MemResult(pct: min(used / total * 100, 100),
                         usedGB: used / 1_073_741_824,
                         totalGB: total / 1_073_741_824)
    }

    // MARK: - Disk

    private struct DiskResult { let pct, usedGB, totalGB: Double }

    /// Disk usage changes slowly and the "important usage" capacity query can
    /// take a few milliseconds, so it's refreshed every 30s rather than every tick.
    private func fetchDiskThrottled(now: Date) -> DiskResult {
        if now.timeIntervalSince(lastDiskRead) >= Self.diskInterval {
            lastDisk = fetchDisk()
            lastDiskRead = now
        }
        return lastDisk
    }

    /// Used space as Finder reports it: available capacity includes purgeable
    /// space (local snapshots, caches macOS can reclaim on demand), so the
    /// panel agrees with Finder rather than reading fuller than it is.
    private func fetchDisk() -> DiskResult {
        let root = URL(fileURLWithPath: "/")
        if let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey,
                                                           .volumeAvailableCapacityForImportantUsageKey]),
           let total = values.volumeTotalCapacity, total > 0,
           let available = values.volumeAvailableCapacityForImportantUsage {
            let totalD = Double(total)
            let used = max(totalD - Double(available), 0)
            return DiskResult(pct: min(used / totalD * 100, 100),
                              usedGB: used / 1_000_000_000, totalGB: totalD / 1_000_000_000)
        }

        var st = statfs()
        guard statfs("/", &st) == 0 else { return DiskResult(pct: 0, usedGB: 0, totalGB: 0) }
        let bs    = Double(st.f_bsize)
        let total = Double(st.f_blocks) * bs
        let used  = total - Double(st.f_bavail) * bs
        guard total > 0 else { return DiskResult(pct: 0, usedGB: 0, totalGB: 0) }
        return DiskResult(pct: used / total * 100,
                          usedGB: used / 1_000_000_000,
                          totalGB: total / 1_000_000_000)
    }

    // MARK: - Network details

    /// Cheap reads (getifaddrs + the dynamic store) every tick; Wi-Fi radio
    /// details cost a round trip to the Wi-Fi daemon, so only while the panel
    /// is open (`wifi` is nil otherwise).
    private func readNetworkDetails(wifi: CWInterface?) -> NetworkDetails {
        let state = NetworkDetailsReader.globalState(dynamicStore)
        return NetworkDetailsReader.assemble(addresses: NetworkDetailsReader.interfaceAddresses(),
                                             primary: state.primary, router: state.router, dns: state.dns,
                                             labels: ifaceNames,
                                             wifi: wifi.flatMap(NetworkDetailsReader.wifiDetails))
    }

    // MARK: - Disk activity & battery

    /// Read/write speed from cumulative block-storage counters. The first
    /// tick (no baseline) and counter resets read as 0.
    private func fetchDiskIO(now: Date) -> (read: Double, write: Double) {
        guard let totals = SystemInfo.diskIOTotals() else { return (0, 0) }
        defer { previousDiskIO = (totals.read, totals.write, now) }
        guard let previous = previousDiskIO else { return (0, 0) }
        let elapsed = now.timeIntervalSince(previous.time)
        guard elapsed > 0 else { return (0, 0) }
        return (Double(Self.networkDelta(current: totals.read, previous: previous.read)) / elapsed,
                Double(Self.networkDelta(current: totals.write, previous: previous.write)) / elapsed)
    }

    /// Battery state changes slowly; reading it every 10s is plenty.
    private func fetchBatteryThrottled(now: Date) -> BatteryInfo? {
        if now.timeIntervalSince(lastBatteryRead) >= Self.batteryInterval {
            lastBattery = BatteryReader.read()
            lastBatteryRead = now
        }
        return lastBattery
    }

    // MARK: - Network  (64-bit counters via NetworkCounters)

    private struct NetResult {
        var downBps: Double = 0
        var upBps:   Double = 0
        // Raw deltas for this poll tick, handed to HistoryRecorder.
        var deltaIn:     UInt64 = 0
        var deltaOut:    UInt64 = 0
        var elapsed:     Double = 0
        var ssid:        String? = nil
        var ssidDeltaIn:  UInt64 = 0
        var ssidDeltaOut: UInt64 = 0
    }

    /// Pure delta computation guarding against counter resets (interface
    /// down/up, reboot): a decrease never produces a negative or huge delta,
    /// only ever 0. With 64-bit counters a decrease can only mean a reset.
    static func networkDelta(current: UInt64, previous: UInt64) -> UInt64 {
        current >= previous ? current - previous : 0
    }

    /// Per-interface (in, out) deltas between two raw-counter snapshots,
    /// applying `networkDelta`'s reset guard to each. An interface with no
    /// baseline in `previous` (new since last poll) or absent from `current`
    /// (disappeared — down, removed, VPN dropped) is simply skipped: never
    /// crashes, never contributes a spurious delta.
    static func interfaceDeltas(current: [String: (bytesIn: UInt64, bytesOut: UInt64)],
                                previous: [String: (bytesIn: UInt64, bytesOut: UInt64)])
        -> [String: (bytesIn: UInt64, bytesOut: UInt64)] {
        var result: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        for (name, cur) in current {
            guard let prev = previous[name] else { continue }
            result[name] = (networkDelta(current: cur.bytesIn, previous: prev.bytesIn),
                            networkDelta(current: cur.bytesOut, previous: prev.bytesOut))
        }
        return result
    }

    /// Sums per-interface deltas over the interfaces that carry real traffic,
    /// so a VPN tunnel's bytes aren't counted a second time on top of the
    /// physical interface underneath it. Interfaces missing from `kinds` are
    /// excluded.
    static func physicalTotals(deltas: [String: (bytesIn: UInt64, bytesOut: UInt64)],
                               kinds: [String: InterfaceKind]) -> (bytesIn: UInt64, bytesOut: UInt64) {
        var totalIn: UInt64 = 0, totalOut: UInt64 = 0
        for (name, d) in deltas where kinds[name]?.countsTowardTotals == true {
            totalIn  &+= d.bytesIn
            totalOut &+= d.bytesOut
        }
        return (totalIn, totalOut)
    }

    private func fetchNetwork(now: Date, wifiInterface: String?, ssid: String?) -> NetResult {
        let counters = NetworkCounters.read()
        var snapshot: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        for c in counters {
            snapshot[c.name] = (c.bytesIn, c.bytesOut)
            if ifaceKinds[c.name] == nil {
                ifaceKinds[c.name] = InterfaceKind.classify(name: c.name, type: c.type)
            }
        }

        let deltas = Self.interfaceDeltas(current: snapshot, previous: previousIfaceRaw)
        previousIfaceRaw = snapshot

        // Per-interface accumulation (every kind except loopback is listed).
        for (name, d) in deltas where ifaceKinds[name] != .loopback {
            if d.bytesIn  > 0 { ifaceAccIn[name,  default: 0] &+= d.bytesIn }
            if d.bytesOut > 0 { ifaceAccOut[name, default: 0] &+= d.bytesOut }
        }

        // Per-SSID usage: attribute the Wi-Fi interface's traffic to the
        // network it's currently joined to.
        let wifiName = wifiInterface ?? "en0"
        let wifiDelta = deltas[wifiName] ?? (0, 0)
        if let ssid = ssid {
            if wifiDelta.bytesIn  > 0 { ssidAccIn[ssid,  default: 0] &+= wifiDelta.bytesIn }
            if wifiDelta.bytesOut > 0 { ssidAccOut[ssid, default: 0] &+= wifiDelta.bytesOut }
            if wifiDelta.bytesIn > 0 || wifiDelta.bytesOut > 0 { ssidSeen[ssid] = now }
        }

        let totals = Self.physicalTotals(deltas: deltas, kinds: ifaceKinds)
        accIn  &+= totals.bytesIn
        accOut &+= totals.bytesOut

        defer { previousNetTime = now }
        guard let prevTime = previousNetTime else { return NetResult() }
        let elapsed = now.timeIntervalSince(prevTime)
        guard elapsed > 0 else { return NetResult() }

        return NetResult(downBps: Double(totals.bytesIn) / elapsed,
                         upBps: Double(totals.bytesOut) / elapsed,
                         deltaIn: totals.bytesIn, deltaOut: totals.bytesOut, elapsed: elapsed,
                         ssid: ssid, ssidDeltaIn: wifiDelta.bytesIn, ssidDeltaOut: wifiDelta.bytesOut)
    }

    // MARK: - Helpers

    private func buildIfaceList() -> [NetworkInterfaceData] {
        let keys = Set(ifaceAccIn.keys).union(ifaceAccOut.keys)
        return keys
            .compactMap { k -> NetworkInterfaceData? in
                let i = ifaceAccIn[k] ?? 0
                let o = ifaceAccOut[k] ?? 0
                guard i > 0 || o > 0 else { return nil }
                return NetworkInterfaceData(name: k, label: ifaceNames[k] ?? Self.fallbackLabel(k),
                                            totalIn: i, totalOut: o,
                                            kind: ifaceKinds[k] ?? InterfaceKind.classify(name: k, type: 0))
            }
            .sorted { ($0.totalIn + $0.totalOut) > ($1.totalIn + $1.totalOut) }
    }

    private static func fallbackLabel(_ bsdName: String) -> String {
        if bsdName.hasPrefix("utun") || bsdName.hasPrefix("ipsec") { return "VPN (\(bsdName))" }
        if bsdName.hasPrefix("awdl") { return "AirDrop (\(bsdName))" }
        if bsdName.hasPrefix("llw") { return "Low-latency Wi-Fi (\(bsdName))" }
        return bsdName
    }

    private func buildSSIDList() -> [SSIDUsageRecord] {
        let keys = Set(ssidAccIn.keys).union(ssidAccOut.keys)
        return keys
            .compactMap { ssid -> SSIDUsageRecord? in
                let i = ssidAccIn[ssid]  ?? 0
                let o = ssidAccOut[ssid] ?? 0
                guard i > 0 || o > 0 else { return nil }
                return SSIDUsageRecord(ssid: ssid,
                                       totalIn:  i, totalOut: o,
                                       lastSeen: ssidSeen[ssid] ?? Date())
            }
            .sorted { ($0.totalIn + $0.totalOut) > ($1.totalIn + $1.totalOut) }
    }

    private func cacheIfaceNames() {
        guard let list = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return }
        for iface in list {
            if let bsd   = SCNetworkInterfaceGetBSDName(iface) as String?,
               let label = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? {
                ifaceNames[bsd] = label
            }
        }
    }

    private func loadDefaults() {
        let ud = UserDefaults.standard
        accIn  = UInt64(ud.double(forKey: DK.totalIn))
        accOut = UInt64(ud.double(forKey: DK.totalOut))
        privateResetDate = (ud.object(forKey: DK.resetDate) as? Date) ?? Date()
        if let d = ud.dictionary(forKey: DK.ifaceIn)  as? [String: Double] { ifaceAccIn  = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ifaceOut) as? [String: Double] { ifaceAccOut = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ssidIn)  as? [String: Double] { ssidAccIn  = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ssidOut) as? [String: Double] { ssidAccOut = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ssidSeen) as? [String: Double] {
            ssidSeen = d.mapValues { Date(timeIntervalSince1970: $0) }
        }
        totalDataIn = accIn;  totalDataOut = accOut
        dataResetDate = privateResetDate
    }

    /// fetchQueue only.
    private func persistDefaults() {
        let ud = UserDefaults.standard
        ud.set(Double(accIn),  forKey: DK.totalIn)
        ud.set(Double(accOut), forKey: DK.totalOut)
        ud.set(privateResetDate, forKey: DK.resetDate)
        ud.set(ifaceAccIn.mapValues  { Double($0) }, forKey: DK.ifaceIn)
        ud.set(ifaceAccOut.mapValues { Double($0) }, forKey: DK.ifaceOut)
        ud.set(ssidAccIn.mapValues  { Double($0) },         forKey: DK.ssidIn)
        ud.set(ssidAccOut.mapValues { Double($0) },         forKey: DK.ssidOut)
        ud.set(ssidSeen.mapValues   { $0.timeIntervalSince1970 }, forKey: DK.ssidSeen)
        lastPersist = Date()
    }

    // MARK: - Formatting (kept here for API stability; see Format in Theme.swift)

    static func fmtBps(_ bps: Double) -> String {
        let k = max(bps, 0) / 1_024
        if k < 1_024 { return String(format: "%.1f KB/s", k) }
        let m = k / 1_024
        if m < 1_024 { return String(format: "%.2f MB/s", m) }
        return String(format: "%.2f GB/s", m / 1_024)
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let kb = Double(bytes) / 1_024
        if kb < 1_024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1_024
        if mb < 1_024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1_024
        if gb < 1_024 { return String(format: "%.2f GB", gb) }
        return String(format: "%.2f TB", gb / 1_024)
    }
}

// MARK: - Wi-Fi Location Authorizer
//
// CWInterface.ssid() silently returns nil unless the process has Location
// Services authorization — this has nothing to do with actually using
// location data, it's simply the privacy gate Apple put on Wi-Fi network
// info starting in macOS 10.15. Requesting it once (if not already
// determined) is enough to unlock per-SSID data usage tracking.

private final class WifiLocationAuthorizer: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()

    override init() {
        super.init()
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }
}
