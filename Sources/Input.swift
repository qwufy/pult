import AppKit
import Carbon.HIToolbox

enum Keys {
    static let tag: Int64 = 0x50554C54
    static func press(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.setIntegerValueField(.eventSourceUserData, value: tag)
            e?.post(tap: .cghidEventTap)
        }
    }
    static func type(_ s: String) {
        // По символам, чтобы не разрезать эмодзи
        for ch in s {
            if ch == "\n" { press(36); continue }
            let u = Array(String(ch).utf16)
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                e?.setIntegerValueField(.eventSourceUserData, value: tag)
                e?.post(tap: .cghidEventTap)
            }
        }
    }
}

struct Snippet: Codable, Identifiable, Equatable { var id = UUID(); var trigger: String; var text: String }

final class Snippets: ObservableObject {
    static let shared = Snippets()
    @Published var list: [Snippet] = [] {
        didSet { if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "snippets") } }
    }
    init() {
        if let d = UserDefaults.standard.data(forKey: "snippets"), let l = try? JSONDecoder().decode([Snippet].self, from: d) { list = l }
    }
    static func match(_ buffer: String, _ list: [Snippet]) -> Snippet? {
        list.filter { $0.trigger.count >= 2 && buffer.hasSuffix($0.trigger) }.max { $0.trigger.count < $1.trigger.count }
    }
    static func expand(_ s: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM.yyyy"; let date = f.string(from: Date())
        f.dateFormat = "HH:mm"; let time = f.string(from: Date())
        return s.replacingOccurrences(of: "{дата}", with: date).replacingOccurrences(of: "{время}", with: time)
            .replacingOccurrences(of: "{буфер}", with: NSPasteboard.general.string(forType: .string) ?? "")
    }
}

/// Перехват ввода. Нажатия не сохраняются: в памяти живут только последние 32 символа для сниппетов.
final class InputTap: ObservableObject {
    static let shared = InputTap()
    @Published var cleaning = false
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var buffer = ""
    private var lastQuit = Date.distantPast
    private var invert = false, quitGuard = false, snippets = false, smooth = false
    private var cleanWindows: [NSWindow] = []
    private var cleanTimer: Timer?

    func start() {
        reload()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.reload() }
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.sync() }
    }
    private func reload() {
        let d = UserDefaults.standard
        invert = d.bool(forKey: "invertMouse"); quitGuard = d.bool(forKey: "quitGuard"); snippets = d.bool(forKey: "snippetsOn")
        if !snippets { buffer = "" }
        smooth = d.bool(forKey: "smoothOn")
        let s = SmoothScroll.shared
        s.speed = max(0.25, d.double(forKey: "smoothSpeed")); s.tau = max(0.03, d.double(forKey: "smoothTau")); s.invert = invert
        if !smooth { s.stop() }
        sync()
    }
    private func sync() {
        let want = smooth || invert || quitGuard || snippets || cleaning
        if want, tap == nil, Access.trusted { install() }
        if tap != nil, !want || !Access.trusted { uninstall() }
    }
    private func install() {
        let types: [UInt32] = [CGEventType.scrollWheel.rawValue, CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
                               CGEventType.flagsChanged.rawValue, CGEventType.leftMouseDown.rawValue, 14]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1)) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, e, _ in
            InputTap.shared.handle(type, e) ? Unmanaged.passUnretained(e) : nil
        }, userInfo: nil)
        guard let t = tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
    }
    private func uninstall() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil; source = nil
        SmoothScroll.shared.stop()
    }
    /// true: пропустить событие дальше, false: поглотить.
    private func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return true
        }
        if e.getIntegerValueField(.eventSourceUserData) == Keys.tag { return true }
        if type == .scrollWheel {
            if smooth, SmoothScroll.shared.take(e) { return false }
            if invert, e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 { Self.invertScroll(e) }
            return true
        }
        if type == .leftMouseDown { buffer = ""; return true }
        if cleaning { return false }
        guard type == .keyDown else { return true }
        let code = e.getIntegerValueField(.keyboardEventKeycode)
        let mods = e.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        if quitGuard, code == 12, mods == .maskCommand {
            if e.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return false }
            if Date().timeIntervalSince(lastQuit) < 1.5 { lastQuit = .distantPast; return true }
            lastQuit = Date()
            HUD.show("Нажмите ⌘Q ещё раз, чтобы завершить")
            return false
        }
        guard snippets else { return true }
        if !mods.isDisjoint(with: [.maskCommand, .maskControl]) { buffer = ""; return true }
        if code == 51 { _ = buffer.popLast(); return true }
        if [36, 48, 53, 76, 123, 124, 125, 126].contains(code) { buffer = ""; return true }
        var n = 0
        var chars = [UniChar](repeating: 0, count: 8)
        e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &n, unicodeString: &chars)
        buffer = String((buffer + String(utf16CodeUnits: chars, count: n)).suffix(32))
        if let s = Snippets.match(buffer, Snippets.shared.list) {
            buffer = ""
            DispatchQueue.main.async {
                for _ in 0..<(s.trigger.count - 1) { Keys.press(51) }
                Keys.type(Snippets.expand(s.text))
            }
            return false
        }
        return true
    }
    static func invertScroll(_ e: CGEvent) {
        for (d, p, f) in [(CGEventField.scrollWheelEventDeltaAxis1, CGEventField.scrollWheelEventPointDeltaAxis1, CGEventField.scrollWheelEventFixedPtDeltaAxis1),
                          (.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)] {
            let a = e.getIntegerValueField(d), b = e.getIntegerValueField(p), c = e.getDoubleValueField(f)
            e.setIntegerValueField(d, value: -a)
            e.setIntegerValueField(p, value: -b)
            e.setDoubleValueField(f, value: -c)
        }
    }

    // MARK: чистка клавиатуры
    func startCleaning() {
        guard Access.ensure() else { return }
        cleaning = true
        sync()
        guard tap != nil else { cleaning = false; HUD.show("Не удалось заблокировать клавиатуру"); return }
        for (i, s) in NSScreen.screens.enumerated() {
            let w = NSWindow(contentRect: s.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.level = .screenSaver
            if i == 0 {
                let b = NSButton(title: "Клавиатура заблокирована. Нажмите мышью, чтобы закончить (или само через 2 минуты)", target: self, action: #selector(stopCleaning))
                b.bezelStyle = .rounded; b.controlSize = .large; b.appearance = NSAppearance(named: .darkAqua)
                b.sizeToFit()
                b.setFrameOrigin(NSPoint(x: (s.frame.width - b.frame.width) / 2, y: s.frame.height / 2))
                w.contentView?.addSubview(b)
            }
            w.setFrame(s.frame, display: true)
            w.orderFrontRegardless()
            cleanWindows.append(w)
        }
        cleanTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in self?.stopCleaning() }
    }
    @objc func stopCleaning() {
        cleanTimer?.invalidate()
        cleaning = false
        cleanWindows.forEach { $0.close() }
        cleanWindows = []
        sync()
    }
}

