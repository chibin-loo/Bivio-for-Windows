import Foundation

/// Classification of a document's lines and graphics into elements.
enum FlowItem {
    case line(TextLine)
    case object(Element)
    case pageEnd(Int)
}

extension Reconstructor {
    var m: BodyMetrics { layout.metrics }

    // MARK: Geometry helpers

    func columnBounds(_ l: TextLine) -> (Double, Double) {
        if m.twoColumn && l.column > 0 && l.column - 1 < m.columnLefts.count {
            return (m.columnLefts[l.column - 1], m.columnRights[l.column - 1])
        }
        return (m.left, m.right)
    }

    func columnBounds(page: Int, box: Box) -> (Double, Double) {
        if m.twoColumn, let g = layout.pages[page].gutter, m.columnLefts.count == 2 {
            if box.maxX < g { return (m.columnLefts[0], m.columnRights[0]) }
            if box.minX > g { return (m.columnLefts[1], m.columnRights[1]) }
        }
        return (m.left, m.right)
    }

    func isCentered(_ l: TextLine) -> Bool {
        let (left, right) = columnBounds(l)
        let lg = l.left - left, rg = right - l.right
        return lg > 1.2 * m.size && rg > 1.2 * m.size && abs(lg - rg) < max(3, 0.04 * (right - left))
    }

    func isFullWidth(_ l: TextLine) -> Bool {
        let (_, right) = columnBounds(l)
        return l.right > right - 0.8 * m.size
    }

    func indentOf(_ l: TextLine) -> Double { l.left - columnBounds(l).0 }

    func boldFraction(_ l: TextLine) -> Double {
        let text = l.glyphs.filter { layout.style($0).math == nil }
        guard !text.isEmpty else { return 0 }
        return Double(text.filter { layout.style($0).bold }.count) / Double(text.count)
    }

    func mathFraction(_ l: TextLine) -> Double {
        guard !l.glyphs.isEmpty else { return 0 }
        return Double(l.glyphs.filter { layout.isMathGlyph($0) }.count) / Double(l.glyphs.count)
    }

    func monoFraction(_ l: TextLine) -> Double {
        guard !l.glyphs.isEmpty else { return 0 }
        return Double(l.glyphs.filter { layout.style($0).mono }.count) / Double(l.glyphs.count)
    }

    /// A sub-line made of some of a line's glyphs.
    func subLine(_ l: TextLine, _ glyphs: [Glyph]) -> TextLine {
        TextLine(glyphs: glyphs, page: l.page, column: l.column, baseline: l.baseline, size: l.size)
    }

    // MARK: Driver

    func analyze() {
        // TeX math fonts: give unmapped codes their symbols back.
        for p in layout.pages {
            for l in p.lines { decode(l) }
            for r in p.regions { r.lines.forEach { decode($0) } }
        }
        learnHeadings()
        var flow: [FlowItem] = []
        for page in layout.pages {
            extractFootnotes(page)
            var objects: [Element] = []
            objects += detectTables(page)
            objects += detectFigures(page)
            objects += detectFramed(page)
            flow += pageFlow(page, objects: objects)
            flow.append(.pageEnd(page.index))
        }
        classify(flow)
        settleUndecidedDisplays()
        stats["elements"] = elements.count
    }

    private func decode(_ l: TextLine) {
        var changed = false
        for i in l.glyphs.indices {
            let st = layout.style(l.glyphs[i])
            let (t, piece) = TeXEncodings.decode(l.glyphs[i].text, style: st)
            if t != l.glyphs[i].text { l.glyphs[i].text = t; changed = true }
            if piece { l.glyphs[i].spaceBefore = false; l.glyphs[i].piece = true }
        }
        if changed { l.invalidateWords() }
    }

