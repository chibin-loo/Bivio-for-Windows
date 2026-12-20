import CPDFium
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Everything pdf2tex reads from a PDF: glyphs, vector paths, images, links, outline and metadata,
/// in page coordinates (points, origin at the bottom left of the crop box). PDFium does the parsing
/// (fonts, encodings, content streams, forms); CoreGraphics reads the Info dictionary and XMP, or
/// PDFObjects where there is no CoreGraphics.

struct RGBA: Hashable, Codable {
    var r: UInt8, g: UInt8, b: UInt8, a: UInt8
    static let black = RGBA(r: 0, g: 0, b: 0, a: 255)
    static let white = RGBA(r: 255, g: 255, b: 255, a: 255)
    var isBlack: Bool { r < 8 && g < 8 && b < 8 }
    var isWhite: Bool { r > 248 && g > 248 && b > 248 }
    var isGray: Bool { abs(Int(r) - Int(g)) < 6 && abs(Int(g) - Int(b)) < 6 }
    var luminance: Double { (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) / 255 }
    func distance(_ o: RGBA) -> Int { abs(Int(r) - Int(o.r)) + abs(Int(g) - Int(o.g)) + abs(Int(b) - Int(o.b)) }
}

/// A font as the PDF names it (subset prefix removed) with PDFium's descriptor information.
struct FontFace: Hashable {
    var name: String          // e.g. CMBX10, LMRoman10-Italic, NimbusRomNo9L-Regu
    var flags: Int32          // PDF font descriptor flags
    var weight: Int32         // 100…900, or -1
    var italicAngle: Int32
}

struct Glyph {
    var text: String          // the Unicode text of the glyph (ligatures still joined)
    var font: Int             // index into PDFSource.fonts
    var size: Double          // font size in points, after the text matrix
    var x: Double, y: Double  // origin: x at the left of the glyph, y on the baseline
    var box: Box              // tight ink box
    var advance: Double       // right end of the glyph's advance (loose box)
    var color: RGBA
    var angle: Double         // radians, 0 for horizontal text
    var invisible: Bool       // render mode 3 (OCR layers)
    var spaceBefore: Bool     // PDFium saw a word break before this glyph
    var order: Int            // content-stream order on the page
    var piece = false         // part of a taller delimiter built from pieces
    var forceSpaceBefore = false  // explicit OCR word boundaries, even if boxes touch
}

enum SegmentKind { case move, line, curve, close }

struct PathSegment {
    var kind: SegmentKind
    var p: Point              // end point
    var c1 = Point(0, 0), c2 = Point(0, 0)   // control points of a curve
}

struct VectorPath {
    var segments: [PathSegment]
    var fill: RGBA?           // nil: not filled
    var stroke: RGBA?         // nil: not stroked
    var lineWidth: Double
    var evenOdd: Bool
    var dash: [Double]
    var dashPhase: Double
    var lineCap: Int32
    var lineJoin: Int32
    var bounds: Box
    var order: Int
}

struct PageImage {
    var rect: Box             // where it is drawn on the page
    var rotated: Bool
    var pixelWidth: Int, pixelHeight: Int
    var data: Data            // lossless PNG of decoded pixels, including masks and Decode transforms
    var fileExtension: String // "jpg" or "png"
    var hash: String          // of the decoded pixels, to recognise repeats
    var order: Int
}

struct LinkArea {
    var rect: Box
    var uri: String?
    var destPage: Int?
    var destY: Double?
    var hasBorder: Bool
}

struct OutlineItem {
    var title: String
    var level: Int
    var page: Int?
    var y: Double?
}

struct SourcePage {
    var index: Int
    var width: Double, height: Double
    var glyphs: [Glyph] = []
    var paths: [VectorPath] = []
    var images: [PageImage] = []
    var links: [LinkArea] = []
    var shadings = 0
    var referenceScans: [PageImage] = []
}

enum PDFSourceError: Error, CustomStringConvertible {
    case cannotOpen(String, Int)
    var description: String {
        switch self {
        case .cannotOpen(let path, let code):
            let why = [1: "unknown error", 2: "file not found or unreadable", 3: "not a PDF or damaged",
                       4: "password protected", 5: "unsupported security handler", 6: "page error"][code] ?? "error \(code)"
            return "Can't open \(path): \(why)"
        }
    }
}

final class PDFSource {
    static let libraryReady: Bool = {
        var config = FPDF_LIBRARY_CONFIG()
        config.version = 2
        FPDF_InitLibraryWithConfig(&config)
        return true
    }()

    let url: URL
    let doc: FPDF_DOCUMENT
    private(set) var fonts: [FontFace] = []
    private var fontIndex: [FontFace: Int] = [:]
    let pageCount: Int
    private(set) var ocrPages = Set<Int>()
    private lazy var ocrData: [PDFOCRPage] = {
        guard let path = ProcessInfo.processInfo.environment["BIVIO_PDF_OCR_FILE"],
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= PDFOCRPage.maxEncodedBytes,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let pages = try? JSONDecoder().decode([PDFOCRPage].self, from: data) else { return [] }
        return pages
    }()

