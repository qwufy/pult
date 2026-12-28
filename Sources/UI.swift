import SwiftUI
import ServiceManagement

func bytes(_ v: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(v), countStyle: .memory) }

enum Tab: String, CaseIterable { case system, windows, clipboard, tools, settings
    var icon: String { ["system": "gauge.medium", "windows": "macwindow", "clipboard": "doc.on.clipboard", "tools": "wrench.and.screwdriver", "settings": "gearshape"][rawValue]! }
    var title: String { ["system": "Система", "windows": "Окна", "clipboard": "Буфер", "tools": "Инструменты", "settings": "Настройки"][rawValue]! }
}

struct RootView: View {
    @State var tab: Tab = .system
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Button { tab = t } label: {
                        VStack(spacing: 3) { Image(systemName: t.icon).font(.system(size: 15)); Text(t.title).font(.system(size: 10)) }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(tab == t ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .system: SystemTab()
                    case .windows: WindowsTab()
                    case .clipboard: ClipboardTab()
                    case .tools: ToolsTab()
                    case .settings: SettingsTab()
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(width: 380, height: 540)
    }
}

struct Card<C: View>: View {
    let title: String
    @ViewBuilder let content: C
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundColor(.secondary)
            content
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct Meter: View {
    let name: String, value: String, part: Double
    var body: some View {
        VStack(spacing: 4) {
            HStack { Text(name); Spacer(); Text(value).monospacedDigit().foregroundColor(.secondary) }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(part > 0.9 ? Color.red : .accentColor).frame(width: g.size.width * min(1, max(0, part)))
                }
            }.frame(height: 5)
        }
    }
}

struct SystemTab: View {
    @ObservedObject var m = SystemMonitor.shared
    @ObservedObject var a = AudioControl.shared
    var body: some View {
        Card(title: "НАГРУЗКА") {
            Meter(name: "Процессор", value: "\(Int(m.cpu * 100)) %", part: m.cpu)
            GeometryReader { g in
                Path { p in
                    for (i, v) in m.cpuHistory.enumerated() {
                        let pt = CGPoint(x: g.size.width * CGFloat(i) / 59, y: g.size.height * (1 - v))
                        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    }
                }.stroke(Color.accentColor, lineWidth: 1.5)
            }.frame(height: 34)
            Meter(name: "Память", value: "\(bytes(m.memUsed)) из \(bytes(m.memTotal))", part: m.memUsed / m.memTotal)
            Meter(name: "Диск", value: "свободно \(ByteCountFormatter.string(fromByteCount: Int64(m.diskFree), countStyle: .file))", part: 1 - m.diskFree / m.diskTotal)
        }
        Card(title: "ДАТЧИКИ И СЕТЬ") {
            row("Процессор", m.cpuTemp.map { "\(Int($0)) °C" } ?? "нет данных")
            if let g = m.gpuTemp { row("Графика", "\(Int(g)) °C") }
            if !m.fans.isEmpty { row("Вентиляторы", m.fans.map { "\($0)" }.joined(separator: " / ") + " об/мин") }
            row("Сеть", "↓ \(bytes(m.netDown))/с   ↑ \(bytes(m.netUp))/с")
            if let b = m.battery { row("Батарея", "\(b) %" + (m.charging ? ", от сети" : "")) }
            if let h = m.batteryHealth { row("Здоровье батареи", "\(h) %" + (m.cycles.map { ", циклов: \($0)" } ?? "")) }
        }
        Card(title: "ЗВУК") {
            Picker("Выход", selection: Binding(get: { a.current }, set: { a.select($0) })) { ForEach(a.outputs) { Text($0.name).tag($0.id) } }
            HStack { Image(systemName: "speaker.fill"); Slider(value: Binding(get: { a.volume }, set: { a.setVolume($0) })); Image(systemName: "speaker.wave.3.fill") }
            Button { a.toggleMic() } label: { Label(a.micMuted ? "Включить микрофон  ⌃⌥M" : "Выключить микрофон  ⌃⌥M", systemImage: a.micMuted ? "mic.slash.fill" : "mic.fill") }
        }
        Card(title: "САМЫЕ АКТИВНЫЕ ПРОЦЕССЫ") { ForEach(m.top) { row($0.name, String(format: "%.0f %%", $0.cpu)) } }
    }
    func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).lineLimit(1); Spacer(); Text(v).monospacedDigit().foregroundColor(.secondary) }
    }
}

