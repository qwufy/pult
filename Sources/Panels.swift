import AppKit
import SwiftUI

enum HUD {
    private static var win: NSPanel?
    private static var gen = 0
    static func show(_ text: String) {
        DispatchQueue.main.async {
            win?.close()
            let v = NSHostingView(rootView: Text(text).font(.system(size: 15, weight: .medium)).padding(.horizontal, 22).padding(.vertical, 14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).fixedSize())
            let size = v.fittingSize
            let w = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.isOpaque = false; w.backgroundColor = .clear; w.level = .statusBar; w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = v
            if let f = NSScreen.main?.visibleFrame { w.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + f.height * 0.15)) }
            w.orderFrontRegardless()
            win = w; gen += 1
            let g = gen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { if g == gen { win?.close(); win = nil } }
        }
    }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct SearchRow: Identifiable {
    let id: String; let title: String; let detail: String
    let icon: NSImage?
    let run: () -> Void
}

final class SearchPanel: NSObject, ObservableObject, NSWindowDelegate {
    enum Mode { case apps, clipboard }
    static let shared = SearchPanel()
    @Published var query = "" { didSet { update() } }
    @Published var rows: [SearchRow] = []
    @Published var index = 0
    @Published var mode = Mode.apps
    private var panel: KeyPanel?
    private var monitor: Any?
    private var apps: [(String, URL)] = []

    func toggle(_ m: Mode) {
        if panel != nil { let same = mode == m; close(); if same { return } }
        mode = m
        if m == .apps { loadApps() }
        query = ""
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: SearchView(model: self))
        p.delegate = self
        let at = NSEvent.mouseLocation
        if let f = (NSScreen.screens.first { $0.frame.contains(at) } ?? NSScreen.main)?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - 300, y: f.midY - 120))
        }
        panel = p
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let s = self, s.panel?.isKeyWindow == true else { return e }
            switch e.keyCode {
            case 53: s.close()
            case 125: s.index = min(s.index + 1, max(0, s.rows.count - 1))
            case 126: s.index = max(0, s.index - 1)
            case 36, 76: s.activate(s.index)
            default: return e
            }
            return nil
        }
    }
    func close() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        let p = panel
        panel = nil
        p?.close()
    }
    func windowDidResignKey(_ n: Notification) { if panel != nil { close() } }
    func activate(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        let r = rows[i]
        close(); r.run()
    }
    private func loadApps() {
        var out: [String: URL] = [:]
        for d in ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for u in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: d), includingPropertiesForKeys: nil)) ?? [] where u.pathExtension == "app" {
                let n = FileManager.default.displayName(atPath: u.path)
                out[n.hasSuffix(".app") ? String(n.dropLast(4)) : n] = u
            }
        }
        apps = out.map { ($0.key, $0.value) }.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }
    func update() {
        index = 0
        let q = query.trimmingCharacters(in: .whitespaces)
        if mode == .clipboard {
            rows = Clipboard.shared.filtered(q).prefix(60).map { c in
                SearchRow(id: c.id.uuidString, title: c.title, detail: c.pinned ? "закреплено" : "", icon: NSImage(systemSymbolName: c.icon, accessibilityDescription: nil)) { Clipboard.shared.paste(c) }
            }
            return
        }
        var r: [SearchRow] = []
        if let v = Calc.eval(q) {
            let s = String(format: "%.10g", v)
            r.append(SearchRow(id: "calc", title: s, detail: "скопировать", icon: NSImage(systemSymbolName: "equal.circle", accessibilityDescription: nil)) { Clipboard.shared.copyText(s); HUD.show("Скопировано") })
        }
        r += WorkSets.shared.list.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }.map { s in
            SearchRow(id: s.id.uuidString, title: s.name, detail: "рабочий набор", icon: NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil)) { WorkSets.shared.apply(s) }
        }
        let found = q.isEmpty ? apps : apps.filter { $0.0.localizedCaseInsensitiveContains(q) || $0.1.lastPathComponent.localizedCaseInsensitiveContains(q) }
        let ranked = found.sorted { a, b in
            let x = a.0.lowercased().hasPrefix(q.lowercased()), y = b.0.lowercased().hasPrefix(q.lowercased())
            return x != y ? x : a.0.localizedCaseInsensitiveCompare(b.0) == .orderedAscending
        }
        r += ranked.prefix(40).map { a in
            SearchRow(id: a.1.path, title: a.0, detail: "", icon: NSWorkspace.shared.icon(forFile: a.1.path)) { NSWorkspace.shared.open(a.1) }
        }
        rows = r
    }
}

struct SearchView: View {
    @ObservedObject var model: SearchPanel
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: model.mode == .apps ? "magnifyingglass" : "doc.on.clipboard").foregroundColor(.secondary)
                TextField(model.mode == .apps ? "Программа или пример, например 12*7" : "Поиск в истории буфера", text: $model.query)
                    .textFieldStyle(.plain).font(.system(size: 20)).focused($focus)
            }.padding(16)
            Divider()
            if model.rows.isEmpty { Spacer(); Text("Ничего нет").foregroundColor(.secondary); Spacer() }
            else {
                ScrollViewReader { p in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, r in
                                HStack(spacing: 10) {
                                    if let ic = r.icon { Image(nsImage: ic).resizable().scaledToFit().frame(width: 22, height: 22) }
                                    Text(r.title).lineLimit(1)
                                    Spacer()
                                    Text(r.detail).font(.caption).foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(i == model.index ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle()).onTapGesture { model.activate(i) }.id(i)
                            }
                        }.padding(8)
                    }.onChange(of: model.index) { p.scrollTo($0) }
                }
            }
        }
        .frame(width: 600, height: 400).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onAppear { focus = true }
    }
}
