import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum OutFormat: String, CaseIterable, Identifiable {
    case jpeg, png, heic, tiff, pdf, docx, rtf, odt, html, txt
    static let images: [OutFormat] = [.jpeg, .png, .heic, .tiff]
    static let docs: [OutFormat] = [.docx, .rtf, .odt, .html, .txt]
    var id: String { rawValue }
    var title: String { self == .jpeg ? "JPEG" : rawValue.uppercased() }
    var ext: String { self == .jpeg ? "jpg" : rawValue }
    var type: UTType { [.png: UTType.png, .heic: .heic, .tiff: .tiff, .pdf: .pdf][self] ?? .jpeg }
    var lossy: Bool { self == .jpeg || self == .heic || self == .pdf }
}
struct ConvertError: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// Оригиналы только читаются. Готовый файл никогда не заменяет существующий.
enum Converter {
    static func isPDF(_ u: URL) -> Bool { type(u)?.conforms(to: .pdf) == true }
    static func supported(_ u: URL) -> Bool { isPDF(u) || isImage(u) || Documents.isDoc(u) }
    static func isImage(_ u: URL) -> Bool { type(u).map { $0.conforms(to: .image) } ?? false }
    private static func type(_ u: URL) -> UTType? {
        (try? u.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: u.pathExtension)
    }
    static func free(_ dir: URL, _ name: String, _ ext: String) -> URL {
        func u(_ n: String) -> URL { dir.appendingPathComponent(ext.isEmpty ? n : "\(n).\(ext)") }
        var r = u(name), i = 2
        while FileManager.default.fileExists(atPath: r.path) { r = u("\(name) \(i)"); i += 1 }
        return r
    }
    /// Картинка с учётом поворота из EXIF, при необходимости уменьшенная.
    static func load(_ u: URL, limit: Int?) throws -> CGImage {
        guard let s = CGImageSourceCreateWithURL(u as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { throw ConvertError("не удалось открыть картинку") }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                  kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), limit ?? .max)]
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { throw ConvertError("не удалось прочитать картинку") }
        return i
    }
    private static func flatten(_ i: CGImage) throws -> CGImage {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(i.alphaInfo) { return i }
        let cs = i.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConvertError("не хватило памяти") }
        let r = CGRect(x: 0, y: 0, width: i.width, height: i.height)
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r); c.draw(i, in: r)
        guard let o = c.makeImage() else { throw ConvertError("не хватило памяти") }
        return o
    }
    static func encode(_ i: CGImage, _ f: OutFormat, _ q: Double) throws -> Data {
        let d = NSMutableData()
        guard let t = CGImageDestinationCreateWithData(d, f.type.identifier as CFString, 1, nil) else { throw ConvertError("формат \(f.title) не поддерживается") }
        CGImageDestinationAddImage(t, f == .jpeg ? try flatten(i) : i, f.lossy ? [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary : nil)
        guard CGImageDestinationFinalize(t) else { throw ConvertError("не удалось сохранить в \(f.title)") }
        return d as Data
    }
    static func open(_ u: URL) throws -> PDFDocument {
        guard let d = PDFDocument(url: u) else { throw ConvertError("не удалось открыть PDF") }
        if d.isLocked { throw ConvertError("PDF защищён паролем") }
        return d
    }
    static func render(_ p: PDFPage, limit: Int?) throws -> CGImage {
        let b = p.bounds(for: .cropBox), turned = p.rotation % 180 != 0
        let size = turned ? CGSize(width: b.height, height: b.width) : b.size
        let long = max(size.width, size.height)
        guard long > 0 else { throw ConvertError("пустая страница") }
        let k = min(200 / 72, CGFloat(min(limit ?? 8000, 8000)) / long)
        guard let c = CGContext(data: nil, width: max(1, Int((size.width * k).rounded())), height: max(1, Int((size.height * k).rounded())), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ConvertError("не хватило памяти") }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.interpolationQuality = .high
        c.scaleBy(x: k, y: k)
        p.draw(with: .cropBox, to: c)
        guard let i = c.makeImage() else { throw ConvertError("не хватило памяти") }
        return i
    }
    private static func page(_ i: CGImage, _ q: Double) throws -> PDFDocument {
        // Через JPEG: иначе фотография легла бы в PDF без сжатия
        let j = try encode(i, .jpeg, q)
        guard let pr = CGDataProvider(data: j as CFData), let img = CGImage(jpegDataProviderSource: pr, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw ConvertError("не удалось создать страницу") }
        let k = 842 / CGFloat(max(i.width, i.height)) // длинная сторона как у A4
        var box = CGRect(x: 0, y: 0, width: CGFloat(i.width) * k, height: CGFloat(i.height) * k)
        let d = NSMutableData()
        guard let cons = CGDataConsumer(data: d), let c = CGContext(consumer: cons, mediaBox: &box, nil) else { throw ConvertError("не удалось создать страницу") }
        c.beginPDFPage(nil); c.draw(img, in: box); c.endPDFPage(); c.closePDF()
        guard let p = PDFDocument(data: d as Data), p.pageCount == 1 else { throw ConvertError("не удалось создать страницу") }
        return p
    }
    private static func made(_ d: Data) throws -> PDFDocument {
        guard let p = PDFDocument(data: d), p.pageCount > 0 else { throw ConvertError("не удалось собрать PDF") }
        return p
    }
    /// Любой файл в любой формат, кроме объединения.
    static func one(_ u: URL, _ f: OutFormat, limit: Int?, quality: Double) throws -> URL {
        if Documents.isDoc(u) {
            if OutFormat.images.contains(f) { throw ConvertError("документ нельзя сохранить картинкой, сначала сделайте PDF") }
            return try Documents.convert(u, f)
        }
        if isPDF(u) {
            if f == .pdf { throw ConvertError("уже PDF") }
            if f == .txt { return try Documents.pdfText(u) }
        }
        if f == .pdf { return try toPDF([u], limit: limit, quality: quality) }
        guard OutFormat.images.contains(f) else { throw ConvertError("в \(f.title) можно преобразовать только документ") }
        return try toImages(u, f, limit: limit, quality: quality)
    }
    /// Один файл в картинку или в набор картинок (многостраничный PDF: в отдельную папку).
    static func toImages(_ u: URL, _ f: OutFormat, limit: Int?, quality: Double) throws -> URL {
        let dir = u.deletingLastPathComponent(), name = u.deletingPathExtension().lastPathComponent
        guard isPDF(u) else {
            let out = free(dir, name, f.ext)
            try encode(try load(u, limit: limit), f, quality).write(to: out, options: .withoutOverwriting)
            return out
        }
        let d = try open(u)
        guard d.pageCount > 0 else { throw ConvertError("в PDF нет страниц") }
        if d.pageCount == 1 {
            let out = free(dir, name, f.ext)
            try encode(try render(d.page(at: 0)!, limit: limit), f, quality).write(to: out, options: .withoutOverwriting)
            return out
        }
        let folder = free(dir, name + " (страницы)", "")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let digits = String(d.pageCount).count
        for n in 0..<d.pageCount {
            try autoreleasepool {
                guard let p = d.page(at: n) else { return }
                let no = String(format: "%0\(digits)d", n + 1)
                try encode(try render(p, limit: limit), f, quality).write(to: folder.appendingPathComponent("\(no).\(f.ext)"), options: .withoutOverwriting)
            }
        }
        return folder
    }
    /// Все файлы по порядку в один PDF.
    static func toPDF(_ list: [URL], limit: Int?, quality: Double, step: (Int) -> Void = { _ in }) throws -> URL {
        let out = PDFDocument()
        var keep: [PDFDocument] = [] // страницы ссылаются на свои документы до записи
        for (n, u) in list.enumerated() {
            step(n)
            do {
                try autoreleasepool {
                    // Документ нельзя отпускать до записи: иначе его страницы окажутся пустыми
                    let d = isPDF(u) ? try open(u) : Documents.isDoc(u) ? try made(Documents.pdf(u)) : try page(try load(u, limit: limit), quality)
                    keep.append(d)
                    for i in 0..<d.pageCount { if let p = d.page(at: i)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) } }
                }
            } catch { throw ConvertError("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        guard out.pageCount > 0, let first = list.first, let data = withExtendedLifetime(keep, { out.dataRepresentation() }) else { throw ConvertError("не удалось собрать PDF") }
        let name = list.count == 1 ? first.deletingPathExtension().lastPathComponent : "Объединённый"
        let dest = free(first.deletingLastPathComponent(), name, "pdf")
        try data.write(to: dest, options: .withoutOverwriting)
        return dest
    }
}

final class ConvertModel: ObservableObject {
    @Published var files: [URL] = []
    @Published var format = OutFormat.jpeg
    @Published var limit = 0
    @Published var quality = 0.85
    @Published var busy = false
    @Published var progress = 0.0
    @Published var done: [URL] = []
    @Published var errors: [String] = []
    @Published var notes: [String] = []
    @Published var merge = true
    /// Форматы, в которые можно перевести хотя бы один из добавленных файлов.
    var formats: [OutFormat] {
        if files.isEmpty { return OutFormat.allCases }
        let doc = files.contains(where: Documents.isDoc), pdf = files.contains(where: Converter.isPDF), img = files.contains(where: Converter.isImage)
        return (img || pdf ? OutFormat.images : []) + [.pdf] + (doc ? OutFormat.docs : pdf ? [.txt] : [])
    }
    var merging: Bool { format == .pdf && merge && files.count > 1 }

    func add(_ u: [URL]) {
        done = []; errors = []; notes = []
        let fresh = files.isEmpty
        let good = u.filter { Converter.supported($0) && !files.contains($0) }
        let bad = u.filter { !Converter.supported($0) }
        files += good
        if fresh { merge = !files.contains(where: Documents.isDoc) }
        if !formats.contains(format) { format = fresh || format != .pdf ? (files.contains(where: Documents.isDoc) ? .pdf : formats[0]) : format }
        errors = bad.map { "\($0.lastPathComponent): пока не поддерживается" }
    }
    func choose() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.allowedContentTypes = [.image, .pdf, .rtf, .rtfd, .html, .plainText] + ["docx", "doc", "odt", "md"].compactMap { UTType(filenameExtension: $0) }
        if p.runModal() == .OK { add(p.urls) }
    }
    func run() {
        guard !busy, !files.isEmpty else { return }
        let list = files, f = format, l = limit == 0 ? nil : limit, q = quality, join = merging
        busy = true; progress = 0; done = []; errors = []
        notes = f != .pdf && f != .txt ? list.filter(Documents.hasPictures).map { "\($0.lastPathComponent): картинки не перенеслись, их сохраняет только PDF" } : []
        DispatchQueue.global(qos: .userInitiated).async {
            var ok: [URL] = [], bad: [String] = []
            func tell(_ n: Int) { DispatchQueue.main.async { self.progress = Double(n) / Double(list.count) } }
            if join {
                do { ok.append(try Converter.toPDF(list, limit: l, quality: q, step: tell)) } catch { bad.append(error.localizedDescription) }
            } else {
                for (n, u) in list.enumerated() {
                    tell(n)
                    autoreleasepool {
                        do { ok.append(try Converter.one(u, f, limit: l, quality: q)) }
                        catch { bad.append("\(u.lastPathComponent): \(error.localizedDescription)") }
                    }
                }
            }
            DispatchQueue.main.async {
                self.busy = false; self.done = ok; self.errors = bad
                if bad.isEmpty { self.files.removeAll { list.contains($0) } } // добавленные за это время остаются
            }
        }
    }
}

