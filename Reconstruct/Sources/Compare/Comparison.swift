import Foundation
#if canImport(PDFKit)
import CoreGraphics
import ImageIO
import PDFKit
#endif

/// Measures how close a rebuilt PDF is to the original: text, layout, fonts, math, images,
/// graphics, rendered pixels, structure, and (given the .tex) how editable the source is.
struct ComparisonResult {
    var metrics: [String: Double] = [:]
    var counts: [String: [Int]] = [:]      // name → [original, rebuilt]
    var notes: [String] = []
    var pages: [[String: Double]] = []

    var dictionary: [String: Any] {
        ["metrics": metrics, "counts": counts.mapValues { $0 }, "notes": notes, "pages": pages]
    }

    var summary: String {
        var s = metrics.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.fmt(4))" }.joined(separator: "\n")
        s += "\n" + counts.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value[0]) → \($0.value[1])" }.joined(separator: "\n")
        if !notes.isEmpty { s += "\n" + notes.joined(separator: "\n") }
        return s
    }
}

struct WordInfo: Hashable {
    var text: String
    var page: Int
    var x: Double
    var y: Double
    var size: Double
    var bold: Bool
    var italic: Bool
    var mono: Bool
    var smallCaps: Bool
    var family: String
    var math: Bool

    static func == (a: WordInfo, b: WordInfo) -> Bool { a.text == b.text }
    func hash(into h: inout Hasher) { h.combine(text) }
}

enum Normalize {
    static func token(_ s: String) -> String {
        var t = Symbols.expandLigatures(s).precomposedStringWithCompatibilityMapping
        let map: [Character: String] = ["“": "\"", "”": "\"", "‘": "'", "’": "'", "–": "-", "—": "-", "−": "-", "‐": "-", "\u{A0}": " ",
                                        "␣": " ", "∗": "*", "·": ".", "⋅": "."]
        t = String(t.flatMap { map[$0] ?? String($0) })
        return t
    }

    /// Family classes that look alike: Computer Modern in its Type 1, EC and Latin Modern cuts.
    static func familyClass(_ f: FontFamily) -> String {
        switch f {
        case .computerModern, .latinModern, .ecFonts: return "modern"
        default: return f.key
        }
    }
}

enum PDFComparison {
    /// Words in reading order. A run of formula words counts as one word: math spacing stretches and
    /// shrinks with the line, which moves where a formula splits into "words".
    static func words(_ layout: DocumentLayout) -> [WordInfo] {
        let raw = rawWords(layout)
        var out: [WordInfo] = []
        func isOp(_ t: String) -> Bool { t.count <= 2 && t.allSatisfy { "=+-<>≤≥≈×·/*:|∈→".contains($0) } }
        for w in raw {
            if var last = out.last, last.page == w.page, abs(last.y - w.y) < 0.5,
               (last.math && (w.math || isOp(w.text))) || (isOp(last.text) && w.math) || (isOp(last.text) && out.count >= 2 && out[out.count - 2].math && isOp(last.text)) && w.math {
                last.text += w.text
                last.math = true
                out[out.count - 1] = last
                continue
            }
            out.append(w)
        }
        return out
    }

    static func rawWords(_ layout: DocumentLayout) -> [WordInfo] {
        var out: [WordInfo] = []
        for p in layout.pages {
            var lines = p.lines
            // Labels of drawings in reading order (top to bottom, then left to right).
            for r in p.regions.sorted(by: { $0.box.maxY > $1.box.maxY }) {
                lines += r.lines.sorted { abs($0.baseline - $1.baseline) > 1 ? $0.baseline > $1.baseline : $0.left < $1.left }
            }
            var pending: WordInfo?
            for (li, l) in lines.enumerated() {
                let ws = l.words
                for (wi, w) in ws.enumerated() {
                    let gs = Array(w.glyphs)
                    let main = gs.first { layout.style($0).math == nil } ?? gs[0]
                    let st = layout.style(main)
                    var text = Normalize.token(w.text)
                    if text.isEmpty { continue }
                    var info = WordInfo(text: text, page: p.index, x: w.left, y: l.baseline, size: main.size, bold: st.bold,
                                        italic: st.italic || st.slanted, mono: st.mono, smallCaps: st.smallCaps,
                                        family: Normalize.familyClass(st.family), math: gs.contains { layout.isMathGlyph($0) })
                    if let pend = pending {
                        // A word hyphenated at the end of the previous line.
                        if let f = text.first, f.isLowercase {
                            text = String(pend.text.dropLast()) + text
                            info.text = text; info.x = pend.x; info.y = pend.y; info.page = pend.page
                        } else { out.append(pend) }
                        pending = nil
                    }
                    if wi == ws.count - 1, text.count > 2, text.hasSuffix("-"), li + 1 < lines.count, text.dropLast().last?.isLetter == true {
                        pending = info
                        continue
                    }
                    out.append(info)
                }
            }
            if let pend = pending { out.append(pend) }
        }
        return out
    }

