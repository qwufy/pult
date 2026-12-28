import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Ждёт новые скриншоты в папке, куда их сохраняет macOS (⌘⇧3, ⌘⇧4, ⌘⇧5), и отдаёт их в виде PNG.
final class ShotWatcher: ObservableObject {
    static let shared = ShotWatcher()
    static let mark = "com.apple.metadata:kMDItemIsScreenCapture"
    @Published var blocked = false
    var onShot: (Data) -> Void = { Clipboard.shared.addShot($0) }
    private let fixed: URL?
    // Открытие «Рабочего стола» ждёт ответа на запрос macOS, поэтому всё идёт в своей очереди
    private let queue = DispatchQueue(label: "pult.shots", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var folder: URL?
    private var since = Date()
    private var seen: Set<UInt64> = []

    init(folder: URL? = nil) { fixed = folder }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 15, leeway: .seconds(3))
        t.setEventHandler { [weak self] in self?.attach() }
        t.resume(); timer = t
    }
    func stop() { queue.sync { timer?.cancel(); timer = nil; detach() } }

    static var systemFolder: URL {
        let desk = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        guard let s = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !s.isEmpty else { return desk }
        let u = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue ? u : desk
    }
    private func detach() { source?.cancel(); source = nil; folder = nil }
    /// Папку могли сменить или удалить, а доступ дать позже: проверяем изредка.
    private func attach() {
        guard fixed != nil || UserDefaults.standard.bool(forKey: "shotCopy") else { detach(); return }
        let want = fixed ?? Self.systemFolder
        if folder == want, source != nil { return }
        detach()
        let fd = open(want.path, O_EVTONLY)
        let ok = fd >= 0 && (try? FileManager.default.contentsOfDirectory(atPath: want.path)) != nil
        DispatchQueue.main.async { if self.blocked == ok { self.blocked = !ok } }
        guard ok else { if fd >= 0 { close(fd) }; return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        s.setEventHandler { [weak self, weak s] in
            guard let self = self, let s = s else { return }
            if s.data.contains(.delete) || s.data.contains(.rename) { self.detach() } else { self.scan() }
        }
        s.setCancelHandler { close(fd) }
        since = Date(); folder = want; source = s
        s.resume()
        if fixed == nil { NSLog("Pult: слежу за скриншотами") }
    }
    private func scan() {
        guard let dir = folder, let all = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles) else { return }
        let from = max(since.addingTimeInterval(-1), Date().addingTimeInterval(-600))
        let fresh = all.compactMap { u -> (URL, Date)? in
            guard let d = try? u.resourceValues(forKeys: [.creationDateKey]).creationDate, d >= from, Self.isShot(u) else { return nil }
            return (u, d)
        }.sorted { $0.1 < $1.1 }
        for (u, _) in fresh {
            // Номер файла не меняется при переименовании, поэтому снимок не скопируется дважды
            guard let n = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.systemFileNumber] as? UInt64, !seen.contains(n),
                  let raw = try? Data(contentsOf: u), let png = Self.png(raw) else { continue }
            seen.insert(n)
            DispatchQueue.main.async { self.onShot(png) }
        }
    }
    static func isShot(_ u: URL) -> Bool {
        guard let t = UTType(filenameExtension: u.pathExtension), t.conforms(to: .image) else { return false }
        return getxattr(u.path, mark, nil, 0, 0, 0) > 0
    }
    static func png(_ d: Data) -> Data? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
        if CGImageSourceGetType(s) as String? == UTType.png.identifier { return d }
        let out = NSMutableData()
        guard let w = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(w, i, CGImageSourceCopyPropertiesAtIndex(s, 0, nil))
        return CGImageDestinationFinalize(w) ? out as Data : nil
    }
    /// Миниатюра и размер, чтобы не распаковывать снимок целиком при каждой отрисовке.
    static func thumb(_ d: Data) -> (NSImage?, String) {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil) else { return (nil, "") }
        let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any]
        let size = (p?[kCGImagePropertyPixelWidth] as? Int).flatMap { w in (p?[kCGImagePropertyPixelHeight] as? Int).map { "\(w)×\($0)" } } ?? ""
        let o = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceCreateThumbnailWithTransform: true] as [CFString: Any]
        return (CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary).map { NSImage(cgImage: $0, size: .zero) }, size)
    }
}
