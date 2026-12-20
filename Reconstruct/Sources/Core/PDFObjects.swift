#if !canImport(CoreGraphics)
import CMiniz
import Foundation

/// The few things pdf2tex needs from a PDF's own objects that PDFium's public API doesn't give: every
/// key of the Info dictionary, the XMP packet, and which fonts carry a ToUnicode map. On macOS
/// CoreGraphics reads them (PDFSource.swift); this is the reader for other systems.
///
/// It finds objects by scanning the file for "N G obj" rather than by the cross-reference table, so a
/// damaged table doesn't matter; when an object is defined twice the later definition wins, as in an
/// incrementally updated file. The input is untrusted: every read is bounds-checked, and nesting,
/// inflated sizes and the number of objects visited are limited.

indirect enum PDFObject {
    case null
    case bool(Bool)
    case int(Int)
    case real(Double)
    case string([UInt8])
    case name(String)
    case array([PDFObject])
    case dictionary([String: PDFObject])
    /// A stream's dictionary and where its data starts in the file.
    case stream([String: PDFObject], Int)
    case reference(Int)
}

/// Bytes that can be read at any index: 0 outside them.
final class PDFBytes {
    let base: UnsafePointer<UInt8>
    let count: Int
    private let owned: UnsafeMutablePointer<UInt8>?

    /// The caller keeps the memory for as long as this is used.
    init(borrowing buffer: UnsafeRawBufferPointer) {
        count = buffer.count
        if let start = buffer.baseAddress {
            base = start.assumingMemoryBound(to: UInt8.self)
            owned = nil
        } else {
            let empty = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            empty.initialize(to: 0)
            base = UnsafePointer(empty)
            owned = empty
        }
    }

    init(copying bytes: [UInt8]) {
        let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, bytes.count))
        memory.initialize(to: 0)
        bytes.withUnsafeBufferPointer { if let b = $0.baseAddress { memory.update(from: b, count: $0.count) } }
        base = UnsafePointer(memory)
        owned = memory
        count = bytes.count
    }

    deinit { owned?.deallocate() }

    subscript(_ i: Int) -> UInt8 { i >= 0 && i < count ? base[i] : 0 }

    func has(_ word: String, at i: Int) -> Bool {
        var k = i
        for c in word.utf8 {
            guard k >= 0, k < count, base[k] == c else { return false }
            k += 1
        }
        return true
    }
}

/// Reads one object at a time from PDFBytes.
struct PDFParser {
    let bytes: PDFBytes
    var position: Int

