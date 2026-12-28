import AppKit
import SwiftUI

/// Окно истории буфера, как Win+V: открывается у курсора, выбранное сразу вставляется.
final class ClipPanel: NSObject, ObservableObject, NSWindowDelegate {
    enum Kind: String, CaseIterable { case all = "Все", text = "Текст", image = "Картинки", pinned = "Закреплённые" }
    static let shared = ClipPanel()
    static let size = NSSize(width: 360, height: 460)
    @Published var query = "" { didSet { index = 0 } }
    @Published var kind = Kind.all { didSet { index = 0 } }
    @Published var index = 0
    private var panel: KeyPanel?
    private var monitor: Any?

    var list: [ClipItem] { Self.pick(Clipboard.shared.items, kind, query.trimmingCharacters(in: .whitespaces)) }

    /// Порядок как в истории: последнее скопированное сверху.
    static func pick(_ items: [ClipItem], _ kind: Kind, _ q: String) -> [ClipItem] {
        items.filter { i in
            switch kind {
            case .all: break
            case .text: guard case .text = i.body else { return false }
            case .image: guard case .image = i.body else { return false }
            case .pinned: guard i.pinned else { return false }
            }
            if q.isEmpty { return true }
            if case .text(let s) = i.body { return s.localizedCaseInsensitiveContains(q) }
            return i.title.localizedCaseInsensitiveContains(q)
        }
    }
    func toggle() {
        if panel != nil { close(); return }
        Clipboard.shared.poll()
        query = ""; kind = .all
        let at = Self.caret() ?? NSRect(origin: NSEvent.mouseLocation, size: .zero)
        let p = KeyPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isReleasedWhenClosed = false
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: ClipView(model: self))
        p.delegate = self
        let mid = NSPoint(x: at.midX, y: at.midY)
        if let f = (NSScreen.screens.first { $0.frame.contains(mid) } ?? NSScreen.main)?.visibleFrame { p.setFrameOrigin(Self.place(at, Self.size, in: f)) }
        panel = p
        p.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let s = self, s.panel?.isKeyWindow == true else { return e }
            return s.key(e.keyCode, command: e.modifierFlags.contains(.command)) ? nil : e
        }
    }
    func key(_ code: UInt16, command: Bool) -> Bool {
        let l = list
        if command {
            if let n = [18, 19, 20, 21, 23, 22, 26, 28, 25].firstIndex(of: code) { choose(n); return true }
            if code == 51, l.indices.contains(index) { remove(l[index]); return true }
            if code == 35, l.indices.contains(index) { Clipboard.shared.pin(l[index]); return true }
            return false
        }
        switch code {
        case 53: close()
        case 125: index = min(index + 1, max(0, l.count - 1))
        case 126: index = max(0, index - 1)
        case 36, 76: choose(index)
        case 48: kind = Kind.allCases[(Kind.allCases.firstIndex(of: kind)! + 1) % Kind.allCases.count]
        default: return false
        }
        return true
    }
    func remove(_ i: ClipItem) { Clipboard.shared.remove(i); index = min(index, max(0, list.count - 1)) }
    func choose(_ n: Int) { let l = list; if l.indices.contains(n) { paste(l[n]) } }
    func paste(_ i: ClipItem) { close(); Clipboard.shared.paste(i) }
    func close() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        let p = panel
        panel = nil
        p?.close()
    }
    func windowDidResignKey(_ n: Notification) { if panel != nil { close() } }

    /// Под курсором, а если места нет, то над ним; всегда целиком на экране.
    static func place(_ at: NSRect, _ s: NSSize, in f: NSRect) -> NSPoint {
        var y = at.minY - 8 - s.height
        if y < f.minY { y = at.maxY + 8 }
        return NSPoint(x: min(max(at.minX, f.minX + 8), f.maxX - s.width - 8), y: min(max(y, f.minY + 8), f.maxY - s.height - 8))
    }
    /// Место текстового курсора. Не все программы его сообщают, тогда берём мышь.
    static func caret() -> NSRect? {
        guard Access.trusted else { return nil }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.2)
        var el: CFTypeRef?, range: CFTypeRef?, out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &el) == .success, let e = el, CFGetTypeID(e) == AXUIElementGetTypeID() else { return nil }
        let field = e as! AXUIElement
        AXUIElementSetMessagingTimeout(field, 0.2)
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let r = range,
              AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString, r, &out) == .success,
              let v = out, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var b = CGRect.zero
        guard AXValueGetValue(v as! AXValue, .cgRect, &b), b.height > 1, b.height < 400, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        let c = NSRect(x: b.minX, y: top - b.maxY, width: b.width, height: b.height)
        return NSScreen.screens.contains { $0.frame.contains(NSPoint(x: c.midX, y: c.midY)) } ? c : nil
    }
}

struct ClipView: View {
    @ObservedObject var model: ClipPanel
    @ObservedObject var clip = Clipboard.shared
    @FocusState private var focus: Bool
    var body: some View {
        let l = model.list
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Поиск в буфере", text: $model.query).textFieldStyle(.plain).font(.system(size: 15)).focused($focus)
                Button("Очистить") { clip.clear() }.controlSize(.small).help("Удалить всё, кроме закреплённого")
            }.padding(.horizontal, 14).padding(.vertical, 12)
            Picker("", selection: $model.kind) { ForEach(ClipPanel.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).padding(.horizontal, 12).padding(.bottom, 10)
            Divider()
            if l.isEmpty {
                Spacer()
                Text(clip.items.isEmpty ? "Скопируйте что-нибудь, и оно появится здесь." : "Ничего не найдено").foregroundColor(.secondary)
                Spacer()
            } else {
                ScrollViewReader { p in
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(Array(l.enumerated()), id: \.element.id) { n, i in ClipCard(item: i, number: n, chosen: n == model.index, model: model).id(i.id) }
                        }.padding(10)
                    }.onChange(of: model.index) { n in if l.indices.contains(n) { p.scrollTo(l[n].id) } }
                }
            }
            Divider()
            Text("↩ вставить   ⇥ раздел   ⌘P закрепить   ⌘⌫ удалить").font(.caption2).foregroundColor(.secondary).padding(.vertical, 7)
        }
        .frame(width: ClipPanel.size.width, height: ClipPanel.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12)))
        .onAppear { focus = true }
    }
}

struct ClipCard: View {
    let item: ClipItem, number: Int, chosen: Bool, model: ClipPanel
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                if let t = item.thumb {
                    Image(nsImage: t).resizable().scaledToFit().frame(maxWidth: 270, maxHeight: 110, alignment: .leading).cornerRadius(4)
                    Text(item.title).font(.caption).foregroundColor(.secondary)
                } else if case .files = item.body {
                    Label(item.title, systemImage: item.icon).lineLimit(2)
                } else { Text(item.preview).lineLimit(4) }
            }
            Spacer(minLength: 0)
            VStack(spacing: 8) {
                Button { Clipboard.shared.pin(item) } label: { Image(systemName: item.pinned ? "pin.fill" : "pin") }.help("Закрепить")
                Button { model.remove(item) } label: { Image(systemName: "xmark") }.help("Удалить")
                if number < 9 { Text("⌘\(number + 1)").font(.caption2).foregroundColor(.secondary) }
            }.buttonStyle(.plain)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(chosen ? Color.accentColor.opacity(0.28) : Color.primary.opacity(hover ? 0.12 : 0.06), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle()).onHover { hover = $0 }.onTapGesture { model.paste(item) }
    }
}
