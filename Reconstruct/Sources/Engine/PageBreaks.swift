import Foundation

/// TeX's page builder, run over the vertical list the classified elements imply. It settles what the
/// spacing on a page can't: whether an equation was typed after a blank line. When the equation is
/// tall and the line before it long, both readings put it in the same place (see
/// `displayFollowsBlankLine`), but they don't stretch and shrink alike and don't allow the same
/// breaks, so TeX can break the pages differently under each: the reading that breaks them where the
/// original did is the source's.
///
/// Natural heights come from the page itself, which TeX set at its natural size when the page didn't
/// fill (a ragged bottom); the stretch, shrink and penalties come from the standard classes (article,
/// report and book at 10, 11 and 12pt, as TeX Live's size1x.clo, article.cls and latex.ltx define
/// them). The model answers only for one-column documents with a ragged bottom, only for pages that
/// end short of the bottom, and only when exactly one reading reproduces the original's breaks.
extension Reconstructor {
    /// Glue in bp: natural size, stretch and shrink.
    struct Glue {
        var natural = 0.0, stretch = 0.0, shrink = 0.0
        static func pt(_ n: Double, _ st: Double = 0, _ sh: Double = 0) -> Glue {
            let k = 72 / 72.27
            return Glue(natural: n * k, stretch: st * k, shrink: sh * k)
        }
        static func + (a: Glue, b: Glue) -> Glue { Glue(natural: a.natural + b.natural, stretch: a.stretch + b.stretch, shrink: a.shrink + b.shrink) }
    }

    /// The standard classes' \normalsize vertical spacing, from size10/11/12.clo.
    struct ClassSpacing {
        let size: Int
        let topskip: Double, footnotesep: Double, ex: Double            // pt
        var footnoteSkip: Double { size == 10 ? 9.5 : size == 11 ? 11 : 12 }   // \footnotesize's \baselineskip, pt
        let aboveDisplay: Glue, aboveDisplayShort: Glue, belowDisplayShort: Glue
        let topsep: [Glue], parsep: [Glue], itemsep: [Glue]             // list levels 1, 2, 3
        let partopsep: Glue, intextsep: Glue, textfloatsep: Glue, footins: Glue
        let parskip = Glue.pt(0, 1)
        init?(size: Int) {
            self.size = size
            ex = 0.430555 * Double(size)
            switch size {
            case 10:
                topskip = 10; footnotesep = 6.65
                aboveDisplay = .pt(10, 2, 5); aboveDisplayShort = .pt(0, 3); belowDisplayShort = .pt(6, 3, 3)
                topsep = [.pt(8, 2, 4), .pt(4, 2, 1), .pt(2, 1, 1)]; parsep = [.pt(4, 2, 1), .pt(2, 1, 1), .pt(0)]
                itemsep = [.pt(4, 2, 1), .pt(2, 1, 1), .pt(2, 1, 1)]
                partopsep = .pt(2, 1, 1); intextsep = .pt(12, 2, 2); textfloatsep = .pt(20, 2, 4); footins = .pt(9, 4, 2)
            case 11:
                topskip = 11; footnotesep = 7.7
                aboveDisplay = .pt(11, 3, 6); aboveDisplayShort = .pt(0, 3); belowDisplayShort = .pt(6.5, 3.5, 3)
                topsep = [.pt(9, 3, 5), .pt(4.5, 2, 1), .pt(2, 1, 1)]; parsep = [.pt(4.5, 2, 1), .pt(2, 1, 1), .pt(0)]
                itemsep = [.pt(4.5, 2, 1), .pt(2, 1, 1), .pt(2, 1, 1)]
                partopsep = .pt(3, 1, 1); intextsep = .pt(12, 2, 2); textfloatsep = .pt(20, 2, 4); footins = .pt(10, 4, 2)
            case 12:
                topskip = 12; footnotesep = 8.4
                aboveDisplay = .pt(12, 3, 7); aboveDisplayShort = .pt(0, 3); belowDisplayShort = .pt(6.5, 3.5, 3)
                topsep = [.pt(10, 4, 6), .pt(5, 2.5, 1), .pt(2.5, 1, 1)]; parsep = [.pt(5, 2.5, 1), .pt(2.5, 1, 1), .pt(0)]
                itemsep = [.pt(5, 2.5, 1), .pt(2.5, 1, 1), .pt(2.5, 1, 1)]
                partopsep = .pt(3, 2, 2); intextsep = .pt(14, 4, 4); textfloatsep = .pt(20, 2, 4); footins = .pt(10.8, 4, 2)
            default: return nil
            }
        }
        func level(_ l: Int) -> Int { min(max(l, 1), 3) - 1 }
        /// \section is -3.5ex plus -1ex minus -.2ex before and 2.3ex plus .2ex after; lower levels 3.25ex and 1.5ex.
        func headingBefore(_ level: Int) -> Glue { .pt((level <= 1 ? 3.5 : 3.25) * ex, ex, 0.2 * ex) }
        func headingAfter(_ level: Int) -> Glue { .pt((level <= 1 ? 2.3 : 1.5) * ex, 0.2 * ex) }
        /// The \baselineskip a line of this font size (bp) was set with: the size commands' pairs.
        func baselineSkip(fontSize: Double) -> Double {
            let pt = fontSize * 72.27 / 72
            let pairs: [(Double, Double)] = [(10, 12), (10.95, 13.6), (12, size == 12 ? 14.5 : 14), (14.4, 18), (17.28, 22), (20.74, 25), (24.88, 30)]
            let skip = pairs.first { abs($0.0 - pt) < 0.3 }?.1 ?? 1.2 * pt
            return skip * 72 / 72.27
        }
    }

