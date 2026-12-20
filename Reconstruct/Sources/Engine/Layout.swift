import Foundation

/// Turns PDFSource pages into PageLayouts: cleaned glyphs, rules, graphics regions, columns, lines in
/// reading order, headers and footers, and the body text metrics of the whole document.
final class DocumentLayout {
    let source: PDFSource
    private(set) var styles: [FontStyle] = []
    var pages: [PageLayout] = []
    var raw: [SourcePage] = []
    var metrics = BodyMetrics()

    init(source: PDFSource, withImages: Bool = true, maxPages: Int = 2000) {
        self.source = source
        let n = min(source.pageCount, maxPages)
        for i in 0..<n {
            let p = source.page(i, withImages: withImages)
            raw.append(p)
        }
        let mapped = source.fontsWithToUnicode
        styles = source.fonts.map { f in
            var s = FontClassifier.classify(f)
            s.trustUnicode = mapped.contains(f.name)
            return s
        }
        // A ToUnicode map with gaps leaves bare codes behind: control characters, or letters and
        // digits where the font has none. Such a font's text is decoded by its TeX encoding.
        var suspicious = Set<Int>()
        for p in raw {
            for g in p.glyphs where g.font >= 0 && g.font < styles.count && styles[g.font].trustUnicode && !suspicious.contains(g.font) {
                guard let sc = g.text.unicodeScalars.first else { continue }
                let s = styles[g.font]
                let c = Character(sc)
                switch s.math {
                case .bigSymbols?: if sc.value < 0x20 || (c.isASCII && (c.isLetter || c.isNumber)) { suspicious.insert(g.font) }
                case .symbols?: if sc.value < 0x20 || (c.isASCII && (c.isLowercase || c.isNumber)) { suspicious.insert(g.font) }
                case .italic?: if sc.value < 0x20 { suspicious.insert(g.font) }
                default: break
                }
            }
        }
        for i in suspicious { styles[i].trustUnicode = false }
        for p in raw { pages.append(layoutPage(p)) }
        detectHeadersAndFooters()
        metrics = measure()
    }

    /// Before the metrics are known: the most common glyph size on the pages read so far.
    lazy var metricsGuessSize: Double = {
        var counts: [Double: Int] = [:]
        for p in raw { for g in p.glyphs { counts[(g.size * 10).rounded() / 10, default: 0] += 1 } }
        return counts.max { $0.value < $1.value }?.key ?? 10
    }()

    func style(_ g: Glyph) -> FontStyle {
        g.font >= 0 && g.font < styles.count ? styles[g.font] : FontStyle(family: .other("Unknown"), name: "Unknown")
    }

    /// Small images set inside a line of text (an icon, a logo): glyph order → image.
    var inlineImages: [Int: PageImage] = [:]
    static let inlineImageMark = "\u{FFFC}"

    /// Math letters set in the text italic (mathptmx, mathpazo …): no math italic font in the document,
    /// but math symbol fonts are there.
    lazy var mathItalicIsTextItalic: Bool = {
        !styles.contains { $0.math == .italic } && styles.contains { $0.math != nil }
    }()

    func isMathGlyph(_ g: Glyph) -> Bool {
        if style(g).math != nil { return true }
        if let s = g.text.unicodeScalars.first, s.value >= 0x1D400 && s.value <= 0x1D7FF { return true }
        return false
    }

    // MARK: Glyph clean-up

    /// Joins TeX's separately drawn accents with their letters (é drawn as ´ over e).
    private func composeAccents(_ glyphs: [Glyph]) -> [Glyph] {
        var gs = glyphs
        var removed = Set<Int>()
        for i in gs.indices {
            guard let ch = gs[i].text.first, gs[i].text.count == 1,
                  let mark = Symbols.combiningForSpacing[ch], styles.indices.contains(gs[i].font),
                  styles[gs[i].font].math == nil else { continue }
            let a = gs[i]
            // The letter is the neighbour in content order whose box is under (or over, for a cedilla) the accent.
            var best: Int?
            for j in [i + 1, i - 1, i + 2, i - 2] where gs.indices.contains(j) && !removed.contains(j) {
                let l = gs[j]
                guard styles.indices.contains(l.font), styles[l.font].math == nil,
                      l.text.count == 1, let lc = l.text.first, lc.isLetter || lc == "ı" || lc == "ȷ" else { continue }
                let overlap = min(a.box.maxX, l.advance) - max(a.box.minX, l.x)
                guard overlap > 0.4 * min(a.box.width, max(l.advance - l.x, 0.1)) else { continue }
                let above = a.box.minY > l.y + 0.25 * l.size
                let below = ch == "¸" || ch == "˛" ? a.box.maxY < l.y + 0.2 * l.size : false
                if above || below { best = j; break }
            }
            guard let j = best else { continue }
            var base = gs[j].text
            if base == "ı" { base = "i" } else if base == "ȷ" { base = "j" }
            let composed = (base + String(mark)).precomposedStringWithCanonicalMapping
            gs[j].text = composed
            gs[j].box = gs[j].box.union(a.box)
            gs[j].spaceBefore = gs[j].spaceBefore || (j > i && a.spaceBefore)
            removed.insert(i)
        }
        return gs.enumerated().filter { !removed.contains($0.offset) }.map { $0.element }
    }

    // MARK: Rules and graphics