    /// Indices of matching elements along a longest common subsequence.
    static func align<T: Hashable>(_ a: [T], _ b: [T]) -> [(Int, Int)] {
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for c in diff {
            switch c {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if removed.contains(i) { i += 1; continue }
            if inserted.contains(j) { j += 1; continue }
            pairs.append((i, j)); i += 1; j += 1
        }
        return pairs
    }

    static func similarity<T: Hashable>(_ a: [T], _ b: [T]) -> Double {
        if a.isEmpty && b.isEmpty { return 1 }
        // Large inputs: compare in chunks to bound the diff's cost.
        if a.count + b.count > 60000 {
            let n = max(1, (a.count + b.count) / 60000 + 1)
            var total = 0.0
            for k in 0..<n {
                let sa = Array(a[(a.count * k / n)..<(a.count * (k + 1) / n)])
                let sb = Array(b[(b.count * k / n)..<(b.count * (k + 1) / n)])
                total += Double(align(sa, sb).count)
            }
            return 2 * total / Double(a.count + b.count)
        }
        return 2 * Double(align(a, b).count) / Double(a.count + b.count)
    }

    static func compare(original: URL, rebuilt: URL, tex: URL?, pngFolder: URL?) throws -> ComparisonResult {
        var r = ComparisonResult()
        let srcA = try PDFSource(url: original), srcB = try PDFSource(url: rebuilt)
        let la = DocumentLayout(source: srcA, withImages: true), lb = DocumentLayout(source: srcB, withImages: true)
        r.counts["pages"] = [srcA.pageCount, srcB.pageCount]
        r.metrics["pageCountMatch"] = srcA.pageCount == srcB.pageCount ? 1 : 0
        r.metrics["pageCountRatio"] = Double(min(srcA.pageCount, srcB.pageCount)) / Double(max(1, max(srcA.pageCount, srcB.pageCount)))
        let sizesMatch = la.pages.count == lb.pages.count && zip(la.pages, lb.pages).allSatisfy { abs($0.width - $1.width) < 1 && abs($0.height - $1.height) < 1 }
        r.metrics["pageSizeMatch"] = sizesMatch ? 1 : 0

        // An independent PDFKit view of all page text, including headers and footers. The
        // reconstruction's own layout classifier is not an independent text oracle.
        // Elsewhere, PDFium's own text: not independent of the parser, but of that classifier.
        func nativeWords(_ url: URL) -> [[String]] {
            #if canImport(PDFKit)
            guard let document = PDFDocument(url: url) else { return [] }
            return (0..<document.pageCount).map { index in
                Normalize.token(document.page(at: index)?.string ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init)
            }
            #else
            guard let document = try? PDFSource(url: url) else { return [] }
            return (0..<document.pageCount).map { Normalize.token(document.plainText($0)).split(whereSeparator: { $0.isWhitespace }).map(String.init) }
            #endif
        }
        let nativeA = nativeWords(original), nativeB = nativeWords(rebuilt)
        r.metrics["rawWordSimilarity"] = similarity(nativeA.flatMap { $0 }, nativeB.flatMap { $0 })
        let nativePageCount = max(nativeA.count, nativeB.count)
        var nativeScores: [Double] = []
        for i in 0..<nativePageCount { nativeScores.append(similarity(i < nativeA.count ? nativeA[i] : [], i < nativeB.count ? nativeB[i] : [])) }
        r.metrics["rawPageWordSimilarity"] = nativeScores.isEmpty ? 1 : nativeScores.reduce(0, +) / Double(nativeScores.count)

        // Text.
        let wa = words(la), wb = words(lb)
        r.counts["words"] = [wa.count, wb.count]
        let ta = wa.map { $0.text }, tb = wb.map { $0.text }
        r.metrics["wordSimilarity"] = similarity(ta, tb)
        let ca = Array(ta.joined()), cb = Array(tb.joined())
        r.metrics["charSimilarity"] = similarity(ca, cb)
        // Per page.
        var perPage: [Double] = []
        let pages = max(srcA.pageCount, srcB.pageCount)
        for p in 0..<pages {
            let pa = wa.filter { $0.page == p }.map { $0.text }, pb = wb.filter { $0.page == p }.map { $0.text }
            perPage.append(pa.isEmpty && pb.isEmpty ? 1 : similarity(pa, pb))
        }
        r.metrics["pageWordSimilarity"] = perPage.isEmpty ? 1 : perPage.reduce(0, +) / Double(perPage.count)
        // Lines that break at the same words.
        func lineKeys(_ l: DocumentLayout) -> [String] {
            l.pages.flatMap { $0.lines.map { line in Normalize.token(line.text) } }
        }
        let lka = lineKeys(la), lkb = lineKeys(lb)
        var bag: [String: Int] = [:]
        for k in lkb { bag[k, default: 0] += 1 }
        var same = 0
        for k in lka where (bag[k] ?? 0) > 0 { same += 1; bag[k]! -= 1 }
        r.metrics["lineBreakAgreement"] = lka.isEmpty ? 1 : Double(same) / Double(lka.count)
        r.counts["lines"] = [lka.count, lkb.count]

        // Layout, fonts and styles of the words both have.
        let pairs = align(wa, wb)
        var dx: [Double] = [], dy: [Double] = []
        var samePage = 0, styleSame = 0, sizeSame = 0, familySame = 0
        for (i, j) in pairs {
            let a = wa[i], b = wb[j]
            if a.page == b.page { samePage += 1; dx.append(abs(a.x - b.x)); dy.append(abs(a.y - b.y)) }
            if a.bold == b.bold && a.italic == b.italic && a.mono == b.mono && a.smallCaps == b.smallCaps { styleSame += 1 }
            if abs(a.size - b.size) < 0.35 { sizeSame += 1 }
            if a.family == b.family { familySame += 1 }
        }
        let np = Double(max(1, pairs.count))
        r.metrics["samePageFraction"] = Double(samePage) / np
        r.metrics["positionDxMedian"] = median(dx)
        r.metrics["positionDyMedian"] = median(dy)
        r.metrics["positionDxP90"] = percentile(dx, 0.9)
        r.metrics["positionDyP90"] = percentile(dy, 0.9)
        r.metrics["positionWithin2pt"] = dx.isEmpty ? 0 : Double(zip(dx, dy).filter { $0 < 2 && $1 < 2 }.count) / np
        r.metrics["styleAgreement"] = Double(styleSame) / np
        r.metrics["sizeAgreement"] = Double(sizeSame) / np
        r.metrics["familyAgreement"] = Double(familySame) / np

        // Font distributions over glyphs.
        func fontDist(_ l: DocumentLayout) -> [String: Double] {
            var d: [String: Double] = [:]
            var n = 0.0
            for p in l.pages { for line in p.lines { for g in line.glyphs {
                let s = l.style(g)
                let key = "\(Normalize.familyClass(s.family))|\(s.bold)|\(s.italic || s.slanted)|\(s.mono)|\(s.math != nil)"
                d[key, default: 0] += 1; n += 1
            } } }
            return d.mapValues { $0 / max(n, 1) }
        }
        let fa = fontDist(la), fb = fontDist(lb)
        let keys = Set(fa.keys).union(fb.keys)
        r.metrics["fontDistributionSimilarity"] = 1 - 0.5 * keys.reduce(0) { $0 + abs((fa[$1] ?? 0) - (fb[$1] ?? 0)) }

        // Math glyphs, in reading order.
        func mathGlyphs(_ l: DocumentLayout) -> [String] {
            l.pages.flatMap { p in p.lines.flatMap { line in line.glyphs.filter { l.isMathGlyph($0) }.map { Normalize.token($0.text) } } }
        }
        let ma = mathGlyphs(la), mb = mathGlyphs(lb)
        r.counts["mathGlyphs"] = [ma.count, mb.count]
        r.metrics["mathSimilarity"] = ma.isEmpty && mb.isEmpty ? 1 : similarity(ma, mb)

        // Images: matched by pixels, then compared by placement.
        let ia = la.raw.flatMap { p in p.images.map { (p.index, $0) } }, ib = lb.raw.flatMap { p in p.images.map { (p.index, $0) } }
        r.counts["images"] = [ia.count, ib.count]
        r.metrics["imageCountMatch"] = ia.count == ib.count ? 1 : 0
        if !ia.isEmpty || !ib.isEmpty {
            var pixel = 0.0, place = 0.0
            var usedB = Set<Int>()
            for (pa, img) in ia {
                var best: (Int, Double)?
                for (k, (_, other)) in ib.enumerated() where !usedB.contains(k) {
                    let s = imageContentSimilarity(img.data, other.data)
                    if best == nil || s > best!.1 { best = (k, s) }
                }
                if let b = best {
                    usedB.insert(b.0)
                    pixel += b.1
                    let (pb, other) = ib[b.0]
                    if pa == pb { place += img.rect.iou(other.rect) }
                }
            }
            r.metrics["imagePixelSimilarity"] = pixel / Double(max(ia.count, ib.count))
            r.metrics["imagePlacementIoU"] = place / Double(max(ia.count, ib.count))
        }
        // Vector graphics.
        let da = la.pages.reduce(0) { $0 + $1.regions.reduce(0) { $0 + $1.paths.count } }
        let db = lb.pages.reduce(0) { $0 + $1.regions.reduce(0) { $0 + $1.paths.count } }
        r.counts["drawingPaths"] = [da, db]
        let pathsA = la.raw.flatMap { $0.paths }, pathsB = lb.raw.flatMap { $0.paths }
        r.counts["allVectorPaths"] = [pathsA.count, pathsB.count]
        let segmentsA = pathsA.reduce(0) { $0 + $1.segments.count }, segmentsB = pathsB.reduce(0) { $0 + $1.segments.count }
        r.counts["allVectorSegments"] = [segmentsA, segmentsB]
        r.metrics["vectorPathCountRatio"] = pathsA.isEmpty && pathsB.isEmpty ? 1 : Double(min(pathsA.count, pathsB.count)) / Double(max(pathsA.count, pathsB.count))
        r.metrics["vectorSegmentCountRatio"] = segmentsA == 0 && segmentsB == 0 ? 1 : Double(min(segmentsA, segmentsB)) / Double(max(segmentsA, segmentsB))
        r.counts["rules"] = [la.pages.reduce(0) { $0 + $1.rules.count }, lb.pages.reduce(0) { $0 + $1.rules.count }]
        // Region-by-region pixel similarity of the drawings, rendered.
        var regionScores: [Double] = [], mathScores: [Double] = [], alignedMathScores: [Double] = []

        // Rendered pages.
        var ssims: [Double] = [], inks: [Double] = [], diffs: [Double] = []
        let dpi = 60.0
        for p in 0..<pages {
            guard p < srcA.pageCount, p < srcB.pageCount,
                  let ra = srcA.renderGray(p, dpi: dpi), let rb = srcB.renderGray(p, dpi: dpi) else {
                ssims.append(0); inks.append(0); diffs.append(1)
                if p < la.pages.count, la.pages[p].lines.contains(where: { $0.glyphs.contains(where: { la.isMathGlyph($0) }) }) {
                    mathScores.append(0); alignedMathScores.append(0)
                }
                continue
            }
            let w = min(ra.width, rb.width), h = min(ra.height, rb.height)
            let s = Image.ssim(ra.pixels, ra.width, rb.pixels, rb.width, w, h)
            let ink = Image.inkF1(ra.pixels, ra.width, rb.pixels, rb.width, w, h)
            let d = Image.meanAbsDiff(ra.pixels, ra.width, rb.pixels, rb.width, w, h)
            ssims.append(s); inks.append(ink); diffs.append(d)
            r.pages.append(["page": Double(p + 1), "ssim": s, "inkF1": ink, "meanAbsDiff": d, "words": perPage[p]])
            // Include nearby upright digits, fraction rules and limits: font-only math
            // matching cannot distinguish a correct fraction from the same glyphs in a row.
            for line in la.pages[p].lines {
                let math = line.glyphs.filter { la.isMathGlyph($0) }
                guard !math.isEmpty else { continue }
                let box = math.reduce(Box.empty) { $0.union($1.box) }
                let pad = max(line.size, 1), scale = dpi / 72
                let x0 = max(0, Int((box.minX - pad) * scale))
                let x1 = min(w, Int(ceil((box.maxX + pad) * scale)))
                let y0 = max(0, Int((la.pages[p].height - box.maxY - pad) * scale))
                let y1 = min(h, Int(ceil((la.pages[p].height - box.minY + pad) * scale)))
                if x1 > x0, y1 > y0 {
                    let crop = (x0, y0, x1, y1)
                    let absolute = Image.inkF1(ra.pixels, ra.width, rb.pixels, rb.width, w, h, crop: crop)
                    mathScores.append(absolute)
                    // Local translation up to six PDF points isolates equation shape from
                    // paragraph spacing. Absolute score and page/word positions stay visible.
                    var aligned = absolute
                    let radius = Int(ceil(6 * scale))
                    for dy in -radius...radius { for dx in -radius...radius {
                        aligned = max(aligned, Image.inkF1(ra.pixels, ra.width, rb.pixels, rb.width, w, h, crop: crop, offsetB: (dx, dy)))
                    } }
                    alignedMathScores.append(aligned)
                }
            }
            for reg in la.pages[p].regions where reg.box.width > 20 && reg.box.height > 20 {
                let scale = dpi / 72
                let x0 = Int(reg.box.minX * scale), x1 = Int(reg.box.maxX * scale)
                let y0 = Int((la.pages[p].height - reg.box.maxY) * scale), y1 = Int((la.pages[p].height - reg.box.minY) * scale)
                guard x1 > x0 + 4, y1 > y0 + 4, x1 <= w, y1 <= h else { continue }
                regionScores.append(Image.inkF1(ra.pixels, ra.width, rb.pixels, rb.width, w, h, crop: (x0, y0, x1, y1)))
            }
            if let folder = pngFolder {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if let a = srcA.renderPNG(p, dpi: 72) { try? a.write(to: folder.appendingPathComponent("page\(p + 1)-original.png")) }
                if let b = srcB.renderPNG(p, dpi: 72) { try? b.write(to: folder.appendingPathComponent("page\(p + 1)-rebuilt.png")) }
            }
        }
        r.metrics["visualSSIM"] = ssims.isEmpty ? 0 : ssims.reduce(0, +) / Double(ssims.count)
        r.metrics["visualInkF1"] = inks.isEmpty ? 0 : inks.reduce(0, +) / Double(inks.count)
        r.metrics["visualMeanAbsDiff"] = diffs.isEmpty ? 1 : diffs.reduce(0, +) / Double(diffs.count)
        r.metrics["mathInkF1"] = mathScores.isEmpty ? (ma.isEmpty ? 1 : 0) : mathScores.reduce(0, +) / Double(mathScores.count)
        r.metrics["mathAlignedInkF1"] = alignedMathScores.isEmpty ? (ma.isEmpty ? 1 : 0) : alignedMathScores.reduce(0, +) / Double(alignedMathScores.count)
        if !regionScores.isEmpty { r.metrics["figureInkF1"] = regionScores.reduce(0, +) / Double(regionScores.count) }

        // Structure, read the same way from both.
        let sa = structure(original), sb = structure(rebuilt)
        for (k, v) in sa.counts { r.counts["structure." + k] = [v, sb.counts[k] ?? 0] }
        for (k, v) in sb.counts where sa.counts[k] == nil { r.counts["structure." + k] = [0, v] }
        r.metrics["headingSimilarity"] = sa.headings.isEmpty && sb.headings.isEmpty ? 1 : similarity(sa.headings, sb.headings)

        if let tex = tex, let source = try? String(contentsOf: tex, encoding: .utf8) {
            editability(source, originalWords: wa, originalImages: ia.count, into: &r)
        }
        // One number to watch: text, layout and pixels together.
        let m = r.metrics
        r.metrics["overall"] = 0.3 * (m["wordSimilarity"] ?? 0) + 0.15 * (m["pageWordSimilarity"] ?? 0) + 0.1 * (m["styleAgreement"] ?? 0)
            + 0.1 * (m["positionWithin2pt"] ?? 0) + 0.15 * (m["visualInkF1"] ?? 0) + 0.1 * (m["visualSSIM"] ?? 0)
            + 0.05 * (m["mathSimilarity"] ?? 0) + 0.05 * (m["headingSimilarity"] ?? 0)
        return r
    }

    /// Compare every decoded RGBA component, including alpha. Thumbnail hashes are not content
    /// verification: different colours or masks can share the same coarse grey thumbnail.
    static func imageContentSimilarity(_ a: Data, _ b: Data) -> Double {
        func pixels(_ data: Data) -> (Int, Int, [UInt8])? {
            #if canImport(PDFKit)
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  image.width <= 16000, image.height <= 16000, image.width * image.height <= 40_000_000 else { return nil }
            let w = image.width, h = image.height
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            guard let context = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return (w, h, bytes)
            #else
            return Pixels(png: data).map { ($0.width, $0.height, $0.premultipliedRGBA) }
            #endif
        }
        guard let x = pixels(a), let y = pixels(b), x.0 == y.0, x.1 == y.1, !x.2.isEmpty else { return 0 }
        var error: Int64 = 0
        for i in x.2.indices { error += Int64(abs(Int(x.2[i]) - Int(y.2[i]))) }
        return 1 - Double(error) / (255 * Double(x.2.count))
    }

    static func hashSimilarity(_ a: String, _ b: String) -> Double {
        let pa: [Character] = Array(a.split(separator: "-").first ?? ""), pb: [Character] = Array(b.split(separator: "-").first ?? "")
        guard pa.count == pb.count, !pa.isEmpty else { return 0 }
        var d = 0
        for (x, y) in zip(pa, pb) { d += abs(Int(String(x), radix: 16)! - Int(String(y), radix: 16)!) }
        return max(0, 1 - Double(d) / Double(pa.count * 15) * 4)
    }

    struct Structure { var headings: [String] = []; var counts: [String: Int] = [:] }

    static func structure(_ url: URL) -> Structure {
        var s = Structure()
        guard let rec = try? Reconstructor(url: url) else { return s }
        rec.analyze()
        for e in rec.elements {
            switch e.kind {
            case .heading(let level, let numbered, let lines):
                s.headings.append("\(level)|\(numbered)|" + Normalize.token(lines.map { $0.text }.joined(separator: " ")))
                s.counts["headings", default: 0] += 1
            case .paragraph(let parts, _, _):
                s.counts["paragraphs", default: 0] += 1
                for p in parts {
                    switch p {
                    case .display(let d): s.counts["displays", default: 0] += 1; s.counts["displayRows", default: 0] += d.rows.count
                    case .list(let l): s.counts["lists", default: 0] += 1; s.counts["listItems", default: 0] += countItems(l)
                    case .float: s.counts["floats", default: 0] += 1
                    case .code: s.counts["code", default: 0] += 1
                    case .text: break
                    }
                }
            case .table: s.counts["tables", default: 0] += 1
            case .figure: s.counts["figures", default: 0] += 1
            case .code: s.counts["code", default: 0] += 1
            case .title: s.counts["title", default: 0] += 1
            case .abstract: s.counts["abstract", default: 0] += 1
            case .bibliography(_, let items): s.counts["bibitems", default: 0] += items.count
            case .toc: s.counts["toc", default: 0] += 1
            default: break
            }
        }
        s.counts["footnotes"] = rec.stats["footnotes"] ?? 0
        return s
    }

    static func countItems(_ l: ListBlock) -> Int { l.items.count + l.items.reduce(0) { $0 + $1.children.reduce(0) { $0 + countItems($1) } } }

    /// Editability of the source: the text is there as text, structure as commands, and nothing
    /// is placed by absolute coordinates or pasted in as a picture of the page.
    static func editability(_ tex: String, originalWords: [WordInfo], originalImages: Int, into r: inout ComparisonResult) {
        let body: String = {
            guard let b = tex.range(of: "\\begin{document}") else { return tex }
            return String(tex[b.upperBound...])
        }()
        // The original's distinct words, as words in the source. Words LaTeX writes by itself
        // (Contents, Figure, References …) and repeats (a table of contents) don't count.
        let generated: Set<String> = ["contents", "chapter", "figure", "figures", "table", "tables", "abstract", "references",
                                      "bibliography", "page", "appendix", "list", "part", "index", "proof"]
        let texWords = Set(body.lowercased().split { !$0.isLetter }.map(String.init))
        var distinct = Set<String>()
        for w in originalWords where !w.math {
            for part in w.text.lowercased().split(whereSeparator: { !$0.isLetter }) where part.count >= 3 && !generated.contains(String(part)) {
                distinct.insert(String(part))
            }
        }
        let total = distinct.count
        let found = distinct.filter { texWords.contains($0) }.count
        r.metrics["sourceTextCoverage"] = total == 0 ? 1 : Double(found) / Double(total)
        func count(_ pattern: String, in s: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length)) ?? 0
        }
        let includes = count(#"\\includegraphics"#, in: body)
        r.counts["includegraphics"] = [originalImages, includes]
        r.metrics["noPageSnapshots"] = includes <= originalImages ? 1 : 0
        let absolute = count(#"\\put\(|\\begin\{textblock|\\begin\{picture\}|\\vspace\*?\{-|\\hspace\*?\{-|\\raisebox\{-|\\AddToShipoutPicture|\\pdfximage"#, in: body)
        r.counts["absolutePositioning"] = [0, absolute]
        r.metrics["noAbsolutePositioning"] = absolute == 0 ? 1 : 0
        // Forced line breaks in running text (outside tables, displays, titles and centred blocks).
        var stripped = body
        for env in ["tabular", "align", "align\\*", "gather", "gather\\*", "center", "pmatrix", "bmatrix", "matrix", "cases", "vmatrix",
                    "Bmatrix", "Vmatrix", "array", "lstlisting", "verbatim", "minipage", "tikzpicture", "thebibliography"] {
            stripped = stripped.replacingOccurrences(of: "\\\\begin\\{\(env)\\}[\\s\\S]*?\\\\end\\{\(env)\\}", with: " ", options: .regularExpression)
        }
        stripped = stripped.replacingOccurrences(of: #"\\(fbox|parbox|title|author|caption)\{[^\n]*"#, with: " ", options: .regularExpression)
        let breaks = count(#"\\\\(?![a-zA-Z])"#, in: stripped)
        let paragraphs = max(1, body.components(separatedBy: "\n\n").count)
        r.counts["forcedBreaks"] = [0, breaks]
        r.metrics["forcedBreaksPerParagraph"] = Double(breaks) / Double(paragraphs)
        r.counts["sectioning"] = [0, count(#"\\(chapter|section|subsection|subsubsection|paragraph)\*?\{"#, in: body)]
        r.counts["inlineMath"] = [0, count(#"\$[^$]+\$"#, in: body)]
        r.counts["mathEnvironments"] = [0, count(#"\\begin\{(equation|align|gather)\*?\}|\\\["#, in: body)]
        r.counts["tikzNodes"] = [0, count(#"\\node\b"#, in: body)]
        r.counts["tikzEdges"] = [0, count(#"\\draw[^;]*\(n[0-9]+[.)][^;]*\(n[0-9]+[.)]"#, in: body)]
        r.counts["repairComments"] = [0, count(#"% pdf2tex: this block did not compile"#, in: body)]
        r.metrics["repairFree"] = count(#"% pdf2tex: this block did not compile"#, in: body) == 0 ? 1 : 0
    }
}

enum Image {
    static func ssim(_ a: [UInt8], _ wa: Int, _ b: [UInt8], _ wb: Int, _ w: Int, _ h: Int) -> Double {
        let win = 8, stride = 4
        let c1: Double = 6.5025, c2: Double = 58.5225
        var total = 0.0, n = 0
        var y = 0
        while y + win <= h {
            var x = 0
            while x + win <= w {
                var sa = 0.0, sb = 0.0, saa = 0.0, sbb = 0.0, sab = 0.0
                for j in 0..<win {
                    let ra = (y + j) * wa + x, rb = (y + j) * wb + x
                    for i in 0..<win {
                        let va = Double(a[ra + i]), vb = Double(b[rb + i])
                        sa += va; sb += vb; saa += va * va; sbb += vb * vb; sab += va * vb
                    }
                }
                let k = Double(win * win)
                let ma = sa / k, mb = sb / k
                let va = saa / k - ma * ma, vb = sbb / k - mb * mb, cov = sab / k - ma * mb
                // Blank windows on both sides would dominate: skip them.
                if !(ma > 250 && mb > 250) {
                    total += ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2))
                    n += 1
                }
                x += stride
            }
            y += stride
        }
        return n == 0 ? 1 : total / Double(n)
    }

    static func inkF1(_ a: [UInt8], _ wa: Int, _ b: [UInt8], _ wb: Int, _ w: Int, _ h: Int, crop: (Int, Int, Int, Int)? = nil, offsetB: (Int, Int) = (0, 0)) -> Double {
        let bounds = crop ?? (0, 0, w, h)
        let x0 = max(0, min(w, bounds.0)), y0 = max(0, min(h, bounds.1))
        let x1 = max(x0, min(w, bounds.2)), y1 = max(y0, min(h, bounds.3))
        func ink(_ p: [UInt8], _ pw: Int, _ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < w && y < h && p[y * pw + x] < 180 }
        func near(_ p: [UInt8], _ pw: Int, _ x: Int, _ y: Int) -> Bool {
            for dy in -1...1 { for dx in -1...1 {
                let xx = x + dx, yy = y + dy
                if xx >= 0 && yy >= 0 && xx < w && yy < h && ink(p, pw, xx, yy) { return true }
            } }
            return false
        }
        var inkA = 0, inkB = 0, aInB = 0, bInA = 0
        for y in y0..<min(y1, h) {
            for x in x0..<min(x1, w) {
                let ia = ink(a, wa, x, y), ib = ink(b, wb, x + offsetB.0, y + offsetB.1)
                if ia { inkA += 1; if near(b, wb, x + offsetB.0, y + offsetB.1) { aInB += 1 } }
                if ib { inkB += 1; if near(a, wa, x, y) { bInA += 1 } }
            }
        }
        if inkA == 0 && inkB == 0 { return 1 }
        if inkA == 0 || inkB == 0 { return 0 }
        let recall = Double(aInB) / Double(inkA), precision = Double(bInA) / Double(inkB)
        return precision + recall == 0 ? 0 : 2 * precision * recall / (precision + recall)
    }

    static func meanAbsDiff(_ a: [UInt8], _ wa: Int, _ b: [UInt8], _ wb: Int, _ w: Int, _ h: Int) -> Double {
        var s = 0.0
        for y in 0..<h { for x in 0..<w { s += abs(Double(a[y * wa + x]) - Double(b[y * wb + x])) } }
        return s / Double(max(1, w * h)) / 255
    }
}
