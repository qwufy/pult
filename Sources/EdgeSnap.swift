import AppKit
import ApplicationServices

/// Окно, подведённое мышью к краю экрана, занимает половину, четверть или весь экран.
/// Только наблюдает за мышью (глобальный монитор), поэтому не может её задержать.
final class EdgeSnap {
    static let shared = EdgeSnap()
    private var monitor: Any?
    private var down: NSPoint?
    private var window: AXUIElement?
    private var start = CGRect.zero
    private var looked = false, moving = false
    private var target: (snap: Snap, screen: NSScreen)?
    private var preview: NSPanel?

    func start(_ d: UserDefaults = .standard) {
        sync()
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.sync() }
    }
    private func sync() {
        let on = UserDefaults.standard.bool(forKey: "edgeSnap")
        if on, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] e in self?.handle(e) }
        } else if !on, let m = monitor {
            NSEvent.removeMonitor(m); monitor = nil; reset()
        }
    }
    /// Координаты Cocoa: начало снизу слева. bar: высота строки меню.
    static func zone(_ p: NSPoint, _ f: NSRect, bar: CGFloat) -> Snap? {
        guard p.x >= f.minX - 1, p.x <= f.maxX + 1, p.y >= f.minY - 1, p.y <= f.maxY + 1 else { return nil }
        let edge: CGFloat = 4, corner: CGFloat = 130
        let l = p.x <= f.minX + edge, r = p.x >= f.maxX - edge, t = p.y >= f.maxY - max(edge, bar)
        if l || r {
            if p.y >= f.maxY - corner { return l ? .topLeft : .topRight }
            if p.y <= f.minY + corner { return l ? .bottomLeft : .bottomRight }
            return l ? .left : .right
        }
        return t ? .full : nil
    }
    private func handle(_ e: NSEvent) {
        let p = NSEvent.mouseLocation
        switch e.type {
        case .leftMouseDown:
            reset(); down = p
        case .leftMouseDragged:
            guard let d = down else { return }
            if !looked {
                guard hypot(p.x - d.x, p.y - d.y) > 6 else { return }
                looked = true
                guard Access.trusted, let w = WindowManager.shared.window(at: p), let f = WindowManager.shared.frame(w) else { return }
                window = w; start = f
            }
            guard let w = window else { return }
            guard let s = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }),
                  let z = Self.zone(p, s.frame, bar: s.frame.maxY - s.visibleFrame.maxY) else { clear(); return }
            if !moving {
                // Едет именно окно, а не выделение текста, файл или граница размера
                guard let f = WindowManager.shared.frame(w) else { return }
                moving = f.origin != start.origin && abs(f.width - start.width) < 2 && abs(f.height - start.height) < 2
                guard moving else { return }
            }
            if target?.snap != z || target?.screen != s { target = (z, s); show(z, s) }
        case .leftMouseUp:
            if let t = target, let w = window {
                let old = start
                // Даём программе закончить своё перетаскивание
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { WindowManager.shared.place(w, t.snap, on: t.screen, from: old) }
            }
            reset()
        default: break
        }
    }
    private func clear() { target = nil; preview?.orderOut(nil) }
    private func reset() { clear(); down = nil; window = nil; looked = false; moving = false }

    private func show(_ z: Snap, _ s: NSScreen) {
        let v = s.visibleFrame
        let r = z.rect(in: CGRect(x: 0, y: 0, width: v.width, height: v.height), window: .zero)
        let f = NSRect(x: v.minX + r.minX, y: v.maxY - r.maxY, width: r.width, height: r.height).insetBy(dx: 6, dy: 6)
        let p = preview ?? {
            let p = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.isOpaque = false; p.backgroundColor = .clear; p.ignoresMouseEvents = true; p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .transient]
            let b = NSView()
            b.wantsLayer = true
            b.layer?.cornerRadius = 12; b.layer?.borderWidth = 2
            p.contentView = b
            preview = p
            return p
        }()
        p.contentView?.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.22).cgColor
        p.contentView?.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
        p.setFrame(f, display: true)
        p.orderFrontRegardless()
    }
}