    init(url: URL) throws {
        _ = PDFSource.libraryReady
        self.url = url
        #if canImport(CoreGraphics)
        guard let d = FPDF_LoadDocument(url.path, nil) else {
            throw PDFSourceError.cannotOpen(url.path, Int(FPDF_GetLastError()))
        }
        #else
        // From memory, so any file name works; PDFium reads from it until the document is closed.
        guard let data = try? Data(contentsOf: url) else { throw PDFSourceError.cannotOpen(url.path, 2) }
        contents = UnsafeMutableRawBufferPointer.allocate(byteCount: max(1, data.count), alignment: 16)
        contents.initializeMemory(as: UInt8.self, repeating: 0)
        data.copyBytes(to: contents)
        guard let d = FPDF_LoadMemDocument64(contents.baseAddress, data.count, nil) else {
            let code = Int(FPDF_GetLastError())
            contents.deallocate()
            throw PDFSourceError.cannotOpen(url.path, code)
        }
        #endif
        doc = d
        pageCount = Int(FPDF_GetPageCount(d))
    }

    #if canImport(CoreGraphics)
    deinit { FPDF_CloseDocument(doc) }
    #else
    private let contents: UnsafeMutableRawBufferPointer
    private lazy var objects = PDFObjects(UnsafeRawBufferPointer(contents))
    deinit {
        FPDF_CloseDocument(doc)
        contents.deallocate()
    }
    #endif

    // MARK: Metadata

    #if canImport(CoreGraphics)
    /// The Info dictionary, every key (not only the standard ones), as text.
    lazy var info: [String: String] = {
        var out: [String: String] = [:]
        guard let cg = CGPDFDocument(url as CFURL), let dict = cg.info else { return out }
        CGPDFDictionaryApplyBlock(dict, { key, object, _ in
            let k = String(cString: key)
            if let s = PDFSource.text(of: object) { out[k] = s }
            return true
        }, nil)
        return out
    }()

    /// The document's XMP packet, if it has one.
    lazy var xmp: String? = {
        guard let cg = CGPDFDocument(url as CFURL), let catalog = cg.catalog else { return nil }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let s = stream else { return nil }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(s, &format) as Data? else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }()

