import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let popover = NSPopover()
    private var item: NSStatusItem!
    func applicationDidFinishLaunching(_ n: Notification) {
        // Меню нужно, чтобы ⌘C/⌘V/⌘A работали в полях ввода
        let main = NSMenu(), holder = NSMenuItem(), edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Скопировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать все", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        holder.submenu = edit; main.addItem(holder); NSApp.mainMenu = main

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "Пульт")
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        item.button?.target = self; item.button?.action = #selector(toggle)
        popover.behavior = .transient; popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: RootView())
        WindowManager.shared.start(); Clipboard.shared.start(); InputTap.shared.start(); Switcher.shared.start(); Hotkeys.shared.start()
        NSLog("Pult: accessibility=%d screen=%d", Access.trusted ? 1 : 0, CGPreflightScreenCaptureAccess() ? 1 : 0)
        NSLog("Pult: занятых сочетаний: %d", Hotkeys.shared.failed.count)
        if !Access.trusted { Access.request() }
        SystemMonitor.shared.onTick = { [weak self] in self?.updateTitle() }
        Alerts.shared.start()
        FinderBridge.shared.start()
        EdgeSnap.shared.start()
        ShotWatcher.shared.start()
        SystemMonitor.shared.alerts = true
        SystemMonitor.shared.start()
    }
    func updateTitle() {
        let d = UserDefaults.standard, m = SystemMonitor.shared
        var p: [String] = []
        if d.bool(forKey: "barCPU") { p.append("\(Int(m.cpu * 100))%") }
        if d.bool(forKey: "barTemp"), let t = m.cpuTemp { p.append("\(Int(t))°") }
        if d.bool(forKey: "barNet") { p.append("↓\(bytes(m.netDown)) ↑\(bytes(m.netUp))") }
        let s = p.isEmpty ? "" : " " + p.joined(separator: " ")
        if item.button?.title != s { item.button?.title = s }
    }
    @objc func toggle() {
        if popover.isShown { popover.performClose(nil); return }
        guard let b = item.button else { return }
        AudioControl.shared.refresh()
        SystemMonitor.shared.panelVisible = true
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }
    func popoverDidClose(_ n: Notification) { SystemMonitor.shared.panelVisible = false }
}