    static func rule(from p: VectorPath, page: Int) -> Rule? {
        let b = p.bounds
        let segs = p.segments.filter { $0.kind != .close }
        guard segs.allSatisfy({ $0.kind != .curve }) else { return nil }
        if p.fill != nil, segs.count >= 4, segs.count <= 6 {
            // A filled axis-aligned rectangle.
            let pts = segs.map { $0.p }
            let axis = zip(pts, pts.dropFirst() + [pts[0]]).allSatisfy { abs($0.x - $1.x) < 0.05 || abs($0.y - $1.y) < 0.05 }
            guard axis else { return nil }
            let t = min(b.width, b.height), l = max(b.width, b.height)
            if t <= 2.6 && l >= 2.5 * max(t, 0.3) {
                return Rule(box: b, horizontal: b.width >= b.height, thickness: t, color: p.fill!, page: page)
            }
            return nil
        }
        if let stroke = p.stroke, p.fill == nil, segs.count == 2, segs[0].kind == .move, segs[1].kind == .line, p.dash.isEmpty {
            let a = segs[0].p, c = segs[1].p
            let w = p.lineWidth
            if abs(a.y - c.y) < 0.05, abs(a.x - c.x) > 2, w <= 2.6 {
                return Rule(box: Box(minX: min(a.x, c.x), minY: a.y - w / 2, maxX: max(a.x, c.x), maxY: a.y + w / 2),
                            horizontal: true, thickness: w, color: stroke, page: page, path: p)
            }
            if abs(a.x - c.x) < 0.05, abs(a.y - c.y) > 2, w <= 2.6 {
                return Rule(box: Box(minX: a.x - w / 2, minY: min(a.y, c.y), maxX: a.x + w / 2, maxY: max(a.y, c.y)),
                            horizontal: false, thickness: w, color: stroke, page: page, path: p)
            }
        }
        return nil
    }

    static func isPaleRectangle(_ p: VectorPath) -> Bool {
        guard p.stroke == nil, let f = p.fill, f.luminance > 0.82 else { return false }
        let segs = p.segments.filter { $0.kind != .close }
        let pts = segs.map { $0.p }
        guard segs.count >= 4, segs.count <= 6, segs.allSatisfy({ $0.kind != .curve }) else { return false }
        return zip(pts, pts.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.05 || abs($0.y - $1.y) < 0.05 }
    }

    /// Joins rules drawn in pieces (a frame drawn one line at a time) into whole rules.
    static func mergeRules(_ rules: [Rule]) -> [Rule] {
        var out: [Rule] = []
        for horizontal in [true, false] {
            let rs = rules.filter { $0.horizontal == horizontal }
                .sorted { horizontal ? ($0.y, $0.box.minX) < ($1.y, $1.box.minX) : ($0.x, $0.box.minY) < ($1.x, $1.box.minY) }
            var cur: Rule?
            for r in rs {
                if var c = cur {
                    let sameLine = horizontal ? abs(c.y - r.y) < 0.3 && abs(c.thickness - r.thickness) < 0.2
                                              : abs(c.x - r.x) < 0.3 && abs(c.thickness - r.thickness) < 0.2
                    let touching = horizontal ? r.box.minX <= c.box.maxX + 0.6 : r.box.minY <= c.box.maxY + 0.6
                    if sameLine && touching && c.color.distance(r.color) < 30 {
                        c.box = c.box.union(r.box)
                        if var p = c.path {
                            // One straight line over the whole length.
                            let a = horizontal ? Point(c.box.minX, c.y) : Point(c.x, c.box.minY)
                            let b = horizontal ? Point(c.box.maxX, c.y) : Point(c.x, c.box.maxY)
                            p.segments = [PathSegment(kind: .move, p: a), PathSegment(kind: .line, p: b)]
                            p.bounds = Box(points: [a, b])
                            c.path = p
                        }
                        cur = c; continue
                    }
                    out.append(c)
                }
                cur = r
            }
            if let c = cur { out.append(c) }
        }
        return out
    }

    /// A filled rectangle big enough to be a background (code listing, colour box), not a figure.
    private static func isBackground(_ p: VectorPath, glyphsInside: Int) -> Bool {
        guard p.fill != nil, p.bounds.width > 40, p.bounds.height > 10, glyphsInside >= 3 else { return false }
        let segs = p.segments.filter { $0.kind != .close }
        let pts = segs.map { $0.p }
        let rectangular = segs.count <= 6 && segs.allSatisfy { $0.kind != .curve }
            && zip(pts, pts.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.05 || abs($0.y - $1.y) < 0.05 }
        let rounded = segs.count <= 10 && segs.filter { $0.kind == .curve }.count == 4
        return rectangular || rounded
    }