    private static func text(of object: CGPDFObjectRef, depth: Int = 0) -> String? {
        guard depth < 8 else { return nil }
        switch CGPDFObjectGetType(object) {
        case .string:
            var s: CGPDFStringRef?
            guard CGPDFObjectGetValue(object, .string, &s), let str = s,
                  let cf = CGPDFStringCopyTextString(str) else { return nil }
            return cf as String
        case .name:
            var n: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .name, &n), let name = n else { return nil }
            return String(cString: name)
        case .integer:
            var i: CGPDFInteger = 0
            return CGPDFObjectGetValue(object, .integer, &i) ? String(i) : nil
        case .real:
            var r: CGPDFReal = 0
            return CGPDFObjectGetValue(object, .real, &r) ? String(Double(r)) : nil
        case .boolean:
            var b: CGPDFBoolean = 0
            return CGPDFObjectGetValue(object, .boolean, &b) ? (b != 0 ? "true" : "false") : nil
        case .array:
            var arr: CGPDFArrayRef?
            guard CGPDFObjectGetValue(object, .array, &arr), let a = arr else { return nil }
            var parts: [String] = []
            for i in 0..<min(256, CGPDFArrayGetCount(a)) {
                var o: CGPDFObjectRef?
                if CGPDFArrayGetObject(a, i, &o), let obj = o, let t = text(of: obj, depth: depth + 1) { parts.append(t) }
            }
            return parts.joined(separator: ", ")
        default:
            return nil
        }
    }

    /// Fonts (by name, without subset prefix) that carry a ToUnicode map: their text can be trusted
    /// as it is; the others may report bare character codes.
    lazy var fontsWithToUnicode: Set<String> = {
        var out = Set<String>()
        guard let cg = CGPDFDocument(url as CFURL) else { return out }
        var seenForms = 0
        func scan(_ resources: CGPDFDictionaryRef, depth: Int) {
            var fonts: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let f = fonts {
                CGPDFDictionaryApplyBlock(f, { _, object, _ in
                    var fd: CGPDFDictionaryRef?
                    guard CGPDFObjectGetValue(object, .dictionary, &fd), let font = fd else { return true }
                    var name: UnsafePointer<CChar>?
                    var stream: CGPDFStreamRef?
                    if CGPDFDictionaryGetName(font, "BaseFont", &name), let n = name, CGPDFDictionaryGetStream(font, "ToUnicode", &stream) {
                        out.insert(PDFSource.stripSubset(String(cString: n)))
                    }
                    return true
                }, nil)
            }
            guard depth < 4 else { return }
            var xobjects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xs = xobjects {
                CGPDFDictionaryApplyBlock(xs, { _, object, _ in
                    var st: CGPDFStreamRef?
                    guard seenForms < 400, CGPDFObjectGetValue(object, .stream, &st), let s = st, let d = CGPDFStreamGetDictionary(s) else { return true }
                    var res: CGPDFDictionaryRef?
                    if CGPDFDictionaryGetDictionary(d, "Resources", &res), let r = res { seenForms += 1; scan(r, depth: depth + 1) }
                    return true
                }, nil)
            }
        }
        for i in 1...max(1, cg.numberOfPages) {
            guard let page = cg.page(at: i), let dict = page.dictionary else { continue }
            var res: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dict, "Resources", &res), let r = res { scan(r, depth: 0) }
        }
        return out
    }()
    #else
    /// The Info dictionary, every key (not only the standard ones), as text.
    lazy var info: [String: String] = {
        var out = objects.encrypted ? [:] : objects.info
        // What PDFium read, for a damaged or encrypted file.
        for key in ["Title", "Author", "Subject", "Keywords", "Creator", "Producer", "BivioPackages", "Packages"] where out[key] == nil {
            let length = FPDF_GetMetaText(doc, key, nil, 0)
            guard length > 2, length < 1 << 20 else { continue }
            var units = [UInt16](repeating: 0, count: Int(length) / 2 + 1)
            _ = FPDF_GetMetaText(doc, key, &units, length)
            out[key] = String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
        }
        return out
    }()

    /// The document's XMP packet, if it has one.
    lazy var xmp: String? = objects.encrypted ? nil : objects.xmp

    /// Fonts (by name, without subset prefix) that carry a ToUnicode map: their text can be trusted
    /// as it is; the others may report bare character codes. When the file's fonts can't be read,
    /// all of them: DocumentLayout withdraws its trust from math fonts whose text looks like codes.
    lazy var fontsWithToUnicode: Set<String> = {
        guard let found = objects.fonts() else { return Set(fonts.map { $0.name }) }
        return Set(found.filter { $0.value }.map { PDFSource.stripSubset($0.key) })
    }()
    #endif

    lazy var outline: [OutlineItem] = {
        var items: [OutlineItem] = []
        var seen = Set<OpaquePointer>()
        func walk(_ parent: FPDF_BOOKMARK?, _ level: Int) {
            var child = FPDFBookmark_GetFirstChild(doc, parent)
            while let b = child, !seen.contains(b), items.count < 5000 {
                seen.insert(b)
                let len = FPDFBookmark_GetTitle(b, nil, 0)
                var buf = [UInt16](repeating: 0, count: Int(len) / 2 + 1)
                _ = FPDFBookmark_GetTitle(b, &buf, len)
                let title = String(decoding: buf.prefix { $0 != 0 }, as: UTF16.self)
                var page: Int?, y: Double?
                var dest = FPDFBookmark_GetDest(doc, b)
                if dest == nil, let action = FPDFBookmark_GetAction(b), FPDFAction_GetType(action) == CUnsignedLong(PDFACTION_GOTO) {
                    dest = FPDFAction_GetDest(doc, action)
                }
                if let d = dest {
                    let p = FPDFDest_GetDestPageIndex(doc, d)
                    if p >= 0 { page = Int(p) }
                    var hx: FPDF_BOOL = 0, hy: FPDF_BOOL = 0, hz: FPDF_BOOL = 0
                    var fx: FS_FLOAT = 0, fy: FS_FLOAT = 0, fz: FS_FLOAT = 0
                    if FPDFDest_GetLocationInPage(d, &hx, &hy, &hz, &fx, &fy, &fz) != 0, hy != 0 { y = Double(fy) }
                }
                items.append(OutlineItem(title: title, level: level, page: page, y: y))
                walk(b, level + 1)
                child = FPDFBookmark_GetNextSibling(doc, b)
            }
        }
        walk(nil, 0)
        return items
    }()

    // MARK: Pages

    #if !canImport(CoreGraphics)
    /// A page's text as PDFium gives it, without pdf2tex's own layout.
    func plainText(_ index: Int) -> String {
        guard let page = FPDF_LoadPage(doc, Int32(index)) else { return "" }
        defer { FPDF_ClosePage(page) }
        guard let text = FPDFText_LoadPage(page) else { return "" }
        defer { FPDFText_ClosePage(text) }
        let count = FPDFText_CountChars(text)
        guard count > 0 else { return "" }
        var units = [UInt16](repeating: 0, count: Int(count) * 2 + 2)
        let written = Int(FPDFText_GetText(text, 0, count, &units))
        return String(decoding: units.prefix(max(0, written - 1)), as: UTF16.self)
    }
    #endif

    private func fontID(_ face: FontFace) -> Int {
        if let i = fontIndex[face] { return i }
        fonts.append(face)
        fontIndex[face] = fonts.count - 1
        return fonts.count - 1
    }

    /// Reads one page. `withImages` decodes and re-encodes image pixels (slower).
    func page(_ index: Int, withImages: Bool = true) -> SourcePage {
        guard let page = FPDF_LoadPage(doc, Int32(index)) else {
            return SourcePage(index: index, width: 612, height: 792)
        }
        defer { FPDF_ClosePage(page) }
        var l: Float = 0, b: Float = 0, r: Float = 0, t: Float = 0
        var origin = Point(0, 0)
        var width = Double(FPDF_GetPageWidthF(page)), height = Double(FPDF_GetPageHeightF(page))
        if FPDFPage_GetCropBox(page, &l, &b, &r, &t) != 0 || FPDFPage_GetMediaBox(page, &l, &b, &r, &t) != 0 {
            origin = Point(Double(min(l, r)), Double(min(b, t)))
            if FPDFPage_GetRotation(page) % 2 == 0 {
                width = Double(abs(r - l)); height = Double(abs(t - b))
            }
        }
        var out = SourcePage(index: index, width: width, height: height)
        pageIndex = index
        let shift = Matrix(a: 1, b: 0, c: 0, d: 1, e: -origin.x, f: -origin.y)
        readGlyphs(page, shift: shift, into: &out)
        var order = 0
        let count = FPDFPage_CountObjects(page)
        for i in 0..<count {
            if let obj = FPDFPage_GetObject(page, i) {
                readObject(obj, page: page, parent: shift, depth: 0, withImages: withImages, order: &order, into: &out)
            }
        }
        readLinks(page, shift: shift, into: &out)
        if out.glyphs.isEmpty, let recognized = ocrData.first(where: { $0.index == index }) {
            for line in recognized.lines {
                guard line.text.count <= 8192, [line.x, line.y, line.width, line.height].allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }), line.height > 0, line.width > 0 else { continue }
                let font = fontID(FontFace(name: line.bold == true ? "Helvetica-Bold" : "Helvetica", flags: 0, weight: line.bold == true ? 700 : 400, italicAngle: 0))
                let estimated = line.fontSize ?? (line.height * out.height / 0.8)
                let size = estimated.isFinite ? min(144, max(4, estimated)) : 12
                let normalizedBaseline = line.baseline.flatMap { $0.isFinite && $0 >= 0 && $0 <= 1 ? $0 : nil } ?? (line.y + line.height * 0.18)
                let baseline = normalizedBaseline * out.height
                let words = line.words ?? [PDFOCRWord(text: line.text, x: line.x, width: line.width)]
                for (wordIndex, word) in words.enumerated() {
                    guard word.x.isFinite, word.width.isFinite, word.x >= 0, word.x <= 1, word.width > 0, word.width <= 1, !word.text.isEmpty, word.text.count <= 8192 else { continue }
                    let chars = Array(word.text)
                    var space = wordIndex > 0
                    for (column, char) in chars.enumerated() {
                        if char.isWhitespace { space = true; continue }
                        let left = (word.x + word.width * Double(column) / Double(chars.count)) * out.width
                        let right = (word.x + word.width * Double(column + 1) / Double(chars.count)) * out.width
                        let box = Box(minX: left, minY: line.y * out.height, maxX: right, maxY: (line.y + line.height) * out.height)
                        out.glyphs.append(Glyph(text: String(char), font: font, size: size, x: left, y: baseline, box: box, advance: right, color: .black, angle: 0, invisible: false, spaceBefore: space, order: out.glyphs.count, forceSpaceBefore: space))
                        space = false
                    }
                }
            }
            if !out.glyphs.isEmpty {
                ocrPages.insert(index)
                out.referenceScans = out.images.filter { $0.rect.area >= out.width * out.height * 0.65 }
                out.images.removeAll { $0.rect.area >= out.width * out.height * 0.65 }
            }
        }
        return out
    }

    private func readGlyphs(_ page: FPDF_PAGE, shift: Matrix, into out: inout SourcePage) {
        guard let tp = FPDFText_LoadPage(page) else { return }
        defer { FPDFText_ClosePage(tp) }
        let n = FPDFText_CountChars(tp)
        var nameBuf = [CChar](repeating: 0, count: 512)
        var pendingSpace = false
        var faceCache: [OpaquePointer: (Int, Bool)] = [:]
        var pendingHigh: UInt32 = 0
        for i in 0..<n {
            let code = FPDFText_GetUnicode(tp, i)
            if FPDFText_IsGenerated(tp, i) == 1 {
                if code == 0x20 || code == 0x0D || code == 0x0A { pendingSpace = true }
                continue
            }
            if code == 0x0D || code == 0x0A { pendingSpace = true; continue }
            // PDFium reports a hyphen at the end of a line as 0x02 (a math font may also use code 2).
            let isHyphen = FPDFText_IsHyphen(tp, i) == 1
            let maybeHyphen = code == 0x02
            if code == 0xFFFE || code == 0xFFFF { continue }
            // Surrogate pairs come as two chars.
            var scalarValue = code
            if code >= 0xD800 && code < 0xDC00 { pendingHigh = code; continue }
            if code >= 0xDC00 && code < 0xE000 {
                guard pendingHigh != 0 else { continue }
                scalarValue = 0x10000 + ((pendingHigh - 0xD800) << 10) + (code - 0xDC00)
                pendingHigh = 0
            }
            if isHyphen { scalarValue = 0x2D }
            guard let scalar = Unicode.Scalar(scalarValue) else { continue }
            if scalar == " " || scalar == "\u{A0}" || scalarValue < 0x20 {
                // TeX's math fonts put real symbols at these codes (a big parenthesis at 0x20 in cmex):
                // keep the ones that leave ink, drop real spaces.
                var l0 = 0.0, r0 = 0.0, b0 = 0.0, t0 = 0.0
                FPDFText_GetCharBox(tp, i, &l0, &r0, &b0, &t0)
                if r0 - l0 < 0.3 || t0 - b0 < 0.3 { pendingSpace = true; continue }
            }
            var fontID = 0, invisible = false
            if let obj = FPDFText_GetTextObject(tp, i) {
                if let cached = faceCache[obj] {
                    (fontID, invisible) = cached
                } else {
                    var face = FontFace(name: "Unknown", flags: 0, weight: -1, italicAngle: 0)
                    if let f = FPDFTextObj_GetFont(obj) {
                        let len = FPDFFont_GetBaseFontName(f, &nameBuf, nameBuf.count)
                        if len > 0 { face.name = PDFSource.stripSubset(String(cString: nameBuf)) }
                        face.flags = FPDFFont_GetFlags(f)
                        face.weight = FPDFFont_GetWeight(f)
                        var angle: Int32 = 0
                        if FPDFFont_GetItalicAngle(f, &angle) != 0 { face.italicAngle = angle }
                        if face.name == "Unknown" {
                            let fl = FPDFFont_GetFamilyName(f, &nameBuf, nameBuf.count)
                            if fl > 0 { face.name = String(cString: nameBuf) }
                        }
                    }
                    fontID = self.fontID(face)
                    invisible = FPDFTextObj_GetTextRenderMode(obj) == FPDF_TEXTRENDERMODE_INVISIBLE
                    faceCache[obj] = (fontID, invisible)
                }
            }
            var text = String(Character(scalar))
            if maybeHyphen && !isHyphen {
                let name = fonts.indices.contains(fontID) ? fonts[fontID].name.uppercased() : ""
                if !(name.hasPrefix("CMEX") || name.contains("MATH") || name.contains("EXTENSION") || name.hasPrefix("TXEX") || name.hasPrefix("PXEX")) {
                    text = "-"
                }
            }
            var ox = 0.0, oy = 0.0
            FPDFText_GetCharOrigin(tp, i, &ox, &oy)
            var cl = 0.0, cr = 0.0, cb = 0.0, ct = 0.0
            FPDFText_GetCharBox(tp, i, &cl, &cr, &cb, &ct)
            var loose = FS_RECTF()
            FPDFText_GetLooseCharBox(tp, i, &loose)
            var r: UInt32 = 0, g: UInt32 = 0, bl: UInt32 = 0, a: UInt32 = 255
            FPDFText_GetFillColor(tp, i, &r, &g, &bl, &a)
            let o = shift.apply(Point(ox, oy))
            var box = Box(points: [shift.apply(Point(cl, cb)), shift.apply(Point(cr, ct))])
            if box.width == 0 && box.height == 0 { box = Box(minX: o.x, minY: o.y, maxX: o.x, maxY: o.y) }
            let looseRight = shift.apply(Point(Double(max(loose.left, loose.right)), 0)).x
            let size = FPDFText_GetFontSize(tp, i)
            out.glyphs.append(Glyph(
                text: text, font: fontID, size: size > 0 ? size : 10,
                x: o.x, y: o.y, box: box, advance: max(looseRight, box.maxX),
                color: RGBA(r: UInt8(r & 255), g: UInt8(g & 255), b: UInt8(bl & 255), a: UInt8(a & 255)),
                angle: Double(FPDFText_GetCharAngle(tp, i)), invisible: invisible,
                spaceBefore: pendingSpace, order: out.glyphs.count))
            pendingSpace = false
        }
    }

    static func stripSubset(_ name: String) -> String {
        // "ABCDEF+CMR10" → "CMR10"
        if let plus = name.firstIndex(of: "+"), name.distance(from: name.startIndex, to: plus) == 6,
           name[..<plus].allSatisfy({ $0.isUppercase }) {
            return String(name[name.index(after: plus)...])
        }
        return name
    }

    private func matrix(of obj: FPDF_PAGEOBJECT) -> Matrix {
        var m = FS_MATRIX()
        guard FPDFPageObj_GetMatrix(obj, &m) != 0 else { return .identity }
        return Matrix(a: Double(m.a), b: Double(m.b), c: Double(m.c), d: Double(m.d), e: Double(m.e), f: Double(m.f))
    }

    private func readObject(_ obj: FPDF_PAGEOBJECT, page: FPDF_PAGE, parent: Matrix, depth: Int,
                            withImages: Bool, order: inout Int, into out: inout SourcePage) {
        order += 1
        switch FPDFPageObj_GetType(obj) {
        case FPDF_PAGEOBJ_PATH:
            if let p = readPath(obj, parent: parent, order: order) { out.paths.append(p) }
        case FPDF_PAGEOBJ_IMAGE:
            if let img = readImage(obj, page: page, parent: parent, withPixels: withImages, order: order) { out.images.append(img) }
        case FPDF_PAGEOBJ_FORM:
            guard depth < 12 else { return }
            let m = matrix(of: obj).then(parent)
            let n = FPDFFormObj_CountObjects(obj)
            for i in 0..<max(0, n) {
                if let child = FPDFFormObj_GetObject(obj, CUnsignedLong(i)) {
                    readObject(child, page: page, parent: m, depth: depth + 1, withImages: withImages, order: &order, into: &out)
                }
            }
        case FPDF_PAGEOBJ_SHADING:
            out.shadings += 1
        default:
            break
        }
    }

    private func color(_ get: (UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> FPDF_BOOL) -> RGBA? {
        var r: UInt32 = 0, g: UInt32 = 0, b: UInt32 = 0, a: UInt32 = 255
        guard get(&r, &g, &b, &a) != 0 else { return nil }
        return RGBA(r: UInt8(r & 255), g: UInt8(g & 255), b: UInt8(b & 255), a: UInt8(a & 255))
    }

    private func readPath(_ obj: FPDF_PAGEOBJECT, parent: Matrix, order: Int) -> VectorPath? {
        let m = matrix(of: obj).then(parent)
        var fillMode: Int32 = 0
        var stroke: FPDF_BOOL = 0
        FPDFPath_GetDrawMode(obj, &fillMode, &stroke)
        if fillMode == FPDF_FILLMODE_NONE && stroke == 0 { return nil }   // a clipping path
        let n = FPDFPath_CountSegments(obj)
        guard n > 0 else { return nil }
        var segs: [PathSegment] = []
        segs.reserveCapacity(Int(n))
        var bounds = Box.empty
        var i: Int32 = 0
        while i < n {
            guard let s = FPDFPath_GetPathSegment(obj, i) else { i += 1; continue }
            var x: Float = 0, y: Float = 0
            FPDFPathSegment_GetPoint(s, &x, &y)
            let p = m.apply(Point(Double(x), Double(y)))
            let type = FPDFPathSegment_GetType(s)
            let closes = FPDFPathSegment_GetClose(s) != 0
            if type == FPDF_SEGMENT_BEZIERTO, i + 2 < n,
               let s2 = FPDFPath_GetPathSegment(obj, i + 1), let s3 = FPDFPath_GetPathSegment(obj, i + 2) {
                var x2: Float = 0, y2: Float = 0, x3: Float = 0, y3: Float = 0
                FPDFPathSegment_GetPoint(s2, &x2, &y2)
                FPDFPathSegment_GetPoint(s3, &x3, &y3)
                let c2 = m.apply(Point(Double(x2), Double(y2))), end = m.apply(Point(Double(x3), Double(y3)))
                segs.append(PathSegment(kind: .curve, p: end, c1: p, c2: c2))
                bounds.add(p); bounds.add(c2); bounds.add(end)
                if FPDFPathSegment_GetClose(s3) != 0 { segs.append(PathSegment(kind: .close, p: end)) }
                i += 3
                continue
            }
            segs.append(PathSegment(kind: type == FPDF_SEGMENT_MOVETO ? .move : .line, p: p))
            bounds.add(p)
            if closes { segs.append(PathSegment(kind: .close, p: p)) }
            i += 1
        }
        var width: Float = 1
        FPDFPageObj_GetStrokeWidth(obj, &width)
        var dash: [Double] = []
        let dc = FPDFPageObj_GetDashCount(obj)
        if dc > 0 {
            var arr = [Float](repeating: 0, count: Int(dc))
            if FPDFPageObj_GetDashArray(obj, &arr, Int(dc)) != 0 { dash = arr.map { Double($0) * m.scale } }
        }
        let fill = fillMode != FPDF_FILLMODE_NONE ? color { FPDFPageObj_GetFillColor(obj, $0, $1, $2, $3) } ?? .black : nil
        let strokeColor = stroke != 0 ? color { FPDFPageObj_GetStrokeColor(obj, $0, $1, $2, $3) } ?? .black : nil
        if let f = fill, f.a == 0, strokeColor == nil || strokeColor!.a == 0 { return nil }   // invisible
        var phase: Float = 0
        FPDFPageObj_GetDashPhase(obj, &phase)
        return VectorPath(segments: segs, fill: fill, stroke: strokeColor,
                          lineWidth: Double(width) * m.scale, evenOdd: fillMode == FPDF_FILLMODE_ALTERNATE,
                          dash: dash, dashPhase: Double(phase),
                          lineCap: FPDFPageObj_GetLineCap(obj), lineJoin: FPDFPageObj_GetLineJoin(obj),
                          bounds: bounds, order: order)
    }

    private var pageIndex = 0

    private func readImage(_ obj: FPDF_PAGEOBJECT, page: FPDF_PAGE, parent: Matrix, withPixels: Bool, order: Int) -> PageImage? {
        let m = matrix(of: obj).then(parent)
        let corners = [Point(0, 0), Point(1, 0), Point(0, 1), Point(1, 1)].map { m.apply($0) }
        let rect = Box(points: corners)
        let rotated = abs(m.b) > 1e-6 || abs(m.c) > 1e-6
        var pw: UInt32 = 0, ph: UInt32 = 0
        FPDFImageObj_GetImagePixelSize(obj, &pw, &ph)
        guard pw > 0, ph > 0, pw <= 16000, ph <= 16000, UInt64(pw) * UInt64(ph) <= 40_000_000 else { return nil }
        guard withPixels else {
            return PageImage(rect: rect, rotated: rotated, pixelWidth: Int(pw), pixelHeight: Int(ph),
                             data: Data(), fileExtension: "png", hash: "", order: order)
        }
        // Render this image object at its native pixel resolution so PDFium applies its own
        // mask, decode array and colour space. Matching masks by dimensions confuses distinct
        // images of the same size. Changing this in-memory matrix never changes the input file.
        var originalMatrix = FS_MATRIX()
        guard FPDFPageObj_GetMatrix(obj, &originalMatrix) != 0 else { return nil }
        var nativeMatrix = FS_MATRIX(a: Float(pw), b: 0, c: 0, d: Float(ph), e: 0, f: 0)
        guard FPDFPageObj_SetMatrix(obj, &nativeMatrix) != 0 else { return nil }
        let rendered = FPDFImageObj_GetRenderedBitmap(doc, page, obj)
        _ = FPDFPageObj_SetMatrix(obj, &originalMatrix)
        guard let bitmap = rendered else { return nil }
        defer { FPDFBitmap_Destroy(bitmap) }
        guard let pixels = PDFSource.cgImage(bitmap) else { return nil }
        let hash = PDFSource.pixelHash(pixels)
        guard let png = PDFSource.png(pixels) else { return nil }
        return PageImage(rect: rect, rotated: rotated, pixelWidth: pixels.width, pixelHeight: pixels.height,
                         data: png, fileExtension: "png", hash: hash, order: order)
    }

    private func readLinks(_ page: FPDF_PAGE, shift: Matrix, into out: inout SourcePage) {
        var pos: Int32 = 0
        var link: FPDF_LINK?
        var guardCount = 0
        while FPDFLink_Enumerate(page, &pos, &link) != 0, let l = link, guardCount < 10000 {
            guardCount += 1
            var r = FS_RECTF()
            guard FPDFLink_GetAnnotRect(l, &r) != 0 else { continue }
            let rect = Box(points: [shift.apply(Point(Double(r.left), Double(r.bottom))),
                                    shift.apply(Point(Double(r.right), Double(r.top)))])
            var area = LinkArea(rect: rect, uri: nil, destPage: nil, destY: nil, hasBorder: false)
            if let annot = FPDFLink_GetAnnot(page, l) {
                var hr: Float = 0, vr: Float = 0, bw: Float = 0
                if FPDFAnnot_GetBorder(annot, &hr, &vr, &bw) != 0 { area.hasBorder = bw > 0 }
                FPDFPage_CloseAnnot(annot)
            }
            if let action = FPDFLink_GetAction(l), FPDFAction_GetType(action) == CUnsignedLong(PDFACTION_URI) {
                let len = FPDFAction_GetURIPath(doc, action, nil, 0)
                var buf = [CChar](repeating: 0, count: Int(len) + 1)
                _ = FPDFAction_GetURIPath(doc, action, &buf, len)
                area.uri = String(cString: buf)
            }
            var dest = FPDFLink_GetDest(doc, l)
            if dest == nil, let action = FPDFLink_GetAction(l), FPDFAction_GetType(action) == CUnsignedLong(PDFACTION_GOTO) {
                dest = FPDFAction_GetDest(doc, action)
            }
            if let d = dest {
                let p = FPDFDest_GetDestPageIndex(doc, d)
                if p >= 0 { area.destPage = Int(p) }
                var hx: FPDF_BOOL = 0, hy: FPDF_BOOL = 0, hz: FPDF_BOOL = 0
                var fx: FS_FLOAT = 0, fy: FS_FLOAT = 0, fz: FS_FLOAT = 0
                if FPDFDest_GetLocationInPage(d, &hx, &hy, &hz, &fx, &fy, &fz) != 0, hy != 0 { area.destY = Double(fy) }
            }
            out.links.append(area)
        }
    }

    // MARK: Bitmaps

    #if canImport(CoreGraphics)
    /// A PDFium bitmap as a CGImage (copied, so the bitmap can be freed).
    static func cgImage(_ bitmap: FPDF_BITMAP) -> CGImage? {
        let w = Int(FPDFBitmap_GetWidth(bitmap)), h = Int(FPDFBitmap_GetHeight(bitmap))
        let stride = Int(FPDFBitmap_GetStride(bitmap))
        guard w > 0, h > 0, let base = FPDFBitmap_GetBuffer(bitmap) else { return nil }
        let src = base.assumingMemoryBound(to: UInt8.self)
        let format = FPDFBitmap_GetFormat(bitmap)
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        var hasAlpha = false
        for y in 0..<h {
            let row = src + y * stride
            for x in 0..<w {
                let o = (y * w + x) * 4
                switch format {
                case Int32(FPDFBitmap_Gray):
                    let v = row[x]; rgba[o] = v; rgba[o + 1] = v; rgba[o + 2] = v
                case Int32(FPDFBitmap_BGR):
                    rgba[o] = row[x * 3 + 2]; rgba[o + 1] = row[x * 3 + 1]; rgba[o + 2] = row[x * 3]
                case Int32(FPDFBitmap_BGRA), Int32(FPDFBitmap_BGRA_Premul):
                    rgba[o] = row[x * 4 + 2]; rgba[o + 1] = row[x * 4 + 1]; rgba[o + 2] = row[x * 4]; rgba[o + 3] = row[x * 4 + 3]
                    if row[x * 4 + 3] != 255 { hasAlpha = true }
                default:   // BGRx
                    rgba[o] = row[x * 4 + 2]; rgba[o + 1] = row[x * 4 + 1]; rgba[o + 2] = row[x * 4]
                }
            }
        }
        let gray = format == Int32(FPDFBitmap_Gray)
        if gray {
            var g = [UInt8](repeating: 0, count: w * h)
            for i in 0..<(w * h) { g[i] = rgba[i * 4] }
            guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
            return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        let info = hasAlpha ? (format == Int32(FPDFBitmap_BGRA_Premul) ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.last.rawValue) : CGImageAlphaInfo.noneSkipLast.rawValue
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// A coarse fingerprint of an image's pixels: 16×16 grey thumbnail, quantised.
    static func pixelHash(_ image: CGImage) -> String {
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return "" }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
        return px.map { String(format: "%x", $0 >> 4) }.joined() + "-\(image.width)x\(image.height)"
    }
    #else
    /// A PDFium bitmap's pixels (copied, so the bitmap can be freed).
    static func cgImage(_ bitmap: FPDF_BITMAP) -> Pixels? {
        let w = Int(FPDFBitmap_GetWidth(bitmap)), h = Int(FPDFBitmap_GetHeight(bitmap))
        let stride = Int(FPDFBitmap_GetStride(bitmap))
        guard w > 0, h > 0, let base = FPDFBitmap_GetBuffer(bitmap) else { return nil }
        let src = base.assumingMemoryBound(to: UInt8.self)
        let format = FPDFBitmap_GetFormat(bitmap)
        if format == Int32(FPDFBitmap_Gray) {
            var grey = [UInt8](repeating: 0, count: w * h)
            for y in 0..<h { for x in 0..<w { grey[y * w + x] = src[y * stride + x] } }
            return Pixels(width: w, height: h, channels: 1, bytes: grey)
        }
        let size = format == Int32(FPDFBitmap_BGR) ? 3 : 4
        let premultiplied = format == Int32(FPDFBitmap_BGRA_Premul)
        var hasAlpha = false
        if premultiplied || format == Int32(FPDFBitmap_BGRA) {
            for y in 0..<h where !hasAlpha { for x in 0..<w where src[y * stride + x * 4 + 3] != 255 { hasAlpha = true; break } }
        }
        let channels = hasAlpha ? 4 : 3
        var out = [UInt8](repeating: 255, count: w * h * channels)
        for y in 0..<h {
            let row = src + y * stride
            for x in 0..<w {
                let p = row + x * size, o = (y * w + x) * channels
                var r = Int(p[2]), g = Int(p[1]), b = Int(p[0])
                if hasAlpha {
                    let a = Int(p[3])
                    out[o + 3] = UInt8(a)
                    if premultiplied && a > 0 && a < 255 { r = min(255, (r * 255 + a / 2) / a); g = min(255, (g * 255 + a / 2) / a); b = min(255, (b * 255 + a / 2) / a) }
                }
                out[o] = UInt8(r); out[o + 1] = UInt8(g); out[o + 2] = UInt8(b)
            }
        }
        return Pixels(width: w, height: h, channels: channels, bytes: out)
    }

    static func png(_ image: Pixels) -> Data? { image.png() }

    /// A coarse fingerprint of an image's pixels: 16×16 grey thumbnail, quantised.
    static func pixelHash(_ image: Pixels) -> String {
        let n = 16, w = image.width, h = image.height, c = image.channels
        var out = ""
        for j in 0..<n {
            for i in 0..<n {
                let x0 = i * w / n, y0 = j * h / n
                let x1 = max(x0 + 1, (i + 1) * w / n), y1 = max(y0 + 1, (j + 1) * h / n)
                var sum = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let o = (y * w + x) * c
                        sum += c == 1 ? Int(image.bytes[o]) * 1000 : Int(image.bytes[o]) * 299 + Int(image.bytes[o + 1]) * 587 + Int(image.bytes[o + 2]) * 114
                    }
                }
                out += String(sum / (1000 * (x1 - x0) * (y1 - y0)) >> 4, radix: 16)
            }
        }
        return out + "-\(w)x\(h)"
    }
    #endif

    /// Renders a page to 8-bit grey pixels at `dpi` (white background, no annotations).
    func renderGray(_ index: Int, dpi: Double) -> (width: Int, height: Int, pixels: [UInt8])? {
        guard let page = FPDF_LoadPage(doc, Int32(index)) else { return nil }
        defer { FPDF_ClosePage(page) }
        let w = max(1, Int((Double(FPDF_GetPageWidthF(page)) * dpi / 72).rounded()))
        let h = max(1, Int((Double(FPDF_GetPageHeightF(page)) * dpi / 72).rounded()))
        guard let bmp = FPDFBitmap_Create(Int32(w), Int32(h), 0) else { return nil }
        defer { FPDFBitmap_Destroy(bmp) }
        FPDFBitmap_FillRect(bmp, 0, 0, Int32(w), Int32(h), 0xFFFFFFFF)
        FPDF_RenderPageBitmap(bmp, page, 0, 0, Int32(w), Int32(h), 0, 0)
        let stride = Int(FPDFBitmap_GetStride(bmp))
        guard let base = FPDFBitmap_GetBuffer(bmp) else { return nil }
        let src = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            let row = src + y * stride
            for x in 0..<w {
                let b = Int(row[x * 4]), g = Int(row[x * 4 + 1]), r = Int(row[x * 4 + 2])
                out[y * w + x] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
            }
        }
        return (w, h, out)
    }

    /// Renders a page as a PNG (for reports).
    func renderPNG(_ index: Int, dpi: Double) -> Data? {
        #if canImport(CoreGraphics)
        guard let g = renderGray(index, dpi: dpi),
              let provider = CGDataProvider(data: Data(g.pixels) as CFData),
              let img = CGImage(width: g.width, height: g.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: g.width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return PDFSource.png(img)
        #else
        guard let g = renderGray(index, dpi: dpi) else { return nil }
        return Pixels(width: g.width, height: g.height, channels: 1, bytes: g.pixels).png()
        #endif
    }
}
