import AppKit
import SwiftUI
import ApplicationServices

/// Закрытые функции macOS: публичного способа узнать стол окна и перейти к нему нет.
/// Если какой-то из них не окажется, переключатель работает проще, но не падает.
enum Private {
    private static let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    private static let any = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    typealias Conn = @convention(c) () -> Int32
    typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Front = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32
    typealias PSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32
    typealias AXWin = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> Int32
    private static func sym<T>(_ h: UnsafeMutableRawPointer?, _ n: String, _ t: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: t) } }
    static let conn = sym(sky, "CGSMainConnectionID", Conn.self)
    static let spaces = sym(sky, "CGSCopySpacesForWindows", Spaces.self)
    static let front = sym(sky, "_SLPSSetFrontProcessWithOptions", Front.self)
    static let psn = sym(any, "GetProcessForPID", PSN.self)
    typealias Post = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32
    static let post = sym(sky, "SLPSPostEventRecordTo", Post.self)
    static let axWindow = sym(any, "_AXUIElementGetWindow", AXWin.self)

    /// Сообщает программе, что ключевым стало именно это окно.
    static func makeKey(_ p: inout ProcessSerialNumber, _ id: CGWindowID) {
        guard let post = post else { return }
        var b = [UInt8](repeating: 0, count: 0xf8)
        b[0x04] = 0xf8
        b[0x3a] = 0x10
        for i in 0..<4 { b[0x3c + i] = UInt8(truncatingIfNeeded: id >> (8 * UInt32(i))) }
        for i in 0x20..<0x30 { b[i] = 0xff }
        for phase: UInt8 in [1, 2] { b[0x08] = phase; _ = post(&p, &b) }
    }
    typealias Active = @convention(c) (Int32) -> UInt64
    private static let act = sym(sky, "CGSGetActiveSpace", Active.self)
    static var activeSpace: UInt64 { guard let c = conn, let a = act else { return 0 }; return a(c()) }
    static func hasSpace(_ id: CGWindowID) -> Bool {
        guard let c = conn, let s = spaces else { return false }
        return ((s(c(), 7, [NSNumber(value: id)] as CFArray)?.takeRetainedValue() as? [Any])?.isEmpty == false)
    }
}

struct WinInfo: Identifiable {
    let id: CGWindowID; let pid: pid_t
    let app: String; let title: String; let onScreen: Bool
    let icon: NSImage?
}