enum ConvertWindow {
    private static var win: NSWindow?
    private static let model = ConvertModel()
    static func open(_ files: [URL] = []) {
        if !files.isEmpty { model.add(files) }
        if win == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 540), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Конвертер"
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.contentView = NSHostingView(rootView: ConvertView(m: model))
            w.center()
            win = w
        }
        NSApp.activate(ignoringOtherApps: true)
        win?.makeKeyAndOrderFront(nil)
    }
}

struct ConvertView: View {
    @ObservedObject var m: ConvertModel
    @State private var over = false
    private var pictures: Bool { m.files.isEmpty ? OutFormat.images.contains(m.format) : (OutFormat.images + [.pdf]).contains(m.format) && m.files.contains { Converter.isImage($0) || (Converter.isPDF($0) && m.format != .pdf) } }
    private var hint: String {
        if m.merging { return "Порядок страниц меняется перетаскиванием в списке." }
        if pictures { return "Результат появится рядом с оригиналом. Место съёмки и другие данные о фото не переносятся." }
        return "Результат появится рядом с оригиналом. Сложное оформление, колонтитулы и сноски могут измениться."
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                if m.files.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.doc").font(.system(size: 38)).foregroundColor(.secondary)
                        Text("Перетащите сюда картинки, PDF или документы")
                        Button("Выбрать файлы…") { m.choose() }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(m.files, id: \.self) { u in
                            HStack {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 20, height: 20)
                                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { m.files.removeAll { $0 == u } } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                            }
                        }.onMove { m.files.move(fromOffsets: $0, toOffset: $1) }
                    }.scrollContentBackground(.hidden)
                }
            }
            .frame(height: 230)
            .background(RoundedRectangle(cornerRadius: 10).fill(over ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(over ? Color.accentColor : .secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
            .dropDestination(for: URL.self) { u, _ in m.add(u.filter(\.isFileURL)); return true } isTargeted: { over = $0 }
            if !m.files.isEmpty {
                HStack { Button("Добавить…") { m.choose() }; Button("Убрать все") { m.files = [] }; Spacer(); Text("Файлов: \(m.files.count)").foregroundColor(.secondary) }
            }
            Picker("Во что", selection: $m.format) { ForEach(m.formats) { Text($0.title).tag($0) } }
            if m.format == .pdf && m.files.count > 1 { Toggle("Объединить всё в один PDF", isOn: $m.merge) }
            Group {
            if pictures { Picker("Размер", selection: $m.limit) {
                Text("Как в оригинале").tag(0); Text("До 2560 точек").tag(2560); Text("До 1600 точек").tag(1600); Text("До 1080 точек").tag(1080)
            } }
            if pictures && m.format.lossy {
                HStack { Text("Качество"); Slider(value: $m.quality, in: 0.3...1); Text("\(Int(m.quality * 100)) %").monospacedDigit().frame(width: 48, alignment: .trailing) }
            }
            }
            Text(hint)
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Group {
            if !m.notes.isEmpty && !m.busy { Text(m.notes.prefix(3).joined(separator: "\n")).font(.caption).foregroundColor(.orange) }
            if !m.errors.isEmpty { Text(m.errors.prefix(4).joined(separator: "\n")).font(.caption).foregroundColor(.red).textSelection(.enabled) }
            }
            HStack {
                if m.busy { ProgressView(value: m.progress).frame(width: 150) }
                else if !m.done.isEmpty {
                    Label("Готово: \(m.done.count)", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                    Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting(m.done) }
                }
                Spacer()
                Button(m.merging ? "Объединить" : "Преобразовать") { m.run() }
                    .keyboardShortcut(.defaultAction).disabled(m.files.isEmpty || m.busy)
            }
        }
        .disabled(m.busy).padding(16).frame(width: 440, height: 540)
    }
}

