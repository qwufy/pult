import AppKit
import Vision
import IOKit.pwr_mgt

enum Shell {
    static func run(_ path: String, _ args: [String], done: @escaping (Int32, String) -> Void = { _, _ in }) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: path); p.arguments = args
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { DispatchQueue.main.async { done(-1, "") }; return }
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            DispatchQueue.main.async { done(p.terminationStatus, String(decoding: d, as: UTF8.self)) }
        }
    }
}

final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()
    @Published var on = false
    @Published var until: Date?
    private var id: IOPMAssertionID = 0
    private var timer: Timer?
    func start(minutes: Int?) {
        stop()
        guard IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "Пульт: не засыпать" as CFString, &id) == kIOReturnSuccess else { return }
        on = true
        if let m = minutes {
            until = Date().addingTimeInterval(Double(m) * 60)
            timer = Timer.scheduledTimer(withTimeInterval: Double(m) * 60, repeats: false) { [weak self] _ in self?.stop() }
        }
    }
    func stop() {
        if on { IOPMAssertionRelease(id) }
        timer?.invalidate(); on = false; until = nil
    }
}

enum Tools {
    static func confirm(_ title: String, _ text: String, _ ok: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title; a.informativeText = text; a.alertStyle = .warning
        a.addButton(withTitle: ok); a.addButton(withTitle: "Отмена")
        return a.runModal() == .alertFirstButtonReturn
    }
    static func screenAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        return false
    }
    static func screenshot() {
        guard screenAccess() else { return }
        Clipboard.shared.shooting = true
        Shell.run("/usr/sbin/screencapture", ["-i", "-c"]) { _, _ in Clipboard.shared.poll(); Clipboard.shared.shooting = false }
    }
    static func record() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")) }
    static func ocr() {
        guard screenAccess() else { return }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        Shell.run("/usr/sbin/screencapture", ["-i", "-x", f.path]) { _, _ in
            guard FileManager.default.fileExists(atPath: f.path) else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let s = recognize(f)
                try? FileManager.default.removeItem(at: f)
                DispatchQueue.main.async {
                    if s.isEmpty { HUD.show("Текст не найден") } else { Clipboard.shared.copyText(s); HUD.show("Текст скопирован") }
                }
            }
        }
    }
    static func recognize(_ f: URL) -> String {
        let h = VNImageRequestHandler(url: f)
        let qr = VNDetectBarcodesRequest(), t = VNRecognizeTextRequest()
        t.recognitionLevel = .accurate; t.recognitionLanguages = ["ru-RU", "en-US"]; t.usesLanguageCorrection = true
        try? h.perform([qr])
        if let v = qr.results?.first?.payloadStringValue { return v }
        try? h.perform([t])
        return lines(t)
    }
    static func recognize(_ i: CGImage) -> String {
        let t = VNRecognizeTextRequest()
        t.recognitionLevel = .accurate; t.recognitionLanguages = ["ru-RU", "en-US"]; t.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: i).perform([t])
        return lines(t)
    }
    private static func lines(_ t: VNRecognizeTextRequest) -> String {
        (t.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
    private static var sampler: NSColorSampler?
    static func pickColor() {
        sampler = NSColorSampler()
        sampler?.show { c in
            sampler = nil
            guard let c = c?.usingColorSpace(.sRGB) else { return }
            let hex = hexString(c)
            Clipboard.shared.copyText(hex); HUD.show("\(hex) скопирован")
        }
    }
    static func hexString(_ c: NSColor) -> String {
        String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
    static func cleanURL() {
        guard let s = NSPasteboard.general.string(forType: .string), let c = URLCleaner.clean(s) else { HUD.show("В буфере нет ссылки"); return }
        Clipboard.shared.copyText(c); HUD.show("Ссылка очищена")
    }
    private static func script(_ s: String) {
        Shell.run("/usr/bin/osascript", ["-e", s]) { c, _ in if c != 0 { HUD.show("Не получилось. Проверьте доступ в «Автоматизации»") } }
    }
    static func darkMode() { script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode") }
    static func emptyTrash() {
        if confirm("Очистить Корзину?", "Файлы удалятся навсегда, вернуть их будет нельзя.", "Очистить") { script("tell application \"Finder\" to empty trash") }
    }
    static func desktopIcons() {
        let hidden = CFPreferencesCopyAppValue("CreateDesktop" as CFString, "com.apple.finder" as CFString).map { "\($0)" }
        let show = hidden == "0" || hidden == "false"
        Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "CreateDesktop", "-bool", show ? "true" : "false"]) { _, _ in
            CFPreferencesAppSynchronize("com.apple.finder" as CFString)
            Shell.run("/usr/bin/killall", ["Finder"])
        }
    }
    static func lock() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_NOW), let f = dlsym(h, "SACLockScreenImmediate") else {
            Shell.run("/usr/bin/pmset", ["displaysleepnow"]); return
        }
        typealias Fn = @convention(c) () -> Int32
        _ = unsafeBitCast(f, to: Fn.self)()
    }
    static func displayOff() { Shell.run("/usr/bin/pmset", ["displaysleepnow"]) }
    static func eject() {
        let k: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsInternalKey]
        let v = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: k, options: .skipHiddenVolumes) ?? []).filter {
            let r = try? $0.resourceValues(forKeys: Set(k))
            return r?.volumeIsEjectable == true && r?.volumeIsInternal != true
        }
        if v.isEmpty { HUD.show("Внешних дисков нет"); return }
        DispatchQueue.global().async {
            var bad: [String] = []
            for u in v { do { try NSWorkspace.shared.unmountAndEjectDevice(at: u) } catch { bad.append(u.lastPathComponent) } }
            DispatchQueue.main.async { HUD.show(bad.isEmpty ? "Диски извлечены" : "Не извлечены: " + bad.joined(separator: ", ")) }
        }
    }
    static var userApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != "com.apple.finder" && $0.processIdentifier != getpid() }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }
    static func quitAll() {
        if confirm("Завершить все программы?", "Программы с несохранёнными данными сначала спросят о сохранении.", "Завершить") { userApps.forEach { $0.terminate() } }
    }

    // MARK: удаление программ
    static func leftovers(bundleID: String, library: URL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]) -> [URL] {
        // Только точное совпадение с идентификатором, чтобы не задеть чужие файлы.
        guard bundleID.contains("."), !bundleID.contains("/"), !bundleID.hasPrefix(".") else { return [] }
        return ["Caches/\(bundleID)", "Preferences/\(bundleID).plist", "Application Support/\(bundleID)", "Containers/\(bundleID)",
                "Saved Application State/\(bundleID).savedState", "HTTPStorages/\(bundleID)", "WebKit/\(bundleID)", "Logs/\(bundleID)"]
            .map { library.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    static func uninstall() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.directoryURL = URL(fileURLWithPath: "/Applications"); p.allowedContentTypes = [.application]
        p.prompt = "Выбрать"; p.message = "Какую программу удалить?"
        guard p.runModal() == .OK, let u = p.url else { return }
        guard !u.path.hasPrefix("/System/"), let b = Bundle(url: u)?.bundleIdentifier, b != Bundle.main.bundleIdentifier else { HUD.show("Эту программу удалить нельзя"); return }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == b }) { HUD.show("Сначала завершите программу"); return }
        let all = [u] + leftovers(bundleID: b)
        guard confirm("Переместить в Корзину?", all.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n"), "В Корзину") else { return }
        NSWorkspace.shared.recycle(all) { _, e in
            DispatchQueue.main.async { HUD.show(e == nil ? "Перемещено в Корзину" : "Удалось не всё: \(e!.localizedDescription)") }
        }
    }
}

