import AppKit

/// Отправка выделенных в Finder файлов в конвертер: сочетанием или через меню правой кнопки.
final class FinderBridge: NSObject {
    static let shared = FinderBridge()
    static let script = """
    set o to ""
    tell application "Finder"
        repeat with f in (get selection)
            set o to o & POSIX path of (f as alias) & linefeed
        end repeat
    end tell
    return o
    """
    static func paths(_ s: String) -> [URL] {
        s.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    }
    func start() { NSApp.servicesProvider = self }

    func convertSelection() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { ConvertWindow.open(); return }
        Shell.run("/usr/bin/osascript", ["-e", Self.script]) { code, out in
            guard code == 0 else { HUD.show("Разрешите «Пульту» Finder: Конфиденциальность → Автоматизация"); return }
            let u = Self.paths(out)
            if u.isEmpty { HUD.show("Сначала выделите файлы в Finder") } else { ConvertWindow.open(u) }
        }
    }
    /// Вызывается системой из меню «Службы».
    @objc func convertFiles(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let u = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !u.isEmpty { ConvertWindow.open(u) }
    }
}