struct AccessNote: View {
    @State private var ok = Access.trusted
    let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        Group {
            if !ok {
                Card(title: "НУЖНО РАЗРЕШЕНИЕ") {
                    Text("Для окон, вставки, сниппетов и мыши включите «Пульт» в разделе «Универсальный доступ».").fixedSize(horizontal: false, vertical: true)
                    Button("Открыть настройки") {
                        Access.request()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
            }
        }.onReceive(tick) { _ in ok = Access.trusted }
    }
}

struct Tile: View {
    let title: String, icon: String; var keys = ""
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 20)
                Text(title).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                Text(keys).font(.system(size: 10)).foregroundColor(.secondary)
            }.padding(8).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
let two = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
func hidePopover() { (NSApp.delegate as? AppDelegate)?.popover.performClose(nil) }

struct WindowsTab: View {
    @AppStorage("quitGuard") var quitGuard = false
    @AppStorage("edgeSnap") var edgeSnap = true
    var body: some View {
        AccessNote()
        Tile(title: "Переключатель окон", icon: "rectangle.on.rectangle", keys: "⌥Tab") { hidePopover(); Switcher.shared.trigger(1, sticky: true) }
        SetsCard()
        if !CGPreflightScreenCaptureAccess() {
            HStack {
                Text("Для превью окон нужна «Запись экрана».").font(.caption).foregroundColor(.secondary)
                Spacer()
                Button("Разрешить") { _ = Tools.screenAccess() }
            }
        }
        LazyVGrid(columns: two, spacing: 8) {
            ForEach(Snap.allCases) { s in Tile(title: s.title, icon: s.icon, keys: s.keys) { hidePopover(); WindowManager.shared.apply(s) } }
        }
        Toggle("Раскладывать окна у краёв экрана", isOn: $edgeSnap)
        Toggle("Завершать по ⌘Q только со второго нажатия", isOn: $quitGuard)
        RunningApps()
    }
}

struct RunningApps: View {
    @State private var apps = Tools.userApps
    let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        Card(title: "ОТКРЫТЫЕ ПРОГРАММЫ") {
            ForEach(apps, id: \.processIdentifier) { a in
                HStack {
                    if let i = a.icon { Image(nsImage: i).resizable().frame(width: 18, height: 18) }
                    Text(a.localizedName ?? "?").lineLimit(1)
                    Spacer()
                    Button { a.terminate() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Завершить")
                }
            }
            Button("Завершить все…") { hidePopover(); Tools.quitAll() }
        }.onReceive(tick) { _ in apps = Tools.userApps }
    }
}