    /// One box of the vertical list: a line, an equation, a figure, a table.
    struct VItem {
        var page: Int
        var y: Double                // its baseline (for a figure or table, its bottom)
        var height: Double           // above y
        var depth: Double            // below y
        var skip: Double             // the \baselineskip it was set with
        var breakable: Bool          // whether TeX may break between the item before and this one
        var penalty: Int             // the penalty for that break; -10000 when it must
        var glue: Glue               // glue between the two (discarded at a break, but for keep)
        var keep = Glue()            // the part of glue before the penalty, which a break there leaves on the page
        var display: DisplayBlock? = nil
        var float = false
        var note = false             // a line with a footnote mark: its note goes on the page with it
    }

    /// What lies between the item just placed and the next one. \addvspace sees only the last skip
    /// (\lastskip) and replaces it when it is smaller; glue before that stays.
    private struct Between {
        var fixed = Glue(), last = Glue()
        var penalty: Int?
        var kept = Glue()
        var nobreak = false
        var forced = false
        var glue: Glue { fixed + last }
        mutating func vspace(_ g: Glue) { if g.natural > last.natural { last = g } }
        mutating func vskip(_ g: Glue) { fixed = fixed + last; last = g }
        /// \addpenalty puts the penalty before the last skip, or after all of it when \lastskip is zero
        /// (after a float's -\parskip, say): then the glue before it stays on the page at that break.
        mutating func add(penalty p: Int) {
            if penalty == nil || p < penalty! { kept = last.natural == 0 ? fixed + last : fixed }
            penalty = min(penalty ?? p, p)
        }
    }