    /// Lines and objects of one page in reading order.
    private func pageFlow(_ page: PageLayout, objects: [Element]) -> [FlowItem] {
        var items: [(col: Int, y: Double, item: FlowItem)] = []
        for l in page.lines where !l.used { items.append((l.column, l.baseline + 0.7 * l.size, .line(l))) }
        for o in objects {
            var col = 0
            if page.twoColumn, let g = page.gutter {
                let b = boxOf(o)
                if b.maxX < g + 2 { col = 1 } else if b.minX > g - 2 { col = 2 } else { col = 0 }
            }
            items.append((col, o.top, .object(o)))
        }
        guard page.twoColumn else {
            return items.sorted { $0.y > $1.y }.map { $0.item }
        }
        // Bands separated by full-width items; left column before right in each band.
        let sorted = items.sorted { $0.y > $1.y }
        var out: [FlowItem] = []
        var left: [FlowItem] = [], right: [FlowItem] = []
        for it in sorted {
            switch it.col {
            case 0: out += left; out += right; left = []; right = []; out.append(it.item)
            case 1: left.append(it.item)
            default: right.append(it.item)
            }
        }
        return out + left + right
    }

    func boxOf(_ e: Element) -> Box {
        switch e.kind {
        case .table(let t): return t.box
        case .figure(let f): return f.box
        case .framed(_, let b): return b
        default: return Box(minX: m.left, minY: e.top - 10, maxX: m.right, maxY: e.top)
        }
    }

    // MARK: Headings

    func headingKey(_ l: TextLine) -> String {
        let main = l.glyphs.filter { layout.style($0).math == nil }
        let st = main.first.map { layout.style($0) }
        return "\(Int((l.size * 10).rounded()))-\(st?.bold ?? false)-\(st?.italic ?? false)-\(st?.smallCaps ?? false)"
    }

