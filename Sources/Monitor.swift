import Foundation
import IOKit
import IOKit.ps

/// Чтение датчиков SMC (Intel). Только чтение, ничего не записывает.
final class SMC {
    private var conn: io_connect_t = 0
    private var missing = false
    private var known: [String: [UInt8]] = [:] // описания датчиков не меняются, пустое: датчика нет
    init?() {
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        guard IOServiceOpen(s, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
    }
    deinit { IOServiceClose(conn) }

    // Структура обмена: 80 байт. key@0, dataSize@28, dataType@32, result@40, command@42, bytes@48
    private func call(_ input: [UInt8]) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: 80)
        var size = 80
        let r = IOConnectCallStructMethod(conn, 2, input, 80, &out, &size)
        missing = r == KERN_SUCCESS && out[40] == 132 // такого датчика нет
        return r == KERN_SUCCESS && out[40] == 0 ? out : nil
    }
    func read(_ key: String) -> Double? {
        let k = Array(key.utf8)
        guard k.count == 4 else { return nil }
        var inp = [UInt8](repeating: 0, count: 80)
        for i in 0..<4 { inp[i] = k[3 - i] }
        let info: [UInt8]
        if let c = known[key] { info = c } else {
            inp[42] = 9
            if let i = call(inp) { info = i; known[key] = i } else { if missing { known[key] = [] }; return nil }
        }
        guard !info.isEmpty else { return nil }
        for i in 28..<32 { inp[i] = info[i] }
        inp[42] = 5
        guard let o = call(inp) else { return nil }
        let type = String(bytes: info[32..<36].reversed(), encoding: .ascii) ?? ""
        let be = UInt16(o[48]) << 8 | UInt16(o[49])
        switch type {
        case "sp78": return Double(Int16(bitPattern: be)) / 256
        case "fpe2": return Double(be) / 4
        case "ui8 ": return Double(o[48])
        case "flt ":
            let b = UInt32(o[48]) | UInt32(o[49]) << 8 | UInt32(o[50]) << 16 | UInt32(o[51]) << 24
            return Double(Float(bitPattern: b))
        default: return nil
        }
    }
    func first(_ keys: [String]) -> Double? {
        for k in keys { if let v = read(k), v > 5, v < 125 { return v } }
        return nil
    }
    var cpuTemp: Double? {
        ["TC1C", "TC2C", "TC3C", "TC4C"].compactMap { read($0) }.filter { $0 > 5 && $0 < 125 }.max()
            ?? first(["TC0F", "TC0E", "TC0D", "TC0P", "TCXC"])
    }
    var gpuTemp: Double? { first(["TCGC", "TG0D", "TG0P"]) }
    var fans: [Int] { (0..<Int(read("FNum") ?? 0)).compactMap { read("F\($0)Ac").map { Int($0) } } }
}

struct ProcInfoRow: Identifiable { let id = UUID(); let name: String; let cpu: Double }