struct ClipboardTab: View {
    @ObservedObject var c = Clipboard.shared
    @State private var q = ""
    @AppStorage("clipboardOn") var on = true
    @AppStorage("shotCopy") var shots = true
    @ObservedObject var watcher = ShotWatcher.shared
    var body: some View {
        HStack { TextField("Поиск", text: $q).textFieldStyle(.roundedBorder); Button("Очистить") { c.clear() } }
        Toggle("Запоминать скопированное", isOn: $on)
        Toggle("Сразу копировать новые скриншоты", isOn: $shots)
        if shots && watcher.blocked {
            Text("Нет доступа к папке со скриншотами. Включите её для «Пульта»: «Конфиденциальность и безопасность → Файлы и папки».").font(.caption).foregroundColor(.red)
        }
        Text("⌥V: окно буфера у курсора. ⌃⌥B: вставить без оформления.").font(.caption).foregroundColor(.secondary)
        let l = c.filtered(q)
        if l.isEmpty { Text("Скопируйте что-нибудь, и оно появится здесь.").foregroundColor(.secondary) }
        LazyVStack(spacing: 4) {
            ForEach(l) { i in
                HStack(spacing: 8) {
                    if let n = i.thumb { Image(nsImage: n).resizable().scaledToFit().frame(width: 84, height: 52) }
                    else { Image(systemName: i.icon).foregroundColor(.secondary) }
                    Text(i.title).lineLimit(2)
                    Spacer(minLength: 4)
                    Button { c.pin(i) } label: { Image(systemName: i.pinned ? "pin.fill" : "pin") }.buttonStyle(.plain)
                    Button { c.remove(i) } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.padding(8).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle()).onTapGesture { c.copy(i); HUD.show("Скопировано") }
            }
        }
    }
}

struct ToolsTab: View {
    @ObservedObject var k = KeepAwake.shared
    @AppStorage("note") var note = ""
    var body: some View {
        Card(title: "НЕ ЗАСЫПАТЬ") {
            HStack {
                if k.on {
                    if let u = k.until { Text("До \(u.formatted(date: .omitted, time: .shortened))") } else { Text("Пока не выключите") }
                    Spacer(); Button("Выключить") { k.stop() }
                } else {
                    Button("30 мин") { k.start(minutes: 30) }; Button("1 час") { k.start(minutes: 60) }
                    Button("3 часа") { k.start(minutes: 180) }; Button("Всегда") { k.start(minutes: nil) }
                }
            }
        }
        LazyVGrid(columns: two, spacing: 8) {
            Group {
            Tile(title: "Поиск", icon: "magnifyingglass", keys: "⌥Пробел") { hidePopover(); SearchPanel.shared.toggle() }
            Tile(title: "Снимок", icon: "camera.viewfinder", keys: "⌃⌥S") { hidePopover(); Tools.screenshot() }
            Tile(title: "Текст и QR", icon: "text.viewfinder", keys: "⌃⌥T") { hidePopover(); Tools.ocr() }
            Tile(title: "Пипетка", icon: "eyedropper", keys: "⌃⌥P") { hidePopover(); Tools.pickColor() }
            Tile(title: "Запись экрана", icon: "record.circle") { hidePopover(); Tools.record() }
            Tile(title: "Очистить ссылку", icon: "link") { Tools.cleanURL() }
            Tile(title: "Чистка клавиатуры", icon: "keyboard") { hidePopover(); InputTap.shared.startCleaning() }
            }
            Group {
            Tile(title: "Конвертер файлов", icon: "arrow.triangle.2.circlepath", keys: "⌃⌥F") { hidePopover(); ConvertWindow.open() }
            Tile(title: "Тёмная тема", icon: "moon") { Tools.darkMode() }
            Tile(title: "Значки стола", icon: "menubar.dock.rectangle") { Tools.desktopIcons() }
            Tile(title: "Извлечь диски", icon: "eject") { Tools.eject() }
            Tile(title: "Заблокировать", icon: "lock") { hidePopover(); Tools.lock() }
            Tile(title: "Погасить экран", icon: "display") { hidePopover(); Tools.displayOff() }
            Tile(title: "Удалить программу", icon: "trash.square") { hidePopover(); Tools.uninstall() }
            Tile(title: "Очистить Корзину", icon: "trash") { hidePopover(); Tools.emptyTrash() }
            }
        }
        Card(title: "ЗАМЕТКИ") { TextEditor(text: $note).font(.body).frame(height: 110) }
    }
}

