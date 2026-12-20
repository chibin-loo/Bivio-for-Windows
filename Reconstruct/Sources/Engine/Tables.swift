import Foundation

extension Reconstructor {
    /// Tables are found from their rules: horizontal rules with matching extents (plus vertical
    /// rules, if any) with column-structured text between them.
    func detectTables(_ page: PageLayout) -> [Element] {
        let used = consumedRules[page.index] ?? []
        let allH = page.rules.indices.filter { i in
            let r = page.rules[i]
            return r.horizontal && !used.contains(i) && r.length > 2.5 * m.size
                && !page.lines.contains { l in !l.used && l.box.expanded(0.3).contains(r.box) }   // not a fraction bar inside a line
        }.sorted { page.rules[$0].y > page.rules[$1].y }
        let allV = page.rules.indices.filter { !page.rules[$0].horizontal && !used.contains($0) }
        guard !allH.isEmpty else { return [] }
        // Frames around code or around one column of text are not tables: leave their rules alone.
        var frameRules = Set<Int>()
        for f in page.frames {
            let inside = page.lines.filter { !$0.used && f.contains($0.box, tolerance: 1) }
            let innerVertical = allV.contains { i -> Bool in let v = page.rules[i]; return v.x > f.minX + 2 && v.x < f.maxX - 2 && v.box.maxY > f.minY && v.box.minY < f.maxY }
            let code = !inside.isEmpty && inside.filter { monoFraction($0) > 0.7 }.count * 2 >= inside.count
            let columns = inside.contains { l in zip(l.words, l.words.dropFirst()).contains { $1.left - $0.right > 1.5 * l.size } }
            if code || (!innerVertical && !columns) {
                for (i, r) in page.rules.enumerated() where f.expanded(1.5).contains(r.box) {
                    let onEdge = r.horizontal ? (abs(r.y - f.maxY) < 1.5 || abs(r.y - f.minY) < 1.5) : (abs(r.x - f.minX) < 1.5 || abs(r.x - f.maxX) < 1.5)
                    if onEdge { frameRules.insert(i) }
                }
            }
        }
        let hs = allH.filter { !frameRules.contains($0) }
        let vs = allV.filter { !frameRules.contains($0) }
        guard !hs.isEmpty else { return [] }

        // Group horizontal rules that share a column span (partial rules fall inside the span).
        var groups: [[Int]] = []
        for i in hs {
            let r = page.rules[i]
            if let gi = groups.lastIndex(where: { g in
                let top = page.rules[g[0]]
                let inside = r.box.minX >= top.box.minX - 3 && r.box.maxX <= top.box.maxX + 3
                let same = abs(r.box.minX - top.box.minX) < 3 && abs(r.box.maxX - top.box.maxX) < 3
                return same || (inside && g.count >= 1 && page.rules[g.last!].y - r.y < 4 * m.baselineSkip)
            }) {
                // Text between the last rule of the group and this one must look like table rows,
                // inside the rules' span (a line of text from the margin ends the table).
                let last = page.rules[groups[gi].last!]
                let span = page.rules[groups[gi][0]].box
                let between = page.lines.filter { !$0.used && $0.baseline < last.y && $0.baseline > r.y && $0.box.xOverlap(last.box) > 0 }
                if between.allSatisfy({ $0.box.minX >= span.minX - 3 && $0.box.maxX <= span.maxX + 3 && isTableRow($0, span: span) }) {
                    groups[gi].append(i); continue
                }
            }
            groups.append([i])
        }
        var out: [Element] = []
        for g in groups {
            let rs = g.map { page.rules[$0] }
            let top = rs.max { $0.y < $1.y }!, bottom = rs.min { $0.y < $1.y }!
            let span = Box(minX: rs.map { $0.box.minX }.min()!, minY: bottom.box.minY, maxX: rs.map { $0.box.maxX }.max()!, maxY: top.box.maxY)
            let vertical = vs.filter { i in
                let v = page.rules[i]
                return v.box.minX >= span.minX - 2 && v.box.maxX <= span.maxX + 2 && v.box.maxY > span.minY + 1 && v.box.minY < span.maxY - 1
            }
            let rows = page.lines.filter { l in !l.used && l.baseline < top.y && l.baseline > bottom.y
                && l.box.minX >= span.minX - 3 && l.box.maxX <= span.maxX + 3 }
                .sorted { $0.baseline > $1.baseline }
            guard !rows.isEmpty else { continue }
            if rs.count < 2 && vertical.isEmpty { continue }
            let structured = rows.filter { isTableRow($0, span: span) }.count
            if vertical.isEmpty && Double(structured) < 0.5 * Double(rows.count) && rows.count > 1 { continue }
            for l in rows { l.used = true }   // before the caption is looked for
            if let t = buildTable(page, rows: rows, rules: g, verticals: vertical, span: span) {
                for i in g + vertical { consumedRules[page.index, default: []].insert(i) }
                let e = Element(.table(t), page: page.index, top: t.box.maxY)
                e.number = t.number
                if let n = t.number { e.label = "tab:" + slug(n) }
                e.floatSpec = floatSpec(t.box, page: page)
                e.wide = m.twoColumn && t.box.width > (m.columnWidths.first ?? 1e9) + 20
                out.append(e)
            } else {
                for l in rows { l.used = false }
            }
        }
        stats["tables", default: 0] += out.count
        return out
    }