    /// The vertical list of the document, or of the elements that start on the given pages (and the page
    /// before). blankBefore overrides, for an equation, whether it was typed after a blank line. nil when
    /// the elements include something the model doesn't know.
    func verticalList(blankBefore overrides: [ObjectIdentifier: Bool] = [:], pages: ClosedRange<Int>? = nil) -> [VItem]? {
        guard let cs = ClassSpacing(size: m.classSize) else { return nil }
        let B = m.baselineSkip, em = Double(m.classSize) * 72 / 72.27
        var items: [VItem] = []
        var between = Between()
        var lastLineRight = Double.infinity
        var afterHeading = false          // \@afterheading: no break after the next paragraph's first line
        func put(_ page: Int, y: Double, height: Double, depth: Double, skip: Double, display: DisplayBlock? = nil, float: Bool = false) {
            let pen = between.forced ? -10000 : (between.penalty ?? 0)
            items.append(VItem(page: page, y: y, height: max(0, height), depth: max(0, depth), skip: skip,
                               breakable: !items.isEmpty && (between.forced || (!between.nobreak && pen < 10000)),
                               penalty: pen, glue: between.glue, keep: between.penalty == nil ? Glue() : between.kept,
                               display: display, float: float))
            between = Between()
        }
        // Pages with footnotes, and their marks: a raised small glyph among them in a line marks one
        // (math superscripts can look the same; they only make the model decline more often).
        var marks: [Int: Set<String>] = [:]
        for n in inline.footnotes { marks[n.page, default: []].insert(n.mark) }
        func putLine(_ l: TextLine, skip: Double? = nil) {
            put(l.page, y: l.baseline, height: l.box.maxY - l.baseline, depth: l.baseline - l.box.minY, skip: skip ?? B)
            if let ms = marks[l.page], l.glyphs.contains(where: { g in g.y > l.baseline + 0.15 * l.size && g.size < 0.85 * l.size && ms.contains(where: { $0.hasPrefix(g.text) }) }) {
                items[items.count - 1].note = true
            }
        }
        /// Lines TeX broke as one chunk (a paragraph, or its part before or after a display): \clubpenalty
        /// after the first line (10000 after a heading), \widowpenalty before the last (\displaywidowpenalty
        /// before a display), \brokenpenalty after a hyphen.
        func putLines(_ ls: [TextLine], club: Bool, widow: Bool, beforeDisplay: Bool) {
            for (i, l) in ls.enumerated() {
                if i > 0 {
                    var pen = 0
                    if i == 1 && club { pen += afterHeading ? 10_000 : 150 }
                    if i == ls.count - 1 { pen += beforeDisplay ? 50 : widow ? 150 : 0 }
                    if ls[i - 1].text.hasSuffix("-") { pen += 100 }
                    between.add(penalty: pen)
                }
                putLine(l)
            }
            if club { afterHeading = false }
        }
        func putBox(page: Int, top: Double, bottom: Double, float: Bool) {
            put(page, y: bottom, height: top - bottom, depth: 0, skip: B, float: float)
        }
        /// \@trivlist: \topsep, plus \partopsep after a blank line, plus the \parskip outside the
        /// list above it; \topsep (and \partopsep) again below; \itemsep and \parsep between items.
        func putList(_ lb: ListBlock, afterText: Bool, outerParskip: Glue) {
            let lv = cs.level(lb.level)
            let topsepadd = afterText ? cs.topsep[lv] : cs.topsep[lv] + cs.partopsep
            if !between.nobreak { between.add(penalty: -51) }
            between.vspace(topsepadd + outerParskip)
            for (n, item) in lb.items.enumerated() {
                if n > 0 { between.add(penalty: -51); between.vspace(cs.itemsep[lv]); between.vskip(cs.parsep[lv]) }
                putLines(item.lines, club: true, widow: true, beforeDisplay: false)
                for child in item.children { putList(child, afterText: true, outerParskip: cs.parsep[lv]) }
            }
            between.add(penalty: -51)
            between.vspace(topsepadd)
        }
        /// An environment set as a trivlist (center, verbatim, quotation): \topsep around it.
        func trivlist(afterText: Bool, _ body: () -> Void) {
            if !between.nobreak { between.add(penalty: -51) }
            between.vspace(afterText ? cs.topsep[0] : cs.topsep[0] + cs.partopsep)
            body()
            between.add(penalty: -51)
            between.vspace(cs.topsep[0])
        }
        func putFloat(_ e: Element, inParagraph: Bool) -> Bool {
            guard let (top, bottom, page) = floatBox(e) else { return false }
            let caption = floatsInOutput(e)
            if caption {
                // \@inserthere: \intextsep above and below, breaks allowed on both sides; after a
                // float typed between paragraphs, \vskip -\parskip as well, so a heading that follows
                // adds its space to the \intextsep instead of taking the larger.
                between.vskip(cs.intextsep)
                putBox(page: page, top: top, bottom: bottom, float: true)
                between.vskip(cs.intextsep)
                if !inParagraph { between.vskip(Glue(natural: 0, stretch: -cs.parskip.stretch, shrink: 0)) }
            } else {
                trivlist(afterText: true) { putBox(page: page, top: top, bottom: bottom, float: false) }
            }
            return true
        }
        func putDisplay(_ d: DisplayBlock, blank: Bool) {
            guard let (_, last) = displayBaselines(d) else { return }
            let left = d.rows.flatMap { $0.glyphs }.map { $0.box.minX }.min() ?? d.box.minX
            let short: Bool
            if blank {
                // The blank line starts a paragraph holding only its indent: TeX sets that as an empty
                // line, a \baselineskip under the text, and the display comes after it (short skips).
                between.vskip(cs.parskip)
                if let p = items.last {
                    // It goes with the display (\predisplaypenalty is 10000): at the top of its page
                    // when the display opens one.
                    let top = textBlock.top - cs.topskip * 72 / 72.27
                    put(d.page, y: p.page == d.page ? p.y - B : top, height: 0, depth: 0, skip: B)
                }
                short = m.left + (noIndentDocument ? 0 : m.parIndent) + 2 * em < left
            } else {
                short = lastLineRight + 2 * em < left
            }
            between.nobreak = true
            between.vskip(short ? cs.aboveDisplayShort : cs.aboveDisplay)
            put(d.page, y: last, height: d.box.maxY - last, depth: last - d.box.minY, skip: B, display: d)
            between.vskip(short ? cs.belowDisplayShort : cs.aboveDisplay)
        }
        for e in elements {
            if let r = pages, e.page < r.lowerBound - 1 || e.page > r.upperBound { continue }
            switch e.kind {
            case .title(let title, let authors, let date):
                let ls = (title + authors.flatMap { $0.flatMap { $0 } } + (date ?? [])).sorted { ($0.page, -$0.baseline) < ($1.page, -$1.baseline) }
                for (i, l) in ls.enumerated() { if i > 0 { between.nobreak = true }; putLine(l, skip: cs.baselineSkip(fontSize: l.size)) }
                between.vskip(.pt(1.5 * Double(m.classSize)))        // \maketitle ends with \vskip 1.5em
            case .heading(let level, _, let ls):
                if level == 0 { between.forced = true }                // a chapter starts a page
                if !between.nobreak { between.add(penalty: -300) }
                between.vspace(cs.headingBefore(level))
                between.vskip(cs.parskip)
                for (i, l) in ls.enumerated() { if i > 0 { between.nobreak = true }; putLine(l, skip: cs.baselineSkip(fontSize: l.size)) }
                between.vskip(cs.headingAfter(level))
                between.nobreak = true
                afterHeading = true
            case .runInHeading(_, let line):
                if !between.nobreak { between.add(penalty: -300) }
                between.vspace(cs.headingBefore(4))
                putLine(line)
            case .paragraph(let parts, _, _):
                for (pi, part) in parts.enumerated() {
                    let afterText: Bool = { if pi > 0, case .text = parts[pi - 1] { return true }; return false }()
                    switch part {
                    case .text(let ls):
                        if pi == 0 { between.vskip(cs.parskip) }
                        let beforeDisplay: Bool = { if pi + 1 < parts.count, case .display = parts[pi + 1] { return true }; return false }()
                        let afterDisplay: Bool = { if pi > 0, case .display = parts[pi - 1] { return true }; return false }()
                        putLines(ls, club: pi == 0 || afterDisplay, widow: pi == parts.count - 1 || beforeDisplay, beforeDisplay: beforeDisplay)
                        lastLineRight = ls.last?.right ?? lastLineRight
                    case .display(let d):
                        putDisplay(d, blank: overrides[ObjectIdentifier(d)] ?? (pi == 0))
                    case .list(let lb):
                        putList(lb, afterText: afterText, outerParskip: cs.parskip)
                    case .code(let cb):
                        trivlist(afterText: afterText) { for (i, l) in cb.lines.enumerated() { if i > 0 { between.add(penalty: 0) }; putLine(l) } }
                    case .float(let fe):
                        guard putFloat(fe, inParagraph: true) else { return nil }
                    }
                }
            case .table, .figure, .framed:
                guard putFloat(e, inParagraph: false) else { return nil }
            case .code(let cb):
                trivlist(afterText: false) { for (i, l) in cb.lines.enumerated() { if i > 0 { between.add(penalty: 0) }; putLine(l) } }
            case .abstract(let paras):
                trivlist(afterText: false) { for p in paras { putLines(p, club: true, widow: true, beforeDisplay: false) } }
            case .bibliography(let heading, let entries):
                between.add(penalty: -300)
                between.vspace(cs.headingBefore(1))
                for l in heading { putLine(l, skip: cs.baselineSkip(fontSize: l.size)) }
                between.vskip(cs.headingAfter(1)); between.nobreak = true
                for (n, entry) in entries.enumerated() {
                    if n > 0 { between.add(penalty: -51); between.vspace(cs.itemsep[0]); between.vskip(cs.parsep[0]) }
                    putLines(entry.lines, club: true, widow: true, beforeDisplay: false)
                }
            case .newpage:
                between.forced = true
            case .toc:
                return nil
            }
        }
        // Pages must follow one another (a float set out of order can't be modelled).
        for k in items.indices.dropFirst() where items[k].page < items[k - 1].page { return nil }
        return items
    }