struct AlertsCard: View {
    @ObservedObject var a = Alerts.shared
    @AppStorage("alertsOn") var on = true
    @AppStorage("alertHeat") var heat = true
    @AppStorage("heatLimit") var limit = 95.0
    @AppStorage("alertCPU") var cpu = true
    @AppStorage("alertMemory") var memory = true
    @AppStorage("alertBattery") var battery = true
    @AppStorage("alertDisk") var disk = true
    var body: some View {
        Card(title: "УВЕДОМЛЕНИЯ") {
            Toggle("Предупреждать о проблемах", isOn: $on)
            if on {
                HStack {
                    Toggle("Перегрев от", isOn: $heat)
                    Picker("", selection: $limit) { ForEach([85.0, 90, 95, 100], id: \.self) { Text("\(Int($0)) °C").tag($0) } }.labelsHidden().fixedSize()
                }
                Toggle("Процессор загружен больше 3 минут", isOn: $cpu)
                Toggle("Не хватает памяти", isOn: $memory)
                Toggle("Заряд 20 % и 10 %", isOn: $battery)
                Toggle("На диске меньше 10 ГБ", isOn: $disk)
                if a.denied {
                    Text("macOS не разрешает «Пульту» уведомления.").font(.caption).foregroundColor(.red)
                    Button("Открыть настройки") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.notifications")!) }
                } else { Button("Проверить") { a.test() } }
            }
        }.onAppear { if Bundle.main.bundleIdentifier != nil { a.refresh() } }
    }
}

struct SettingsTab: View {
    @AppStorage("barCPU") var barCPU = true
    @AppStorage("barTemp") var barTemp = true
    @AppStorage("barNet") var barNet = false
    @AppStorage("invertMouse") var invert = false
    @AppStorage("smoothOn") var smooth = true
    @AppStorage("smoothSpeed") var speed = 1.0
    @AppStorage("smoothTau") var tau = 0.09
    @AppStorage("autoCleanURL") var autoURL = false
    @AppStorage("snippetsOn") var snipOn = false
    @ObservedObject var s = Snippets.shared
    @State private var login = SMAppService.mainApp.status == .enabled
    var body: some View {
        AccessNote()
        Card(title: "СТРОКА МЕНЮ") {
            Toggle("Загрузка процессора", isOn: $barCPU); Toggle("Температура", isOn: $barTemp); Toggle("Скорость сети", isOn: $barNet)
        }
        Card(title: "ПОВЕДЕНИЕ") {
            Toggle("Запускать при входе в систему", isOn: Binding(get: { login }, set: { v in
                do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { HUD.show(error.localizedDescription) }
                login = SMAppService.mainApp.status == .enabled
            }))
            Toggle("Сразу убирать метки слежения из ссылок", isOn: $autoURL)
        }
        AlertsCard()
        Card(title: "КОЛЁСИКО МЫШИ") {
            Toggle("Плавная прокрутка", isOn: $smooth)
            if smooth {
                HStack { Text("Скорость").frame(width: 80, alignment: .leading); Slider(value: $speed, in: 0.5...3) }
                HStack { Text("Плавность").frame(width: 80, alignment: .leading); Slider(value: $tau, in: 0.04...0.25) }
            }
            Toggle("Обратное направление", isOn: $invert)
            Text("Трекпад и Magic Mouse работают как обычно.").font(.caption).foregroundColor(.secondary)
        }
        Card(title: "СНИППЕТЫ") {
            Toggle("Заменять сокращения при наборе", isOn: $snipOn)
            ForEach($s.list) { $i in
                HStack {
                    TextField(";адрес", text: $i.trigger).frame(width: 85)
                    TextField("Текст", text: $i.text)
                    Button { s.list.removeAll { $0.id == i.id } } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.textFieldStyle(.roundedBorder)
            }
            Button("Добавить") { s.list.append(Snippet(trigger: "", text: "")) }
            Text("Можно вставлять {дата}, {время}, {буфер}. Сокращение: от двух символов.").font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !Hotkeys.shared.failed.isEmpty { Text("Заняты другими программами: " + Hotkeys.shared.failed.joined(separator: ", ")).font(.caption) }
        Button("Завершить Пульт") { NSApp.terminate(nil) }
    }
}