final class Switcher: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = Switcher()
    @Published var wins: [WinInfo] = []
    @Published var index = 0
    @Published var shots: [CGWindowID: NSImage] = [:]
    private var recent: [CGWindowID] = []
    private var panel: KeyPanel?
    private var monitor: Any?
    private var release: Timer?
    private var active = false
    private let queue = DispatchQueue(label: "pult.shots", qos: .userInitiated)

    func start() {
        let c = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self?.noteFront() }
            }
        }
        // Ловит переключение между окнами одной программы
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.noteFront() }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
    }
    static func order(_ ids: [CGWindowID], recent: [CGWindowID]) -> [CGWindowID] {
        let known = recent.filter(Set(ids).contains)
        return known + ids.filter { !Set(known).contains($0) }
    }
    static func step(_ i: Int, _ d: Int, _ n: Int) -> Int { n == 0 ? 0 : ((i + d) % n + n) % n }

    private static func raw(_ o: CGWindowListOption) -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([o, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    }
    private func noteFront() {
        guard !active, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return }
        let w = Self.raw(.optionOnScreenOnly).first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }
        guard let id = w?[kCGWindowNumber as String] as? CGWindowID, recent.first != id else { return }
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        if recent.count > 100 { recent.removeLast() }
    }
    static func list(recent: [CGWindowID] = []) -> [WinInfo] {
        var apps: [pid_t: NSRunningApplication] = [:]
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular && a.processIdentifier != getpid() { apps[a.processIdentifier] = a }
        var out: [CGWindowID: WinInfo] = [:], ids: [CGWindowID] = []
        // Сначала видимые в порядке глубины, затем свёрнутые и с других столов
        for w in raw(.optionOnScreenOnly) + raw(.optionAll) {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, out[id] == nil,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, let a = apps[pid],
                  (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bd = w[kCGWindowBounds as String] as? NSDictionary, let b = CGRect(dictionaryRepresentation: bd as CFDictionary),
                  b.width >= 120, b.height >= 130 else { continue }
            let on = w[kCGWindowIsOnscreen as String] as? Bool ?? false
            // Скрытые служебные окна не привязаны ни к одному столу
            if !on && !Private.hasSpace(id) { continue }
            out[id] = WinInfo(id: id, pid: pid, app: a.localizedName ?? "", title: w[kCGWindowName as String] as? String ?? "", onScreen: on, icon: a.icon)
            ids.append(id)
        }
        return order(ids, recent: recent).compactMap { out[$0] }
    }

    /// sticky: открыто мышью, выбор щелчком или Enter, а не отпусканием ⌥.
    func trigger(_ dir: Int, sticky: Bool = false) {
        if active { index = Self.step(index, dir, wins.count); return }
        noteFront()
        wins = Self.list(recent: recent)
        guard !wins.isEmpty else { HUD.show("Нет открытых окон"); return }
        index = Self.step(0, dir, wins.count)
        active = true
        if sticky { show(); return }
        let began = Date()
        let t = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            guard let s = self else { return }
            if !NSEvent.modifierFlags.contains(.option) { s.finish(s.index) }
            else if s.panel == nil, Date().timeIntervalSince(began) > 0.12 { s.show() } // быстрое нажатие: без панели
        }
        RunLoop.main.add(t, forMode: .common)
        release = t
    }
    private func show() {
        guard let f = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        let size = SwitcherView.size(count: wins.count, screen: f.size)
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: SwitcherView(model: self, size: size))
        p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
        p.delegate = self
        panel = p
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let s = self, s.active else { return e }
            let cols = SwitcherView.columns(s.wins.count, s.panel?.frame.width ?? 0)
            switch e.keyCode {
            case 53: s.close()
            case 48: s.index = Self.step(s.index, e.modifierFlags.contains(.shift) ? -1 : 1, s.wins.count)
            case 123: s.index = Self.step(s.index, -1, s.wins.count)
            case 124: s.index = Self.step(s.index, 1, s.wins.count)
            case 125: s.index = min(s.index + cols, s.wins.count - 1)
            case 126: s.index = max(s.index - cols, 0)
            case 36, 76: s.finish(s.index)
            default: break
            }
            return nil
        }
        capture()
    }
    private func capture() {
        let live = Set(wins.map(\.id))
        shots = shots.filter { live.contains($0.key) }
        guard CGPreflightScreenCaptureAccess() else { return }
        for w in wins {
            queue.async { [weak self] in
                guard self?.active == true, let c = CGWindowListCreateImage(.null, .optionIncludingWindow, w.id, [.boundsIgnoreFraming, .nominalResolution]),
                      c.width > 1 else { return }
                // Уменьшаем сразу, чтобы не держать в памяти полные снимки
                let k = min(1, 440 / Double(max(c.width, c.height)))
                let sw = max(1, Int(Double(c.width) * k)), sh = max(1, Int(Double(c.height) * k))
                guard let x = CGContext(data: nil, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                x.interpolationQuality = .medium
                x.draw(c, in: CGRect(x: 0, y: 0, width: sw, height: sh))
                guard let s = x.makeImage() else { return }
                DispatchQueue.main.async { self?.shots[w.id] = NSImage(cgImage: s, size: NSSize(width: sw, height: sh)) }
            }
        }
    }
    func windowDidResignKey(_ n: Notification) { if active { close() } }
    func close() {
        active = false
        release?.invalidate(); release = nil
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        let p = panel
        panel = nil
        p?.close()
    }
    func finish(_ i: Int) {
        guard active else { return }
        let w = wins.indices.contains(i) ? wins[i] : nil
        close()
        if let w = w { focus(w) }
    }
    func focus(_ w: WinInfo) {
        guard let app = NSRunningApplication(processIdentifier: w.pid) else { return }
        if app.isHidden { app.unhide() }
        var ax: AXUIElement?
        if Access.trusted, let get = Private.axWindow {
            let e = AXUIElementCreateApplication(w.pid)
            AXUIElementSetMessagingTimeout(e, 0.5)
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXWindowsAttribute as CFString, &v) == .success, let l = v as? [AXUIElement] {
                ax = l.first { var id: CGWindowID = 0; return get($0, &id) == 0 && id == w.id }
            }
        }
        if let a = ax { AXUIElementSetAttributeValue(a, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
        // Сначала обычная активация: она переходит на стол программы. Если сразу вызвать
        // _SLPSSetFrontProcessWithOptions, программа станет активной, но стол не сменится.
        app.activate(options: .activateIgnoringOtherApps)
        if let a = ax { raise(a) }
        // Затем, уже на нужном столе, поднимаем конкретное окно
        for delay in w.onScreen ? [0.05] : [0.15, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let s = self, !s.active, NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid else { return }
                var p = ProcessSerialNumber()
                if let g = Private.psn, let f = Private.front, g(w.pid, &p) == 0, f(&p, w.id, 0x200) == 0 { Private.makeKey(&p, w.id) }
                if let a = ax { s.raise(a) }
            }
        }
        // Свёрнутое окно без доступа не развернуть: говорим об этом, а не молчим
        if !Access.trusted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                guard !Self.list().contains(where: { $0.id == w.id && $0.onScreen }) else { return }
                HUD.show("Чтобы открыть это окно, включите «Универсальный доступ»")
                Access.request()
            }
        }
    }
    private func raise(_ a: AXUIElement) {
        AXUIElementPerformAction(a, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(a, kAXMainAttribute as CFString, kCFBooleanTrue)
    }
}

