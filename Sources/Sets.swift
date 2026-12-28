import AppKit
import SwiftUI
import ApplicationServices

struct SetApp: Codable, Identifiable, Equatable {
    var id: String // bundle id
    var name: String
    var screen: Int
    var rects: [CGRect] // доли свободной области экрана, чтобы набор пережил смену монитора
}
struct WorkSet: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var apps: [SetApp]
    var links: [String] = []
    var hideOthers = false
}

final class WorkSets: ObservableObject {
    static let shared = WorkSets()
    @Published var list: [WorkSet] = [] {
        didSet { if let d = try? JSONEncoder().encode(list) { UserDefaults.standard.set(d, forKey: "workSets") } }
    }
    private var run = 0
    init() {
        if let d = UserDefaults.standard.data(forKey: "workSets"), let l = try? JSONDecoder().decode([WorkSet].self, from: d) { list = l }
    }
    static func share(_ r: CGRect, of a: CGRect) -> CGRect {
        CGRect(x: (r.minX - a.minX) / a.width, y: (r.minY - a.minY) / a.height, width: r.width / a.width, height: r.height / a.height)
    }
    static func place(_ s: CGRect, in a: CGRect) -> CGRect {
        CGRect(x: a.minX + s.minX * a.width, y: a.minY + s.minY * a.height, width: s.width * a.width, height: s.height * a.height)
    }
    /// Только веб-адреса и существующие файлы.
    static func link(_ s: String) -> URL? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("/") { return FileManager.default.fileExists(atPath: t) ? URL(fileURLWithPath: t) : nil }
        guard !t.isEmpty, !t.contains(where: \.isWhitespace) else { return nil }
        guard let u = URL(string: t.contains("://") ? t : "https://" + t), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host?.contains(".") == true else { return nil }
        return u
    }
    static func title(_ s: String) -> String { s.hasPrefix("/") ? (s as NSString).lastPathComponent : s.replacingOccurrences(of: "https://", with: "") }

    /// Запоминает обычные окна текущего рабочего стола.
    func capture(_ name: String) {
        guard Access.ensure() else { return }
        let wm = WindowManager.shared, areas = wm.areas()
        guard !areas.isEmpty else { return }
        let visible = Switcher.list().filter(\.onScreen)
        var apps: [SetApp] = []
        for w in visible where !apps.contains(where: { $0.name == w.app }) {
            guard let a = NSRunningApplication(processIdentifier: w.pid), let b = a.bundleIdentifier else { continue }
            let ids = Set(visible.filter { $0.pid == w.pid }.map(\.id))
            let frames = wm.windows(w.pid).filter { e in wm.id(e).map(ids.contains) ?? true }.compactMap { wm.frame($0) }
            guard let f = frames.first else { continue }
            func common(_ r: CGRect) -> CGFloat { let i = r.intersection(f); return i.isNull ? 0 : i.width * i.height }
            let s = areas.indices.max { common(areas[$0]) < common(areas[$1]) }!
            apps.append(SetApp(id: b, name: w.app, screen: s, rects: frames.map { Self.share($0, of: areas[s]) }))
        }
        guard !apps.isEmpty else { HUD.show("Здесь нет обычных окон. Перейдите на рабочий стол, где они открыты"); return }
        let n = name.trimmingCharacters(in: .whitespaces)
        list.append(WorkSet(name: n.isEmpty ? "Набор \(list.count + 1)" : n, apps: apps))
        HUD.show("Набор сохранён, программ: \(apps.count)")
    }
    func apply(number n: Int) {
        if list.indices.contains(n) { apply(list[n]) } else { HUD.show("Набора \(n + 1) пока нет") }
    }
    func apply(_ s: WorkSet) {
        guard Access.ensure() else { return }
        run += 1
        let me = run
        HUD.show(s.name)
        if s.hideOthers {
            let keep = Set(s.apps.map(\.id))
            for a in Tools.userApps where !keep.contains(a.bundleIdentifier ?? "") { a.hide() }
        }
        for l in s.links { if let u = Self.link(l) { NSWorkspace.shared.open(u) } }
        open(Array(s.apps.reversed()), me, missing: []) // первая в списке была сверху, поэтому открываем её последней
    }
    private func open(_ left: [SetApp], _ me: Int, missing: [String]) {
        guard me == run else { return } // уже запущен другой набор
        guard let a = left.first else {
            if !missing.isEmpty { HUD.show("Не удалось разложить: " + missing.joined(separator: ", ")) }
            return
        }
        let rest = Array(left.dropFirst())
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.id) else { open(rest, me, missing: missing + [a.name]); return }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true; c.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: u, configuration: c) { app, _ in
            DispatchQueue.main.async {
                guard let app = app else { self.open(rest, me, missing: missing + [a.name]); return }
                self.arrange(a, app, Date().addingTimeInterval(12)) { ok in self.open(rest, me, missing: ok ? missing : missing + [a.name]) }
            }
        }
    }
    /// Ждёт окно (программа могла только запуститься) и ставит его на место.
    private func arrange(_ a: SetApp, _ app: NSRunningApplication, _ until: Date, _ done: @escaping (Bool) -> Void) {
        let wm = WindowManager.shared, areas = wm.areas(), w = wm.windows(app.processIdentifier)
        guard !w.isEmpty, !areas.isEmpty else {
            if Date() > until || app.isTerminated { done(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.arrange(a, app, until, done) }
            return
        }
        let area = areas.indices.contains(a.screen) ? areas[a.screen] : areas[0]
        func put() { for (e, r) in zip(w, a.rects) { wm.unminimize(e); wm.setFrame(e, Self.place(r, in: area)) } }
        put()
        // Некоторые программы сразу после запуска возвращают окно на своё место
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { put() }
        done(true)
    }
    func addFiles(_ id: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = true
        guard p.runModal() == .OK, let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].links += p.urls.map(\.path).filter { !list[i].links.contains($0) }
        HUD.show("Добавлено в «\(list[i].name)»")
    }
}