    /// The baselines of a display's first and last rows: the most common baseline of its larger glyphs.
    func displayBaselines(_ d: DisplayBlock) -> (Double, Double)? {
        func baseline(_ row: DisplayRow) -> Double? {
            guard let S = row.glyphs.map({ $0.size }).max() else { return nil }
            var counts: [Int: Int] = [:]
            for g in row.glyphs where g.size > 0.9 * S { counts[Int((g.y * 2).rounded()), default: 0] += 1 }
            return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { Double($0.key) / 2 }
        }
        guard let f = d.rows.first.flatMap(baseline), let l = d.rows.last.flatMap(baseline) else { return nil }
        return (f, l)
    }

    /// The top of the text block (y) and its height. From the geometry options the PDF's metadata
    /// names; else the class's own layout, when the metadata lists the packages without geometry or
    /// the pages match it; else as measured (the first baselines can mislead: a title, a display).
    var textBlock: (top: Double, height: Double) {
        if let t = textBlockMemo { return t }
        let t = measureTextBlock()
        textBlockMemo = t
        return t
    }

    private func measureTextBlock() -> (top: Double, height: Double) {
        let topskip = Double(m.classSize <= 10 ? 10 : m.classSize) * 72 / 72.27
        let top = m.top + topskip
        guard let page = layout.pages.first else { return (top, top - measuredTextBottom().y) }
        if let g = meta.packages.first(where: { $0.name == "geometry" }) {
            if let block = geometryBlock(g.options ?? "", paperHeight: page.height) { return block }
        } else if let std = Reconstructor.standardLayout(size: m.classSize, paperWidth: page.width, paperHeight: page.height, twoColumn: m.twoColumn),
                  abs(m.left - std.left) < 0.7, abs(m.textWidth - std.width) < 1.2,
                  !meta.packages.isEmpty || abs((page.height - top) - std.top) < 1.2 {
            return (page.height - std.top, std.height)
        }
        return (top, top - measuredTextBottom().y)
    }

