//
//  SystemMonitor.swift
//  SysVitals
//
//  Copyright © 2026 Adeleke Joshua A.
//  Licensed under the MIT License. See LICENSE in the project root for details.
//
//  Polls CPU, Memory, Disk, Network, and Temperature on a configurable interval
//  (see Preferences.refreshInterval, 2s by default). Cumulative network data
//  (per-interface and per-SSID) is persisted in UserDefaults and survives app
//  restarts until the user explicitly resets it.
//
//  Required frameworks are declared once, in Package.swift's linkerSettings —
//  not repeated here to avoid the two drifting out of sync.
//

import Foundation
import Darwin
import IOKit
import SystemConfiguration
import CoreWLAN
import CoreLocation
import Combine

// MARK: - Public Models

/// Cumulative data-usage record for one network interface.
struct NetworkInterfaceData: Identifiable, Equatable {
    let id    = UUID()
    let name:  String    // BSD name  — "en0", "utun1", …
    let label: String    // Friendly  — "Wi-Fi", "VPN", …
    var totalIn:  UInt64 // bytes downloaded since last reset
    var totalOut: UInt64 // bytes uploaded   since last reset

    static func == (l: Self, r: Self) -> Bool {
        l.name == r.name && l.totalIn == r.totalIn && l.totalOut == r.totalOut
    }
}

/// Cumulative data-usage record for one Wi-Fi SSID.
struct SSIDUsageRecord: Identifiable, Equatable {
    let id       = UUID()
    let ssid:    String    // Network name e.g. "HomeWifi"
    var totalIn:  UInt64   // bytes downloaded while connected to this SSID
    var totalOut: UInt64   // bytes uploaded
    var lastSeen: Date     // last time traffic was recorded on this SSID

    static func == (l: Self, r: Self) -> Bool {
        l.ssid == r.ssid && l.totalIn == r.totalIn && l.totalOut == r.totalOut
    }
}

// MARK: - SystemMonitor

final class SystemMonitor: ObservableObject {

    // ── Real-time metrics (updated every 2 s on main thread) ─────────────────
    @Published var cpuUsage:       Double = 0.0   // 0–100 %
    @Published var memoryUsage:    Double = 0.0   // 0–100 %
    @Published var memoryUsedGB:   Double = 0.0
    @Published var memoryTotalGB:  Double = 0.0
    @Published var diskUsage:      Double = 0.0   // 0–100 %
    @Published var diskUsedGB:     Double = 0.0
    @Published var diskTotalGB:    Double = 0.0
    @Published var downloadSpeed:  String = "0 KB/s"
    @Published var uploadSpeed:    String = "0 KB/s"
    @Published var cpuTemperature: Double = 0.0   // °C via SMC (Intel only; 0 = unavailable)
    /// Always-available qualitative thermal state from Apple's ProcessInfo API.
    /// Works on all Macs including Apple Silicon where direct °C reading is locked.
    @Published var thermalState: ProcessInfo.ThermalState = .nominal

    // ── Rolling history for sparklines (most recent last) ─────────────────────
    @Published var cpuHistory:    [Double] = []
    @Published var memoryHistory: [Double] = []
    private let historyLimit = 60   // ~2 min at the default 2s refresh interval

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

    // MARK: Private — fetchQueue-only state

    private var timer:     Timer?
    private var currentInterval: TimeInterval = 2.0
    private let fetchQueue = DispatchQueue(label: "com.sysvitals.fetch", qos: .utility)

    // CPU
    private var previousCPUInfo: [Int32] = []

    // Network — realtime
    private struct RawStats { var bytesIn: UInt64; var bytesOut: UInt64 }
    private var previousNetStats: RawStats?
    private var previousNetTime:  Date?

    // Network — per-interface raw kernel counters (for delta)
    private var previousIfaceRaw: [String: RawStats] = [:]

    // Network — cumulative accumulators (written on fetchQueue, read on main)
    private var accIn:    UInt64 = 0
    private var accOut:   UInt64 = 0
    private var ifaceAccIn:  [String: UInt64] = [:]
    private var ifaceAccOut: [String: UInt64] = [:]
    private var privateResetDate: Date = Date()