    func isTableRow(_ l: TextLine, span: Box) -> Bool {
        let ws = l.words
        if ws.count <= 3 { return true }
        for (a, b) in zip(ws, ws.dropFirst()) where b.left - a.right > 0.9 * l.size { return true }
        // A body line spanning the table width with ordinary spacing is not a row.
        return !(l.width > 0.85 * span.width)
    }

    private func buildTable(_ page: PageLayout, rows lines: [TextLine], rules: [Int], verticals: [Int], span: Box) -> TableBlock? {
        let t = TableBlock(box: span)
        let em = m.size
        // Words of every row.
        let rowWords: [[Word]] = lines.map { $0.words }
        // Column separators: x ranges empty on (almost) every row, or vertical rules.
        let x0 = span.minX, x1 = span.maxX
        let step = 0.5
        let bins = max(1, Int((x1 - x0) / step) + 1)
        var cover = [Int](repeating: 0, count: bins)
        for ws in rowWords {
            var c = [Bool](repeating: false, count: bins)
            for w in ws {
                let a = max(0, Int((w.left - x0) / step)), b = min(bins - 1, Int((w.right - x0) / step))
                if a <= b { for k in a...b { c[k] = true } }
            }
            for k in 0..<bins where c[k] { cover[k] += 1 }
        }
        let limit = max(0, Int(Double(lines.count) * 0.2))
        var seps: [Double] = []
        var k = 0
        // Ignore the margins outside the first and last ink.
        let firstInk = cover.firstIndex { $0 > 0 } ?? 0, lastInk = cover.lastIndex { $0 > 0 } ?? bins - 1
        k = firstInk
        while k <= lastInk {
            if cover[k] <= limit {
                var e = k
                while e + 1 <= lastInk && cover[e + 1] <= limit { e += 1 }
                if Double(e - k + 1) * step >= 0.6 * em && e < lastInk { seps.append(x0 + Double(k + e + 1) * step / 2) }
                k = e + 1
            } else { k += 1 }
        }
        let vx = verticals.map { page.rules[$0].x }.sorted()
        for x in vx where x > x0 + 2 && x < x1 - 2 && !seps.contains(where: { abs($0 - x) < 0.8 * em }) { seps.append(x) }
        seps.sort()
        let ncol = seps.count + 1
        guard ncol >= 1 else { return nil }
        func column(_ x: Double) -> Int { seps.firstIndex { x < $0 } ?? seps.count }

        // Cells.
        var cellsPerRow: [[(start: Int, span: Int, glyphs: [Glyph], line: TextLine)]] = []
        for (ri, ws) in rowWords.enumerated() {
            var cells: [(Int, Int, [Glyph], TextLine)] = []
            for w in ws {
                let a = column(w.left + 0.1), b = column(w.right - 0.1)
                if let li = cells.indices.last, cells[li].0 + cells[li].1 - 1 >= a {
                    let s = cells[li].0
                    cells[li].1 = max(cells[li].1, b - s + 1)
                    cells[li].2 += Array(w.glyphs)
                } else {
                    cells.append((a, b - a + 1, Array(w.glyphs), lines[ri]))
                }
            }
            cellsPerRow.append(cells.map { (start: $0.0, span: $0.1, glyphs: $0.2, line: $0.3) })
        }
        // Cells that reach over the content of several columns span them (a header over two columns
        // can sit entirely between their separators).
        let fullRows = cellsPerRow.filter { $0.count == ncol && $0.allSatisfy { $0.span == 1 } }
        if !fullRows.isEmpty {
            var extent = [Box](repeating: .empty, count: ncol)
            for row in fullRows { for c in row { extent[c.start] = extent[c.start].union(c.glyphs.reduce(Box.empty) { $0.union($1.box) }) } }
            for ri in cellsPerRow.indices where cellsPerRow[ri].count < ncol {
                for ci in cellsPerRow[ri].indices {
                    let cb = cellsPerRow[ri][ci].glyphs.reduce(Box.empty) { $0.union($1.box) }
                    let covered = (0..<ncol).filter { k in !extent[k].isEmpty && cb.minX < extent[k].maxX - 1 && cb.maxX > extent[k].minX + 1 }
                    if covered.count >= 2, let a = covered.first, let b = covered.last {
                        cellsPerRow[ri][ci].start = a; cellsPerRow[ri][ci].span = b - a + 1
                    } else if covered.count == 1 {
                        cellsPerRow[ri][ci].start = covered[0]; cellsPerRow[ri][ci].span = 1
                    }
                }
            }
        }
        // Alignment of each column from its single-column cells.
        var aligns = [String](repeating: "c", count: ncol)
        for c in 0..<ncol {
            let cs = cellsPerRow.flatMap { $0 }.filter { $0.start == c && $0.span == 1 }
            guard cs.count >= 1 else { continue }
            let lefts = cs.map { $0.glyphs.map { $0.x }.min()! }, rights = cs.map { $0.glyphs.map { $0.advance }.max()! }
            let centers = zip(lefts, rights).map { ($0 + $1) / 2 }
            let spreadL = (lefts.max()! - lefts.min()!), spreadR = (rights.max()! - rights.min()!), spreadC = (centers.max()! - centers.min()!)
            if cs.count == 1 { aligns[c] = "c"; continue }
            let best = min(spreadL, spreadR, spreadC)
            aligns[c] = best == spreadL && spreadL < 1.5 ? "l" : best == spreadR && spreadR < 1.5 ? "r" : spreadC < 1.5 ? "c" : (spreadL <= spreadR ? "l" : "r")
        }
        t.columns = aligns
        // Vertical rules: boundary indices.
        for x in vx {
            if x <= x0 + 2.5 { t.verticalRules.append(0) }
            else if x >= x1 - 2.5 { t.verticalRules.append(ncol) }
            else if let si = seps.firstIndex(where: { abs($0 - x) < 0.8 * em }) { t.verticalRules.append(si + 1) }
        }
        // Rows and their cells (empty cells filled in).
        for cells in cellsPerRow {
            var row: [[TextLine]] = []
            var spans: [Int] = []
            var col = 0
            for c in cells.sorted(by: { $0.start < $1.start }) {
                while col < c.start { row.append([]); spans.append(1); col += 1 }
                if c.start < col {
                    // Overlaps the previous cell: join it.
                    if var last = row.popLast(), !last.isEmpty {
                        last = [subLine(c.line, (last.first?.glyphs ?? []) + c.glyphs)]
                        row.append(last)
                    } else { row.append([subLine(c.line, c.glyphs)]) }
                    continue
                }
                row.append([subLine(c.line, c.glyphs)])
                spans.append(min(c.span, max(1, ncol - col)))
                col += min(c.span, max(1, ncol - col))
            }
            while col < ncol { row.append([]); spans.append(1); col += 1 }
            t.rows.append(row)
            t.spans.append(spans)
        }
        // Horizontal rules before each row (index rows.count: after the last row).
        let rs = rules.map { page.rules[$0] }
        t.booktabs = rs.contains { $0.thickness > 0.62 } && verticals.isEmpty
        let baselines = lines.map { $0.baseline }
        for r in rs {
            let idx = baselines.firstIndex { $0 < r.y } ?? baselines.count
            let full = r.box.minX <= x0 + 2.5 && r.box.maxX >= x1 - 2.5
            var cmd: String
            if full {
                if t.booktabs {
                    cmd = idx == 0 ? "\\toprule" : idx == baselines.count ? "\\bottomrule" : "\\midrule"
                    if idx != 0 && idx != baselines.count && r.thickness > 0.62 { cmd = "\\midrule[\\heavyrulewidth]" }
                } else { cmd = "\\hline" }
            } else {
                let a = column(r.box.minX + 2) + 1, b = column(r.box.maxX - 2) + 1
                cmd = t.booktabs ? "\\cmidrule{\(a)-\(b)}" : "\\cline{\(a)-\(b)}"
            }
            t.ruleKinds[idx, default: []].append(cmd)
        }
        // Caption above or below.
        let cands = page.lines.filter { !$0.used && isCaptionStart($0, words: ["Table", "TABLE", "Tab."]) && $0.box.xOverlap(Box(minX: span.minX - 60, minY: 0, maxX: span.maxX + 60, maxY: 1)) > 0 }
        let skip = m.baselineSkip
        if let c = cands.filter({ $0.box.minY > span.maxY && $0.box.minY - span.maxY < 3 * skip }).min(by: { $0.baseline < $1.baseline }) {
            t.caption = gatherCaption(c, page: page); t.captionAbove = true
        } else if let c = cands.filter({ $0.baseline < span.minY && span.minY - $0.box.maxY < 3 * skip }).max(by: { $0.baseline < $1.baseline }) {
            t.caption = gatherCaption(c, page: page); t.captionAbove = false
        }
        if let c = t.caption.first, c.words.count > 1 {
            t.number = c.words[1].text.trimmingCharacters(in: CharacterSet(charactersIn: ":."))
            for l in t.caption { t.box = t.box.union(l.box) }
        }
        return t
    }
}