struct SetsCard: View {
    @ObservedObject var m = WorkSets.shared
    @State private var name = ""
    @State private var link = ""
    @State var open: UUID?
    var body: some View {
        Card(title: "РАБОЧИЕ НАБОРЫ") {
            ForEach(Array(m.list.enumerated()), id: \.element.id) { n, s in
                HStack {
                    Button { hidePopover(); m.apply(s) } label: { Label(s.name, systemImage: "play.fill").lineLimit(1) }
                    Spacer()
                    if n < 9 { Text("⌃⌥\(n + 1)").font(.system(size: 10)).foregroundColor(.secondary) }
                    Button { open = open == s.id ? nil : s.id; link = "" } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.plain).help("Изменить")
                }
                if open == s.id, let i = m.list.firstIndex(where: { $0.id == s.id }) { edit(i) }
            }
            HStack {
                TextField("Название, например «Работа»", text: $name).textFieldStyle(.roundedBorder)
                Button("Запомнить окна") { m.capture(name); name = "" }
            }
            Text("Откройте нужные программы, расставьте окна на одном столе и нажмите «Запомнить окна».").font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder func edit(_ i: Int) -> some View {
        let s = m.list[i]
        VStack(alignment: .leading, spacing: 6) {
            TextField("Название", text: Binding(get: { m.list.indices.contains(i) ? m.list[i].name : "" }, set: { if m.list.indices.contains(i) { m.list[i].name = $0 } })).textFieldStyle(.roundedBorder)
            ForEach(s.apps) { a in line("macwindow", a.name) { m.list[i].apps.removeAll { $0.id == a.id } } }
            ForEach(s.links, id: \.self) { l in line(l.hasPrefix("/") ? "doc" : "link", WorkSets.title(l)) { m.list[i].links.removeAll { $0 == l } } }
            HStack {
                TextField("Сайт, например mail.ru", text: $link).textFieldStyle(.roundedBorder).onSubmit { add(i) }
                Button("Добавить") { add(i) }.disabled(WorkSets.link(link) == nil)
            }
            Toggle("Скрывать остальные программы", isOn: Binding(get: { m.list.indices.contains(i) && m.list[i].hideOthers }, set: { if m.list.indices.contains(i) { m.list[i].hideOthers = $0 } }))
            HStack {
                Button("Добавить файл…") { let id = s.id; hidePopover(); m.addFiles(id) }
                Spacer()
                Button("Удалить набор") { open = nil; m.list.removeAll { $0.id == s.id } }
            }
        }.padding(.leading, 10)
    }
    private func add(_ i: Int) {
        guard let u = WorkSets.link(link), m.list.indices.contains(i), !m.list[i].links.contains(u.absoluteString) else { return }
        m.list[i].links.append(u.absoluteString); link = ""
    }
    private func line(_ icon: String, _ t: String, _ del: @escaping () -> Void) -> some View {
        HStack { Image(systemName: icon).foregroundColor(.secondary); Text(t).lineLimit(1).truncationMode(.middle); Spacer(); Button(action: del) { Image(systemName: "xmark") }.buttonStyle(.plain) }
    }
}