/// Калькулятор для командной строки: + - * / ^ и скобки.
struct Calc {
    private var s: [Character]; private var i = 0
    private init(_ t: String) { s = Array(t) }
    static func eval(_ t: String) -> Double? {
        let x = t.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/").filter { $0 != " " }
        guard x.count < 200, x.contains(where: \.isNumber), x.contains(where: { "+-*/^".contains($0) }), x.allSatisfy({ "0123456789.+-*/^()".contains($0) }) else { return nil }
        var c = Calc(x)
        guard let v = c.sum(), c.i == c.s.count, v.isFinite else { return nil }
        return v
    }
    private mutating func take(_ o: String) -> Character? {
        guard i < s.count, o.contains(s[i]) else { return nil }
        i += 1; return s[i - 1]
    }
    private mutating func sum() -> Double? {
        guard var v = mul() else { return nil }
        while let o = take("+-") { guard let r = mul() else { return nil }; v = o == "+" ? v + r : v - r }
        return v
    }
    private mutating func mul() -> Double? {
        guard var v = unary() else { return nil }
        while let o = take("*/") { guard let r = unary() else { return nil }; v = o == "*" ? v * r : v / r }
        return v
    }
    private mutating func unary() -> Double? {
        if take("-") != nil { return unary().map { -$0 } }
        guard let b = atom() else { return nil }
        if take("^") != nil { return unary().map { pow(b, $0) } }
        return b
    }
    private mutating func atom() -> Double? {
        if take("(") != nil { let v = sum(); return take(")") == nil ? nil : v }
        let st = i
        while i < s.count, s[i].isNumber || s[i] == "." { i += 1 }
        return Double(String(s[st..<i]))
    }
}