/// Глобальные сочетания клавиш, без особых разрешений.
final class Hotkeys {
    static let shared = Hotkeys()
    private var actions: [UInt32: () -> Void] = [:]
    private(set) var failed: [String] = []
    func start() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, e, _ in
            var id = EventHotKeyID()
            GetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            Hotkeys.shared.actions[id.id]?()
            return noErr
        }, 1, &spec, nil, nil)
        let co = controlKey | optionKey
        let snaps: [(Int, Snap)] = [(kVK_LeftArrow, .left), (kVK_RightArrow, .right), (kVK_UpArrow, .top), (kVK_DownArrow, .bottom),
            (kVK_ANSI_U, .topLeft), (kVK_ANSI_I, .topRight), (kVK_ANSI_J, .bottomLeft), (kVK_ANSI_K, .bottomRight), (kVK_Return, .full),
            (kVK_ANSI_C, .center), (kVK_ANSI_N, .nextDisplay), (kVK_Delete, .restore)]
        for (k, s) in snaps { add(k, co, s.keys) { WindowManager.shared.apply(s) } }
        add(kVK_Space, optionKey, "⌥Пробел") { SearchPanel.shared.toggle() }
        add(kVK_Tab, optionKey, "⌥Tab") { Switcher.shared.trigger(1) }
        add(kVK_Tab, optionKey | shiftKey, "⌥⇧Tab") { Switcher.shared.trigger(-1) }
        add(kVK_ANSI_V, optionKey, "⌥V") { ClipPanel.shared.toggle() }
        add(kVK_ANSI_V, co, "⌃⌥V") { ClipPanel.shared.toggle() }
        add(kVK_ANSI_B, co, "⌃⌥B") { Clipboard.shared.pastePlain() }
        add(kVK_ANSI_S, co, "⌃⌥S") { Tools.screenshot() }
        add(kVK_ANSI_T, co, "⌃⌥T") { Tools.ocr() }
        add(kVK_ANSI_P, co, "⌃⌥P") { Tools.pickColor() }
        add(kVK_ANSI_F, co, "⌃⌥F") { FinderBridge.shared.convertSelection() }
        for (n, k) in [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9].enumerated() {
            add(k, co, "⌃⌥\(n + 1)") { WorkSets.shared.apply(number: n) }
        }
        add(kVK_ANSI_M, co, "⌃⌥M") { AudioControl.shared.toggleMic() }
    }
    private func add(_ key: Int, _ mods: Int, _ name: String, _ f: @escaping () -> Void) {
        let id = UInt32(actions.count + 1)
        actions[id] = f
        var ref: EventHotKeyRef?
        if RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: 0x50554C54, id: id), GetApplicationEventTarget(), 0, &ref) != noErr { failed.append(name) }
    }
}