/// Проверка документов: свои файлы плюс, если передан, настоящий DOCX с картинкой.
func documentTest(_ sample: String?, _ check: (String, Bool, String) -> Void) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("pult-" + UUID().uuidString)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    do {
        let cp = dir.appendingPathComponent("письмо.txt")
        let body = "Привет, мир. Это старый файл.\n" + (1...150).map { "Строка \($0)" }.joined(separator: "\n")
        try body.data(using: .windowsCP1251)!.write(to: cp)
        for f in OutFormat.docs where f != .txt {
            let u = try Converter.one(cp, f, limit: nil, quality: 1)
            let back = try Converter.one(u, .txt, limit: nil, quality: 1)
            let s = try String(contentsOf: back, encoding: .utf8)
            check("документы: TXT, \(f.title) и обратно", s.contains("Привет, мир") && s.contains("Строка 150"), "")
        }
        let p = try Converter.one(cp, .pdf, limit: nil, quality: 1), d = PDFDocument(url: p)
        let first = d?.page(at: 0)?.bounds(for: .mediaBox).size
        check("документы: текст в PDF по страницам", (d?.pageCount ?? 0) >= 3 && d?.string?.contains("Привет, мир") == true && d?.string?.contains("Строка 150") == true && abs((first?.width ?? 0) - 595) < 1 && abs((first?.height ?? 0) - 842) < 1, "страниц: \(d?.pageCount ?? 0), лист \(first ?? .zero), начало: \((d?.string ?? "").prefix(30).debugDescription), есть 150: \(d?.string?.contains("Строка 150") == true)")
        if sample != nil { try? fm.removeItem(atPath: sample! + ".txt.pdf"); try fm.copyItem(atPath: p.path, toPath: sample! + ".txt.pdf") }
        let t = try Converter.one(p, .txt, limit: nil, quality: 1)
        check("документы: PDF в текст", try String(contentsOf: t, encoding: .utf8).contains("Строка 77"), "")
        // Скан: та же страница картинкой
        let img = try Converter.render(d!.page(at: 0)!, limit: 2400), png = dir.appendingPathComponent("скан.png")
        try Converter.encode(img, .png, 1).write(to: png)
        let scan = try Converter.one(png, .pdf, limit: nil, quality: 0.9), st = try Converter.one(scan, .txt, limit: nil, quality: 1)
        check("документы: скан распознан", try String(contentsOf: st, encoding: .utf8).contains("Привет"), "")
        check("документы: KOI8", Documents.text(Data([0xF0, 0xD2, 0xC9, 0xD7, 0xC5, 0xD4])) == "Привет", "")
        let bad = dir.appendingPathComponent("битый.docx"); try Data("нет".utf8).write(to: bad)
        var n = 0
        for f in [OutFormat.pdf, .txt] { do { _ = try Converter.one(bad, f, limit: nil, quality: 1) } catch { n += 1 } }
        check("документы: битый файл", n == 2 && !fm.fileExists(atPath: dir.appendingPathComponent("битый.pdf").path), "")
        let mix = try Converter.toPDF([cp, png], limit: nil, quality: 0.9)
        check("документы: объединение с картинкой", PDFDocument(url: mix)?.pageCount == (d?.pageCount ?? 0) + 1, "")
        check("документы: размеры картинок", Documents.pictureSizes(".s3.s3.s3 {width:150; height:75;}<img src=\"a\" class=\"s3\"><img src=\"b\">") == [CGSize(width: 150, height: 75), nil], "")
        if let s = sample {
            let w = dir.appendingPathComponent("договор.docx"); try fm.copyItem(atPath: s, toPath: w.path)
            let u = try Converter.one(w, .pdf, limit: nil, quality: 1), pd = PDFDocument(url: u)!
            let i = NSBitmapImageRep(cgImage: try Converter.render(pd.page(at: 0)!, limit: nil))
            var red = 0
            for x in stride(from: 0, to: i.pixelsWide, by: 8) { for y in stride(from: 0, to: i.pixelsHigh, by: 8) {
                if let c = i.colorAt(x: x, y: y), c.redComponent > 0.8, c.greenComponent < 0.35, c.blueComponent < 0.35 { red += 1 } } }
            check("документы: Word в PDF с картинкой", (500...850).contains(red) && pd.string?.contains("Договор аренды") == true && pd.string?.contains("Ячейка Б") == true && Documents.hasPictures(w), "красных точек \(red)")
            try? fm.removeItem(atPath: s + ".pdf"); try fm.copyItem(atPath: u.path, toPath: s + ".pdf")
        }
    } catch { check("документы", false, error.localizedDescription) }
}