    /// The text block geometry's options give (vertical only): margin, vmargin, top, bottom,
    /// textheight, as the package reads them; nil when they don't settle it.
    func geometryBlock(_ options: String, paperHeight ph: Double) -> (top: Double, height: Double)? {
        func length(_ v: String) -> Double? {
            let units: [(String, Double)] = [("cm", 72 / 2.54), ("mm", 72 / 25.4), ("in", 72), ("bp", 1), ("pt", 72 / 72.27)]
            for (u, k) in units where v.hasSuffix(u) { return Double(v.dropLast(u.count)).map { $0 * k } }
            return nil
        }
        var top: Double?, bottom: Double?, height: Double?
        for item in options.split(separator: ",") {
            let kv = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "margin", "vmargin": guard let v = length(kv[1]) else { return nil }; top = v; bottom = v
            case "top", "tmargin": guard let v = length(kv[1]) else { return nil }; top = v
            case "bottom", "bmargin": guard let v = length(kv[1]) else { return nil }; bottom = v
            case "textheight", "height": guard let v = length(kv[1]) else { return nil }; height = v
            case "includehead", "includefoot", "includeheadfoot", "includeall", "vcentering", "centering": return nil
            default: continue
            }
        }
        if let t = top, let b = bottom { return (ph - t, ph - t - b) }
        if let t = top, let h = height { return (ph - t, h) }
        if let b = bottom, let h = height { return (b + h, h) }
        if let h = height { let t = (ph - h) * 2 / 5; return (ph - t, h) }   // geometry's default ratio, 2:3
        return nil
    }

    /// Where TeX would end the page that starts with items[start]: the index of the first item of the
    /// next page, or items.count when everything left fits; nil when it runs past the end of a list that
    /// isn't the whole document.
    func texPageBreak(_ items: [VItem], from start: Int, goal: Double, extra: Glue, top: Double, documentEnd: Bool) -> Int? {
        let awful = Int.max, deplorable = 100_000
        func badness(_ t: Double, _ s: Double) -> Int {
            if t <= 0 { return 0 }
            if s <= 0 { return 10_000 }
            return min(10_000, Int((100 * pow(t / s, 3)).rounded()))
        }
        var total = top - items[start].y
        var stretch = extra.stretch, shrink = extra.shrink
        let maxDepth = 0.5 * Double(m.classSize) * 72 / 72.27             // \maxdepth is .5\topskip
        var best = items.count, least = awful
        var k = start + 1
        while true {
            let atEnd = k >= items.count
            if atEnd && !documentEnd { return nil }
            if atEnd || items[k].breakable {
                let pen = atEnd ? -10_000 : items[k].penalty
                let keep = atEnd ? Glue() : items[k].keep
                // The last box may hang below the page by \maxdepth at most; the rest counts as height.
                let t = total + keep.natural + max(0, items[k - 1].depth - maxDepth), st = stretch + keep.stretch, sh = shrink + keep.shrink
                let b: Int
                if t <= goal { b = badness(goal - t, st) }
                else if t - goal > sh + 0.01 { b = awful }
                else { b = badness(t - goal, sh) }
                let c: Int
                if b == awful { c = awful } else if pen <= -10_000 { c = pen } else if b < 10_000 { c = b + pen } else { c = deplorable }
                if c <= least { least = c; best = k }
                if c == awful || pen <= -10_000 { return best }
            }
            let it = items[k]
            // A line from a later page that carries a footnote would bring the note along: unmodelled.
            if it.note && it.page != items[start].page { return nil }
            stretch += it.glue.stretch; shrink += it.glue.shrink
            let prev = items[k - 1]
            if it.page == prev.page { total += prev.y - it.y }
            else { total += prev.depth + it.glue.natural + max(it.skip - prev.depth - it.height, 72 / 72.27) + it.height }
            k += 1
        }
    }

    /// Each page's items in a list: page → range of indices.
    func pageRanges(_ items: [VItem]) -> [Int: Range<Int>] {
        var out: [Int: Range<Int>] = [:]
        var start = 0
        for k in items.indices where k + 1 == items.count || items[k + 1].page != items[k].page {
            out[items[k].page] = start..<(k + 1); start = k + 1
        }
        return out
    }

    /// Whether the list ends page q where the original did. nil when it can't tell: the page filled to
    /// the bottom (TeX may have shrunk it, so its heights aren't natural ones), opens with a float, or
    /// needs more of the document than the list holds.
    func reproducesBreak(_ items: [VItem], page q: Int, ranges: [Int: Range<Int>], documentEnd: Bool) -> Bool? {
        guard let range = ranges[q], !items[range.lowerBound].float else { return nil }
        let start = range.lowerBound, end = range.upperBound
        if end == items.count && !documentEnd { return nil }
        let block = textBlock
        var goal = block.height
        var extra = Glue()
        if let span = footnoteSpan[q], let cs = ClassSpacing(size: m.classSize) {
            // The notes' height (\footnotesep over the first baseline), the last one's strut depth
            // (.3 of \footnotesize's \baselineskip) and \skip\footins.
            goal -= (cs.footnotesep + 0.3 * cs.footnoteSkip) * 72 / 72.27 + (span.top - span.bottom) + cs.footins.natural
            extra = Glue(natural: 0, stretch: cs.footins.stretch, shrink: cs.footins.shrink)
        }
        if end < items.count && block.top - items[end - 1].y > goal - 1.0 { return nil }
        // Heights measured from ink can be a point off TeX's boxes: a verdict counts only if it holds
        // with the page that much shorter and taller.
        var verdicts = Set<Bool>()
        for slack in [-1.5, 0, 1.5] {
            guard let predicted = texPageBreak(items, from: start, goal: goal + slack, extra: extra, top: block.top, documentEnd: documentEnd) else { return nil }
            verdicts.insert(predicted == end)
        }
        return verdicts.count == 1 ? verdicts.first : nil
    }

    /// Page p's break and, when it can be checked, the break before it (which may have looked ahead).
    func reproducesBreaks(_ items: [VItem], page p: Int, documentEnd: Bool) -> Bool? {
        let ranges = pageRanges(items)
        guard let here = reproducesBreak(items, page: p, ranges: ranges, documentEnd: documentEnd) else { return nil }
        if reproducesBreak(items, page: p - 1, ranges: ranges, documentEnd: documentEnd) == false { return false }
        return here
    }

    /// A ragged bottom, which the model needs: the standard classes set one unless two-sided or
    /// two-column (book is two-sided by default).
    var raggedBottom: Bool {
        let cls = meta.documentClass ?? "article", opts = meta.classOptions
        guard ["article", "report", "book"].contains(cls), !m.twoColumn, !opts.contains("twocolumn") else { return false }
        return cls == "book" ? opts.contains("oneside") : !opts.contains("twoside")
    }

    /// Equations whose spacing couldn't tell whether a blank line came before them: the reading that
    /// reproduces the original's page breaks, when only one does. Also counts, for the report, the
    /// page breaks the model reproduces as the elements stand.
    func settleUndecidedDisplays() {
        guard raggedBottom, verticalList() != nil else { return }
        for d in undecidedDisplays {
            // Only the pages around it: the one before (whose break may have looked ahead) to two after.
            let id = ObjectIdentifier(d), pages = max(0, d.page - 1)...(d.page + 2)
            let documentEnd = d.page + 2 >= layout.pages.count - 1
            guard let plainList = verticalList(blankBefore: [id: false], pages: pages),
                  let blankList = verticalList(blankBefore: [id: true], pages: pages),
                  let plain = reproducesBreaks(plainList, page: d.page, documentEnd: documentEnd),
                  let blank = reproducesBreaks(blankList, page: d.page, documentEnd: documentEnd), plain != blank else { continue }
            if setBlankLine(before: d, blank) { stats["displaysSettledByPageBreaks", default: 0] += 1 }
        }
        guard let final = verticalList() else { return }
        let ranges = pageRanges(final)
        var checked = 0, reproduced = 0
        for p in 0..<layout.pages.count {
            if let r = reproducesBreak(final, page: p, ranges: ranges, documentEnd: true) { checked += 1; if r { reproduced += 1 } }
        }
        stats["pageBreaksModelled"] = checked
        stats["pageBreaksReproduced"] = reproduced
    }

    /// Splits the paragraph at the display (a blank line before it) or joins it to the paragraph before.
    /// Whether anything changed.
    private func setBlankLine(before d: DisplayBlock, _ blank: Bool) -> Bool {
        for (ei, e) in elements.enumerated() {
            guard case .paragraph(let parts, let indent, let align) = e.kind,
                  let j = parts.firstIndex(where: { if case .display(let x) = $0 { return x === d }; return false }) else { continue }
            if blank {
                guard j > 0, case .text = parts[j - 1] else { return false }
                e.kind = .paragraph(parts: Array(parts[..<j]), indent: indent, align: align)
                let rest = Element(.paragraph(parts: Array(parts[j...]), indent: false, align: align), page: d.page, top: d.box.maxY)
                elements.insert(rest, at: ei + 1)
                return true
            }
            guard j == 0, ei > 0, case .paragraph(let before, let bIndent, let bAlign) = elements[ei - 1].kind,
                  case .text? = before.last else { return false }
            elements[ei - 1].kind = .paragraph(parts: before + parts, indent: bIndent, align: bAlign)
            elements.remove(at: ei)
            return true
        }
        return false
    }
}