final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()
    @Published var cpu = 0.0
    @Published var cpuHistory = [Double](repeating: 0, count: 60)
    @Published var memUsed = 0.0
    let memTotal = Double(ProcessInfo.processInfo.physicalMemory)
    @Published var netDown = 0.0
    @Published var netUp = 0.0
    @Published var cpuTemp: Double?
    @Published var gpuTemp: Double?
    @Published var fans: [Int] = []
    @Published var battery: Int?
    @Published var charging = false
    @Published var batteryHealth: Int?
    @Published var cycles: Int?
    @Published var diskFree = 0.0
    @Published var diskTotal = 1.0
    @Published var top: [ProcInfoRow] = []
    var panelVisible = false { didSet { if panelVisible { slow(); loadTop() } } }
    var alerts = false
    var onTick: (() -> Void)?

    private let smc = SMC()
    private var lastCPU: (busy: UInt32, total: UInt32)?
    private var lastNet: [String: (UInt32, UInt32)] = [:]
    private var lastNetTime = Date()
    private var timer: Timer?
    private var n = 0

    func start() {
        tick(); slow()
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func tick() {
        n += 1
        readCPU(); readMem(); readNet()
        cpuTemp = smc?.cpuTemp
        if panelVisible { gpuTemp = smc?.gpuTemp; fans = smc?.fans ?? []; loadTop() }
        if n % 15 == 0 { slow() }
        onTick?()
        if alerts { Alerts.shared.check(self) }
    }
    func slow() {
        gpuTemp = smc?.gpuTemp; fans = smc?.fans ?? []
        readBattery()
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys) {
            diskFree = Double(v.volumeAvailableCapacityForImportantUsage ?? 0)
            diskTotal = Double(max(v.volumeTotalCapacity ?? 1, 1))
        }
    }
    private func readCPU() {
        var info = host_cpu_load_info()
        var c = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &c) }
        }
        guard r == KERN_SUCCESS else { return }
        let t = info.cpu_ticks
        let busy = t.0 &+ t.1 &+ t.3, total = busy &+ t.2
        if let l = lastCPU, total &- l.total > 0 {
            cpu = min(1, Double(busy &- l.busy) / Double(total &- l.total))
            cpuHistory.removeFirst(); cpuHistory.append(cpu)
        }
        lastCPU = (busy, total)
    }
    private func readMem() {
        var s = vm_statistics64()
        var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let r = withUnsafeMutablePointer(to: &s) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(host, HOST_VM_INFO64, $0, &c) }
        }
        guard r == KERN_SUCCESS else { return }
        let pages = Double(s.internal_page_count) - Double(s.purgeable_count) + Double(s.wire_count) + Double(s.compressor_page_count)
        memUsed = max(0, pages) * Double(vm_kernel_page_size)
    }
    private func readNet() {
        var p: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&p) == 0 else { return }
        defer { freeifaddrs(p) }
        var now: [String: (UInt32, UInt32)] = [:]
        var i = p
        while let a = i {
            let name = String(cString: a.pointee.ifa_name)
            if let sa = a.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK), name.hasPrefix("en"), let d = a.pointee.ifa_data {
                let x = d.assumingMemoryBound(to: if_data.self).pointee
                now[name] = (x.ifi_ibytes, x.ifi_obytes)
            }
            i = a.pointee.ifa_next
        }
        let dt = max(0.1, Date().timeIntervalSince(lastNetTime))
        var down = 0.0, up = 0.0
        for (k, v) in now { if let l = lastNet[k] { down += Double(v.0 &- l.0); up += Double(v.1 &- l.1) } }
        netDown = down / dt; netUp = up / dt
        lastNet = now; lastNetTime = Date()
    }
    private func readBattery() {
        let blob = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(blob).takeRetainedValue() as [CFTypeRef]
        for s in list {
            if let d = IOPSGetPowerSourceDescription(blob, s)?.takeUnretainedValue() as? [String: Any] {
                battery = d[kIOPSCurrentCapacityKey] as? Int
                charging = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            }
        }
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard svc != 0 else { return }
        defer { IOObjectRelease(svc) }
        func g(_ k: String) -> Int? { IORegistryEntryCreateCFProperty(svc, k as CFString, nil, 0)?.takeRetainedValue() as? Int }
        cycles = g("CycleCount")
        if let m = g("AppleRawMaxCapacity") ?? g("MaxCapacity"), let d = g("DesignCapacity"), d > 0, m > 100 {
            batteryHealth = min(100, m * 100 / d)
        }
    }
    private func loadTop() {
        Shell.run("/bin/ps", ["-Aceo", "pcpu=,comm=", "-r"]) { _, out in
            self.top = out.split(separator: "\n").prefix(5).compactMap { l in
                let p = l.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
                guard p.count == 2, let v = Double(p[0].replacingOccurrences(of: ",", with: ".")) else { return nil }
                return ProcInfoRow(name: p[1].trimmingCharacters(in: .whitespaces), cpu: v)
            }
        }
    }
}
