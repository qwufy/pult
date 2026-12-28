import AppKit
import ApplicationServices

enum Snap: String, CaseIterable, Identifiable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight, full, center, nextDisplay, restore
    var id: String { rawValue }
    var title: String {
        ["left": "Слева", "right": "Справа", "top": "Сверху", "bottom": "Снизу", "topLeft": "Левый верх", "topRight": "Правый верх",
         "bottomLeft": "Левый низ", "bottomRight": "Правый низ", "full": "Во весь экран", "center": "По центру",
         "nextDisplay": "Другой экран", "restore": "Вернуть"][rawValue]!
    }
    var keys: String {
        ["left": "⌃⌥←", "right": "⌃⌥→", "top": "⌃⌥↑", "bottom": "⌃⌥↓", "topLeft": "⌃⌥U", "topRight": "⌃⌥I", "bottomLeft": "⌃⌥J",
         "bottomRight": "⌃⌥K", "full": "⌃⌥↩", "center": "⌃⌥C", "nextDisplay": "⌃⌥N", "restore": "⌃⌥⌫"][rawValue]!
    }
    var icon: String {
        ["left": "rectangle.lefthalf.filled", "right": "rectangle.righthalf.filled", "top": "rectangle.tophalf.filled",
         "bottom": "rectangle.bottomhalf.filled", "topLeft": "rectangle.inset.topleft.filled", "topRight": "rectangle.inset.topright.filled",
         "bottomLeft": "rectangle.inset.bottomleft.filled", "bottomRight": "rectangle.inset.bottomright.filled", "full": "rectangle.fill",
         "center": "rectangle.center.inset.filled", "nextDisplay": "display.2", "restore": "arrow.uturn.backward"][rawValue]!
    }
    /// Рамка внутри области экрана (координаты с началом сверху слева).
    func rect(in a: CGRect, window w: CGRect) -> CGRect {
        let hw = a.width / 2, hh = a.height / 2
        switch self {
        case .left: return CGRect(x: a.minX, y: a.minY, width: hw, height: a.height)
        case .right: return CGRect(x: a.minX + hw, y: a.minY, width: hw, height: a.height)
        case .top: return CGRect(x: a.minX, y: a.minY, width: a.width, height: hh)
        case .bottom: return CGRect(x: a.minX, y: a.minY + hh, width: a.width, height: hh)
        case .topLeft: return CGRect(x: a.minX, y: a.minY, width: hw, height: hh)
        case .topRight: return CGRect(x: a.minX + hw, y: a.minY, width: hw, height: hh)
        case .bottomLeft: return CGRect(x: a.minX, y: a.minY + hh, width: hw, height: hh)
        case .bottomRight: return CGRect(x: a.minX + hw, y: a.minY + hh, width: hw, height: hh)
        case .full: return a
        case .center:
            let s = CGSize(width: min(w.width, a.width), height: min(w.height, a.height))
            return CGRect(x: a.midX - s.width / 2, y: a.midY - s.height / 2, width: s.width, height: s.height)
        case .nextDisplay, .restore: return w
        }
    }
}

enum Access {
    static var trusted: Bool { AXIsProcessTrusted() }
    static func request() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    static func ensure() -> Bool {
        if trusted { return true }
        request()
        return false
    }
}

final class WindowManager {
    static let shared = WindowManager()
    private(set) var lastApp: NSRunningApplication?
    private var saved: [(AXUIElement, CGRect)] = []

    func start() {
        lastApp = NSWorkspace.shared.frontmostApplication
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if a?.processIdentifier != getpid() { self?.lastApp = a }
        }
    }
    private func attr(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    func frame(_ w: AXUIElement) -> CGRect? {
        guard let p = attr(w, kAXPositionAttribute), let s = attr(w, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }
    func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var p = r.origin, s = r.size
        let pv = AXValueCreate(.cgPoint, &p)!, sv = AXValueCreate(.cgSize, &s)!
        // Размер дважды: при переносе между экранами первый вызов может быть обрезан.
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
    }
    func areas() -> [CGRect] {
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.map { let v = $0.visibleFrame; return CGRect(x: v.minX, y: h - v.maxY, width: v.width, height: v.height) }
    }
    /// Обычные окна программы на текущем столе, без полноэкранных и служебных.
    func windows(_ pid: pid_t) -> [AXUIElement] {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 0.5)
        return (attr(e, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter {
            (attr($0, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole && (attr($0, "AXFullScreen") as? Bool) != true
        }
    }
    func id(_ w: AXUIElement) -> CGWindowID? {
        var i: CGWindowID = 0
        guard let g = Private.axWindow, g(w, &i) == 0 else { return nil }
        return i
    }
    func unminimize(_ w: AXUIElement) {
        if (attr(w, kAXMinimizedAttribute) as? Bool) == true { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
    }
    /// Окно под точкой экрана (координаты Cocoa).
    func window(at p: NSPoint) -> AXUIElement? {
        let h = NSScreen.screens.first?.frame.maxY ?? 0
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.3)
        var e: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(h - p.y), &e) == .success, let el = e else { return nil }
        if (attr(el, kAXRoleAttribute) as? String) == kAXWindowRole { return el }
        return attr(el, kAXWindowAttribute).map { $0 as! AXUIElement }
    }
    private func remember(_ w: AXUIElement, _ f: CGRect) {
        guard !saved.contains(where: { CFEqual($0.0, w) }) else { return }
        saved.append((w, f))
        if saved.count > 50 { saved.removeFirst() }
    }
    func place(_ w: AXUIElement, _ snap: Snap, on s: NSScreen, from old: CGRect) {
        let h = NSScreen.screens.first?.frame.maxY ?? 0, v = s.visibleFrame
        remember(w, old)
        setFrame(w, snap.rect(in: CGRect(x: v.minX, y: h - v.maxY, width: v.width, height: v.height), window: old))
    }
    func apply(_ snap: Snap) {
        guard Access.ensure() else { return }
        guard let app = lastApp, !app.isTerminated else { return }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1)
        guard let ref = attr(ax, kAXFocusedWindowAttribute) else { HUD.show("Нет активного окна"); return }
        let w = ref as! AXUIElement
        guard let f = frame(w) else { return }
        let idx = saved.firstIndex { CFEqual($0.0, w) }
        if snap == .restore {
            if let i = idx { setFrame(w, saved[i].1); saved.remove(at: i) }
            return
        }
        remember(w, f)
        let all = areas()
        guard !all.isEmpty else { return }
        func overlap(_ r: CGRect) -> CGFloat { let i = r.intersection(f); return i.isNull ? 0 : i.width * i.height }
        let cur = all.indices.max { overlap(all[$0]) < overlap(all[$1]) }!
        if snap == .nextDisplay {
            guard all.count > 1 else { HUD.show("Подключён только один экран"); return }
            let a = all[cur], b = all[(cur + 1) % all.count]
            let kx = b.width / a.width, ky = b.height / a.height
            setFrame(w, CGRect(x: b.minX + (f.minX - a.minX) * kx, y: b.minY + (f.minY - a.minY) * ky, width: f.width * kx, height: f.height * ky))
        } else {
            setFrame(w, snap.rect(in: all[cur], window: f))
        }
    }
}
