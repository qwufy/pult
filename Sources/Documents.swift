import AppKit
import PDFKit

/// Документы: Word, RTF, ODT, HTML и текст. Всё делают встроенные инструменты macOS, без сети.
enum Documents {
    static let plain: Set<String> = ["txt", "text", "md"]
    static let rich: Set<String> = ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm"]
    static func isDoc(_ u: URL) -> Bool { let e = u.pathExtension.lowercased(); return plain.contains(e) || rich.contains(e) }

    /// Код возврата textutil ненадёжен (0 и при ошибке), поэтому результат проверяется по файлу.
    @discardableResult
    private static func tool(_ path: String, _ args: [String], timeout: Double = 90) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let end = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in end.signal() }
        do { try p.run() } catch { return false }
        if end.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return false }
        return true
    }
    /// Текст в любой частой кодировке, включая старую русскую Windows-1251.
    static func text(_ d: Data) -> String? {
        if let s = String(data: d, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { return String(data: d, encoding: .utf16) }
        let koi = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue)))
        // В правильной кодировке русский текст состоит в основном из строчных букв
        func score(_ s: String) -> Int { s.unicodeScalars.reduce(0) { $0 + ((0x430...0x44F).contains($1.value) ? 2 : (0x410...0x42F).contains($1.value) ? 0 : $1.value > 127 ? -1 : 0) } }
        return [.windowsCP1251, koi].compactMap { String(data: d, encoding: $0) }.max { score($0) < score($1) } ?? String(data: d, encoding: .isoLatin1)
    }
    static func hasPictures(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        guard ["docx", "odt"].contains(e), let d = try? Data(contentsOf: u, options: .mappedIfSafe) else { return false }
        return d.range(of: Data((e == "docx" ? "word/media/" : "Pictures/").utf8)) != nil
    }
    private static func temp() throws -> URL {
        let t = FileManager.default.temporaryDirectory.appendingPathComponent("pult-doc-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
        return t
    }
    private static func textutil(_ u: URL, to f: String, _ out: URL, trusted: Bool = false) throws {
        var args = ["-convert", f, "-output", out.path, "-encoding", "UTF-8"], src = u
        let e = u.pathExtension.lowercased()
        if plain.contains(e) {
            guard let s = text(try Data(contentsOf: u)) else { throw ConvertError("не удалось определить кодировку") }
            src = out.deletingLastPathComponent().appendingPathComponent("source.txt")
            try Data(s.utf8).write(to: src)
            args += ["-format", "txt", "-inputencoding", "UTF-8", "-font", "Helvetica", "-fontsize", "12"]
        } else {
            args += ["-format", e == "htm" ? "html" : e]
            if e.hasPrefix("htm"), !trusted { args.append("-noload") } // чужая страница не должна ничего скачивать
        }
        tool("/usr/bin/textutil", args + [src.path])
        guard FileManager.default.fileExists(atPath: out.path) else { throw ConvertError("файл повреждён, защищён паролем или в другом формате") }
    }
    static func convert(_ u: URL, _ f: OutFormat) throws -> URL {
        let e = u.pathExtension.lowercased(), dir = u.deletingLastPathComponent(), name = u.deletingPathExtension().lastPathComponent
        if e == f.ext { throw ConvertError("уже в формате \(f.title)") }
        let t = try temp()
        defer { try? FileManager.default.removeItem(at: t) }
        let tmp = t.appendingPathComponent("out." + f.ext)
        if f == .pdf { try pdf(u, t).write(to: tmp) } else { try textutil(u, to: f.ext, tmp) }
        let out = Converter.free(dir, name, f.ext)
        try FileManager.default.moveItem(at: tmp, to: out) // moveItem не заменяет существующее
        return out
    }
    static func pdf(_ u: URL) throws -> Data {
        let t = try temp()
        defer { try? FileManager.default.removeItem(at: t) }
        return try pdf(u, t)
    }
    private static func pdf(_ u: URL, _ t: URL) throws -> Data {
        let rtfd = t.appendingPathComponent("page.rtfd")
        // Для Word берём разметку Quick Look: textutil потерял бы картинки
        var sizes: [CGSize?] = []
        if ["doc", "docx"].contains(u.pathExtension.lowercased()), let z = try? word(u, t, rtfd) { sizes = z } else { try textutil(u, to: "rtfd", rtfd) }
        let s = try NSAttributedString(url: rtfd, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
        return try Thread.isMainThread ? print(s, t, sizes) : DispatchQueue.main.sync { try print(s, t, sizes) }
    }
    /// Размеры картинок по порядку из разметки Quick Look: в RTFD они теряются.
    static func pictureSizes(_ h: String) -> [CGSize?] {
        func all(_ p: String, _ s: String) -> [[String]] {
            guard let x = try? NSRegularExpression(pattern: p) else { return [] }
            return x.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
        }
        func number(_ k: String, _ s: String) -> Double? { all("(?:^|[^-\\w])" + k + ": ?([\\d.]+)", s).first.flatMap { Double($0[1]) } }
        var css: [String: CGSize] = [:]
        for m in all("\\.(s\\d+)[.\\w]* \\{([^}]*)\\}", h) {
            if let w = number("width", m[2]), let g = number("height", m[2]), w > 0, g > 0 { css[m[1]] = CGSize(width: w, height: g) }
        }
        return all("<img[^>]*>", h).map { t in
            (all("class=\"([^\"]*)\"", t[0]).first?[1] ?? "").split(separator: " ").compactMap { css[String($0)] }.first
        }
    }
    private static func word(_ u: URL, _ t: URL, _ rtfd: URL) throws -> [CGSize?] {
        let ql = t.appendingPathComponent("ql")
        try FileManager.default.createDirectory(at: ql, withIntermediateDirectories: true)
        tool("/usr/bin/qlmanage", ["-p", "-o", ql.path, u.path], timeout: 40)
        guard let d = try FileManager.default.contentsOfDirectory(at: ql, includingPropertiesForKeys: nil).first else { throw ConvertError("нет разметки") }
        let page = d.appendingPathComponent("Preview.html")
        var h = try String(contentsOf: page, encoding: .utf8)
        // Убираем нарисованный лист: поля и размер задаст PDF
        h = h.replacingOccurrences(of: #"width: [\d.]+; padding-left: [\d.]+; padding-right: [\d.]+; min-height: [\d.]+; padding-top: [\d.]+; padding-bottom: [\d.]+;"#, with: "", options: .regularExpression)
        try h.write(to: page, atomically: true, encoding: .utf8)
        try textutil(page, to: "rtfd", rtfd, trusted: true)
        return pictureSizes(h)
    }
    /// Раскладывает текст по страницам A4. Текст в PDF остаётся текстом.
    private static func print(_ s: NSAttributedString, _ t: URL, _ sizes: [CGSize?]) throws -> Data {
        let out = t.appendingPathComponent("print.pdf")
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: out])
        info.paperSize = NSSize(width: 595, height: 842)
        info.leftMargin = 57; info.rightMargin = 57; info.topMargin = 57; info.bottomMargin = 57
        info.horizontalPagination = .fit; info.verticalPagination = .automatic
        info.isHorizontallyCentered = false; info.isVerticallyCentered = false
        let width: CGFloat = 595 - 114
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 728))
        v.appearance = NSAppearance(named: .aqua)
        v.textContainerInset = .zero; v.textContainer?.lineFragmentPadding = 0
        v.isVerticallyResizable = true; v.isHorizontallyResizable = false
        let m = NSMutableAttributedString(attributedString: s)
        var count = 0, n = 0
        m.enumerateAttribute(.attachment, in: NSRange(location: 0, length: m.length)) { a, _, _ in if a != nil { count += 1 } }
        m.enumerateAttribute(.attachment, in: NSRange(location: 0, length: m.length)) { a, _, _ in
            guard let a = a as? NSTextAttachment else { return }
            var z = a.bounds.size
            if z.width <= 0 { z = a.attachmentCell?.cellSize() ?? .zero }
            if count == sizes.count, let k = sizes[n] { z = k }
            n += 1
            guard z.width > 0 else { return }
            let k = min(1, width / z.width, 700 / z.height) // крупная картинка должна поместиться на лист
            if k < 1 || count == sizes.count {
                if let i = a.image ?? (a.attachmentCell as? NSTextAttachmentCell)?.image { a.attachmentCell = nil; a.image = i }
                a.bounds = NSRect(x: 0, y: 0, width: z.width * k, height: z.height * k)
            }
        }
        v.textStorage?.setAttributedString(m)
        if let c = v.textContainer { v.layoutManager?.ensureLayout(for: c) }
        v.sizeToFit()
        let op = NSPrintOperation(view: v, printInfo: info)
        op.showsPrintPanel = false; op.showsProgressPanel = false
        guard op.run(), let d = try? Data(contentsOf: out), !d.isEmpty else { throw ConvertError("не удалось собрать PDF") }
        return d
    }
    /// Текст из PDF. Если это скан, распознаёт страницы.
    static func pdfText(_ u: URL) throws -> URL {
        let d = try Converter.open(u)
        var parts: [String] = []
        for n in 0..<d.pageCount {
            try autoreleasepool {
                guard let p = d.page(at: n) else { return }
                let s = (p.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                parts.append(s.isEmpty ? Tools.recognize(try Converter.render(p, limit: 3000)) : s)
            }
        }
        let all = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !all.isEmpty else { throw ConvertError("текст не найден") }
        let out = Converter.free(u.deletingLastPathComponent(), u.deletingPathExtension().lastPathComponent, "txt")
        try Data(all.utf8).write(to: out, options: .withoutOverwriting)
        return out
    }
}