func selftest() -> Never {
    var bad = 0
    func check(_ n: String, _ ok: Bool, _ info: String = "") { print(ok ? "ok  " : "FAIL", n, info); if !ok { bad += 1 } }
    check("калькулятор", Calc.eval("2+3*4") == 14 && Calc.eval("(1+2)^2/3") == 3 && Calc.eval("-2^2") == -4 && Calc.eval("1,5*2") == 3)
    check("калькулятор: мусор", Calc.eval("2+") == nil && Calc.eval("(1+2") == nil && Calc.eval("1/0") == nil && Calc.eval("safari") == nil && Calc.eval("1.2.3+1") == nil)
    check("ссылки", URLCleaner.clean("https://a.ru/x?id=5&utm_source=q&fbclid=1#z") == "https://a.ru/x?id=5#z" && URLCleaner.clean("https://a.ru/?utm_a=1") == "https://a.ru/" && URLCleaner.clean("привет") == nil)
    let l = [Snippet(trigger: ";а", text: "1"), Snippet(trigger: ";;а", text: "2"), Snippet(trigger: "", text: "3")]
    check("сниппеты", Snippets.match("тест ;;а", l)?.text == "2" && Snippets.match("тест", l) == nil)
    let a = CGRect(x: 0, y: 25, width: 1000, height: 800)
    check("окна", Snap.right.rect(in: a, window: a) == CGRect(x: 500, y: 25, width: 500, height: 800) && Snap.bottomLeft.rect(in: a, window: a).minY == 425)
    let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 3, wheel2: 0, wheel3: 0)!
    let p0 = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
    InputTap.invertScroll(e)
    check("прокрутка", e.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3 && e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -p0)
    check("удаление: опасные имена", Tools.leftovers(bundleID: "").isEmpty && Tools.leftovers(bundleID: "../x.y").isEmpty && Tools.leftovers(bundleID: "abc").isEmpty)
    check("цвет", Tools.hexString(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000")
    let v = NSHostingView(rootView: Text("Привет Hello 2026").font(.system(size: 40)).foregroundColor(.black).padding(30).background(Color.white))
    v.frame = NSRect(origin: .zero, size: v.fittingSize)
    let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    savePNG(v, f)
    let t = Tools.recognize(f); try? FileManager.default.removeItem(at: f)
    check("распознавание текста", t.contains("Привет") && t.contains("2026"), t)
    let m = SystemMonitor.shared
    m.tick(); m.slow(); Thread.sleep(forTimeInterval: 1); m.tick()
    check("процессор", m.cpu > 0 && m.cpu <= 1, "\(Int(m.cpu * 100))%")
    check("память", m.memUsed > 1e9 && m.memUsed < m.memTotal, bytes(m.memUsed))
    check("диск", m.diskFree > 0, bytes(m.diskFree))
    check("температура", m.cpuTemp != nil, "\(m.cpuTemp ?? 0)")
    check("вентиляторы", !m.fans.isEmpty, "\(m.fans)")
    check("батарея", m.battery != nil, "\(m.battery ?? -1)% здоровье \(m.batteryHealth ?? -1)% циклы \(m.cycles ?? -1)")
    AudioControl.shared.refresh()
    check("звук", !AudioControl.shared.outputs.isEmpty, AudioControl.shared.outputs.map(\.name).joined(separator: ", "))
    let k = KeepAwake.shared
    k.start(minutes: 1); let was = k.on; k.stop()
    check("не засыпать", was && !k.on)
    convertTest { check($0, $1, $2) }
    documentTest(CommandLine.arguments.last.flatMap { $0.hasSuffix(".docx") ? $0 : nil }) { check($0, $1, $2) }
    let wa = CGRect(x: 0, y: 25, width: 1680, height: 950), wr = CGRect(x: 840, y: 25, width: 840, height: 475)
    let half = WorkSets.share(wr, of: wa)
    check("наборы: место окна", half == CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5) && WorkSets.place(half, in: CGRect(x: 100, y: 0, width: 1000, height: 800)) == CGRect(x: 600, y: 0, width: 500, height: 400))
    check("наборы: ссылки", WorkSets.link("mail.ru")?.absoluteString == "https://mail.ru" && WorkSets.link("/Applications") != nil && WorkSets.link("/нет/такого") == nil
        && WorkSets.link("javascript:alert(1)") == nil && WorkSets.link("ftp://a.ru") == nil && WorkSets.link("слово") == nil && WorkSets.link("") == nil)
    let ws = WorkSet(name: "Работа", apps: [SetApp(id: "com.apple.Safari", name: "Safari", screen: 0, rects: [half])], links: ["https://mail.ru"], hideOthers: true)
    check("наборы: сохранение", (try? JSONDecoder().decode(WorkSet.self, from: JSONEncoder().encode(ws))) == ws)
    check("Finder: список файлов", FinderBridge.paths("/a/б в.png\n/c.pdf\n\n").map(\.path) == ["/a/б в.png", "/c.pdf"])
    shotTest { check($0, $1, $2) }
    clipPanelTest { check($0, $1, $2) }
    let sf = NSRect(x: 0, y: 0, width: 1680, height: 1050), sf2 = NSRect(x: 1680, y: 0, width: 1000, height: 800)
    func z(_ x: CGFloat, _ y: CGFloat) -> Snap? { EdgeSnap.zone(NSPoint(x: x, y: y), sf, bar: 24) }
    check("края: зоны", z(0, 500) == .left && z(1679, 500) == .right && z(800, 1049) == .full && z(0, 1040) == .topLeft && z(1679, 1000) == .topRight
        && z(1, 10) == .bottomLeft && z(1679, 0) == .bottomRight && z(800, 500) == nil && z(800, 0) == nil && z(20, 500) == nil)
    check("края: второй экран", EdgeSnap.zone(NSPoint(x: 1681, y: 400), sf2, bar: 0) == .left && EdgeSnap.zone(NSPoint(x: 500, y: 400), sf2, bar: 0) == nil)
    var ar = AlertRule(hold: 60, cooldown: 1800), hits: [Int] = []
    // 0…100 с жарко, до 120 остыло ненадолго, 200…3000 остыло надолго, потом снова жарко
    for t in stride(from: 0, through: 4000, by: 2) where ar.feed(t < 100 || (t >= 120 && t < 200) || t >= 3000, Double(t)) { hits.append(t) }
    check("уведомления: выдержка и повтор", hits == [60, 3060], "\(hits)")
    var az = AlertRule(hold: 60, cooldown: 0)
    _ = az.feed(true, 0)
    check("уведомления: после сна", !az.feed(true, 5000))
    check("уведомления: текст", Alerts.describe(" 187,5 Safari Web\n 2.0 b", cpu: true) == "Больше всего нагружает Safari Web: 187 % одного ядра." && Alerts.describe("", cpu: true) == "")
    check("уведомления: память", [1, 2, 4].contains(Alerts.pressure), "уровень \(Alerts.pressure)")
    var g = Glide(), sum = 0, steps: [Int] = []
    g.add(300); while g.moving && steps.count < 500 { let d = g.step(1.0 / 60, tau: 0.09); steps.append(d); sum += d }
    check("плавность: весь путь и затухание", sum == 300 && steps.count > 15 && steps.count < 80 && steps[0] > steps[10], "\(steps.count) кадров")
    g.add(500); _ = g.step(0.016, tau: 0.09); g.add(-40)
    check("плавность: разворот", g.left == -40)
    func wheel(_ v: Int32, _ f: CGEventFlags = [], unit: CGScrollEventUnit = .line) -> CGEvent {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1, wheel1: v, wheel2: 0, wheel3: 0)!; e.flags = f; return e
    }
    let sc = SmoothScroll()
    let up = sc.take(wheel(1), animate: false) && sc.y.left > 0 && sc.x.left == 0; sc.stop()
    sc.invert = true; let inv = sc.take(wheel(1), animate: false) && sc.y.left < 0; sc.stop(); sc.invert = false
    let side = sc.take(wheel(1, .maskShift), animate: false) && sc.x.left > 0 && sc.y.left == 0; sc.stop()
    check("плавность: мышь", up && inv && side)
    check("плавность: трекпад и масштаб не тронуты", !sc.take(wheel(5, unit: .pixel), animate: false) && !sc.take(wheel(1, .maskCommand), animate: false))
    let ge = SmoothScroll.event(-7, 0, [])!
    check("плавность: событие", ge.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -7 && ge.getIntegerValueField(.eventSourceUserData) == Keys.tag)
    check("переключатель: порядок", Switcher.order([1, 2, 3, 4], recent: [3, 9, 1]) == [3, 1, 2, 4] && Switcher.step(0, -1, 4) == 3 && Switcher.step(3, 1, 4) == 0 && Switcher.step(0, 1, 0) == 0)
    check("переключатель: функции macOS", Private.conn != nil && Private.spaces != nil && Private.front != nil && Private.psn != nil && Private.axWindow != nil)
    check("переключатель: размер", SwitcherView.size(count: 40, screen: CGSize(width: 1680, height: 1000)).height <= 850)
    let missing = (Snap.allCases.map(\.icon) + Tab.allCases.map(\.icon) + ["camera.viewfinder", "text.viewfinder", "eyedropper", "record.circle", "link", "keyboard", "moon", "menubar.dock.rectangle", "eject", "lock", "display", "trash.square", "trash", "slider.horizontal.3", "equal.circle", "rectangle.on.rectangle", "arrow.triangle.2.circlepath", "arrow.down.doc", "play.fill", "play.rectangle"])
        .filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
    check("значки", missing.isEmpty, missing.joined(separator: " "))
    print(bad == 0 ? "ВСЁ В ПОРЯДКЕ" : "ОШИБОК: \(bad)")
    exit(bad == 0 ? 0 : 1)
}
func clipPanelTest(_ check: (String, Bool, String) -> Void) {
    let f = NSRect(x: 0, y: 0, width: 1680, height: 1000), s = NSSize(width: 360, height: 460)
    func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { ClipPanel.place(NSRect(x: x, y: y, width: 1, height: 20), s, in: f) }
    check("окно буфера: место", at(500, 800) == NSPoint(x: 500, y: 332) && at(500, 100) == NSPoint(x: 500, y: 128) && at(1670, 800).x == 1312 && at(-5, 800).x == 8
        && ClipPanel.place(NSRect(x: 10, y: 300, width: 1, height: 20), s, in: NSRect(x: 0, y: 0, width: 800, height: 600)).y == 132, "")
    let a = ClipItem(body: .text("Привет\nмир")), b = ClipItem(body: .files([URL(fileURLWithPath: "/a/отчёт.pdf")])), c = ClipItem(body: .text("код"), pinned: true)
    func ids(_ k: ClipPanel.Kind, _ q: String) -> [UUID] { ClipPanel.pick([a, b, c], k, q).map(\.id) }
    check("окно буфера: разделы и поиск", ids(.all, "") == [a.id, b.id, c.id] && ids(.text, "") == [a.id, c.id] && ids(.image, "").isEmpty && ids(.pinned, "") == [c.id]
        && ids(.all, "МИР") == [a.id] && ids(.all, "отчёт") == [b.id], "")
    Clipboard.shared.savesPins = false
    let old = Clipboard.shared.items, p = ClipPanel()
    Clipboard.shared.items = [a, b]
    let down = p.key(125, command: false) && p.key(125, command: false) && p.index == 1
    let up = p.key(126, command: false) && p.key(126, command: false) && p.index == 0
    let tab = p.key(48, command: false) && p.kind == .text
    let del = p.key(51, command: true) && Clipboard.shared.items.map(\.id) == [b.id]
    check("окно буфера: клавиши", down && up && tab && del && !p.key(0, command: false), "")
    Clipboard.shared.items = old
}
func shotTest(_ check: (String, Bool, String) -> Void) {
    let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("pult-" + UUID().uuidString)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    func pic(_ w: Int, _ type: NSBitmapImageRep.FileType) -> Data {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: type, properties: [:])!
    }
    func save(_ n: String, _ d: Data, shot: Bool) {
        // Как macOS: сначала скрытый файл с пометкой, затем переименование
        let h = dir.appendingPathComponent("." + n), yes = try! PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        try? d.write(to: h)
        if shot { _ = yes.withUnsafeBytes { setxattr(h.path, ShotWatcher.mark, $0.baseAddress, yes.count, 0, 0) } }
        try? fm.moveItem(at: h, to: dir.appendingPathComponent(n))
    }
    func wait(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
    var got: [Data] = []
    let w = ShotWatcher(folder: dir)
    w.onShot = { got.append($0) }
    w.start(); wait(0.5)
    let one = pic(31, .png)
    save("Снимок 1.png", one, shot: true); wait(0.4)
    save("чужая.png", pic(32, .png), shot: false); save("запись.mov", one, shot: true); wait(0.4)
    try? fm.moveItem(at: dir.appendingPathComponent("Снимок 1.png"), to: dir.appendingPathComponent("другое имя.png")); wait(0.4)
    check("скриншоты: только новые и один раз", got == [one], "\(got.count)")
    save("Снимок 2.jpg", pic(33, .jpeg), shot: true); wait(0.4)
    check("скриншоты: JPEG в PNG", got.count == 2 && got.last?.starts(with: [0x89, 0x50]) == true, "\(got.count)")
    w.stop()
    let pb = NSPasteboard(name: .init("pult-test")); pb.clearContents(); Clipboard.write(one, to: pb)
    check("скриншоты: запись в буфер", pb.data(forType: .png) == one && pb.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide == 31, "")
    pb.releaseGlobally()
    let item = ClipItem(body: .image(one), shot: true)
    check("скриншоты: подпись", item.thumb != nil && item.title.hasPrefix("Скриншот") && item.title.hasSuffix("31×20"), item.title)
    check("буфер: предел картинок", Clipboard.excess([5, nil, 5, 5], count: 2, bytes: 100) == [3] && Clipboard.excess([60, 60, nil], count: 9, bytes: 100) == [1]
        && Clipboard.excess([500], count: 9, bytes: 100).isEmpty, "")
}
func savePNG(_ v: NSView, _ f: URL) {
    v.layoutSubtreeIfNeeded()
    guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
    v.cacheDisplay(in: v.bounds, to: r)
    try? r.representation(using: .png, properties: [:])?.write(to: f)
}
func snapshots(_ dir: String) -> Never {
    AudioControl.shared.refresh()
    let m = SystemMonitor.shared
    m.panelVisible = true; m.tick()
    if let d = try? Data(contentsOf: URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")), let s = CGImageSourceCreateWithData(d as CFData, nil),
       let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1200] as [CFString: Any] as CFDictionary),
       let p = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) {
        Clipboard.shared.items = [ClipItem(body: .image(p), shot: true), ClipItem(body: .text("Пример текста"))]
    }
    for t in Tab.allCases {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
        let v = NSHostingView(rootView: RootView(tab: t).background(Color(nsColor: .windowBackgroundColor)))
        w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        m.tick()
        savePNG(v, URL(fileURLWithPath: dir).appendingPathComponent("\(t.rawValue).png"))
    }
    Clipboard.shared.items += [ClipItem(body: .text("Первая строка\nВторая строка подлиннее, чтобы проверить перенос на карточке\nТретья")), ClipItem(body: .files([URL(fileURLWithPath: "/a/отчёт.pdf")]))]
    let pv = NSHostingView(rootView: ClipView(model: ClipPanel.shared).background(Color(nsColor: .windowBackgroundColor)))
    let pw = NSWindow(contentRect: NSRect(origin: .zero, size: ClipPanel.size), styleMask: .borderless, backing: .buffered, defer: false)
    pw.contentView = pv
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))
    savePNG(pv, URL(fileURLWithPath: dir).appendingPathComponent("clip-window.png"))
    for (n, f) in [("convert-empty", []), ("convert-files", ["/System/Library/CoreServices/DefaultDesktop.heic", "/Библиотека/договор.pdf"]), ("convert-docs", ["/Библиотека/договор.docx", "/Библиотека/отчёт.docx"])] {
        let cm = ConvertModel(); cm.files = f.map { URL(fileURLWithPath: $0) }
        if !f.isEmpty { cm.format = .pdf }
        if n == "convert-docs" { cm.merge = false; cm.errors = ["битый.docx: файл повреждён, защищён паролем или в другом формате"] }
        let cv = NSHostingView(rootView: ConvertView(m: cm).background(Color(nsColor: .windowBackgroundColor)))
        let cw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 540), styleMask: .borderless, backing: .buffered, defer: false)
        cw.contentView = cv
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        savePNG(cv, URL(fileURLWithPath: dir).appendingPathComponent(n + ".png"))
    }
    let s = Switcher.shared
    s.wins = Switcher.list(); s.index = min(1, max(0, s.wins.count - 1))
    let sz = SwitcherView.size(count: s.wins.count, screen: CGSize(width: 1680, height: 1000))
    let sw = NSWindow(contentRect: NSRect(origin: .zero, size: sz), styleMask: .borderless, backing: .buffered, defer: false)
    let sv = NSHostingView(rootView: SwitcherView(model: s, size: sz).background(Color(nsColor: .windowBackgroundColor)))
    sw.contentView = sv
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    savePNG(sv, URL(fileURLWithPath: dir).appendingPathComponent("switcher.png"))
    exit(0)
}