struct SwitcherView: View {
    @ObservedObject var model: Switcher
    let size: CGSize
    static let cell = CGSize(width: 220, height: 176)
    static func columns(_ n: Int, _ width: CGFloat) -> Int { max(1, min(max(n, 1), Int((width - 24) / cell.width))) }
    static func size(count n: Int, screen: CGSize) -> CGSize {
        let cols = min(max(n, 1), max(1, Int((screen.width * 0.9 - 24) / cell.width)))
        let rows = (n + cols - 1) / cols
        return CGSize(width: CGFloat(cols) * cell.width + 24, height: min(CGFloat(rows) * cell.height + 24, screen.height * 0.85))
    }
    var body: some View {
        let cols = Self.columns(model.wins.count, size.width)
        ScrollViewReader { p in
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell.width), spacing: 0), count: cols), spacing: 0) {
                    ForEach(Array(model.wins.enumerated()), id: \.element.id) { i, w in
                        VStack(spacing: 6) {
                            ZStack {
                                if let s = model.shots[w.id] { Image(nsImage: s).resizable().scaledToFit().cornerRadius(5) }
                                else if let ic = w.icon { Image(nsImage: ic).resizable().frame(width: 72, height: 72) }
                            }.frame(width: 200, height: 126)
                            HStack(spacing: 5) {
                                if let ic = w.icon { Image(nsImage: ic).resizable().frame(width: 18, height: 18) }
                                Text(w.title.isEmpty ? w.app : w.title).font(.system(size: 12)).lineLimit(1)
                            }.frame(maxWidth: 200)
                        }
                        .frame(width: Self.cell.width - 8, height: Self.cell.height - 8)
                        .background(i == model.index ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .frame(width: Self.cell.width, height: Self.cell.height)
                        .contentShape(Rectangle()).onTapGesture { model.finish(i) }.id(w.id)
                    }
                }.padding(12)
            }.onChange(of: model.index) { i in if model.wins.indices.contains(i) { p.scrollTo(model.wins[i].id) } }
        }
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}