    /// "2.1" from "2.1 Methods", with the gap TeX leaves after a section number.
    func headingNumber(_ l: TextLine) -> (String, [Glyph])? {
        let ws = l.words
        guard ws.count >= 2 else { return nil }
        let first = ws[0].text
        guard first.range(of: #"^([0-9]+(\.[0-9]+)*|[A-Z](\.[0-9]+)*)\.?$"#, options: .regularExpression) != nil else { return nil }
        let gap = ws[1].left - ws[0].right
        let recognizedHeading = ws[1].glyphs.first?.forceSpaceBefore == true && boldFraction(l) > 0.85 && l.size > 1.12 * m.size
        guard gap > 0.55 * l.size || recognizedHeading else { return nil }
        let rest = ws[1...].flatMap { Array($0.glyphs) }
        return (first.hasSuffix(".") ? String(first.dropLast()) : first, rest)
    }

    func isHeadingCandidate(_ l: TextLine) -> Bool {
        guard l.glyphs.count >= 1, l.glyphs.count < 140 else { return false }
        // Bold or larger; a numbered line only a little larger counts too (some styles, and fonts
        // without a bold cut, set headings in regular weight).
        let bigger = l.size > 1.12 * m.size || (l.size > 1.04 * m.size && headingNumber(l) != nil)
        let bold = boldFraction(l) > 0.85
        guard bigger || bold else { return false }
        if mathFraction(l) > 0.5 { return false }
        if monoFraction(l) > 0.8 { return false }
        let (left, _) = columnBounds(l)
        let atLeft = abs(l.left - left) < 1.5
        return atLeft || isCentered(l) || headingNumber(l) != nil
    }

    private func learnHeadings() {
        var votes: [String: [Int: Int]] = [:]
        for p in layout.pages {
            for l in p.lines where isHeadingCandidate(l) {
                if l.text.range(of: #"^(Chapter|CHAPTER)\s+[0-9IVX]+"#, options: .regularExpression) != nil { hasChapters = true }
                guard let (num, _) = headingNumber(l) else { continue }
                let depth = num.split(separator: ".").count
                votes[headingKey(l), default: [:]][depth, default: 0] += 1
            }
        }
        for (k, v) in votes { headingStyles[k] = v.max { $0.value < $1.value }!.key - (hasChapters ? 1 : 0) }
    }

    /// Section level: 0 chapter, 1 section, 2 subsection, 3 subsubsection, 4 paragraph.
    func headingLevel(_ l: TextLine, number: String?) -> Int {
        if let n = number {
            let depth = n.split(separator: ".").count
            // With chapters, "2.1" is a section.
            return hasChapters ? depth - 1 : depth
        }
        if let d = headingStyles[headingKey(l)] { return d }
        let r = l.size / m.size
        if hasChapters && r > 1.9 { return 0 }
        if r > 1.3 { return 1 }
        if r > 1.08 { return 2 }
        return 3
    }

    // MARK: Footnotes

    private func extractFootnotes(_ page: PageLayout) {
        guard let ri = page.rules.indices.filter({ i in
            let r = page.rules[i]
            guard r.horizontal, r.thickness < 0.7 else { return false }
            let (left, right) = columnBounds(page: page.index, box: r.box)
            let w = right - left
            return abs(r.box.minX - left) < 2.5 && r.length > 0.12 * w && r.length < 0.62 * w
                && page.lines.contains { $0.baseline < r.y && $0.baseline > r.y - 4 * m.size && $0.size < 0.95 * m.size && $0.box.xOverlap(r.box) > 0 }
                && !page.lines.contains { $0.baseline < r.y - 2 && $0.size >= 0.98 * m.size && $0.box.minX < r.box.maxX && $0.column == page.lines.first { $0.box.xOverlap(r.box) > 0 }?.column }
        }).min(by: { page.rules[$0].y > page.rules[$1].y }) else { return }
        let rule = page.rules[ri]
        consumedRules[page.index, default: []].insert(ri)
        let (left, right) = columnBounds(page: page.index, box: rule.box)
        let below = page.lines.filter { $0.baseline < rule.y && $0.box.minX >= left - 2 && $0.box.maxX <= right + 2 }
            .sorted { $0.baseline > $1.baseline }
        guard !below.isEmpty else { return }
        footnoteRuleY[page.index] = rule.y
        footnoteSpan[page.index] = (below.first!.baseline, below.last!.baseline)
        var notes: [(mark: String, lines: [TextLine])] = []
        for l in below {
            let first = l.glyphs.first!
            let raised = first.y - l.baseline > 0.15 * l.size || first.size < 0.8 * l.size && first.y > l.baseline + 0.5
            if raised {
                let markGlyphs = l.glyphs.prefix { $0.y - l.baseline > 0.15 * l.size || ($0.size < 0.8 * l.size && $0.y > l.baseline + 0.5) }
                let mark = markGlyphs.map { $0.text }.joined()
                let rest = Array(l.glyphs.dropFirst(markGlyphs.count))
                notes.append((mark, rest.isEmpty ? [] : [subLine(l, rest)]))
            } else if !notes.isEmpty {
                notes[notes.count - 1].lines.append(l)
            } else {
                notes.append(("", [l]))
            }
            l.used = true
        }
        for n in notes where !n.mark.isEmpty {
            let latex = inline.render(n.lines, rules: [], baseStyle: inline.contextStyle(n.lines))
            inline.footnotes.append(FootnoteRef(page: page.index, mark: n.mark, latex: latex))
        }
        stats["footnotes", default: 0] += notes.count
    }

    // MARK: Figures

    private func detectFigures(_ page: PageLayout) -> [Element] {
        var regions = page.regions
        guard !regions.isEmpty else { return [] }
        // Drawings side by side are one drawing (one tikzpicture keeps their places exactly);
        // images side by side stay panels.
        var merged = true
        while merged {
            merged = false
            outer: for i in regions.indices where regions[i].images.isEmpty {
                for j in regions.indices where j != i && regions[j].images.isEmpty {
                    let a = regions[i].box, b = regions[j].box
                    if a.yOverlap(b) > 0.4 && a.distance(to: b) < 0.45 * (m.right - m.left) {
                        regions[i].paths += regions[j].paths; regions[i].lines += regions[j].lines
                        regions[i].rotated += regions[j].rotated; regions[i].box = a.union(b)
                        regions.remove(at: j); merged = true; break outer
                    }
                }
            }
        }
        // Side-by-side regions (panels) become one figure.
        var groups: [[GraphicsRegion]] = []
        regions.sort { $0.box.minX < $1.box.minX }
        for r in regions {
            if let gi = groups.firstIndex(where: { g in g.contains { $0.box.yOverlap(r.box) > 0.5 && $0.box.distance(to: r.box) < 0.45 * (m.right - m.left) } }) {
                groups[gi].append(r)
            } else { groups.append([r]) }
        }
        let figs = groups.map { FigureBlock(regions: $0.sorted { $0.box.minX < $1.box.minX }) }
        // Captions, page-wide: each "Figure N" line goes to the nearest drawing above it, or else
        // the nearest one below it.
        let skip = m.baselineSkip
        let captionLines = page.lines.filter { !$0.used && isCaptionStart($0, words: ["Figure", "Fig.", "FIGURE", "FIG."]) }
            .sorted { $0.baseline > $1.baseline }
        var taken = Set<Int>()
        for c in captionLines {
            func overlaps(_ f: FigureBlock) -> Bool { c.box.xOverlap(f.box) > 0 || abs(c.box.midX - f.box.midX) < 0.5 * max(f.box.width, c.box.width) }
            let above = figs.indices.filter { !taken.contains($0) && figs[$0].box.minY > c.box.maxY && figs[$0].box.minY - c.box.maxY < 3.5 * skip && overlaps(figs[$0]) }
                .min { figs[$0].box.minY - c.box.maxY < figs[$1].box.minY - c.box.maxY }
            let below = figs.indices.filter { !taken.contains($0) && c.box.minY > figs[$0].box.maxY && c.box.minY - figs[$0].box.maxY < 3 * skip && overlaps(figs[$0]) }
                .min { c.box.minY - figs[$0].box.maxY < c.box.minY - figs[$1].box.maxY }
            guard let fi = above ?? below else { continue }
            taken.insert(fi)
            let fig = figs[fi]
            fig.captionAbove = above == nil
            fig.caption = gatherCaption(c, page: page)
            fig.number = c.words.count > 1 ? c.words[1].text.trimmingCharacters(in: CharacterSet(charactersIn: ":.")) : nil
            // Sub-captions "(a) …" between the panels and the caption, split by panel.
            if !fig.captionAbove && fig.regions.count > 1 {
                let subs = page.lines.filter { l in !l.used && l.baseline > c.baseline && l.baseline < fig.box.minY && l.text.hasPrefix("(") && l.box.xOverlap(fig.box) > 0 }
                for s in subs {
                    s.used = true
                    fig.subcaptions = fig.regions.map { r in
                        let gs = s.glyphs.filter { $0.box.midX >= r.box.minX - 20 && $0.box.midX <= r.box.maxX + 20 }
                        return gs.isEmpty ? [] : [subLine(s, gs)]
                    }
                }
            }
        }
        var out: [Element] = []
        for fig in figs {
            var box = fig.box
            for l in fig.caption { box = box.union(l.box) }
            let e = Element(.figure(fig), page: page.index, top: box.maxY)
            e.number = fig.number
            if let n = fig.number { e.label = "fig:" + slug(n) }
            e.wide = m.twoColumn && fig.box.width > (m.columnWidths.first ?? 1e9) + 20
            e.floatSpec = floatSpec(box, page: page)
            out.append(e)
        }
        stats["figures", default: 0] += out.count
        return out
    }

    /// "Figure 3: …" or "Table 2. …", not a sentence that starts with "Table 2 shows".
    func isCaptionStart(_ l: TextLine, words: [String]) -> Bool {
        let ws = l.words
        guard ws.count >= 2, words.contains(ws[0].text) else { return false }
        let num = ws[1].text
        guard num.range(of: #"^([0-9]+|[A-Z]|[IVXLC]+)(\.[0-9]+)*[a-z]?[:.]?$"#, options: .regularExpression) != nil else { return false }
        if num.hasSuffix(":") || num.hasSuffix(".") { return true }
        if ws.count > 2, ["—", "–", "-", ":"].contains(ws[2].text) { return true }
        return isCentered(l) || ws.count == 2
    }

    func gatherCaption(_ first: TextLine, page: PageLayout) -> [TextLine] {
        var out = [first]
        first.used = true
        var last = first
        let next = page.lines.filter { !$0.used && $0.baseline < first.baseline && $0.column == first.column }.sorted { $0.baseline > $1.baseline }
        for l in next {
            if last.baseline - l.baseline > 1.35 * max(m.baselineSkip, l.size * 1.15) { break }
            if abs(l.size - first.size) > 0.5 { break }
            if isCaptionStart(l, words: ["Figure", "Fig.", "Table", "FIGURE", "TABLE"]) { break }
            out.append(l); l.used = true; last = l
        }
        return out
    }

    func floatSpec(_ box: Box, page: PageLayout) -> String {
        // Everything else on the page counts, tables and captions included (their lines are marked
        // used by then), but not the float's own caption.
        let lines = page.lines.filter { !box.expanded(1).contains($0.box) }
        let above = lines.contains { $0.box.minY > box.maxY + 2 && $0.box.xOverlap(box) > 0 }
        let belowLines = lines.contains { $0.box.maxY < box.minY - 2 && $0.box.xOverlap(box) > 0 }
        // Where the float sits, with LaTeX's other places allowed after it as fallbacks.
        if !above && !belowLines { return "p" }
        if !above { return "tbp" }
        if !belowLines { return "hbp" }
        return "htbp"
    }

    func slug(_ s: String) -> String {
        s.map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "-")).lowercased()
    }

    // MARK: Framed text

    private func detectFramed(_ page: PageLayout) -> [Element] {
        var out: [Element] = []
        for f in page.frames {
            // A frame around code is a listing frame, handled with the code.
            let inside = page.lines.filter { !$0.used && f.contains($0.box, tolerance: 1) }
            guard !inside.isEmpty else { continue }
            if inside.allSatisfy({ monoFraction($0) > 0.7 || $0.glyphs.count < 4 }) { continue }
            if page.regions.contains(where: { f.contains($0.box, tolerance: 2) }) { continue }
            for l in inside { l.used = true }
            let sorted = inside.sorted { $0.baseline > $1.baseline }
            // A frame with a "Figure N:" caption under it is the figure (a placeholder box, say).
            let skip = m.baselineSkip
            if let c = page.lines.filter({ !$0.used && isCaptionStart($0, words: ["Figure", "Fig.", "FIGURE"]) && $0.baseline < f.minY
                                          && f.minY - $0.box.maxY < 3.5 * skip && $0.box.xOverlap(f) > 0 }).max(by: { $0.baseline < $1.baseline }) {
                let fig = FigureBlock(regions: [])
                fig.framed = (sorted, f)
                fig.caption = gatherCaption(c, page: page)
                fig.number = c.words[1].text.trimmingCharacters(in: CharacterSet(charactersIn: ":."))
                var box = f
                for l in fig.caption { box = box.union(l.box) }
                let e = Element(.figure(fig), page: page.index, top: box.maxY)
                e.number = fig.number
                if let n = fig.number { e.label = "fig:" + slug(n) }
                e.floatSpec = floatSpec(box, page: page)
                out.append(e)
            } else {
                out.append(Element(.framed(lines: sorted, box: f), page: page.index, top: f.maxY))
            }
            // Its rules are part of the frame.
            for (i, r) in page.rules.enumerated() where f.expanded(1).contains(r.box) { consumedRules[page.index, default: []].insert(i) }
        }
        return out
    }
}