UserDefaults.standard.register(defaults: ["barCPU": true, "barTemp": true, "clipboardOn": true, "shotCopy": true, "smoothOn": true, "smoothSpeed": 1.0, "smoothTau": 0.09,
    "edgeSnap": true, "alertsOn": true, "alertHeat": true, "heatLimit": 95.0, "alertCPU": true, "alertMemory": true, "alertBattery": true, "alertDisk": true])
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let args = CommandLine.arguments
if args.contains("--selftest") { selftest() }
// Живая проверка: переключиться на окно программы и вернуться назад
if let i = args.firstIndex(of: "--focustest"), args.count > i + 1 {
    func wait(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
    func top() -> String { (Switcher.list().first { $0.onScreen }.map { "\($0.id) \($0.app)" } ?? "нет") + " стол \(Private.activeSpace)" }
    let l = Switcher.list(), back = l.first { $0.onScreen }
    print("доступ:", Access.trusted, "| было:", top())
    if let w = l.first(where: { $0.app == args[i + 1] || String($0.id) == args[i + 1] }) {
        Switcher.shared.focus(w); wait(1.5)
        print("цель:", w.id, w.app, "| стало:", top(), "| активна:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "")
    } else { print("окна не нашлось") }
    if let b = back { Switcher.shared.focus(b); wait(1.5); print("вернулись:", top()) }
    exit(0)
}
if args.contains("--bench") {
    func ms(_ n: String, _ k: Int, _ f: () -> Void) {
        let t = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<k { f() }
        print(n, String(format: "%.2f мс", Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 / Double(k)))
    }
    let m = SystemMonitor.shared
    ms("замер каждые 2 с:", 50) { m.tick() }
    ms("батарея и диск, раз в 30 с:", 10) { m.slow() }
    ms("список окон:", 10) { _ = Switcher.list() }
    exit(0)
}
if args.contains("--windows") {
    let t = Date(), l = Switcher.list()
    print("окон: \(l.count), \(Int(Date().timeIntervalSince(t) * 1000)) мс, запись экрана: \(CGPreflightScreenCaptureAccess())")
    for w in l { print(w.id, w.app, w.onScreen ? "на экране" : "не на экране", w.title.isEmpty ? "без заголовка" : "с заголовком") }
    exit(0)
}
if let i = args.firstIndex(of: "--snapshots"), args.count > i + 1 { snapshots(args[i + 1]) }
let delegate = AppDelegate()
app.delegate = delegate
app.run()
