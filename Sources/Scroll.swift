import AppKit

/// Одна ось: копит путь и отдаёт его затухающими порциями в целых пикселях.
struct Glide {
    private(set) var left = 0.0
    private var carry = 0.0
    var moving: Bool { left != 0 }
    mutating func add(_ px: Double) {
        if px * left < 0 { left = 0; carry = 0 } // смена направления: сразу, без доезда
        left = max(-6000, min(6000, left + px))
    }
    mutating func step(_ dt: Double, tau: Double) -> Int {
        guard left != 0 else { return 0 }
        var d = left * (1 - exp(-dt / tau))
        if abs(left - d) < 0.5 { d = left }
        left -= d
        carry += d
        let out = left == 0 ? carry.rounded() : carry.rounded(.towardZero)
        carry = left == 0 ? 0 : carry - out
        return Int(out)
    }
}

final class SmoothScroll {
    static let shared = SmoothScroll()
    var speed = 1.0, tau = 0.09, invert = false
    var y = Glide(), x = Glide()
    private var timer: Timer?
    private var last = 0.0
    private var flags: CGEventFlags = []

    /// true: событие забрали себе, исходное надо поглотить.
    func take(_ e: CGEvent, animate: Bool = true) -> Bool {
        guard e.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return false }
        // ⌘ и ⌃ с колёсиком обычно означают масштаб: не вмешиваемся
        guard e.flags.isDisjoint(with: [.maskCommand, .maskControl]) else { return false }
        func px(_ l: CGEventField, _ p: CGEventField) -> Double {
            let line = Double(e.getIntegerValueField(l)), point = Double(e.getIntegerValueField(p))
            let v = point != 0 ? point : line
            guard v != 0 else { return 0 }
            return (v < 0 ? -1 : 1) * max(36, abs(point)) * speed * (invert ? -1 : 1)
        }
        var dy = px(.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1)
        var dx = px(.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2)
        guard dx != 0 || dy != 0 else { return false }
        flags = e.flags
        if flags.contains(.maskShift), dx == 0 { dx = dy; dy = 0 } // ⇧: вбок
        flags.remove(.maskShift)
        y.add(dy); x.add(dx)
        if animate, timer == nil {
            last = ProcessInfo.processInfo.systemUptime - 1.0 / 60
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
            tick()
        }
        return true
    }
    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime, dt = min(0.05, now - last)
        last = now
        let dy = y.step(dt, tau: tau), dx = x.step(dt, tau: tau)
        if dy != 0 || dx != 0 { Self.event(dy, dx, flags)?.post(tap: .cgSessionEventTap) }
        if !y.moving && !x.moving { stop() }
    }
    func stop() { timer?.invalidate(); timer = nil; y = Glide(); x = Glide() }
    static func event(_ dy: Int, _ dx: Int, _ flags: CGEventFlags) -> CGEvent? {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy), wheel2: Int32(dx), wheel3: 0)
        e?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e?.setIntegerValueField(.eventSourceUserData, value: Keys.tag) // чтобы не обработать своё же событие
        e?.flags = flags
        return e
    }
}
