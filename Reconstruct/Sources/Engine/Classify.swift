import Foundation

extension Reconstructor {

    func listLabel(_ l: TextLine) -> (label: String, textX: Double, ordered: Bool)? {
        let ws = l.words
        guard ws.count >= 2 else { return nil }
        let w0 = ws[0]
        let t = w0.text
        let gap = ws[1].left - w0.right
        guard gap > 0.4 * l.size, gap < 3 * l.size else { return nil }
        let (left, _) = columnBounds(l)
        // Labels are indented; a line that starts at the margin with "Q." is text.
        guard ws[1].left - left > 0.9 * m.size, w0.left > left + 0.5 * m.size else { return nil }
        if Symbols.listBullets.contains(t) { return (t, ws[1].left, false) }
        if t.range(of: #"^(\(?([0-9]{1,3}|[a-z]|[ivxlc]{1,5}|[A-Z])[\.\)]|\(([0-9]{1,3}|[a-z]|[ivxlc]{1,5}|[A-Z])\))$"#, options: .regularExpression) != nil {
            // Not a numbered heading or an equation number.
            if headingNumber(l) != nil && boldFraction(l) > 0.8 { return nil }
            return (t, ws[1].left, true)
        }
        return nil
    }

    func equationNumber(_ l: TextLine) -> (String, Int)? {
        let ws = l.words
        guard let last = ws.last else { return nil }
        let (_, right) = columnBounds(l)
        guard last.right > right - 2.5 else { return nil }
        let t = last.text
        guard t.range(of: #"^\(([0-9]+(\.[0-9]+)*[a-z]?|[A-Z]?\.?[0-9]+|[*†‡∗]+|[a-zA-Z0-9.′']{1,6})\)$"#, options: .regularExpression) != nil else { return nil }
        if ws.count >= 2 {
            guard last.left - ws[ws.count - 2].right > 0.9 * l.size else { return nil }
        }
        return (String(t.dropFirst().dropLast()), ws.count - 1)
    }

    func isDisplayLine(_ l: TextLine) -> Bool {
        if listLabel(l) != nil { return false }
        if isCaptionStart(l, words: ["Figure", "Fig.", "Table", "FIGURE", "TABLE"]) { return false }
        // A line of prose with a formula in it is not a display.
        let proseWords = l.words.filter { w in
            w.glyphs.count >= 2 && w.glyphs.allSatisfy { !layout.isMathGlyph($0) && ($0.text.first?.isLetter ?? false) && abs($0.y - l.baseline) < 0.5 }
        }.count
        if proseWords >= 4 { return false }
        if isUprightNumerator(l) { return true }
        let hasNumber = equationNumber(l) != nil && l.words.count >= 2
        let mf = mathFraction(l)
        let big = l.glyphs.contains { layout.style($0).math == .bigSymbols }
        let upright = indentOf(l) > 2.2 * m.size && hasUprightFraction(l)
        guard mf >= 0.18 || big || upright || (hasNumber && mf > 0) else { return false }
        let indent = indentOf(l)
        if hasNumber || upright { return true }
        if indent > max(1.25 * m.parIndent, 2.2 * m.size) { return true }
        return false
    }

    /// A numerator of upright digits or words, with no math font to show it: the 1 of x = 1/3, which
    /// comes before the rest of its display. Each word stands on a fraction bar, and TeX sets the bar on the
    /// axis of the formula's line, a quarter of the size above that line's baseline.
    func isUprightNumerator(_ l: TextLine) -> Bool {
        let words = l.words
        guard l.glyphs.count <= 30, !words.isEmpty, indentOf(l) > 2.2 * m.size else { return false }
        let page = layout.pages[l.page]
        let bars = page.rules.filter { r in
            guard r.horizontal, r.length < 0.9 * m.textWidth, l.box.minY > r.y, l.box.minY - r.y < 0.6 * l.size else { return false }
            return page.lines.contains { o in
                guard o !== l && o.column == l.column && o.box.minX < r.box.maxX + o.size
                    && o.box.maxX > r.box.minX - o.size else { return false }
                return abs(o.baseline + 0.25 * o.size - r.y) < 0.08 * o.size && o.glyphs.contains { layout.isMathGlyph($0) }
                    || hasUprightFraction(o)
            }
        }
        // 1/2 + 1/3 has a numerator on each of its bars.
        return words.allSatisfy { w in bars.contains { w.left >= $0.box.minX - 1 && w.right <= $0.box.maxX + 1 } }
    }

    /// A formula of digits only, 1/2 + 1/3 = 5/6: no glyph of it is in a math font, and a fraction bar
    /// beside its + or =, on the axis of that sign, is what shows it. The rules of a table run above or
    /// below its signs, not at half their height.
    func hasUprightFraction(_ l: TextLine) -> Bool {
        let signs = l.glyphs.filter { $0.text == "+" || $0.text == "=" }
        guard !signs.isEmpty else { return false }
        return layout.pages[l.page].rules.contains { r in
            r.horizontal && r.length < 0.5 * m.textWidth && signs.contains { g in
                abs(g.y + 0.25 * g.size - r.y) < 0.08 * g.size
                    && (abs(r.box.minX - g.box.maxX) < 0.6 * g.size || abs(g.box.minX - r.box.maxX) < 0.6 * g.size)
            }
        }
    }

    /// A code line without its line number (listings put numbers left of the code).
    func codeContent(_ l: TextLine) -> (number: String?, glyphs: [Glyph]) {
        let ws = l.words
        guard let w0 = ws.first else { return (nil, l.glyphs) }
        let t = w0.text
        if t.allSatisfy({ $0.isNumber }) {
            let monoNum = w0.glyphs.allSatisfy { layout.style($0).mono }
            let small = (w0.glyphs.first?.size ?? l.size) < 0.9 * (ws.count > 1 ? (ws[1].glyphs.first?.size ?? l.size) : l.size) || !monoNum
            if ws.count == 1 { return small ? (t, []) : (nil, l.glyphs) }
            let gap = ws[1].left - w0.right
            if (small && gap > 0.4 * l.size) || (gap > 0.9 * l.size && !monoNum) {
                return (t, Array(l.glyphs.dropFirst(w0.range.count)))
            }
        }
        return (nil, l.glyphs)
    }

    func isCodeLine(_ l: TextLine) -> Bool {
        let gs = codeContent(l).glyphs
        guard gs.count >= 1 else { return false }
        let mono = gs.filter { layout.style($0).mono }.count
        return Double(mono) / Double(gs.count) >= 0.85
    }

    // MARK: The state machine

    func classify(_ flow: [FlowItem]) {
        blankBeforeDisplays = blankLinesBeforeDisplays(flow)
        var i = 0
        var parts: [ParagraphPart] = []
        var paraIndent = false
        var paraAlign = Align.justified
        var paraPage = 0, paraTop = 0.0
        var prevLine: TextLine?          // last line of the current paragraph's text
        var prevBottom: (page: Int, y: Double, col: Int)?
        var sawContent = false
        var typedInParagraph = Set<ObjectIdentifier>()   // floats whose placement shows no blank line before them

        func flush() {
            guard !parts.isEmpty else { return }
            // A float that ends its paragraph is written after a blank line, unless its placement says it
            // was typed inside: on a roomy page the two read the same, and on a full one the blank line
            // is what lets TeX keep the float right under the text.
            var trailing: [Element] = []
            while parts.count > 1, case .float(let f)? = parts.last, floatsInOutput(f), !typedInParagraph.contains(ObjectIdentifier(f)) {
                trailing.insert(f, at: 0); parts.removeLast()
            }
            let e = Element(.paragraph(parts: parts, indent: paraIndent, align: paraAlign), page: paraPage, top: paraTop)
            elements.append(e)
            elements += trailing
            parts = []; prevLine = nil; paraAlign = .justified
        }
        func append(_ l: TextLine) {
            if case .text(var ls)? = parts.last {
                ls.append(l); parts[parts.count - 1] = .text(ls)
            } else { parts.append(.text([l])) }
            prevLine = l
        }
        func lines(from k: Int) -> [TextLine] {
            var out: [TextLine] = []
            var j = k
            while j < flow.count { if case .line(let l) = flow[j] { out.append(l) }; j += 1 }
            return out
        }

        var pendingBreak = false
        while i < flow.count {
            switch flow[i] {
            case .pageEnd(let p):
                // A page that ends well above the bottom of the text block, before a heading or a new
                // paragraph, was ended on purpose (\clearpage).
                if p + 1 < layout.pages.count, endsEarly(p) { pendingBreak = true }
                i += 1
                continue
            case .object(let e):
                // A float, or a centred table or framed box that follows text: part of the paragraph
                // flow, as LaTeX reads an environment with no blank line before it (a blank line would
                // add \partopsep above a centred environment).
                var inFlow = e.isFloat
                switch e.kind { case .table, .framed: inFlow = true; default: break }
                if !parts.isEmpty && inFlow {
                    if floatsInOutput(e), let pl = prevLine, floatTypedInParagraph(e, after: pl) { typedInParagraph.insert(ObjectIdentifier(e)) }
                    parts.append(.float(e))
                } else {
                    flush()
                    elements.append(e)
                }
                i += 1
                continue
            case .line(let l):
                // Title block at the top of the first page.
                if !sawContent && l.page <= 1 && titleElement == nil {
                    if let n = detectTitle(flow, at: i) { i += n; sawContent = true; continue }
                }
                sawContent = true
                let gapAbove: Double = {
                    guard let pb = prevBottom, pb.page == l.page, pb.col == l.column else { return 0 }
                    return pb.y - l.baseline
                }()

                // Abstract.
                if l.text.range(of: #"^(Abstract|ABSTRACT|Summary)\.?$"#, options: .regularExpression) != nil {
                    flush()
                    let (e, n) = collectAbstract(flow, at: i)
                    elements.append(e); i += n
                    if case .line(let last)? = (i - 1 < flow.count ? flow[i - 1] : nil) { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                if pendingBreak {
                    pendingBreak = false
                    let indent = indentOf(l)
                    let startsNew = isHeadingCandidate(l) || (indent > 0.45 * m.parIndent && indent < 2.2 * m.parIndent) || parts.isEmpty
                    if startsNew {
                        flush()
                        elements.append(Element(.newpage, page: l.page, top: l.box.maxY))
                    }
                }
                // Headings.
                if isHeadingCandidate(l), !isDisplayLine(l), listLabel(l) == nil || headingNumber(l) != nil {
                    let (consumed, handled) = handleHeading(flow, at: i, gapAbove: gapAbove, flush: flush)
                    if handled {
                        i += consumed
                        if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                        continue
                    }
                }

                // Display math.
                if isDisplayLine(l) {
                    // A blank line before a display makes it start a new paragraph, and TeX then sets an
                    // empty line above it: the display sits lower than one that continues the paragraph.
                    let (block, n) = collectDisplay(flow, at: i)
                    let after = textAfterDisplay(flow, at: i + n, page: l.page, column: l.column)
                    if case .text? = parts.last, let pl = prevLine {
                        // On the same page the spacing tells, and when it can't, the document's habit.
                        // A display that opens a page or column always followed a blank line: TeX never
                        // breaks a page between a paragraph's text and its display (\predisplaypenalty is
                        // 10000), only before the empty line that a blank line starts.
                        let samePlace = pl.page == l.page && pl.column == l.column
                        let blank = samePlace ? (pl.baseline - l.box.maxY > 1.6 * m.baselineSkip ? true : displayFollowsBlankLine(pl, block, next: after)) : true
                        if blank == nil { undecidedDisplays.append(block) }
                        if blank ?? blankBeforeDisplays { flush(); paraIndent = false }
                    }
                    if parts.isEmpty { paraIndent = false; paraPage = l.page; paraTop = l.box.maxY }
                    parts.append(.display(block))
                    prevLine = nil
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // Lists.
                if listLabel(l) != nil {
                    // A blank line before a list adds \partopsep to the space above it.
                    if !parts.isEmpty, gapAbove - m.baselineSkip > topsep + 1 { flush() }
                    let (list, n) = collectList(flow, at: i)
                    if parts.isEmpty { paraIndent = false; paraPage = l.page; paraTop = l.box.maxY }
                    if case .text? = parts.last, let pl = prevLine, !isFullWidth(pl) || gapAbove > 1.5 * m.baselineSkip {
                        // The text before ended its paragraph; a list still belongs to it in LaTeX.
                    }
                    parts.append(.list(list))
                    prevLine = nil
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // Code.
                // A code block after text has \topsep above it; a typewriter word one line below the
                // text ends the paragraph.
                let continues: Bool = { if case .text? = parts.last { return gapAbove > 0 && gapAbove < m.baselineSkip + 0.3 * topsep }; return false }()
                if isCodeLine(l) && (l.words.count > 0) && !isInsideParagraphLine(l) && !continues {
                    let (code, n) = collectCode(flow, at: i)
                    // Right after text with no blank line in between (no \partopsep): part of the paragraph.
                    if case .text? = parts.last, gapAbove > 0, gapAbove - m.baselineSkip < topsep + 1 {
                        parts.append(.code(code)); prevLine = nil
                    } else {
                        flush()
                        elements.append(Element(.code(code), page: l.page, top: l.box.maxY))
                    }
                    i += n
                    if case .line(let last) = flow[i - 1] { prevBottom = (last.page, last.baseline, last.column) }
                    continue
                }

                // A quotation: lines indented on both sides that share their left edge.
                if let n = quoteBlock(flow, at: i), n > 0 {
                    flush()
                    var ls: [TextLine] = []
                    for k in i..<(i + n) { if case .line(let q) = flow[k] { ls.append(q) } }
                    elements.append(Element(.paragraph(parts: [.text(ls)], indent: false, align: .quote), page: l.page, top: l.box.maxY))
                    i += n
                    prevBottom = (ls.last!.page, ls.last!.baseline, ls.last!.column)
                    continue
                }

                // Centred lines (a center environment).
                if isCentered(l) && !isFullWidth(l) && mathFraction(l) < 0.5 {
                    let continuing = prevLine != nil && paraAlign == .center && gapAbove < 1.6 * m.baselineSkip
                    if !continuing {
                        flush()
                        paraAlign = .center; paraIndent = false; paraPage = l.page; paraTop = l.box.maxY
                    }
                    append(l)
                    prevBottom = (l.page, l.baseline, l.column)
                    i += 1
                    continue
                }
                if paraAlign == .center { flush() }

                // Paragraph text.
                let indent = indentOf(l)
                let indented = indent > 0.45 * m.parIndent && indent < 2.2 * m.parIndent
                var newPara = parts.isEmpty
                if !newPara {
                    if indented { newPara = true }
                    else if gapAbove > 1.55 * m.baselineSkip, case .text? = parts.last, !isLineskipGap(gapAbove, above: prevLine, below: l) { newPara = true }
                    else if case .code? = parts.last, gapAbove - m.baselineSkip > topsep + 1 { newPara = true }
                    else if let pl = prevLine, case .text? = parts.last, !m.raggedRight, !isFullWidth(pl),
                            pl.page == l.page || true {
                        // The previous line ended short: its paragraph ended there.
                        newPara = true
                    }
                }
                if newPara {
                    // Evidence for the paragraph style: indented first lines, or flush ones after a gap.
                    if !parts.isEmpty || prevBottom != nil {
                        if indented { indentEvidence += 1 }
                        // Between two prose paragraphs only (headings, displays and floats have space of their own).
                        else if gapAbove > 1.3 * m.baselineSkip, gapAbove < 3 * m.baselineSkip, case .text? = parts.last,
                                let pl = prevLine, pl.page == l.page, !isFullWidth(pl) { parskipGaps.append(gapAbove - m.baselineSkip) }
                    }
                    flush()
                    paraIndent = indented
                    paraPage = l.page; paraTop = l.box.maxY
                }
                append(l)
                prevBottom = (l.page, l.baseline, l.column)
                i += 1
            }
        }
        flush()
        _ = lines(from: 0)
    }

    /// \topsep of the standard classes (8, 9 and 10pt for 10, 11 and 12pt), in bp.
    var topsep: Double { Double(m.classSize <= 10 ? 8 : m.classSize == 11 ? 9 : 10) * 72 / 72.27 }

    /// How many lines from `start` form a quotation (quote environment): two or more lines with the
    /// same left edge, indented on both sides, the right side flush except on the last line.
    func quoteBlock(_ flow: [FlowItem], at start: Int) -> Int? {
        guard case .line(let first) = flow[start] else { return nil }
        let (left, right) = columnBounds(first)
        let indent = first.left - left
        guard indent > 1.2 * m.size, indent < 6 * m.size, right - first.right > 1.2 * m.size, mathFraction(first) < 0.3 else { return nil }
        var n = 1
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j], l.page == first.page, abs(l.left - first.left) < 0.8 || (l.left - first.left > 0.8 * m.size && l.left - first.left < 2.2 * m.size) {
            if l.right > right - 1.2 * m.size { break }   // back to full width
            n += 1; j += 1
        }
        guard n >= 2 else { return nil }
        // Not centred lines: those have different left edges.
        var rights: [Double] = []
        for k in start..<(start + n) { if case .line(let l) = flow[k] { rights.append(l.right) } }
        let flushRight = rights.dropLast().allSatisfy { abs($0 - rights[0]) < 1.5 }
        return flushRight ? n : nil
    }

    /// The page's content stops more than a quarter of the text block above its bottom.
    func endsEarly(_ p: Int) -> Bool {
        let page = layout.pages[p]
        var lowest = Double.infinity
        for l in page.lines { lowest = min(lowest, l.box.minY) }
        for r in page.regions { lowest = min(lowest, r.box.minY) }
        for r in page.rules { lowest = min(lowest, r.box.minY) }
        guard lowest.isFinite else { return false }
        let height = m.top - m.bottom
        return lowest - m.bottom > 0.25 * height
    }

    /// A monospace line inside running text (a \texttt word that fills a line) is not a code block.
    private func isInsideParagraphLine(_ l: TextLine) -> Bool {
        let (left, _) = columnBounds(l)
        return abs(l.left - left) < 0.5 && isFullWidth(l) && l.words.count > 6 && monoFraction(l) < 0.95
    }

    // MARK: Title

    private func isDateLike(_ s: String) -> Bool {
        let months = "January|February|March|April|May|June|July|August|September|October|November|December|Jan\\.|Feb\\.|Mar\\.|Apr\\.|Jun\\.|Jul\\.|Aug\\.|Sep\\.|Sept\\.|Oct\\.|Nov\\.|Dec\\."
        return s.range(of: "(\(months))", options: .regularExpression) != nil
            || s.range(of: #"^\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}$"#, options: .regularExpression) != nil
            || s.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil
    }

    func detectTitle(_ flow: [FlowItem], at start: Int) -> Int? {
        var ls: [TextLine] = []
        var j = start
        while j < flow.count, case .line(let l) = flow[j], l.page == {
            if case .line(let f) = flow[start] { return f.page }; return 0 }() {
            if l.text.range(of: #"^(Abstract|ABSTRACT)\.?$"#, options: .regularExpression) != nil { break }
            if headingNumber(l) != nil && isHeadingCandidate(l) && l.size < 1.6 * m.size { break }
            if isDisplayLine(l) { break }
            // A wrapped title's first line can come close to both margins.
            let (cl, cr) = columnBounds(l)
            let centeredOnPage = abs((l.left + l.right) / 2 - (cl + cr) / 2) < max(3, 0.02 * (cr - cl))
            let centered = isCentered(l) || (l.size > 1.25 * m.size && (isFullWidth(l) || centeredOnPage))
            if !centered { break }
            ls.append(l); j += 1
            if ls.count > 14 { break }
        }
        guard !ls.isEmpty, let maxSize = ls.map({ $0.size }).max(), maxSize > 1.2 * m.size else { return nil }
        // The title: the first lines at the largest size.
        guard let ti = ls.firstIndex(where: { abs($0.size - maxSize) < 0.3 }) else { return nil }
        var titleLines: [TextLine] = []
        var k = ti
        while k < ls.count && abs(ls[k].size - maxSize) < 0.3 { titleLines.append(ls[k]); k += 1 }
        var rest = Array(ls[k...])
        var date: [TextLine]? = nil
        if let last = rest.last, isDateLike(last.text) { date = [last]; rest.removeLast() }
        // Authors: split each row at wide gaps; stack rows under the author whose column they share.
        var authors: [[[TextLine]]] = []
        var columns: [(Double, Double)] = []
        for row in rest {
            var groups: [[Glyph]] = [[]]
            var lastEnd = -Double.infinity
            for g in row.glyphs {
                if !groups[groups.count - 1].isEmpty && g.x - lastEnd > 2.6 * row.size { groups.append([]) }
                groups[groups.count - 1].append(g)
                lastEnd = max(lastEnd, g.advance)
            }
            for gs in groups where !gs.isEmpty {
                let sub = subLine(row, gs)
                if let ci = columns.firstIndex(where: { abs(($0.0 + $0.1) / 2 - sub.box.midX) < 30 }),
                   authors.count > ci, let lastRow = authors[ci].last?.last, lastRow.baseline - sub.baseline < 3.2 * m.baselineSkip {
                    authors[ci].append([sub])
                } else {
                    columns.append((sub.box.minX, sub.box.maxX))
                    authors.append([[sub]])
                }
            }
        }
        let e = Element(.title(title: titleLines, authors: authors, date: date), page: titleLines[0].page, top: titleLines[0].box.maxY)
        titleElement = e
        elements.append(e)
        for l in ls { l.used = true }
        stats["title", default: 0] += 1
        return j - start
    }

    // MARK: Abstract

    private func collectAbstract(_ flow: [FlowItem], at start: Int) -> (Element, Int) {
        guard case .line(let head) = flow[start] else { return (Element(.abstract([]), page: 0, top: 0), 1) }
        var paras: [[TextLine]] = []
        var j = start + 1
        var prev = head
        while j < flow.count, case .line(let l) = flow[j] {
            if isHeadingCandidate(l) && (headingNumber(l) != nil || l.size > 1.1 * m.size) { break }
            if l.page != prev.page && !paras.isEmpty { /* abstracts rarely cross pages */ }
            if l.page == prev.page && prev.baseline - l.baseline > 2.4 * m.baselineSkip { break }
            let (left, _) = columnBounds(l)
            if l.left < left + 0.5 && !paras.isEmpty && head.size < m.size + 0.3 && isCentered(head) && l.size >= m.size - 0.2 { break }
            let indented = paras.isEmpty || (l.left - (paras.last!.first!.left) > 0.5 * m.size && !paras.last!.isEmpty
                                              && (prev.right < (paras.last!.map { $0.right }.max() ?? 0) - 1.5 * l.size))
            if paras.isEmpty || indented && l.left > paras[0].map({ $0.left }).min()! + 0.4 * l.size { paras.append([l]) }
            else { paras[paras.count - 1].append(l) }
            prev = l
            j += 1
        }
        stats["abstract", default: 0] += 1
        return (Element(.abstract(paras), page: head.page, top: head.box.maxY), j - start)
    }

    // MARK: Headings

    private func handleHeading(_ flow: [FlowItem], at i: Int, gapAbove: Double, flush: () -> Void) -> (Int, Bool) {
        guard case .line(let l) = flow[i] else { return (0, false) }
        let text = l.text
        // "Chapter 3" followed by the chapter title.
        if text.range(of: #"^(Chapter|CHAPTER|Appendix|APPENDIX)\s+([0-9]+|[A-Z]|[IVXLC]+)$"#, options: .regularExpression) != nil,
           i + 1 < flow.count, case .line(let t) = flow[i + 1], t.size >= m.size * 1.3 {
            flush()
            var titleLines = [t]
            var n = 2
            if i + 2 < flow.count, case .line(let t2) = flow[i + 2], abs(t2.size - t.size) < 0.3, t.baseline - t2.baseline < 1.6 * t.size {
                titleLines.append(t2); n = 3
            }
            hasChapters = true
            let e = Element(.heading(level: 0, numbered: true, lines: titleLines), page: l.page, top: l.box.maxY)
            e.number = l.words.last?.text
            e.label = "chap:" + slug(e.number ?? "")
            if text.hasPrefix("Appendix") || text.hasPrefix("APPENDIX") { e.label = "app:" + slug(e.number ?? "") ; e.floatSpec = "appendix" }
            elements.append(e)
            return (n, true)
        }
        // Run-in paragraph heading: bold words, a wide gap, then ordinary text.
        let ws = l.words
        if l.size < 1.08 * m.size, boldFraction(l) < 0.85 || ws.count > 1 {
            var k = 0
            while k < ws.count && ws[k].glyphs.allSatisfy({ layout.style($0).bold || layout.style($0).math != nil }) { k += 1 }
            if k > 0 && k < ws.count && ws[k].left - ws[k - 1].right > 0.8 * l.size && abs(indentOf(l)) < 1 {
                return (0, false)   // handled as a paragraph with a run-in title by the writer
            }
        }
        if boldFraction(l) <= 0.85 && l.size <= 1.12 * m.size && !(headingNumber(l) != nil && l.size > 1.04 * m.size) { return (0, false) }
        // A heading is short and has space after it.
        var heading = [l]
        var n = 1
        if i + 1 < flow.count, case .line(let next) = flow[i + 1], next.page == l.page,
           headingKey(next) == headingKey(l), l.baseline - next.baseline < 1.5 * l.size, headingNumber(next) == nil {
            heading.append(next); n = 2
        }
        let after: TextLine? = {
            if i + n < flow.count, case .line(let a) = flow[i + n] { return a }
            return nil
        }()
        if let a = after, a.page == l.page, a.column == heading.last!.column {
            let gap = heading.last!.baseline - a.baseline
            let isLarge = l.size > 1.12 * m.size
            if !isLarge && gap < 1.25 * m.baselineSkip && headingNumber(l) == nil { return (0, false) }
        }
        if heading.count == 1 && isFullWidth(l) && headingNumber(l) == nil && l.size < 1.12 * m.size { return (0, false) }
        flush()
        let num = headingNumber(l)
        let level = headingLevel(l, number: num?.0)
        var lines = heading
        if let (_, rest) = num { lines[0] = subLine(l, rest) }
        let lower = heading.map { $0.text }.joined(separator: " ").lowercased()
        if num == nil, ["contents", "table of contents", "list of figures", "list of tables"].contains(lower) {
            let kind = lower.contains("figures") ? "listoffigures" : lower.contains("tables") ? "listoftables" : "tableofcontents"
            var j = i + n
            while j < flow.count, case .line(let t) = flow[j] {
                let last = t.words.last?.text ?? ""
                let isEntry = last.range(of: #"^([0-9]+|[ivxlc]+)$"#, options: .regularExpression) != nil || t.text.contains(". . .")
                if !isEntry { break }
                j += 1
            }
            elements.append(Element(.toc(kind), page: l.page, top: l.box.maxY))
            stats["toc", default: 0] += 1
            return (j - i, true)
        }
        if num == nil, ["references", "bibliography", "works cited", "literature"].contains(lower) {
            let (e, consumed) = collectBibliography(flow, at: i + n, heading: heading)
            elements.append(e)
            return (n + consumed, true)
        }
        let e = Element(.heading(level: level, numbered: num != nil, lines: lines), page: l.page, top: l.box.maxY)
        e.number = num?.0
        if let nm = num?.0 { e.label = (level <= 1 ? "sec:" : "subsec:") + slug(nm) }
        elements.append(e)
        stats["headings", default: 0] += 1
        return (n, true)
    }

    private func collectBibliography(_ flow: [FlowItem], at start: Int, heading: [TextLine]) -> (Element, Int) {
        var items: [(String, [TextLine])] = []
        var j = start
        while j < flow.count, case .line(let l) = flow[j] {
            if isHeadingCandidate(l) && (l.size > 1.1 * m.size || headingNumber(l) != nil) { break }
            let ws = l.words
            if let w0 = ws.first, w0.text.range(of: #"^\[[^\]]{1,12}\]$"#, options: .regularExpression) != nil, ws.count > 1 {
                let rest = ws[1...].flatMap { Array($0.glyphs) }
                items.append((String(w0.text.dropFirst().dropLast()), [subLine(l, rest)]))
            } else if !items.isEmpty {
                items[items.count - 1].1.append(l)
            } else { break }
            j += 1
        }
        for (k, it) in items.enumerated() { bibLabels["[\(it.0)]"] = "ref\(k + 1)" }
        stats["bibitems", default: 0] += items.count
        return (Element(.bibliography(heading: heading, items: items.map { (label: $0.0, lines: $0.1) }), page: heading[0].page, top: heading[0].box.maxY), j - start)
    }

    // MARK: Displays

    /// Whether a display was typed after a blank line, judged by where TeX puts it. The blank line
    /// starts a paragraph that is empty but for its indent. Before \begin{equation} or \[ that
    /// empty line is set a \baselineskip below the text and is so short that the display takes the
    /// short skips; before align or gather amsmath puts it right under the text without interline
    /// glue, as wide as 0.6\linewidth. The space below the display tells the skips apart as well.
    /// nil when both placements are as likely (a tall display after a full line, say).
    func displayFollowsBlankLine(_ pl: TextLine, _ block: DisplayBlock, next: TextLine?) -> Bool? {
        func baseline(_ row: DisplayRow) -> Double? {
            guard let S = row.glyphs.map({ $0.size }).max() else { return nil }
            var counts: [Int: Int] = [:]
            for g in row.glyphs where g.size > 0.9 * S { counts[Int((g.y * 2).rounded()), default: 0] += 1 }
            return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { Double($0.key) / 2 }
        }
        guard let first = block.rows.first, let last = block.rows.last, let top = baseline(first), let bottom = baseline(last) else { return nil }
        let gs = block.rows.flatMap { $0.glyphs }
        let h = max(0, first.glyphs.map { $0.box.maxY }.max()! - top)
        let depth = max(0, bottom - last.glyphs.map { $0.box.minY }.min()!)
        let d = max(0, pl.baseline - pl.box.minY)
        let pt = 72.0 / 72.27, size = Double(m.classSize)
        let skip = size * pt                                      // \abovedisplayskip and \belowdisplayskip
        let shortBelow = (m.classSize == 10 ? 6 : m.classSize == 11 ? 6.5 : m.classSize == 12 ? 7 : 0.6 * size) * pt
        let lineskip = pt, B = m.baselineSkip, em = size * pt
        let left = gs.map { $0.box.minX }.min()!
        let columnLeft = columnBounds(pl).0
        let multiRow = block.rows.count > 1
        func predict(blank: Bool) -> (above: Double, below: Double?) {
            let short: Bool
            let above: Double
            if !blank {
                short = pl.right + 2 * em < left
                above = d + (short ? 0 : skip) + max(B - d - h, lineskip) + h
            } else if multiRow {
                short = columnLeft + m.parIndent + 0.6 * (columnBounds(pl).1 - columnLeft) + 2 * em < left
                above = d + (short ? 0 : skip) + max(B - h, lineskip) + h
            } else {
                short = columnLeft + m.parIndent + 2 * em < left
                above = B + (short ? 0 : skip) + max(B - h, lineskip) + h
            }
            guard let nl = next else { return (above, nil) }
            let hn = max(0, nl.box.maxY - nl.baseline)
            return (above, depth + (short ? shortBelow : skip) + max(B - depth - hn, lineskip) + hn)
        }
        func miss(_ p: (above: Double, below: Double?)) -> Double {
            abs(pl.baseline - top - p.above) + (p.below.flatMap { b in next.map { abs(bottom - $0.baseline - b) } } ?? 0)
        }
        // Depths measured from ink can be a point short of TeX's (an inline fraction's), so
        // placements less than 1.5 bp apart don't decide.
        let b = predict(blank: true), p = predict(blank: false)
        let apart = abs(b.above - p.above) + (b.below.flatMap { x in p.below.map { abs(x - $0) } } ?? 0)
        let blank = miss(b), plain = miss(p)
        return apart < 1.5 || abs(blank - plain) < 0.5 ? nil : blank < plain
    }

    /// Whether the writer puts the element in a figure or table environment (it has a caption), which
    /// TeX floats; without one it is set in place.
    func floatsInOutput(_ e: Element) -> Bool {
        switch e.kind {
        case .figure(let f): return !f.caption.isEmpty
        case .table(let t): return !t.caption.isEmpty
        default: return false
        }
    }

    /// Whether a float right under a paragraph's last line sits further down than \intextsep puts one
    /// typed after a blank line. TeX places a float typed inside the paragraph lower on a full page,
    /// by about a line.
    func floatTypedInParagraph(_ e: Element, after pl: TextLine) -> Bool {
        guard let (top, _, page) = floatBox(e), page == pl.page, top < pl.box.minY else { return false }
        let pt = 72.0 / 72.27
        let expected = max(0, pl.baseline - pl.box.minY) + (m.classSize >= 12 ? 14 : 12) * pt   // depth + \intextsep
        let gap = pl.baseline - top
        return gap > expected + 0.5 * m.baselineSkip && gap < expected + 1.5 * m.baselineSkip
    }

    /// The box TeX floats for a figure, table or framed box: its top and bottom (y) and page. A caption
    /// above the content has \abovecaptionskip (10pt) over it inside the box.
    func floatBox(_ e: Element) -> (top: Double, bottom: Double, page: Int)? {
        var top = -Double.infinity, bottom = Double.infinity, page = e.page
        var caption: [TextLine] = [], above = false
        switch e.kind {
        case .figure(let f):
            for r in f.regions { top = max(top, r.box.maxY); bottom = min(bottom, r.box.minY); page = r.page }
            caption = f.caption; above = f.captionAbove
        case .table(let t):
            top = t.box.maxY; bottom = t.box.minY
            if let l = t.rows.first?.first?.first { page = l.page }
            caption = t.caption; above = t.captionAbove
        case .framed(_, let box):
            top = box.maxY; bottom = box.minY
        default: return nil
        }
        for l in caption { top = max(top, l.box.maxY); bottom = min(bottom, l.baseline) }
        if !caption.isEmpty && above { top += 10 * 72 / 72.27 }
        return top > bottom ? (top, bottom, page) : nil
    }

    /// Whether the space between two lines is TeX's \lineskip rule at work inside one paragraph: when
    /// tall inline math (a radical over a fraction, say) would leave less than \lineskip between the
    /// lines, TeX sets them that far apart instead, so their baselines are more than \baselineskip apart.
    func isLineskipGap(_ gap: Double, above pl: TextLine?, below l: TextLine) -> Bool {
        guard let pl, pl.page == l.page, pl.column == l.column else { return false }
        let depth = max(0, pl.baseline - pl.box.minY), height = max(0, l.box.maxY - l.baseline)
        let apart = depth + height + 72.0 / 72.27
        return apart > m.baselineSkip && abs(gap - apart) < 1.5
    }

    /// The paragraph line right after a display, whose distance tells which skip was below it; not
    /// a heading, list or another display, which bring their own space.
    func textAfterDisplay(_ flow: [FlowItem], at k: Int, page: Int, column: Int) -> TextLine? {
        guard k < flow.count, case .line(let nl) = flow[k], nl.page == page, nl.column == column,
              !isHeadingCandidate(nl), !isDisplayLine(nl), listLabel(nl) == nil else { return nil }
        return nl
    }

    /// Whether the displays whose placement tells were typed after a blank line, most of them. When
    /// none tells, no: a display usually continues its sentence. (The blank lines an author leaves
    /// before lists are no guide; many leave one there and none before a display.)
    func blankLinesBeforeDisplays(_ flow: [FlowItem]) -> Bool {
        var blank = 0, plain = 0
        let savedRules = consumedRules
        var k = 1
        while k < flow.count {
            guard case .line(let l) = flow[k], case .line(let pl) = flow[k - 1],
                  isDisplayLine(l), !isDisplayLine(pl), !isHeadingCandidate(pl) else { k += 1; continue }
            let fresh = flow.compactMap { item -> TextLine? in if case .line(let x) = item, !x.used { return x }; return nil }
            let (block, n) = collectDisplay(flow, at: k)
            consumedRules = savedRules
            for x in fresh { x.used = false }
            let after = textAfterDisplay(flow, at: k + n, page: l.page, column: l.column)
            k += n
            // A display that opens a page or column followed a blank line (see classify).
            guard pl.page == l.page, pl.column == l.column else { blank += 1; continue }
            switch displayFollowsBlankLine(pl, block, next: after) {
            case true?: blank += 1
            case false?: plain += 1
            case nil: break
            }
        }
        return blank > plain
    }

    private func collectDisplay(_ flow: [FlowItem], at start: Int) -> (DisplayBlock, Int) {
        guard case .line(let first) = flow[start] else { fatalError() }
        var ls = [first]
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j], l.page == first.page, l.column == first.column {
            let prev = ls.last!
            let gap = prev.box.minY - l.box.maxY
            let displayish = isDisplayLine(l) || (mathFraction(l) > 0.5 && indentOf(l) > 1.5 * m.size && l.glyphs.count < 30)
            // A denominator can consist entirely of upright digits, which are not classified as
            // math-font glyphs. A nearby fraction rule with a numerator already in this display
            // is geometric evidence that those digits belong to the same equation.
            let denominator = l.glyphs.count <= 60 && indentOf(l) > 2 * m.size && layout.pages[first.page].rules.enumerated().contains { index, rule in
                guard rule.horizontal, !(consumedRules[first.page]?.contains(index) ?? false),
                      rule.length < 0.9 * m.textWidth,
                      l.box.minX >= rule.box.minX - 2, l.box.maxX <= rule.box.maxX + 2,
                      rule.y >= l.box.maxY - 0.5, rule.y - l.box.maxY < 1.1 * m.size else { return false }
                return ls.contains { line in line.glyphs.contains { glyph in
                    glyph.box.midX >= rule.box.minX - 1 && glyph.box.midX <= rule.box.maxX + 1
                        && glyph.box.minY >= rule.y - 0.5 && glyph.box.minY - rule.y < 1.3 * m.size
                } }
            }
            if denominator { ls.append(l); j += 1; continue }
            if displayish && gap < 1.6 * m.baselineSkip { ls.append(l); j += 1; continue }
            // Pieces of the same formula (limits, denominators) sit tight under it.
            if gap < 0.25 * m.size && mathFraction(l) > 0.3 && indentOf(l) > 2 * m.size { ls.append(l); j += 1; continue }
            // A short indented line overlapped by the display so far (a numerator beside a big
            // integral that reaches below it) is part of the same formula, even in upright digits.
            let reach = ls.map { $0.box.minY }.min()!
            if l.box.maxY > reach + 0.1 * m.size && l.glyphs.count < 30 && indentOf(l) > 2 * m.size { ls.append(l); j += 1; continue }
            break
        }
        var box = Box.empty
        for l in ls { box = box.union(l.box) }
        let page = layout.pages[first.page]
        var rules: [Rule] = []
        for (ri, r) in page.rules.enumerated() where r.horizontal && !(consumedRules[first.page]?.contains(ri) ?? false) {
            if box.expanded(1.5).contains(r.box) && r.length < box.width + 2 { rules.append(r); consumedRules[first.page, default: []].insert(ri) }
        }
        // Equation numbers at the right margin.
        var numbers: [(String, Double)] = []
        var lineGlyphs: [(TextLine, [Glyph])] = []
        for l in ls {
            if let (num, wi) = equationNumber(l), l.words.count >= 2 {
                numbers.append((num, l.baseline))
                let keep = l.words[..<wi].flatMap { Array($0.glyphs) }
                lineGlyphs.append((l, keep))
            } else {
                lineGlyphs.append((l, l.glyphs))
            }
        }
        // Rows: lines with a relation on their own baseline or a number, not inside a fraction.
        func insideFraction(_ l: TextLine) -> Bool {
            rules.contains { r in l.box.xOverlap(r.box) > 0.8 && l.box.minX >= r.box.minX - 2 && l.box.maxX <= r.box.maxX + 2
                && abs(l.baseline - r.y) < 1.4 * l.size }
        }
        let displaySize = ls.map { $0.size }.max() ?? m.size
        // Big delimiters (a cases brace, a matrix's parentheses): lines beside them are their rows.
        let bigDelims = ls.flatMap { $0.glyphs }.filter { g in
            (g.piece || layout.style(g).math == .bigSymbols) && g.box.height > 1.8 * g.size
                && g.text.first.map { Symbols.delimiters.contains($0) } == true
        }
        func besideDelimiter(_ l: TextLine) -> Bool {
            bigDelims.contains { d in
                guard d.box.minY < l.baseline, d.box.maxY > l.baseline + 0.3 * l.size else { return false }
                let opener = "([{⟨⌊⌈".contains(d.text.first!)
                // Every glyph of the line is on the inner side of the delimiter.
                return opener ? l.glyphs.allSatisfy { $0.x >= d.box.maxX - 0.5 || $0.order == d.order }
                              : l.glyphs.allSatisfy { $0.advance <= d.box.minX + 0.5 || $0.order == d.order }
            }
        }
        let rowLines = lineGlyphs.filter { (l, gs) in
            if besideDelimiter(l) && !numbers.contains(where: { abs($0.1 - l.baseline) < 0.5 }) { return false }
            if numbers.contains(where: { abs($0.1 - l.baseline) < 0.5 }) { return true }
            // Limits and scripts are set smaller than the rows they belong to.
            if l.size < 0.9 * displaySize { return false }
            if insideFraction(l) { return false }
            // A relation in a numerator or denominator: under or over a fraction bar, with the glyphs
            // beside it close to the bar.
            func inFraction(_ g: Glyph) -> Bool {
                rules.contains { r in
                    guard g.box.midX > r.box.minX, g.box.midX < r.box.maxX else { return false }
                    let near = gs.filter { $0.box.midX > r.box.minX && $0.box.midX < r.box.maxX && abs($0.y - g.y) < 0.5 }
                    guard let top = near.map({ $0.box.maxY }).max(), let bottom = near.map({ $0.box.minY }).min() else { return false }
                    return (top <= r.y && r.y - top < 0.45 * g.size) || (bottom >= r.y && bottom - r.y < 0.45 * g.size)
                }
            }
            return gs.contains { g in abs(g.y - l.baseline) < 0.5 && g.size > 0.9 * l.size
                && (g.text.first.flatMap { Symbols.math[$0] }?.cls == .rel) && !inFraction(g) }
        }.map { $0.0 }
        var rows: [DisplayRow] = []
        if rowLines.count <= 1 {
            rows = [DisplayRow(glyphs: lineGlyphs.flatMap { $0.1 }, number: numbers.first?.0, alignX: nil)]
        } else {
            var buckets = [[Glyph]](repeating: [], count: rowLines.count)
            for (l, gs) in lineGlyphs {
                for g in gs {
                    let y = g.box.midY
                    let k = rowLines.indices.min { abs(rowLines[$0].baseline + 0.3 * rowLines[$0].size - y) < abs(rowLines[$1].baseline + 0.3 * rowLines[$1].size - y) }!
                    buckets[k].append(g)
                }
                _ = l
            }
            for (k, rl) in rowLines.enumerated() {
                let num = numbers.first { abs($0.1 - rl.baseline) < 0.5 }?.0
                let rel = buckets[k].filter { abs($0.y - rl.baseline) < 0.5 && ($0.text.first.flatMap { Symbols.math[$0] }?.cls == .rel) }
                    .min { $0.x < $1.x }
                rows.append(DisplayRow(glyphs: buckets[k], number: num, alignX: rel?.x))
            }
        }
        for l in ls { l.used = true }
        stats["displays", default: 0] += 1
        return (DisplayBlock(rows: rows, rules: rules, box: box, page: first.page), j - start)
    }

    // MARK: Lists

    private func collectList(_ flow: [FlowItem], at start: Int) -> (ListBlock, Int) {
        guard case .line(let first) = flow[start], let lab = listLabel(first) else { fatalError() }
        let root = ListBlock(kind: lab.ordered ? .enumerate : .itemize, textX: lab.textX, level: 1)
        var stack: [ListBlock] = [root]
        var j = start
        var prev: TextLine?
        var end = start   // just past the last line taken
        while j < flow.count {
            // A list goes on over a page break: the next page can open with its items, nested ones too.
            if case .pageEnd = flow[j] { j += 1; continue }
            guard case .line(let l) = flow[j] else { break }
            if let p = prev, p.page == l.page, p.column == l.column, p.baseline - l.baseline > 2.2 * m.baselineSkip { break }
            if let lb = listLabel(l) {
                // Level by text position.
                if lb.textX < root.textX - 1.5 { break }
                while stack.count > 1 && lb.textX < stack.last!.textX - 1.5 { stack.removeLast() }
                if lb.textX > stack.last!.textX + 1.5 {
                    let child = ListBlock(kind: lb.ordered ? .enumerate : .itemize, textX: lb.textX, level: stack.count + 1)
                    if let parentItem = stack.last!.items.last { parentItem.children.append(child) }
                    stack.append(child)
                }
                let rest = l.words.dropFirst().flatMap { Array($0.glyphs) }
                stack.last!.items.append(ListItem(label: lb.label, lines: [subLine(l, rest)]))
                prev = l; j += 1; end = j
                continue
            }
            // Continuation of the current item: starts at an item text position.
            if let level = stack.lastIndex(where: { abs($0.textX - l.left) < 1.6 }), let item = stack[level].items.last {
                while stack.count > level + 1 { stack.removeLast() }
                if item.children.isEmpty { item.lines.append(l) } else { break }
                prev = l; j += 1; end = j
                continue
            }
            break
        }
        stats["lists", default: 0] += 1
        return (root, end - start)
    }

    // MARK: Code

    private func collectCode(_ flow: [FlowItem], at start: Int) -> (CodeBlock, Int) {
        guard case .line(let first) = flow[start] else { fatalError() }
        var ls = [first]
        var j = start + 1
        while j < flow.count, case .line(let l) = flow[j] {
            let prev = ls.last!
            if l.page == prev.page && prev.baseline - l.baseline > 3.5 * max(m.baselineSkip, l.size * 1.2) { break }
            if isCodeLine(l) { ls.append(l); j += 1; continue }
            // A numbered empty line between code lines.
            if codeContent(l).glyphs.isEmpty, j + 1 < flow.count, case .line(let n) = flow[j + 1], isCodeLine(n) { ls.append(l); j += 1; continue }
            break
        }
        let code = CodeBlock(lines: ls)
        let page = layout.pages[first.page]
        let box = ls.filter { $0.page == first.page }.flatMap { codeContent($0).glyphs }.reduce(Box.empty) { $0.union($1.box) }
        code.frame = page.frames.first { $0.contains(box, tolerance: 2) }
        if let f = code.frame {
            for (i, r) in page.rules.enumerated() where f.expanded(1).contains(r.box) { consumedRules[first.page, default: []].insert(i) }
        }
        code.background = page.backgrounds.first { $0.bounds.expanded(2).contains(Point(box.midX, box.midY)) }?.fill
        code.numbered = ls.contains { codeContent($0).number != nil }
        stats["code", default: 0] += 1
        return (code, j - start)
    }
}