    static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 || c == 0x0C || c == 0 }
    static func isDelimiter(_ c: UInt8) -> Bool {
        switch c {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "["), UInt8(ascii: "]"),
             UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "/"), UInt8(ascii: "%"): return true
        default: return false
        }
    }
    static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }

    mutating func skipSpace() {
        while position < bytes.count {
            let c = bytes[position]
            if PDFParser.isSpace(c) {
                position += 1
            } else if c == UInt8(ascii: "%") {
                while position < bytes.count, bytes[position] != 0x0A, bytes[position] != 0x0D { position += 1 }
            } else {
                return
            }
        }
    }

    mutating func value(depth: Int = 0) -> PDFObject? {
        guard depth < 32 else { return nil }
        skipSpace()
        guard position < bytes.count else { return nil }
        let c = bytes[position]
        switch c {
        case UInt8(ascii: "/"):
            return .name(name())
        case UInt8(ascii: "("):
            return .string(literalString())
        case UInt8(ascii: "<"):
            return bytes[position + 1] == UInt8(ascii: "<") ? dictionary(depth: depth) : .string(hexString())
        case UInt8(ascii: "["):
            position += 1
            var items: [PDFObject] = []
            while true {
                skipSpace()
                guard position < bytes.count else { return nil }
                if bytes[position] == UInt8(ascii: "]") { position += 1; return .array(items) }
                guard let item = value(depth: depth + 1) else { return nil }
                items.append(item)
            }
        case UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "."), 0x30...0x39:
            return number()
        default:
            for (word, object) in [("true", PDFObject.bool(true)), ("false", .bool(false)), ("null", .null)] where bytes.has(word, at: position) {
                position += word.utf8.count
                return object
            }
            return nil
        }
    }

    private mutating func dictionary(depth: Int) -> PDFObject? {
        position += 2
        var entries: [String: PDFObject] = [:]
        while true {
            skipSpace()
            guard position < bytes.count else { return nil }
            if bytes[position] == UInt8(ascii: ">") {
                position += bytes[position + 1] == UInt8(ascii: ">") ? 2 : 1
                return .dictionary(entries)
            }
            guard bytes[position] == UInt8(ascii: "/") else { return nil }
            let key = name()
            guard let item = value(depth: depth + 1) else { return nil }
            entries[key] = item
        }
    }

    private mutating func name() -> String {
        position += 1
        var out: [UInt8] = []
        while position < bytes.count {
            let c = bytes[position]
            if PDFParser.isSpace(c) || PDFParser.isDelimiter(c) { break }
            if c == UInt8(ascii: "#"), let h = PDFParser.hexValue(bytes[position + 1]), let l = PDFParser.hexValue(bytes[position + 2]) {
                out.append(h << 4 | l)
                position += 3
            } else {
                out.append(c)
                position += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private mutating func number() -> PDFObject? {
        let start = position
        var real = false
        while position < bytes.count, position - start < 40 {
            let c = bytes[position]
            if c == UInt8(ascii: ".") { real = true } else if !(PDFParser.isDigit(c) || (position == start && (c == UInt8(ascii: "+") || c == UInt8(ascii: "-")))) { break }
            position += 1
        }
        let text = String(decoding: (start..<position).map { bytes[$0] }, as: UTF8.self)
        guard position > start else { return nil }
        if real { return .real(Double(text) ?? 0) }
        guard let n = Int(text) else { return position - start > 1 ? .real(Double(text) ?? 0) : nil }
        // "12 0 R" is a reference; "12 0" are two numbers.
        var ahead = self
        ahead.skipSpace()
        let generation = ahead.position
        while PDFParser.isDigit(ahead.bytes[ahead.position]), ahead.position - generation < 6 { ahead.position += 1 }
        if n >= 0, ahead.position > generation {
            ahead.skipSpace()
            let after = bytes[ahead.position + 1]
            if bytes[ahead.position] == UInt8(ascii: "R"), PDFParser.isSpace(after) || PDFParser.isDelimiter(after) {
                position = ahead.position + 1
                return .reference(n)
            }
        }
        return .int(n)
    }

    private mutating func hexString() -> [UInt8] {
        position += 1
        var out: [UInt8] = [], high: UInt8?
        while position < bytes.count {
            let c = bytes[position]
            position += 1
            if c == UInt8(ascii: ">") { break }
            guard let v = PDFParser.hexValue(c) else { continue }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        if let h = high { out.append(h << 4) }
        return out
    }

    private mutating func literalString() -> [UInt8] {
        position += 1
        var out: [UInt8] = [], open = 1
        while position < bytes.count {
            let c = bytes[position]
            position += 1
            switch c {
            case UInt8(ascii: "("): open += 1; out.append(c)
            case UInt8(ascii: ")"):
                open -= 1
                if open == 0 { return out }
                out.append(c)
            case UInt8(ascii: "\\"):
                let e = bytes[position]
                position += 1
                switch e {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case 0x0D: if bytes[position] == 0x0A { position += 1 }   // the string goes on in the next line
                case 0x0A: break
                case 0x30...0x37:
                    var v = Int(e - 0x30)
                    for _ in 0..<2 where bytes[position] >= 0x30 && bytes[position] <= 0x37 { v = v * 8 + Int(bytes[position] - 0x30); position += 1 }
                    out.append(UInt8(truncatingIfNeeded: v))
                default: out.append(e)
                }
            default: out.append(c)
            }
        }
        return out
    }
}

final class PDFObjects {
    private enum Place { case file(Int), packed(PDFBytes, Int) }

    private let file: PDFBytes
    /// Where each object is, and how far into the file that definition stands.
    private var places: [Int: (order: Int, place: Place)] = [:]
    private var cache: [Int: PDFObject] = [:]
    private var root: PDFObject?
    private var information: PDFObject?
    /// Strings and streams can't be read here when the file is encrypted.
    private(set) var encrypted = false

    private static let maxObjects = 4_000_000
    private static let maxInflated = 64 << 20
    private static let maxInflatedInAll = 512 << 20

    init(_ contents: UnsafeRawBufferPointer) {
        file = PDFBytes(borrowing: contents)
        var packs: [Int] = [], trailers: [(order: Int, isObject: Bool)] = []
        scan(packs: &packs, trailers: &trailers)
        for t in trailers {
            var dictionary: [String: PDFObject]?
            if t.isObject {
                if case .stream(let d, _)? = read(.file(t.order)) { dictionary = d }
            } else {
                var parser = PDFParser(bytes: file, position: t.order)
                if case .dictionary(let d)? = parser.value() { dictionary = d }
            }
            guard let d = dictionary else { continue }
            if let r = d["Root"] { root = r }
            if let i = d["Info"] { information = i }
            if let e = d["Encrypt"], !isNull(e) { encrypted = true }
        }
        guard !encrypted else { return }
        var inflated = 0
        for offset in packs {
            guard inflated < PDFObjects.maxInflatedInAll, case .stream(let d, let start)? = read(.file(offset)),
                  case .name("ObjStm")? = d["Type"], case .int(let n)? = d["N"], case .int(let first)? = d["First"],
                  n > 0, n <= 1_000_000, first >= 0, let data = streamData(d, start), first <= data.count else { continue }
            inflated += data.count
            let contents = PDFBytes(copying: data)
            var header = PDFParser(bytes: contents, position: 0)
            for _ in 0..<n {
                guard case .int(let number)? = header.value(), case .int(let at)? = header.value(), at >= 0, at < contents.count else { break }
                if let known = places[number], known.order > offset { continue }
                places[number] = (offset, .packed(contents, first + at))
            }
        }
    }

    /// One pass over the file: object starts, object streams, and trailers.
    private func scan(packs: inout [Int], trailers: inout [(order: Int, isObject: Bool)]) {
        let p = file.base, n = file.count
        var current: Int?
        var i = 0
        while i < n {
            switch p[i] {
            case UInt8(ascii: "o") where i + 2 < n && p[i + 1] == UInt8(ascii: "b") && p[i + 2] == UInt8(ascii: "j"):
                if places.count < PDFObjects.maxObjects, let number = objectNumber(before: i) {
                    places[number] = (i + 3, .file(i + 3))
                    current = i + 3
                }
                i += 3
            case UInt8(ascii: "/") where i + 4 < n && (p[i + 1] == UInt8(ascii: "O") || p[i + 1] == UInt8(ascii: "X")):
                if let c = current, i - c < 4096 {
                    if file.has("/ObjStm", at: i), packs.last != c { packs.append(c) }
                    if file.has("/XRef", at: i), trailers.last?.order != c { trailers.append((c, true)) }
                }
                i += 1
            case UInt8(ascii: "t") where file.has("trailer", at: i):
                trailers.append((i + 7, false))
                i += 7
            default:
                i += 1
            }
        }
    }

    /// The N of "N G " before the "obj" at `i`.
    private func objectNumber(before i: Int) -> Int? {
        var k = i - 1
        func spaces() -> Bool { let from = k; while k >= 0, i - k < 64, PDFParser.isSpace(file[k]) { k -= 1 }; return k < from }
        func digits() -> Int? {
            var value = 0, scale = 1, count = 0
            while k >= 0, count < 10, PDFParser.isDigit(file[k]) { value += Int(file[k] - 0x30) * scale; scale *= 10; count += 1; k -= 1 }
            return count > 0 ? value : nil
        }
        guard spaces(), digits() != nil, spaces() else { return nil }
        return digits()
    }

    private func read(_ place: Place) -> PDFObject? {
        switch place {
        case .packed(let contents, let offset):
            var parser = PDFParser(bytes: contents, position: offset)
            return parser.value()
        case .file(let offset):
            var parser = PDFParser(bytes: file, position: offset)
            guard let object = parser.value() else { return nil }
            guard case .dictionary(let d) = object else { return object }
            parser.skipSpace()
            guard file.has("stream", at: parser.position) else { return object }
            var start = parser.position + 6
            if file[start] == 0x0D { start += 1 }
            if file[start] == 0x0A { start += 1 }
            return .stream(d, start)
        }
    }

    /// The object behind any references.
    func resolve(_ object: PDFObject?) -> PDFObject? {
        var object = object
        for _ in 0..<16 {
            guard case .reference(let number)? = object else { return object }
            if let known = cache[number] { object = known; continue }
            guard let place = places[number]?.place, let found = read(place) else { return nil }
            cache[number] = found
            object = found
        }
        return nil
    }

    private func isNull(_ object: PDFObject) -> Bool { if case .null = object { return true }; return false }

    private func entries(_ object: PDFObject?) -> [String: PDFObject]? {
        switch resolve(object) {
        case .dictionary(let d)?: return d
        case .stream(let d, _)?: return d
        default: return nil
        }
    }

    /// A stream's data, decompressed; nil for filters other than plain Flate.
    private func streamData(_ d: [String: PDFObject], _ start: Int) -> [UInt8]? {
        var end: Int?
        if case .int(let length)? = resolve(d["Length"]), length >= 0, length <= file.count - start {
            var k = start + length
            while k < start + length + 4, PDFParser.isSpace(file[k]) { k += 1 }
            if file.has("endstream", at: k) { end = start + length }
        }
        if end == nil {
            var k = start
            while k < file.count { if file[k] == UInt8(ascii: "e"), file.has("endstream", at: k) { end = k; break }; k += 1 }
        }
        guard let stop = end, stop >= start, stop <= file.count else { return nil }
        var filters: [PDFObject] = []
        switch resolve(d["Filter"]) {
        case .array(let list)?: filters = list
        case .name(let n)?: filters = [.name(n)]
        default: break
        }
        if filters.isEmpty {
            guard stop - start <= PDFObjects.maxInflated else { return nil }
            return Array(UnsafeBufferPointer(start: file.base + start, count: stop - start))
        }
        guard filters.count == 1, case .name(let filter)? = resolve(filters[0]), filter == "FlateDecode" || filter == "Fl" else { return nil }
        var parameters = resolve(d["DecodeParms"])
        if case .array(let list)? = parameters { parameters = resolve(list.first) }
        if case .int(let predictor)? = resolve(entries(parameters)?["Predictor"]), predictor > 1 { return nil }
        return PDFObjects.inflate(file.base + start, stop - start, limit: PDFObjects.maxInflated)
    }

    static func inflate(_ input: UnsafePointer<UInt8>, _ count: Int, limit: Int) -> [UInt8]? {
        guard count > 0, count <= Int(UInt32.max) else { return nil }
        var z = mz_stream()
        guard mz_inflateInit(&z) == 0 else { return nil }
        defer { mz_inflateEnd(&z) }
        z.next_in = input
        z.avail_in = UInt32(count)
        var out: [UInt8] = [], chunk = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let (status, produced): (Int32, Int) = chunk.withUnsafeMutableBufferPointer { b in
                z.next_out = b.baseAddress
                z.avail_out = UInt32(b.count)
                let s = mz_inflate(&z, 2 /* MZ_SYNC_FLUSH */)
                return (s, b.count - Int(z.avail_out))
            }
            out.append(contentsOf: chunk[0..<produced])
            guard out.count <= limit else { return nil }
            if status != 0 /* MZ_OK; 1 is the end, less than 0 an error */ || produced == 0 { break }
        }
        return out.isEmpty ? nil : out
    }

    // MARK: What pdf2tex reads

    /// The Info dictionary, every key, as text.
    var info: [String: String] {
        var out: [String: String] = [:]
        for (key, value) in entries(information) ?? [:] { if let t = text(value) { out[key] = t } }
        return out
    }

    private func text(_ object: PDFObject, depth: Int = 0) -> String? {
        guard depth < 8, let object = resolve(object) else { return nil }
        switch object {
        case .string(let s): return PDFObjects.textString(s)
        case .name(let n): return n
        case .int(let i): return String(i)
        case .real(let r): return String(r)
        case .bool(let b): return b ? "true" : "false"
        case .array(let items): return items.prefix(256).compactMap { text($0, depth: depth + 1) }.joined(separator: ", ")
        default: return nil
        }
    }

    /// The document's XMP packet, if it has one.
    var xmp: String? {
        guard let catalog = entries(root), case .stream(let d, let start)? = resolve(catalog["Metadata"]), let data = streamData(d, start) else { return nil }
        return String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1)
    }

    /// The fonts the pages use (BaseFont names), and whether each has a ToUnicode map; nil when the
    /// pages can't be read this way.
    func fonts() -> [String: Bool]? {
        guard !encrypted, let catalog = entries(root), let pages = catalog["Pages"] else { return nil }
        var out: [String: Bool] = [:], seen = Set<Int>(), forms = 0, pageCount = 0

        func scan(_ resources: [String: PDFObject], depth: Int) {
            for font in (entries(resources["Font"]) ?? [:]).values {
                guard let f = entries(font), case .name(let name)? = resolve(f["BaseFont"]) else { continue }
                var mapped = false
                if case .stream? = resolve(f["ToUnicode"]) { mapped = true }
                out[name] = (out[name] ?? false) || mapped
            }
            guard depth < 4 else { return }
            for object in (entries(resources["XObject"]) ?? [:]).values {
                if case .reference(let number) = object { guard seen.insert(number).inserted else { continue } }
                guard forms < 400, case .stream(let d, _)? = resolve(object), let r = entries(d["Resources"]) else { continue }
                forms += 1
                scan(r, depth: depth + 1)
            }
        }
        func walk(_ node: PDFObject, inherited: [String: PDFObject], depth: Int) {
            guard depth < 64, pageCount < 100_000 else { return }
            if case .reference(let number) = node { guard seen.insert(number).inserted else { return } }
            guard let d = entries(node) else { return }
            let resources = entries(d["Resources"]) ?? inherited
            if case .array(let kids)? = resolve(d["Kids"]) {
                for kid in kids { walk(kid, inherited: resources, depth: depth + 1) }
            } else {
                pageCount += 1
                scan(resources, depth: 0)
            }
        }
        walk(pages, inherited: [:], depth: 0)
        return pageCount > 0 ? out : nil
    }

    /// A PDF text string: UTF-16 or UTF-8 after a byte-order mark, else PDFDocEncoding.
    static func textString(_ s: [UInt8]) -> String {
        if s.starts(with: [0xFE, 0xFF]) || s.starts(with: [0xFF, 0xFE]) {
            let big = s[0] == 0xFE
            let units = stride(from: 2, to: s.count - 1, by: 2).map { big ? UInt16(s[$0]) << 8 | UInt16(s[$0 + 1]) : UInt16(s[$0 + 1]) << 8 | UInt16(s[$0]) }
            return String(decoding: units, as: UTF16.self)
        }
        if s.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: s.dropFirst(3), as: UTF8.self) }
        let low = Array("\u{2D8}\u{2C7}\u{2C6}\u{2D9}\u{2DD}\u{2DB}\u{2DA}\u{2DC}".unicodeScalars)   // 0x18…0x1F
        let high = Array("•†‡…—–ƒ⁄‹›−‰„“”‘’‚™\u{FB01}\u{FB02}ŁŒŠŸŽıłœšž".unicodeScalars)                  // 0x80…0x9E
        var out = String.UnicodeScalarView()
        for c in s {
            switch c {
            case 0x18...0x1F: out.append(low[Int(c) - 0x18])
            case 0x80...0x9E: out.append(high[Int(c) - 0x80])
            case 0xA0: out.append("€")
            default: out.append(Unicode.Scalar(c))
            }
        }
        return String(out)
    }
}
#endif