/// Проверка на настоящих файлах во временной папке.
func convertTest(_ check: (String, Bool, String) -> Void) {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("pult-" + UUID().uuidString)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    func size(_ u: URL) -> (Int, Int) { (try? Converter.load(u, limit: nil)).map { ($0.width, $0.height) } ?? (0, 0) }
    /// Цвет точки, начало сверху слева
    func px(_ i: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let c = NSBitmapImageRep(cgImage: i).colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
        return c.map { [Int($0.redComponent * 255), Int($0.greenComponent * 255), Int($0.blueComponent * 255)] } ?? []
    }
    func isRed(_ c: [Int]) -> Bool { c.count == 3 && c[0] > 200 && c[1] < 80 && c[2] < 80 }
    func isWhite(_ c: [Int]) -> Bool { c.count == 3 && c.allSatisfy { $0 > 240 } }
    do {
        // 400×200: слева красное, справа прозрачное
        let c = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        let png = dir.appendingPathComponent("фото.png")
        try Converter.encode(c.makeImage()!, .png, 1).write(to: png)
        let before = try Data(contentsOf: png)
        for f in [OutFormat.jpeg, .heic, .tiff] {
            let u = try Converter.toImages(png, f, limit: nil, quality: 0.9), s = size(u)
            check("конвертер: PNG в \(f.title)", s == (400, 200) && u.pathExtension == f.ext, "")
        }
        let jpg = dir.appendingPathComponent("фото.jpg"), ji = try Converter.load(jpg, limit: nil)
        check("конвертер: прозрачное стало белым", isRed(px(ji, 50, 100)) && isWhite(px(ji, 350, 100)), "")
        let again = try Converter.toImages(png, .jpeg, limit: 100, quality: 0.9)
        check("конвертер: не заменяет и уменьшает", again.lastPathComponent == "фото 2.jpg" && size(again) == (100, 50), again.lastPathComponent)
        // Повёрнутое фото с телефона
        let rot = dir.appendingPathComponent("rot.jpg"), d = CGImageDestinationCreateWithURL(rot as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ji, [kCGImagePropertyOrientation: 6] as CFDictionary); CGImageDestinationFinalize(d)
        check("конвертер: поворот фото", size(try Converter.toImages(rot, .png, limit: nil, quality: 1)) == (200, 400), "")
        let one = try Converter.toPDF([png], limit: nil, quality: 0.9)
        check("конвертер: картинка в PDF", PDFDocument(url: one)?.pageCount == 1 && one.lastPathComponent == "фото.pdf", "")
        let all = try Converter.toPDF([png, one, rot], limit: nil, quality: 0.9)
        check("конвертер: объединение", PDFDocument(url: all)?.pageCount == 3 && all.lastPathComponent == "Объединённый.pdf", "")
        let folder = try Converter.toImages(all, .png, limit: nil, quality: 1)
        let pages = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        let p1 = try Converter.load(folder.appendingPathComponent("1.png"), limit: nil), p3 = size(folder.appendingPathComponent("3.png"))
        check("конвертер: PDF в картинки", pages == ["1.png", "2.png", "3.png"] && p1.width > 2300 && isRed(px(p1, 100, 500)) && isWhite(px(p1, p1.width - 100, 500)) && p3.1 > p3.0, "\(p1.width)×\(p1.height)")
        // Страница с поворотом 90° по часовой: красное было слева, станет сверху
        let doc = PDFDocument(url: one)!; doc.page(at: 0)!.rotation = 90
        let r = try Converter.render(doc.page(at: 0)!, limit: 400)
        check("конвертер: повёрнутая страница", r.width == 200 && r.height == 400 && isRed(px(r, 100, 50)) && isWhite(px(r, 100, 350)), "\(px(r, 100, 50)) \(px(r, 100, 350))")
        let lock = dir.appendingPathComponent("lock.pdf")
        PDFDocument(url: one)!.write(to: lock, withOptions: [.userPasswordOption: "test", .ownerPasswordOption: "test"])
        var msg = ""
        do { _ = try Converter.toImages(lock, .png, limit: nil, quality: 1) } catch { msg = error.localizedDescription }
        check("конвертер: PDF с паролем", msg == "PDF защищён паролем", msg)
        let fake = dir.appendingPathComponent("битый.png"); try Data("нет".utf8).write(to: fake)
        var broke = false
        do { _ = try Converter.toImages(fake, .jpeg, limit: nil, quality: 1) } catch { broke = true }
        check("конвертер: битый файл", broke && !fm.fileExists(atPath: dir.appendingPathComponent("битый.jpg").path), "")
        check("конвертер: оригинал не изменился", try Data(contentsOf: png) == before, "")
    } catch { check("конвертер", false, error.localizedDescription) }
}