    private func layoutPage(_ src: SourcePage) -> PageLayout {
        let page = PageLayout(index: src.index, width: src.width, height: src.height)
        page.links = src.links
        let visible = src.glyphs.filter { g in
            !(g.color.a == 0) && g.box.maxX > -5 && g.box.minX < src.width + 5 && g.box.maxY > -5 && g.box.minY < src.height + 5
        }
        var glyphs = composeAccents(visible.filter { abs($0.angle) < 0.02 || abs($0.angle - 2 * .pi) < 0.02 })
        let rotated = visible.filter { !(abs($0.angle) < 0.02 || abs($0.angle - 2 * .pi) < 0.02) }

        // Rules (thin rectangles and straight lines) versus drawings.
        var drawings: [VectorPath] = []
        // Pale filled rectangles without a stroke are backgrounds (code listings, shaded boxes) when they
        // hold text or sit edge to edge with another one of the same colour.
        let pale = src.paths.filter { DocumentLayout.isPaleRectangle($0) }
        var backgroundSet = Set<Int>()
        for (i, p) in pale.enumerated() {
            let holdsText = glyphs.contains { p.bounds.contains(Point($0.box.midX, $0.box.midY)) }
            let touches = pale.enumerated().contains { j, q in j != i && q.fill == p.fill && p.bounds.distance(to: q.bounds) < 1.5 }
            if holdsText || touches { backgroundSet.insert(p.order) }
        }
        for p in src.paths {
            if backgroundSet.contains(p.order) { page.backgrounds.append(p); continue }
            if let r = DocumentLayout.rule(from: p, page: src.index) { page.rules.append(r); continue }
            if p.bounds.width < 0.01 && p.bounds.height < 0.01 { continue }
            // White fills on a white page are invisible (TikZ node backgrounds, pdfTeX \colorbox{white}).
            if p.stroke == nil, let f = p.fill, f.isWhite { continue }
            let inside = glyphs.filter { p.bounds.contains(Point($0.box.midX, $0.box.midY)) }.count
            if DocumentLayout.isBackground(p, glyphsInside: inside) && p.stroke == nil {
                page.backgrounds.append(p); continue
            }
            drawings.append(p)
        }
        page.rules = DocumentLayout.mergeRules(page.rules.filter { $0.color.luminance < 0.93 })
        page.frames = DocumentLayout.frames(from: page.rules)

        // Cluster drawings and images into regions. Straight stroked lines join in (edges, axes and
        // ticks are drawn that way); a cluster of nothing but such lines stays rules (a table).
        let strokedRules = page.rules.indices.filter { page.rules[$0].path != nil }
        let ruleBase = drawings.count + src.images.count
        var items: [(Box, Int)] = drawings.enumerated().map { ($0.element.bounds, $0.offset) }
        let imageBase = drawings.count
        for (i, img) in src.images.enumerated() { items.append((img.rect, imageBase + i)) }
        for (k, ri) in strokedRules.enumerated() { items.append((page.rules[ri].box, ruleBase + k)) }
        var parent = Array(0..<items.count)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        let order = items.indices.sorted { items[$0].0.minY < items[$1].0.minY }
        for (a, ia) in order.enumerated() {
            for ib in order[(a + 1)...] {
                if items[ib].0.minY > items[ia].0.maxY + 6 { break }
                if items[ia].0.distance(to: items[ib].0) <= 6 { parent[find(ia)] = find(ib) }
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in items.indices { groups[find(i), default: []].append(i) }
        var regions: [GraphicsRegion] = []
        var rulesInDrawings = Set<Int>()
        for (_, members) in groups {
            if members.allSatisfy({ $0 >= ruleBase }) { continue }
            var box = Box.empty
            for m in members { box = box.union(items[m].0) }
            let r = GraphicsRegion(page: src.index, box: box)
            for m in members {
                if m < imageBase { r.paths.append(drawings[m]) }
                else if m < ruleBase { r.images.append(src.images[m - imageBase]) }
                else { let ri = strokedRules[m - ruleBase]; r.paths.append(page.rules[ri].path!); rulesInDrawings.insert(ri) }
            }
            // Tiny decorations (a bullet drawn as a path, a dot) are not figures.
            if r.images.isEmpty && box.width < 4 && box.height < 4 && r.paths.count <= 2 { continue }
            regions.append(r)
        }
        if !rulesInDrawings.isEmpty {
            page.rules = page.rules.enumerated().filter { !rulesInDrawings.contains($0.offset) }.map { $0.element }
        }

        // Lines from all glyphs first, then the ones that belong to a figure are moved into it.
        var lines = buildLines(glyphs, page: src.index, pageWidth: src.width)
        // An image no taller than a line and sitting on one is part of the text.
        regions.removeAll { r in
            guard r.isImageOnly, r.images.count == 1 else { return false }
            let img = r.images[0]
            // The line it sits on: an image in text stands on the baseline.
            let fits = lines.indices.filter { i in
                let l = lines[i]
                return img.rect.height < 2.4 * l.size && img.rect.minY < l.baseline + 0.8 * l.size && img.rect.maxY > l.baseline - 0.3 * l.size
                    && img.rect.minX < l.right + 2 * l.size && img.rect.maxX > l.left - 2 * l.size
            }
            guard let li = fits.min(by: { abs(lines[$0].baseline - img.rect.minY) < abs(lines[$1].baseline - img.rect.minY) }) else { return false }
            let l = lines[li]
            let order = 1_000_000 + inlineImages.count
            inlineImages[order] = img
            let g = Glyph(text: DocumentLayout.inlineImageMark, font: -1, size: l.size, x: img.rect.minX, y: l.baseline, box: img.rect,
                          advance: img.rect.maxX, color: .black, angle: 0, invisible: false, spaceBefore: true, order: order)
            lines[li] = TextLine(glyphs: l.glyphs + [g], page: l.page, column: l.column, baseline: l.baseline, size: l.size)
            return true
        }
        if !regions.isEmpty {
            // A line that runs through several drawings (labels on one baseline in side-by-side
            // panels) is split at the drawings' edges.
            var split: [TextLine] = []
            for l in lines {
                let owner = l.glyphs.map { g -> Int? in regions.firstIndex { $0.box.expanded(2).contains(Point(g.box.midX, g.box.midY)) } }
                let distinct = Set(owner.compactMap { $0 })
                if distinct.count >= 2 || (distinct.count == 1 && owner.contains { $0 == nil } && owner.filter { $0 != nil }.count >= 2 && l.words.count > 1) {
                    var start = 0
                    for k in 1...l.glyphs.count where k == l.glyphs.count || owner[k] != owner[start] {
                        split.append(TextLine(glyphs: Array(l.glyphs[start..<k]), page: l.page, column: l.column, baseline: l.baseline, size: l.size))
                        start = k
                    }
                } else { split.append(l) }
            }
            lines = split
            var changed = true
            var rounds = 0
            while changed && rounds < 4 {
                changed = false; rounds += 1
                for r in regions {
                    for l in lines where !l.used {
                        if belongsToFigure(l, r, allLines: lines) {
                            l.used = true; r.lines.append(l); r.box = r.box.union(l.box); changed = true
                        }
                    }
                }
            }
            lines = lines.filter { !$0.used }
            lines.forEach { $0.used = false }
            regions.forEach { r in r.lines.forEach { $0.used = false } }
            for g in rotated {
                if let r = regions.min(by: { $0.box.distance(to: g.box) < $1.box.distance(to: g.box) }), r.box.distance(to: g.box) < 30 {
                    r.rotated.append(g); r.box = r.box.union(g.box)
                }
            }
            // Regions that grew into each other become one.
            regions = DocumentLayout.mergeOverlapping(regions)
        } else if !rotated.isEmpty {
            // Rotated text without graphics: keep it in the flow as it reads.
            lines += buildLines(rotated.map { var g = $0; g.angle = 0; return g }, page: src.index, pageWidth: src.width)
        }
        page.regions = regions.sorted { $0.box.maxY > $1.box.maxY }
        glyphs.removeAll()
        let (ordered, gutter) = readingOrder(lines, pageWidth: src.width)
        page.lines = ordered
        page.gutter = gutter
        page.twoColumn = gutter != nil
        return page
    }

    private static func mergeOverlapping(_ regions: [GraphicsRegion]) -> [GraphicsRegion] {
        var rs = regions
        var merged = true
        while merged {
            merged = false
            outer: for i in rs.indices {
                for j in rs.indices where j > i {
                    if rs[i].box.intersection(rs[j].box).area > 0.2 * min(rs[i].box.area, rs[j].box.area) {
                        rs[i].paths += rs[j].paths; rs[i].images += rs[j].images
                        rs[i].lines += rs[j].lines; rs[i].rotated += rs[j].rotated
                        rs[i].box = rs[i].box.union(rs[j].box)
                        rs.remove(at: j)
                        merged = true
                        break outer
                    }
                }
            }
        }
        return rs
    }

    private func belongsToFigure(_ l: TextLine, _ r: GraphicsRegion, allLines: [TextLine]) -> Bool {
        let inner = r.box.expanded(2)
        let inside = l.glyphs.filter { inner.contains(Point($0.box.midX, $0.box.midY)) }.count
        if inside == l.glyphs.count { return true }
        if Double(inside) >= 0.7 * Double(l.glyphs.count) && l.box.width < r.box.width * 1.2 { return true }
        // Short labels just outside the drawing (axis labels, tick labels, legends).
        let firstWord = l.words.first?.text ?? ""
        if firstWord.hasPrefix("Figure") || firstWord.hasPrefix("Fig.") || firstWord.hasPrefix("Table") { return false }
        if r.images.count > 0 && r.paths.isEmpty { return false }   // text next to a photo is not its label
        // Headings and body-size bold text next to a figure are not labels.
        if l.glyphs.contains(where: { style($0).bold }) && l.size >= metricsGuessSize { return false }
        let near = r.box.distance(to: l.box) < max(14, 1.4 * l.size)
        let short = l.width < max(120, 0.35 * r.box.width) && l.words.count <= 6
        // A label sits within the drawing's width (a line of the surrounding text starts at the margin).
        let within = l.box.minX >= r.box.minX - 3 * l.size && l.box.maxX <= r.box.maxX + 3 * l.size
        guard within else { return false }
        let overlapsX = l.box.xOverlap(r.box) > 0.5 || r.box.contains(Point(l.box.midX, r.box.midY))
        let overlapsY = l.box.yOverlap(r.box) > 0.5
        return near && short && (overlapsX || overlapsY)
    }

    /// Four rules that meet at their ends: an \fbox or a framed paragraph.
    static func frames(from rules: [Rule]) -> [Box] {
        let hs = rules.filter { $0.horizontal }, vs = rules.filter { !$0.horizontal }
        var out: [Box] = []
        for top in hs {
            for bottom in hs where bottom.y < top.y - 3 && abs(bottom.box.minX - top.box.minX) < 1 && abs(bottom.box.maxX - top.box.maxX) < 1 {
                let l = vs.first { abs($0.box.minX - top.box.minX) < 1.5 && $0.box.maxY >= top.y - 1.5 && $0.box.minY <= bottom.y + 1.5 }
                let r = vs.first { abs($0.box.maxX - top.box.maxX) < 1.5 && $0.box.maxY >= top.y - 1.5 && $0.box.minY <= bottom.y + 1.5 }
                if l != nil && r != nil { out.append(Box(minX: top.box.minX, minY: bottom.box.minY, maxX: top.box.maxX, maxY: top.box.maxY)); break }
            }
        }
        return out
    }

    // MARK: Lines

    /// Groups glyphs into lines: exact baselines first, then small raised or lowered groups (scripts,
    /// accents, inline fractions) join the line they belong to.
    func buildLines(_ glyphs: [Glyph], page: Int, pageWidth: Double) -> [TextLine] {
        guard !glyphs.isEmpty else { return [] }
        // 1. Clusters of identical baselines.
        let sorted = glyphs.sorted { $0.y > $1.y || ($0.y == $1.y && $0.x < $1.x) }
        var clusters: [[Glyph]] = []
        var current: [Glyph] = [sorted[0]]
        var cy = sorted[0].y
        for g in sorted.dropFirst() {
            if abs(g.y - cy) <= max(0.45, 0.035 * g.size) { current.append(g) } else {
                clusters.append(current); current = [g]; cy = g.y
            }
        }
        clusters.append(current)

        // 2. Column gutter for the page.
        let gutter = findGutter(clusters, pageWidth: pageWidth)

        // 3. Split clusters at the gutter and at very wide gaps in two-column text.
        struct Cluster { var glyphs: [Glyph]; var column: Int; var y: Double; var size: Double; var box: Box }
        var parts: [Cluster] = []
        for c in clusters {
            let pieces: [(Int, [Glyph])]
            if let g = gutter {
                let crossing = c.contains { $0.box.minX < g.1 - 0.5 && $0.box.maxX > g.0 + 0.5 }
                if crossing { pieces = [(0, c)] } else {
                    let l = c.filter { $0.box.midX < (g.0 + g.1) / 2 }, r = c.filter { $0.box.midX >= (g.0 + g.1) / 2 }
                    pieces = [(1, l), (2, r)].filter { !$0.1.isEmpty }
                }
            } else { pieces = [(0, c)] }
            for (col, gs) in pieces {
                let sizes = gs.map { $0.size }
                let box = gs.reduce(Box.empty) { $0.union($1.box) }
                parts.append(Cluster(glyphs: gs, column: col, y: gs[0].y, size: mode(sizes, step: 0.1) ?? sizes[0], box: box))
            }
        }

        // 4. Attach script-like clusters to a main line.
        var attachedTo = [Int?](repeating: nil, count: parts.count)
        let bySize = parts.indices.sorted { parts[$0].glyphs.count < parts[$1].glyphs.count }
        for i in bySize {
            let c = parts[i]
            var best: (Int, Double)?
            for (j, m) in parts.enumerated() where j != i && attachedTo[j] == nil && m.column == c.column {
                let dy = abs(c.y - m.y)
                guard dy < 1.1 * m.size, dy > 0 else { continue }
                let smaller = c.size < 0.92 * m.size
                let few = c.glyphs.count <= 3
                guard smaller || few else { continue }
                if !smaller && m.glyphs.count < c.glyphs.count { continue }
                // Horizontally overlapping or next to the main line (a big operator can start the line).
                guard c.box.maxX >= m.box.minX - 1.2 * m.size && c.box.minX <= m.box.maxX + 1.2 * m.size else { continue }
                // A real line of small text (footnotes) is far below; captions are not scripts either.
                if c.glyphs.count > 12 && !smaller { continue }
                // A script follows its base: a piece of formula right over or under the line's words
                // (a denominator hanging above the next line) belongs elsewhere.
                if c.glyphs.contains(where: { isMathGlyph($0) }) && m.glyphs.contains(where: { g in
                    !isMathGlyph(g) && abs(g.y - m.y) < 0.1 * m.size
                        && min(g.box.maxX, c.box.maxX) - max(g.box.minX, c.box.minX) > 0.2 * c.size
                        && (c.box.minY > g.box.maxY - 0.5 || c.box.maxY < g.box.minY + 0.5) }) { continue }
                // Most of the script's ink must lie in the main line's band (from below the baseline to
                // above the capitals); a radical sign hangs from its origin, so the origin alone misleads.
                let bandLo = m.y - 0.45 * m.size, bandHi = m.y + 0.95 * m.size
                let h = max(c.box.height, 0.1)
                let ov = max(0, min(c.box.maxY, bandHi) - max(c.box.minY, bandLo)) / h
                guard ov >= 0.45 else { continue }
                let score = (1 - ov) * m.size + abs(c.box.midY - (m.y + 0.3 * m.size))
                if best == nil || score < best!.1 { best = (j, score) }
            }
            if let b = best { attachedTo[i] = b.0 }
        }
        /// Whether following attachments from j arrives at i (attaching i to j would close a loop).
        func leadsTo(_ j: Int, _ i: Int) -> Bool {
            var k = j, n = 0
            while n <= parts.count { if k == i { return true }; guard let a = attachedTo[k] else { return false }; k = a; n += 1 }
            return true
        }
        /// TeX centres a big operator on the axis of its line, a quarter of the size above the
        /// baseline. That tells its line even where nothing else does: an integral that starts a
        /// display stands left of the rest, behind its limits, and reaches down to the text below.
        func isOperator(_ g: Glyph) -> Bool {
            let s = style(g)
            // The font's own codes aren't Unicode yet here.
            guard s.math == .bigSymbols, let c = TeXEncodings.decode(g.text, style: s).0.first else { return false }
            return Symbols.bigOperators.contains(c)
        }
        func attachOperators() {
            for (i, c) in parts.enumerated() where attachedTo[i] == nil && c.glyphs.allSatisfy({ isOperator($0) }) {
                var best: (Int, Double)?
                for (j, m) in parts.enumerated() where j != i && attachedTo[j] == nil && m.column == c.column && m.size > 0.9 * c.size {
                    let off = abs(c.box.midY - (m.y + 0.25 * m.size))
                    guard off < 0.2 * m.size, best == nil || off < best!.1, !leadsTo(j, i) else { continue }
                    // Formula within reach: the operator's limits can stand between them.
                    guard m.glyphs.contains(where: { g in
                        isMathGlyph(g) && max(g.box.minX - c.box.maxX, c.box.minX - g.box.maxX) < 4 * m.size
                    }) else { continue }
                    best = (j, off)
                }
                if let b = best { attachedTo[i] = b.0 }
            }
        }
        /// The vertical gap between a piece and the nearest of the glyphs that overlap it horizontally.
        func inkGap(_ c: Cluster, _ gs: [Glyph], reach: Double) -> Double? {
            gs.filter { $0.box.maxX > c.box.minX - reach && $0.box.minX < c.box.maxX + reach }
                .map { g in max(0, c.box.minY - g.box.maxY, g.box.minY - c.box.maxY) }.min()
        }
        // Small formula pieces that hang further than a line from their baseline (nested fractions
        // and scripts in running text) join the nearest line that overlaps them horizontally.
        // A digit or two in a small size (the bottom of a nested fraction) joins the piece of formula
        // nearest to it.
        attachOperators()
        let typical = mode(parts.filter { $0.glyphs.count >= 8 }.map { $0.size }, step: 0.1) ?? 10
        for (i, c) in parts.enumerated() where attachedTo[i] == nil && c.glyphs.count <= 2 && c.size < 0.7 * typical
            && !c.glyphs.contains(where: { isMathGlyph($0) }) {
            var best: (Int, Double)?
            for (j, p) in parts.enumerated() where j != i && p.column == c.column {
                for g in p.glyphs where isMathGlyph(g) {
                    let dx = abs(g.box.midX - c.box.midX), dy = abs(g.y - c.y)
                    guard dx < 1.5 * typical, dy < 1.2 * typical else { continue }
                    if best == nil || hypot(dx, dy) < best!.1 { best = (j, hypot(dx, dy)) }
                }
            }
            if let b = best, !leadsTo(b.0, i) { attachedTo[i] = b.0 }
        }
        for (i, c) in parts.enumerated() where attachedTo[i] == nil && c.glyphs.count <= 16 && c.glyphs.contains(where: { isMathGlyph($0) }) {
            var best: (Int, Double, Bool)?      // line, score, formula ink nearest
            for (j, m) in parts.enumerated() where j != i && attachedTo[j] == nil && m.column == c.column && m.glyphs.count >= 4 {
                let dy = abs(c.y - m.y)
                // Small pieces, or big operators and delimiters (whose glyph size says nothing of their height).
                let big = c.glyphs.allSatisfy { style($0).math == .bigSymbols || $0.piece }
                guard c.size <= 0.78 * m.size || (big && c.box.minY < m.y + m.size && c.box.maxY > m.y - 0.5 * m.size), dy < 2.0 * m.size,
                      c.box.minX >= m.box.minX - 0.5 * m.size, c.box.maxX <= m.box.maxX + 0.5 * m.size else { continue }
                // The nearest ink above or below the piece decides (a limit hangs under its operator,
                // closer to it than to a table row below), then the nearest baseline.
                let gap = inkGap(c, m.glyphs, reach: 0.3 * m.size)
                let score = (gap ?? m.size) + 0.01 * dy
                let mathInk = gap != nil && inkGap(c, m.glyphs.filter { isMathGlyph($0) }, reach: 0.3 * m.size) == gap
                if best == nil || score < best!.1 { best = (j, score, mathInk) }
            }
            // A piece of formula nearer to other formula ink (its operator, the numerator over it) than
            // to a line of prose goes with the formula, even a cluster of its own.
            // Only a piece set smaller than the text (a whole row of a display is not one), or a big
            // operator or delimiter.
            let big = c.glyphs.allSatisfy { style($0).math == .bigSymbols || $0.piece }
            let formula = parts.indices.filter { j in j != i && parts[j].column == c.column && !leadsTo(j, i) }
                .compactMap { j in inkGap(c, parts[j].glyphs.filter { isMathGlyph($0) }, reach: 0.2 * c.size).map { (j, $0) } }
                .min { $0.1 < $1.1 }
            if big || c.size < 0.85 * typical, let f = formula, f.1 < 1.2 * c.size,
               best == nil || f.1 + 0.5 < best!.1 || (!best!.2 && f.0 != best!.0) {
                best = (f.0, f.1, true)
            }
            if let b = best, !leadsTo(b.0, i) { attachedTo[i] = b.0 }
        }
        // Resolve chains (a script attached to a script).
        func root(_ i: Int) -> Int { var i = i; var n = 0; while let a = attachedTo[i], n < 10 { i = a; n += 1 }; return i }
        var lineGlyphs: [Int: [Glyph]] = [:]
        for i in parts.indices { lineGlyphs[root(i), default: []] += parts[i].glyphs }
        var lines: [TextLine] = []
        for (r, gs) in lineGlyphs {
            let m = parts[r]
            lines.append(TextLine(glyphs: gs, page: page, column: m.column, baseline: m.y, size: m.size))
        }
        return lines
    }

    /// A vertical strip in the middle of the page with no ink on most lines: the column gutter.
    private func findGutter(_ clusters: [[Glyph]], pageWidth: Double) -> (Double, Double)? {
        let lineClusters = clusters.filter { $0.count >= 4 }
        guard lineClusters.count >= 12 else { return nil }
        var minX = Double.infinity, maxX = -Double.infinity
        for c in lineClusters { for g in c { minX = min(minX, g.box.minX); maxX = max(maxX, g.box.maxX) } }
        let w = maxX - minX
        guard w > 200 else { return nil }
        let bins = Int(w) + 1
        var ink = [Int](repeating: 0, count: bins)
        for c in lineClusters {
            var covered = [Bool](repeating: false, count: bins)
            for g in c {
                let a = max(0, Int(g.box.minX - minX)), b = min(bins - 1, Int(g.box.maxX - minX))
                if a <= b { for k in a...b { covered[k] = true } }
            }
            for k in 0..<bins where covered[k] { ink[k] += 1 }
        }
        let lo = Int(0.3 * w), hi = Int(0.7 * w)
        guard hi > lo else { return nil }
        var best: (Int, Int)?
        var k = lo
        let threshold = max(1, lineClusters.count / 12)
        while k <= hi {
            if ink[k] <= threshold {
                var e = k
                while e + 1 < bins && ink[e + 1] <= threshold { e += 1 }
                var s = k
                while s - 1 >= 0 && ink[s - 1] <= threshold { s -= 1 }
                if best == nil || (e - s) > (best!.1 - best!.0) { best = (s, e) }
                k = e + 1
            } else { k += 1 }
        }
        guard let b = best, b.1 - b.0 >= 4, b.1 - b.0 < Int(0.2 * w) else { return nil }
        // Both columns must be well used.
        let leftInk = ink[0..<b.0].reduce(0, +), rightInk = ink[(b.1 + 1)...].reduce(0, +)
        guard leftInk > 0, rightInk > 0, Double(min(leftInk, rightInk)) > 0.25 * Double(max(leftInk, rightInk)) else { return nil }
        let leftLines = lineClusters.filter { c in c.allSatisfy { $0.box.maxX < minX + Double(b.0) + 1 } }.count
        let rightLines = lineClusters.filter { c in c.allSatisfy { $0.box.minX > minX + Double(b.1) - 1 } }.count
        guard leftLines >= 5, rightLines >= 5 else { return nil }
        return (minX + Double(b.0), minX + Double(b.1))
    }

    /// Lines in reading order: full-width lines split the page into bands; in each band the left
    /// column is read before the right one.
    private func readingOrder(_ lines: [TextLine], pageWidth: Double) -> ([TextLine], Double?) {
        let hasColumns = lines.contains { $0.column != 0 }
        let byY = lines.sorted { $0.baseline > $1.baseline || ($0.baseline == $1.baseline && $0.left < $1.left) }
        guard hasColumns else { return (byY, nil) }
        var out: [TextLine] = []
        var left: [TextLine] = [], right: [TextLine] = []
        for l in byY {
            if l.column == 0 {
                out += left; out += right; left = []; right = []
                out.append(l)
            } else if l.column == 1 { left.append(l) } else { right.append(l) }
        }
        out += left; out += right
        let gl = lines.filter { $0.column == 1 }.map { $0.box.maxX }.max() ?? 0
        let gr = lines.filter { $0.column == 2 }.map { $0.box.minX }.min() ?? 0
        return (out, (gl + gr) / 2)
    }

    // MARK: Headers and footers

    private func detectHeadersAndFooters() {
        func signature(_ l: TextLine) -> String {
            l.text.replacingOccurrences(of: #"[0-9]+"#, with: "#", options: .regularExpression)
                .replacingOccurrences(of: #"\b[ivxlc]+\b"#, with: "#", options: .regularExpression)
        }
        func isPageNumber(_ l: TextLine) -> Bool {
            let t = l.text.trimmingCharacters(in: .whitespaces)
            return t.range(of: #"^(page\s+)?([0-9]+|[ivxlcIVXLC]+)(\s+(of|/)\s+[0-9]+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
                || t.range(of: #"^[–—-]\s*[0-9]+\s*[–—-]$"#, options: .regularExpression) != nil
        }
        var topCandidates: [(Int, TextLine)] = [], bottomCandidates: [(Int, TextLine)] = []
        for (pi, p) in pages.enumerated() {
            let ls = p.lines.sorted { $0.baseline > $1.baseline }
            guard ls.count >= 2 else {
                if let only = ls.first, isPageNumber(only), only.baseline < p.height * 0.15 { bottomCandidates.append((pi, only)) }
                continue
            }
            let top = ls[0], second = ls[1]
            if top.baseline - second.baseline > 1.9 * top.size, top.baseline > p.height * 0.8, top.glyphs.count < 120 {
                topCandidates.append((pi, top))
            }
            let bottom = ls[ls.count - 1], above = ls[ls.count - 2]
            if above.baseline - bottom.baseline > 1.9 * bottom.size, bottom.baseline < p.height * 0.2, bottom.glyphs.count < 120 {
                bottomCandidates.append((pi, bottom))
            }
        }
        func repeated(_ cands: [(Int, TextLine)]) -> Set<ObjectIdentifier> {
            var counts: [String: Int] = [:]
            for (_, l) in cands { counts[signature(l), default: 0] += 1 }
            var out = Set<ObjectIdentifier>()
            for (_, l) in cands where isPageNumber(l) || (counts[signature(l)] ?? 0) >= 2 { out.insert(ObjectIdentifier(l)) }
            return out
        }
        let heads = repeated(topCandidates), foots = repeated(bottomCandidates)
        for p in pages {
            p.header = p.lines.filter { heads.contains(ObjectIdentifier($0)) }
            p.footer = p.lines.filter { foots.contains(ObjectIdentifier($0)) }
            p.lines.removeAll { heads.contains(ObjectIdentifier($0)) || foots.contains(ObjectIdentifier($0)) }
        }
    }

    // MARK: Metrics

    private func measure() -> BodyMetrics {
        var m = BodyMetrics()
        var sizeCounts: [Double: Int] = [:]
        var allLines: [TextLine] = []
        for p in pages { allLines += p.lines }
        for l in allLines {
            for g in l.glyphs where style(g).math == nil && abs(g.y - l.baseline) < 0.5 {
                sizeCounts[(g.size * 10).rounded() / 10, default: 0] += 1
            }
        }
        if let best = sizeCounts.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) { m.size = best.key }
        let s = m.size
        m.classSize = abs(s - 10.95) < 0.3 ? 11 : abs(s - 11.96) < 0.3 ? 12 : abs(s - 9.96) < 0.3 ? 10 : Int(s.rounded())
        // A scaled main font: the nominal size times a usual scale factor.
        if ![10, 11, 12].contains(m.classSize) || (abs(s - 9.96) > 0.06 && abs(s - 10.91) > 0.06 && abs(s - 11.96) > 0.06) {
            search: for scale in [0.95, 0.92, 0.9, 0.88, 1.05, 1.1] {
                for (cls, bp) in [(10, 9.9626), (11, 10.9091), (12, 11.9552)] where abs(s - bp * scale) < 0.05 {
                    m.classSize = cls; m.fontScale = scale; break search
                }
            }
        }
        let body = allLines.filter { abs($0.size - s) < 0.35 && $0.glyphs.count >= 3 }

        // Baseline skip: distances between consecutive body lines of a column.
        var skips: [Double] = []
        for p in pages {
            let ls = p.lines.filter { abs($0.size - s) < 0.35 }
            for (a, b) in zip(ls, ls.dropFirst()) where a.column == b.column {
                let d = a.baseline - b.baseline
                if d > 0.9 * s && d < 1.8 * s { skips.append(d) }
            }
        }
        m.baselineSkip = mode(skips, step: 0.05) ?? 1.2 * s

        m.twoColumn = pages.contains { $0.twoColumn } && pages.filter { $0.twoColumn }.count * 2 >= max(1, pages.filter { $0.lines.count > 10 }.count)
        let columns = m.twoColumn ? [1, 2] : [0]
        for col in columns {
            let all = body.filter { m.twoColumn ? $0.column == col : true }
            guard !all.isEmpty else { m.columnLefts.append(72); m.columnRights.append(540); m.columnWidths.append(468); continue }
            // The left margin: the leftmost place where several lines start (indented lists and
            // quotations start further right; a stray label further left is rare and alone).
            // Headings start at the margin too, so every line counts here.
            // Prose only: code (and listing line numbers, which hang outside the block) can start anywhere.
            func prose(_ l: TextLine) -> Bool {
                let letters = l.glyphs.filter { $0.text.first?.isLetter == true }
                return letters.count >= 2 && letters.filter { style($0).mono }.count * 2 < letters.count
            }
            let lefts = (allLines.filter { $0.glyphs.count >= 2 && prose($0) && (m.twoColumn ? $0.column == col : true) }.map { $0.left }
                         + all.filter(prose).map { $0.left }).sorted()
            guard !lefts.isEmpty else { m.columnLefts.append(72); m.columnRights.append(540); m.columnWidths.append(468); continue }
            var left = lefts[0]
            for x in lefts {
                let n = lefts.filter { abs($0 - x) < 0.8 }.count
                if n >= 2 || lefts.count < 3 { left = mode(lefts.filter { abs($0 - x) < 0.8 }, step: 0.1) ?? x; break }
            }
            // The right margin: where lines that start at the margin and run full width end.
            let atMargin = all.filter { abs($0.left - left) < 1 || ($0.left - left > 0.8 * s && $0.left - left < 2.5 * s) }
            let rights = atMargin.map { $0.right }
            let maxRight = rights.isEmpty ? left + 300 : percentile(rights, 0.95)
            let full = rights.filter { $0 > maxRight - 1.5 }
            // Justified lines end at the margin; the reported advances can fall a little short of it.
            let right = full.isEmpty ? maxRight : percentile(full, 0.8)
            m.columnLefts.append(left); m.columnRights.append(right); m.columnWidths.append(right - left)
            let fullFraction = Double(rights.filter { $0 > right - 1 }.count) / Double(max(1, rights.count))
            if fullFraction < 0.25 && rights.count > 10 { m.raggedRight = true }
        }
        m.left = m.columnLefts.first ?? 72
        m.right = m.columnRights.last ?? 540
        // Few lines reach the right margin (short paragraphs, lists): the page numbers, centred under
        // the text block, give its middle.
        if !m.twoColumn {
            let full = body.filter { $0.right > m.right - 1.5 && abs($0.left - m.left) < 1 && $0.width > 0.8 * (m.right - m.left) }.count
            let centres = pages.flatMap { $0.footer }.filter { $0.text.range(of: #"^[0-9ivxlc]+$"#, options: .regularExpression) != nil }
                .map { ($0.left + $0.right) / 2 }
            if full < 4, !centres.isEmpty {
                let c = median(centres)
                if c > m.left { m.right = 2 * c - m.left; m.columnRights = [m.right]; m.columnWidths = [m.right - m.left] }
            }
        }
        // A sparse page's short text is not evidence of a narrow text column. Include its
        // graphics in the observed block, otherwise side-by-side images exceed \linewidth.
        if !m.twoColumn && body.count < 4 {
            for page in pages {
                for region in page.regions where region.box.minX >= m.left - 1 && region.box.maxX <= page.width + 1 {
                    m.right = max(m.right, region.box.maxX)
                }
            }
            m.columnRights = [m.right]; m.columnWidths = [m.right - m.left]
        }
        if m.twoColumn, m.columnRights.count == 2 { m.columnSep = m.columnLefts[1] - m.columnRights[0] }

        // Paragraph indent: first lines that start a bit right of the column edge.
        var indents: [Double] = []
        for l in body {
            if l.words.count >= 2, let label = l.words.first?.text,
               Symbols.listBullets.contains(label) || label.range(of: #"^\(?[0-9a-zA-Z]+[.)]$"#, options: .regularExpression) != nil { continue }
            let col = m.twoColumn ? max(0, l.column - 1) : 0
            guard col < m.columnLefts.count else { continue }
            let d = l.left - m.columnLefts[col]
            if d > 0.8 * s && d < 3 * s { indents.append(d) }
        }
        m.parIndent = mode(indents, step: 0.1) ?? (s < 10.5 ? 15 : s < 11.5 ? 17.62 : 18)

        // Vertical extent of the text block.
        var tops: [Double] = [], bottoms: [Double] = []
        for p in pages {
            let ls = p.lines
            if let t = ls.map({ $0.baseline }).max() { tops.append(t) }
            if let b = ls.map({ $0.baseline }).min() { bottoms.append(b) }
        }
        // Pages whose first line sits at the very top (chapter openings start lower).
        m.top = tops.max() ?? 720
        m.bottom = bottoms.min() ?? 72
        return m
    }
}