    // Temperature
    private let smc = SMCReader()

    // Interface display-name cache (built once on init)
    private var ifaceNames: [String: String] = [:]

    // Wi-Fi — CoreWLAN client for SSID lookup
    // CWInterface.ssid() returns nil unless the process is authorized for
    // Location Services (macOS 10.15+ privacy gate on Wi-Fi info), so we
    // request that authorization once at launch.
    private let wifiClient = CWWiFiClient.shared()
    private let locationAuthorizer = WifiLocationAuthorizer()
    // BSD interface name for the primary Wi-Fi adapter (e.g. "en0")
    private var wifiIfaceName: String? = nil
    // Per-SSID cumulative accumulators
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
        // SSID keys
        static let ssidIn    = "sv.ssidIn"
        static let ssidOut   = "sv.ssidOut"
        static let ssidSeen  = "sv.ssidSeen"
    }

    // MARK: - Lifecycle

    init() {
        loadDefaults()
        cacheIfaceNames()
        cacheWifiInterfaceName()
        startMonitoring()
    }

    deinit { stopMonitoring() }

    // MARK: - Public API

    func startMonitoring() {
        fetchAll()
        timer = Timer.scheduledTimer(withTimeInterval: currentInterval, repeats: true) { [weak self] _ in
            self?.fetchAll()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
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

    // MARK: - Dispatch

    private func fetchAll() {
        fetchQueue.async { [weak self] in
            guard let self = self else { return }

            let cpu    = self.fetchCPU()
            let mem    = self.fetchMemory()
            let disk   = self.fetchDisk()
            let net    = self.fetchNetwork()
            let temp   = self.smc.readCPUTemperature() ?? 0.0
            let ifaces = self.buildIfaceList()
            let ssids  = self.buildSSIDList()
            let ssid   = self.wifiClient.interface()?.ssid()
            // thermalState must be read on the main thread per Apple docs,
            // so we capture it there rather than on fetchQueue.

            DispatchQueue.main.async {
                self.cpuUsage        = cpu
                self.memoryUsage     = mem.pct;  self.memoryUsedGB  = mem.usedGB
                self.memoryTotalGB   = mem.totalGB
                self.cpuHistory    = Support.appendCapped(cpu,     to: self.cpuHistory,    maxCount: self.historyLimit)
                self.memoryHistory = Support.appendCapped(mem.pct, to: self.memoryHistory, maxCount: self.historyLimit)
                self.diskUsage       = disk.pct; self.diskUsedGB    = disk.usedGB
                self.diskTotalGB     = disk.totalGB
                self.downloadSpeed   = net.dl;   self.uploadSpeed   = net.ul
                self.cpuTemperature  = temp
                self.thermalState    = ProcessInfo.processInfo.thermalState
                self.totalDataIn     = self.accIn
                self.totalDataOut    = self.accOut
                self.dataResetDate   = self.privateResetDate
                self.networkInterfaces = ifaces
                self.ssidUsageRecords  = ssids
                self.currentSSID       = ssid
            }
        }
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
    static func cpuUsagePercent(current: [Int32], previous: [Int32],
                                cores: Int, states: Int) -> Double {
        guard cores > 0 else { return 0 }
        var sum = 0.0

        for c in 0..<cores {
            let b = states * c
            func d(_ s: Int32) -> Double {
                let cur = current[b + Int(s)]
                return previous.count > b + Int(s)
                    ? Double(cur - previous[b + Int(s)])
                    : Double(cur)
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
        let page  = Double(vm_page_size)
        let used  = (Double(s.active_count) + Double(s.wire_count) +
                     Double(s.compressor_page_count)) * page
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        return MemResult(pct: min(used / total * 100, 100),
                         usedGB: used / 1_073_741_824,
                         totalGB: total / 1_073_741_824)
    }

    // MARK: - Disk  (statfs)

    private struct DiskResult { let pct, usedGB, totalGB: Double }

    private func fetchDisk() -> DiskResult {
        var st = statfs()
        guard statfs("/", &st) == 0 else { return DiskResult(pct: 0, usedGB: 0, totalGB: 0) }
        let bs    = Double(st.f_bsize)
        let total = Double(st.f_blocks) * bs
        let used  = total - Double(st.f_bavail) * bs
        guard total > 0 else { return DiskResult(pct: 0, usedGB: 0, totalGB: 0) }
        return DiskResult(pct: used / total * 100,
                          usedGB: used / 1_073_741_824,
                          totalGB: total / 1_073_741_824)
    }

    // MARK: - Network  (getifaddrs)

    private struct NetResult { let dl, ul: String }

    private func fetchNetwork() -> NetResult {
        var ptr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ptr) == 0 else { return NetResult(dl: "0 KB/s", ul: "0 KB/s") }
        defer { freeifaddrs(ptr) }

        var totalIn:  UInt64 = 0
        var totalOut: UInt64 = 0
        var snap: [String: RawStats] = [:]

        var cur = ptr
        while let node = cur {
            let iface = node.pointee
            defer { cur = iface.ifa_next }
            let name = String(cString: iface.ifa_name)
            guard name != "lo0",
                  let sa = iface.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
                  let d  = iface.ifa_data?.assumingMemoryBound(to: if_data.self)
            else { continue }
            let ib = UInt64(d.pointee.ifi_ibytes)
            let ob = UInt64(d.pointee.ifi_obytes)
            totalIn  += ib;  totalOut += ob
            snap[name] = RawStats(bytesIn: ib, bytesOut: ob)
        }

        let now = Date()

        // ── Accumulate per-interface deltas ──────────────────────────────────
        // Also track per-SSID usage: attribute the primary Wi-Fi interface
        // traffic to whichever SSID is currently active.
        let activeSsid: String? = wifiClient.interface()?.ssid()

        for (name, s) in snap {
            guard let p = previousIfaceRaw[name] else { continue }
            let dIn  = s.bytesIn  >= p.bytesIn  ? s.bytesIn  - p.bytesIn  : 0
            let dOut = s.bytesOut >= p.bytesOut ? s.bytesOut - p.bytesOut : 0
            if dIn > 0  { ifaceAccIn[name]  = (ifaceAccIn[name]  ?? 0) + dIn  }
            if dOut > 0 { ifaceAccOut[name] = (ifaceAccOut[name] ?? 0) + dOut }

            // If this is the Wi-Fi interface and we know the SSID, accumulate
            if let ssid = activeSsid, name == (wifiIfaceName ?? "en0") {
                if dIn  > 0 { ssidAccIn[ssid]  = (ssidAccIn[ssid]  ?? 0) + dIn  }
                if dOut > 0 { ssidAccOut[ssid] = (ssidAccOut[ssid] ?? 0) + dOut }
                if dIn > 0 || dOut > 0 { ssidSeen[ssid] = now }
            }
        }
        previousIfaceRaw = snap

        // ── Compute speed ────────────────────────────────────────────────────
        let totalSnap = RawStats(bytesIn: totalIn, bytesOut: totalOut)
        guard let prev = previousNetStats, let prevTime = previousNetTime else {
            previousNetStats = totalSnap;  previousNetTime = now
            return NetResult(dl: "0 KB/s", ul: "0 KB/s")
        }
        let elapsed = now.timeIntervalSince(prevTime)
        guard elapsed > 0 else { return NetResult(dl: "0 KB/s", ul: "0 KB/s") }

        let dIn  = totalIn  >= prev.bytesIn  ? totalIn  - prev.bytesIn  : 0
        let dOut = totalOut >= prev.bytesOut ? totalOut - prev.bytesOut : 0

        accIn  += dIn;  accOut += dOut
        previousNetStats = totalSnap;  previousNetTime = now
        persistDefaults()

        return NetResult(dl: Self.fmtBps(Double(dIn)  / elapsed),
                         ul: Self.fmtBps(Double(dOut) / elapsed))
    }

    // MARK: - Helpers

    private func buildIfaceList() -> [NetworkInterfaceData] {
        let keys = Set(ifaceAccIn.keys).union(ifaceAccOut.keys)
        return keys
            .compactMap { k -> NetworkInterfaceData? in
                let i = ifaceAccIn[k] ?? 0
                let o = ifaceAccOut[k] ?? 0
                guard i > 0 || o > 0 else { return nil }
                return NetworkInterfaceData(name: k, label: ifaceNames[k] ?? k,
                                            totalIn: i, totalOut: o)
            }
            .sorted { ($0.totalIn + $0.totalOut) > ($1.totalIn + $1.totalOut) }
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

    /// Cache the BSD name of the primary Wi-Fi interface once at startup.
    private func cacheWifiInterfaceName() {
        wifiIfaceName = wifiClient.interface()?.interfaceName
    }

    private func loadDefaults() {
        let ud = UserDefaults.standard
        accIn  = UInt64(ud.double(forKey: DK.totalIn))
        accOut = UInt64(ud.double(forKey: DK.totalOut))
        privateResetDate = (ud.object(forKey: DK.resetDate) as? Date) ?? Date()
        if let d = ud.dictionary(forKey: DK.ifaceIn)  as? [String: Double] { ifaceAccIn  = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ifaceOut) as? [String: Double] { ifaceAccOut = d.mapValues { UInt64($0) } }
        // SSID data
        if let d = ud.dictionary(forKey: DK.ssidIn)  as? [String: Double] { ssidAccIn  = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ssidOut) as? [String: Double] { ssidAccOut = d.mapValues { UInt64($0) } }
        if let d = ud.dictionary(forKey: DK.ssidSeen) as? [String: Double] {
            ssidSeen = d.mapValues { Date(timeIntervalSince1970: $0) }
        }
        totalDataIn = accIn;  totalDataOut = accOut
        dataResetDate = privateResetDate
    }

    private func persistDefaults() {
        let ud = UserDefaults.standard
        ud.set(Double(accIn),  forKey: DK.totalIn)
        ud.set(Double(accOut), forKey: DK.totalOut)
        ud.set(privateResetDate, forKey: DK.resetDate)
        ud.set(ifaceAccIn.mapValues  { Double($0) }, forKey: DK.ifaceIn)
        ud.set(ifaceAccOut.mapValues { Double($0) }, forKey: DK.ifaceOut)
        // SSID data
        ud.set(ssidAccIn.mapValues  { Double($0) },         forKey: DK.ssidIn)
        ud.set(ssidAccOut.mapValues { Double($0) },         forKey: DK.ssidOut)
        ud.set(ssidSeen.mapValues   { $0.timeIntervalSince1970 }, forKey: DK.ssidSeen)
    }

    static func fmtBps(_ bps: Double) -> String {
        let k = bps / 1_024
        return k < 1_024 ? String(format: "%.1f KB/s", max(k, 0))
                         : String(format: "%.2f MB/s", k / 1_024)
    }

    // MARK: - Public formatting helper

    static func formatBytes(_ bytes: UInt64) -> String {
        let kb = Double(bytes) / 1_024
        if kb < 1_024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1_024
        if mb < 1_024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1_024)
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

// MARK: - SMC Temperature Reader
//
// Reads CPU temperature via the AppleSMC IOKit user-client.
// The Params struct is laid out to exactly match the 80-byte kernel SMC struct
// (verified field-by-field with explicit padding).  vm_size_t calculation is
// not needed here because IOKit manages its own buffers.

final class SMCReader {

    // 80-byte flat struct mirroring SMCParamStruct in the AppleSMC driver.
    // All padding fields are explicit so Swift's sequential layout is
    // identical to the C struct layout.
    private struct Params {             // offset  size
        var key:              UInt32 = 0  //  0       4
        var versMajor:        UInt8  = 0  //  4       1
        var versMinor:        UInt8  = 0  //  5       1
        var versBuild:        UInt8  = 0  //  6       1
        var versReserved:     UInt8  = 0  //  7       1
        var versRelease:      UInt16 = 0  //  8       2
        var pad0:             UInt16 = 0  // 10       2  (align pLimit to 4)
        var pLimitVersion:    UInt16 = 0  // 12       2
        var pLimitLength:     UInt16 = 0  // 14       2
        var pLimitCpu:        UInt32 = 0  // 16       4
        var pLimitGpu:        UInt32 = 0  // 20       4
        var pLimitMem:        UInt32 = 0  // 24       4
        var keyInfoDataSize:  UInt32 = 0  // 28       4
        var keyInfoDataType:  UInt32 = 0  // 32       4
        var keyInfoDataAttrs: UInt8  = 0  // 36       1
        var pad1:             UInt8  = 0  // 37       1  ─┐
        var pad2:             UInt16 = 0  // 38       2  ─┘ fill keyInfo stride to 12
        var result:           UInt8  = 0  // 40       1
        var status:           UInt8  = 0  // 41       1
        var data8:            UInt8  = 0  // 42       1
        var pad3:             UInt8  = 0  // 43       1  (align data32 to 4)
        var data32:           UInt32 = 0  // 44       4
        var bytes: (                      // 48      32  → total = 80
            UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
            UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
            UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
            UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8
        ) = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    private enum Cmd: UInt8 { case readKey = 5; case getKeyInfo = 9 }

    // Ordered list of known CPU temperature SMC keys.
    // Intel keys first; Apple Silicon proxies follow.
    private static let cpuKeys = [
        "TC0D",  // Intel — CPU die
        "TC0P",  // Intel — CPU proximity
        "Tp09",  // Apple Silicon — CPU cluster
        "Tp0P",  // Apple Silicon — CPU P-cluster proximity
        "Tp01",  // Apple Silicon — alt cluster
        "Te05",  // Apple Silicon — efficiency cluster
    ]

    private var conn: io_connect_t = IO_OBJECT_NULL

    init() {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard svc != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(svc) }
        IOServiceOpen(svc, mach_task_self_, 0, &conn)
    }

    deinit {
        if conn != IO_OBJECT_NULL { IOServiceClose(conn); conn = IO_OBJECT_NULL }
    }

    func readCPUTemperature() -> Double? {
        guard conn != IO_OBJECT_NULL else { return nil }
        for key in Self.cpuKeys {
            if let t = readTemp(key), t > 1 { return t }
        }
        return nil
    }

    private func readTemp(_ key: String) -> Double? {
        let code   = fourCC(key)
        let fixedSz = MemoryLayout<Params>.size  // constant — never mutated

        // Step 1 — query data type and size
        var inp = Params(); inp.key = code; inp.data8 = Cmd.getKeyInfo.rawValue
        var out = Params()
        var outSz = fixedSz
        guard IOConnectCallStructMethod(conn, 2, &inp, fixedSz, &out, &outSz) == KERN_SUCCESS,
              out.keyInfoDataSize > 0 else { return nil }

        // Step 2 — read the value (reset outSz — it may have been modified above)
        inp = Params()
        inp.key = code; inp.keyInfoDataSize = out.keyInfoDataSize
        inp.data8 = Cmd.readKey.rawValue
        out = Params(); outSz = fixedSz
        guard IOConnectCallStructMethod(conn, 2, &inp, fixedSz, &out, &outSz) == KERN_SUCCESS
        else { return nil }

        return decodeTemp(bytes: out.bytes, type: out.keyInfoDataType)
    }

    func decodeTemp(
        bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8),
        type: UInt32
    ) -> Double? {
        switch type {
        case fourCC("sp78"):
            // Signed 7.8 fixed-point: (int16) / 256
            let raw  = Int16(bitPattern: UInt16(bytes.0) << 8 | UInt16(bytes.1))
            let t    = Double(raw) / 256.0
            return (1...130 ~= t) ? t : nil
        case fourCC("flt "):
            // Big-endian IEEE-754 float
            let bits = UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16
                     | UInt32(bytes.2) << 8  | UInt32(bytes.3)
            let t    = Double(Float(bitPattern: bits))
            return (1...130 ~= t) ? t : nil
        default:
            return nil
        }
    }

    @inline(__always)
    func fourCC(_ s: String) -> UInt32 {
        var v: UInt32 = 0
        for u in s.unicodeScalars.prefix(4) { v = v << 8 | u.value }
        return v
    }
}
