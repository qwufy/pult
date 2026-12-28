import AppKit
import UserNotifications

/// Срабатывает, если условие держится hold секунд. Повторно: только когда условие
/// пропадало хотя бы на минуту и прошёл cooldown, чтобы не засыпать уведомлениями.
struct AlertRule {
    let hold: Double, cooldown: Double
    private var since: Double?, clearSince: Double?, fired: Double?, armed = true, last: Double?
    init(hold: Double, cooldown: Double) { self.hold = hold; self.cooldown = cooldown }
    mutating func feed(_ on: Bool, _ now: Double) -> Bool {
        if let l = last, now - l > 15 { since = nil } // Mac спал: отсчёт заново
        last = now
        guard on else {
            since = nil
            if clearSince == nil { clearSince = now }
            if !armed, now - clearSince! >= 60 { armed = true }
            return false
        }
        clearSince = nil
        if since == nil { since = now }
        guard armed, now - since! >= hold, fired.map({ now - $0 >= cooldown }) ?? true else { return false }
        armed = false; fired = now
        return true
    }
}

final class Alerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Alerts()
    @Published var denied = false
    private var heat = AlertRule(hold: 60, cooldown: 1800)
    private var cpu = AlertRule(hold: 180, cooldown: 1800)
    private var memory = AlertRule(hold: 120, cooldown: 3600)
    private var low = AlertRule(hold: 0, cooldown: 600)
    private var critical = AlertRule(hold: 0, cooldown: 600)
    private var disk = AlertRule(hold: 0, cooldown: 86400)
    private let d = UserDefaults.standard

    func start() {
        UNUserNotificationCenter.current().delegate = self
        if d.bool(forKey: "alertsOn") { authorize() }
    }
    func authorize(_ then: @escaping (Bool) -> Void = { _ in }) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, e in
            NSLog("Pult: notifications=%d %@", ok ? 1 : 0, e?.localizedDescription ?? "")
            DispatchQueue.main.async { self.denied = !ok; then(ok) }
        }
    }
    func refresh() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            DispatchQueue.main.async { self.denied = s.authorizationStatus == .denied }
        }
    }
    /// 1: норма, 2: памяти мало, 4: критично. Та же оценка, что у macOS.
    static var pressure: Int32 {
        var v: Int32 = 1, n = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &v, &n, nil, 0) == 0 ? v : 1
    }
    func check(_ m: SystemMonitor) {
        guard d.bool(forKey: "alertsOn") else { return }
        let now = ProcessInfo.processInfo.systemUptime
        func on(_ k: String) -> Bool { d.bool(forKey: k) }
        if on("alertHeat"), let t = m.cpuTemp, heat.feed(t >= d.double(forKey: "heatLimit"), now) {
            top(cpu: true) { self.send("heat", "Mac перегревается", "Процессор \(Int(t)) °C уже минуту. \($0)") }
        }
        if on("alertCPU"), cpu.feed(m.cpu >= 0.9, now) {
            top(cpu: true) { self.send("cpu", "Процессор загружен", "Больше 90 % уже 3 минуты. \($0)") }
        }
        if on("alertMemory"), memory.feed(Self.pressure >= 2, now) {
            top(cpu: false) { self.send("memory", "Не хватает памяти", "Mac может замедлиться. \($0)") }
        }
        if on("alertBattery"), let b = m.battery {
            let c = critical.feed(!m.charging && b <= 10, now), l = low.feed(!m.charging && b <= 20, now)
            if c { send("battery", "Батарея почти разряжена", "Осталось \(b) %. Подключите зарядку сейчас.") }
            else if l { send("battery", "Низкий заряд", "Осталось \(b) %. Подключите зарядку.") }
        }
        if on("alertDisk"), m.diskFree > 0, disk.feed(m.diskFree < 10e9, now) {
            send("disk", "Мало места на диске", "Свободно \(ByteCountFormatter.string(fromByteCount: Int64(m.diskFree), countStyle: .file)).")
        }
    }
    private func top(cpu: Bool, _ then: @escaping (String) -> Void) {
        Shell.run("/bin/ps", cpu ? ["-Aceo", "pcpu=,comm=", "-r"] : ["-Aceo", "rss=,comm=", "-m"]) { _, out in then(Self.describe(out, cpu: cpu)) }
    }
    static func describe(_ out: String, cpu: Bool) -> String {
        guard let l = out.split(separator: "\n").first else { return "" }
        let p = l.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
        guard p.count == 2, let v = Double(p[0].replacingOccurrences(of: ",", with: ".")) else { return "" }
        let name = p[1].trimmingCharacters(in: .whitespaces)
        return cpu ? "Больше всего нагружает \(name): \(Int(v)) % одного ядра." : "Больше всего занимает \(name): \(bytes(v * 1024))."
    }
    func send(_ id: String, _ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil)) { e in
            NSLog("Pult: alert %@ %@", id, e?.localizedDescription ?? "ok")
        }
    }
    func test() {
        authorize { ok in
            if ok { self.send("test", "Уведомления работают", "Так «Пульт» предупредит о перегреве, разрядке и нехватке памяти.") }
        }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) {
        h([.banner, .sound, .list])
    }
}
