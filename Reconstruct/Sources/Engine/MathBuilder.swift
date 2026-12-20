import Foundation

/// One atom while math is rebuilt: a glyph, or a finished construct (fraction, radical, …) whose
/// LaTeX is already known.
final class MItem {
    var text: String            // glyph text, empty for composites
    var latex: String           // composites only
    var style: FontStyle?
    var box: Box
    var x: Double               // left of the advance box
    var right: Double           // right of the advance box
    var y: Double               // baseline
    var size: Double
    var big: Bool               // from an extension font or drawn larger than the text
    var cls: AtomClass
    var composite: Bool

    init(glyph g: Glyph, style: FontStyle) {
        text = g.text; latex = ""; self.style = style; box = g.box; x = g.x; right = max(g.advance, g.box.maxX)
        y = g.y; size = g.size; big = style.math == .bigSymbols || g.piece; cls = .ord; composite = false
    }
    init(latex: String, cls: AtomClass, box: Box, y: Double, size: Double) {
        text = ""; self.latex = latex; style = nil; self.box = box; x = box.minX; right = box.maxX
        self.y = y; self.size = size; big = false; self.cls = cls; composite = true
    }
    var char: Character? { text.count == 1 ? text.first : nil }
}

final class MathBuilder {
    let layout: DocumentLayout
    var packages = Set<String>()
    var failures = 0

    init(layout: DocumentLayout) { self.layout = layout }

    /// The main baseline and size of the formula being built, when the caller knows them (the line's).
    private var hint: (baseline: Double, size: Double)?
    /// The formula's text size: smaller glyphs are in script style, where TeX adds no medium or thick space.
    private var topSize = 10.0

    /// LaTeX for the glyphs and rules of one formula (without the $…$ or environment).
    func latex(glyphs: [Glyph], rules: [Rule], display: Bool, baseline: Double? = nil, size: Double? = nil) -> String {
        if let b = baseline, let s = size { hint = (b, s) } else { hint = nil }
        topSize = size ?? glyphs.map { $0.size }.max() ?? 10
        defer { hint = nil }
        let items = glyphs.map { g -> MItem in
            let st = layout.style(g)
            let it = MItem(glyph: g, style: st)
            if st.math == .bigSymbols || g.box.height > 1.45 * g.size { it.big = true }
            return it
        }
        packages.insert("amsmath")
        let s = build(items, rules.map { $0.box }, depth: 0, display: display)
        return MathBuilder.tidy(s)
    }

    // MARK: The recursive builder

    /// The main size and baseline: the largest size among ordinary glyphs (scripts are smaller),
    /// and the most common baseline at that size.
    private func dominant(_ items: [MItem]) -> (size: Double, baseline: Double) {
        let plain = items.filter { !$0.composite && !$0.big }
        let pool = plain.isEmpty ? items : plain
        let size = pool.map { $0.size }.max() ?? 10
        let main = pool.filter { abs($0.size - size) < 0.3 }
        let baseline = mode((main.isEmpty ? pool : main).map { $0.y }, step: 0.25) ?? pool[0].y
        return (size, baseline)
    }

    private func dominantTop(_ items: [MItem], depth: Int) -> (size: Double, baseline: Double) {
        if depth == 0, let h = hint { return (h.size, h.baseline) }
        return dominant(items)
    }

    /// Arrows TeX builds from two overlapping glyphs (\mapsto is ↦ and →, \Longleftrightarrow is ⇐ and ⇒).
    static let joined: [String: String] = ["↦→": "↦", "⇐⇒": "⟺", "←→": "⟷", "−→": "⟶", "←−": "⟵", "=⇒": "⟹", "⇐=": "⟸",
                                           "↦−": "↦", "̸=": "≠", "̸∈": "∉", "̸≡": "≢", "̸⊂": "⊄", "̸⊆": "⊈", "̸<": "≮", "̸>": "≯"]

    private func joinArrows(_ items: [MItem]) -> [MItem] {
        let sorted = items.sorted { $0.x < $1.x }
        var out: [MItem] = []
        for it in sorted {
            if let last = out.last, !last.composite, !it.composite, abs(last.y - it.y) < 0.5,
               it.x < last.right - 0.3, let combo = MathBuilder.joined[last.text + it.text] ?? MathBuilder.joined[it.text + last.text] {
                last.text = combo
                last.right = max(last.right, it.right)
                last.box = last.box.union(it.box)
                continue
            }
            out.append(it)
        }
        return out
    }

    func build(_ input: [MItem], _ rulesIn: [Box], depth: Int, display: Bool) -> String {
        guard !input.isEmpty else { return "" }
        if depth > 14 { failures += 1; return input.sorted { $0.x < $1.x }.map { simpleLatex($0) }.joined(separator: " ") }
        var items = joinArrows(mergePieces(input))
        var rules = rulesIn.filter { r in r.width >= 1.5 }
        let (S, _) = dominant(items)

        // 1. Rules: radicals, fractions, overlines and underlines; widest first.
        rules.sort { $0.width > $1.width }
        while !rules.isEmpty {
            let r = rules.removeFirst()
            // Radical: a √ whose top meets the left end of the bar.
            if let ri = items.firstIndex(where: { $0.char == "√" && abs($0.box.maxX - r.minX) < 2.2 && abs($0.box.maxY - r.maxY) < 2.2 }) {
                let rad = items[ri]
                let inside = items.indices.filter { i in
                    i != ri && items[i].box.midX > r.minX && items[i].box.midX < r.maxX + 0.5
                        && items[i].box.maxY <= r.maxY + 0.6 && items[i].box.minY >= rad.box.minY - 1.5
                }
                let index = items.indices.filter { i in
                    i != ri && !inside.contains(i) && items[i].box.maxX <= rad.box.minX + 0.75 * rad.box.width
                        && items[i].box.minX >= rad.box.minX - 0.8 * S && items[i].box.minY > rad.box.midY - 0.1 * S
                        && items[i].size < 0.9 * max(S, rad.size)
                }
                let innerRules = rules.filter { inner in Box(minX: r.minX, minY: rad.box.minY, maxX: r.maxX, maxY: r.minY).contains(inner, tolerance: 0.5) }
                rules.removeAll { inner in innerRules.contains(inner) }
                let body = build(inside.map { items[$0] }, innerRules, depth: depth + 1, display: display)
                let idx = index.isEmpty ? "" : "[" + build(index.map { items[$0] }, [], depth: depth + 1, display: false) + "]"
                var box = rad.box.union(r)
                for i in inside + index { box = box.union(items[i].box) }
                let baseline = inside.isEmpty ? rad.y : dominant(inside.map { items[$0] }).baseline
                let node = MItem(latex: "\\sqrt\(idx){\(body)}", cls: .ord, box: box, y: baseline, size: S)
                items = items.indices.filter { !inside.contains($0) && !index.contains($0) && $0 != ri }.map { items[$0] } + [node]
                continue
            }
            let num = stack(items, rule: r, above: true, S: S)
            let den = stack(items, rule: r, above: false, S: S)
            if num.isEmpty && den.isEmpty { continue }
            let taken = Set(num + den)
            func rulesIn(_ idx: [Int]) -> [Box] {
                guard !idx.isEmpty else { return [] }
                var b = idx.reduce(Box.empty) { $0.union(items[$1].box) }
                // A radical bar spans its radicand's advance box, which can end past the ink (by a
                // fraction's null delimiter space, say).
                b.maxX = max(b.maxX, idx.map { items[$0].right }.max() ?? b.maxX)
                let radicals = idx.map { items[$0] }.filter { $0.char == "√" }
                return rules.filter { r in
                    if b.expanded(0.5).contains(r) { return true }
                    guard r.minY >= b.minY - 0.5, r.maxY <= b.maxY + 0.5 else { return false }
                    // A nested fraction's bar is as wide as its parts' boxes, past their ink.
                    if r.minX >= b.minX - 0.25 * S, r.maxX <= b.maxX + 0.25 * S {
                        let over = idx.filter { items[$0].box.midX > r.minX && items[$0].box.midX < r.maxX }
                        if over.contains(where: { items[$0].box.minY >= r.midY - 0.3 }) && over.contains(where: { items[$0].box.maxY <= r.midY + 0.3 }) { return true }
                    }
                    return r.maxX <= b.maxX + 0.4 * S && radicals.contains { abs($0.box.maxX - r.minX) < 2.2 && abs($0.box.maxY - r.maxY) < 2.2 }
                }
            }
            let nr = rulesIn(num), dr = rulesIn(den)
            rules.removeAll { x in nr.contains(x) || dr.contains(x) }
            var box = r
            for i in taken { box = box.union(items[i].box) }
            let latexNode: String
            if !num.isEmpty && !den.isEmpty {
                let n = build(num.map { items[$0] }, nr, depth: depth + 1, display: display)
                let d = build(den.map { items[$0] }, dr, depth: depth + 1, display: display)
                let small = (num + den).map { items[$0].size }.max() ?? S
                let inlineStyle = !display && small < 0.85 * S
                latexNode = "\\\(inlineStyle || !display ? "frac" : "frac"){\(n)}{\(d)}"
            } else if num.isEmpty {
                latexNode = "\\overline{" + build(den.map { items[$0] }, dr, depth: depth + 1, display: display) + "}"
            } else {
                latexNode = "\\underline{" + build(num.map { items[$0] }, nr, depth: depth + 1, display: display) + "}"
            }
            // The fraction sits on the main baseline: the bar is on the math axis, about 0.25 em up.
            let node = MItem(latex: latexNode, cls: num.isEmpty || den.isEmpty ? .ord : .inner, box: box,
                             y: num.isEmpty || den.isEmpty ? dominant(taken.map { items[$0] }).baseline : r.midY - 0.25 * S, size: S)
            if !num.isEmpty && !den.isEmpty {
                // TeX puts \nulldelimiterspace (1.2pt) on both sides of a fraction.
                node.x = box.minX - 1.2; node.right = box.maxX + 1.2
            }
            items = items.indices.filter { !taken.contains($0) }.map { items[$0] } + [node]
        }

        // 2. Big operators and limit functions with limits above and below.
        items = attachLimits(items, S: S, depth: depth, display: display)

        // 3. Accents over a glyph (or a group, for wide accents).
        items = attachAccents(items, S: S, depth: depth)

        // 4. Delimiters around several rows: matrices, cases and binomials.
        items = buildMatrices(items, S: S, depth: depth)

        // 5. The remaining items on one baseline with their scripts.
        return linear(items, depth: depth, display: display)
    }

    /// Glyphs above (or below) a fraction bar, within its width, stacked without big gaps.
    private func stack(_ items: [MItem], rule r: Box, above: Bool, S: Double) -> [Int] {
        let cands = items.indices.filter { i in
            let b = items[i].box
            guard b.midX >= r.minX - 0.8 && b.midX <= r.maxX + 0.8, b.minX >= r.minX - 1.5, b.maxX <= r.maxX + 1.5 else { return false }
            return above ? b.minY >= r.midY - 0.3 : b.maxY <= r.midY + 0.3
        }.sorted { a, b in
            above ? items[a].box.minY < items[b].box.minY : items[a].box.maxY > items[b].box.maxY
        }
        var out: [Int] = []
        var edge = above ? r.maxY : r.minY
        for i in cands {
            let b = items[i].box
            let gap = above ? b.minY - edge : edge - b.maxY
            if gap > 0.75 * S { break }
            out.append(i)
            edge = above ? max(edge, b.maxY) : min(edge, b.minY)
        }
        return out
    }

    /// Joins the stacked pieces of an extensible delimiter or radical into one tall glyph.
    private func mergePieces(_ items: [MItem]) -> [MItem] {
        var out: [MItem] = []
        let sorted = items.sorted { $0.box.maxY > $1.box.maxY }
        var used = Set<ObjectIdentifier>()
        for it in sorted where !used.contains(ObjectIdentifier(it)) {
            guard !it.composite, it.big, let c = it.char, Symbols.delimiters.contains(c) || c == "√" else { out.append(it); continue }
            var cur = it
            used.insert(ObjectIdentifier(it))
            var grew = true
            while grew {
                grew = false
                for o in sorted where !used.contains(ObjectIdentifier(o)) && !o.composite && o.big {
                    guard let oc = o.char, oc == c || (c == "{" && oc == "{") || (oc == "|" && c != "|") || (c == "√" && oc == "|") else { continue }
                    if o.box.xOverlap(cur.box) > 0.5 && abs(o.box.maxY - cur.box.minY) < 1.2 {
                        let merged = MItem(latex: "", cls: .ord, box: cur.box.union(o.box), y: cur.y, size: cur.size)
                        merged.text = String(c); merged.style = cur.style; merged.big = true; merged.composite = false
                        merged.x = min(cur.x, o.x); merged.right = max(cur.right, o.right)
                        used.insert(ObjectIdentifier(o)); cur = merged; grew = true
                    }
                }
            }
            out.append(cur)
        }
        return out
    }

    private func attachLimits(_ itemsIn: [MItem], S: Double, depth: Int, display: Bool) -> [MItem] {
        var items = itemsIn
        // Function names written in upright letters (lim, max …) become one item first.
        items = groupFunctionNames(items)
        var changed = true
        var guardCount = 0
        while changed && guardCount < 40 {
            changed = false; guardCount += 1
            for (i, op) in items.enumerated() {
                let isOp = (op.char.map { Symbols.limitOperators.contains($0) } ?? false && !op.composite)
                    || (op.composite && op.cls == .op && op.latex.hasPrefix("\\") && Symbols.limitFunctions.contains(String(op.latex.dropFirst())))
                guard isOp else { continue }
                let reach = max(op.box.width * 0.75, 0.8 * S)
                let upper = items.indices.filter { j in
                    j != i && abs(items[j].box.midX - op.box.midX) < reach && items[j].box.minY >= op.box.maxY - 0.15 * S
                        && items[j].box.minY - op.box.maxY < 1.0 * S && items[j].size <= op.size * 1.01 && !items[j].big
                }
                let lower = items.indices.filter { j in
                    j != i && abs(items[j].box.midX - op.box.midX) < reach && items[j].box.maxY <= op.box.minY + 0.15 * S
                        && op.box.minY - items[j].box.maxY < 1.0 * S && items[j].size <= op.size * 1.01 && !items[j].big
                }
                // Limits are centred on the operator and extend left and right of it together; a
                // limit can have several rows (\substack).
                // Start from the row nearest the operator; further rows are stacked on after.
                func nearestRow(_ idx: [Int], below: Bool) -> [Int] {
                    guard let n = (below ? idx.max { items[$0].box.maxY < items[$1].box.maxY } : idx.min { items[$0].box.minY < items[$1].box.minY }) else { return [] }
                    return idx.filter { abs(items[$0].y - items[n].y) < 0.3 * S }
                }
                var up = extend(nearestRow(upper, below: false), items, center: op.box.midX, S: S)
                var lo = extend(nearestRow(lower, below: true), items, center: op.box.midX, S: S)
                guard !up.isEmpty || !lo.isEmpty else { continue }
                lo = stackRows(lo, items, below: true, center: op.box.midX, reach: reach, S: S, exclude: i)
                up = stackRows(up, items, below: false, center: op.box.midX, reach: reach, S: S, exclude: i)
                let opLatex = op.composite ? op.latex : symbolLatex(op)
                var s = opLatex
                func limit(_ idx: [Int]) -> String {
                    let rows = clusterRows(idx.map { items[$0] }, S: idx.map { items[$0].size }.max() ?? S)
                    if rows.count > 1 {
                        return "\\substack{" + rows.map { build($0, [], depth: depth + 1, display: false) }.joined(separator: " \\\\ ") + "}"
                    }
                    return build(idx.map { items[$0] }, [], depth: depth + 1, display: false)
                }
                if !lo.isEmpty { s += "_{" + limit(lo) + "}" }
                if !up.isEmpty { s += "^{" + limit(up) + "}" }
                var box = op.box
                for j in up + lo { box = box.union(items[j].box) }
                let node = MItem(latex: s, cls: .op, box: box, y: op.composite ? op.y : dominantBaselineNear(op, items, S: S), size: S)
                // The operator is centred over its widest limit, which sets the atom's width.
                node.x = min(op.x, box.minX); node.right = max(op.right, box.maxX)
                let taken = Set(up + lo + [i])
                items = items.indices.filter { !taken.contains($0) }.map { items[$0] } + [node]
                changed = true
                break
            }
        }
        return items
    }

    /// More rows of a limit, stacked under (or over) the first one.
    private func stackRows(_ seed: [Int], _ items: [MItem], below: Bool, center: Double, reach: Double, S: Double, exclude: Int) -> [Int] {
        guard !seed.isEmpty else { return seed }
        var set = Set(seed)
        var edge = below ? seed.map { items[$0].box.minY }.min()! : seed.map { items[$0].box.maxY }.max()!
        let size = items[seed[0]].size
        var grew = true
        while grew {
            grew = false
            let row = items.indices.filter { j in
                j != exclude && !set.contains(j) && !items[j].big && items[j].size <= size * 1.05
                    && abs(items[j].box.midX - center) < max(reach, 2.5 * S)
                    && (below ? items[j].box.maxY <= edge + 0.1 && edge - items[j].box.maxY < 0.45 * S
                              : items[j].box.minY >= edge - 0.1 && items[j].box.minY - edge < 0.45 * S)
            }
            if !row.isEmpty {
                let ext = extend(row, items, center: center, S: S).filter { !set.contains($0) && $0 != exclude }
                for j in ext { set.insert(j) }
                edge = below ? min(edge, ext.map { items[$0].box.minY }.min()!) : max(edge, ext.map { items[$0].box.maxY }.max()!)
                grew = true
            }
        }
        return Array(set).sorted { items[$0].x < items[$1].x }
    }

    /// A limit can be wider than the operator: take the neighbours on the same baseline too.
    private func extend(_ seed: [Int], _ items: [MItem], center: Double, S: Double) -> [Int] {
        guard !seed.isEmpty else { return [] }
        var set = Set(seed)
        var box = seed.reduce(Box.empty) { $0.union(items[$1].box) }
        let y = items[seed[0]].y
        var grew = true
        while grew {
            grew = false
            for (j, it) in items.enumerated() where !set.contains(j) && abs(it.y - y) < 0.3 * S && !it.big {
                if it.box.minX <= box.maxX + 0.35 * S && it.box.maxX >= box.minX - 0.35 * S && it.size <= items[seed[0]].size * 1.05 {
                    set.insert(j); box = box.union(it.box); grew = true
                }
            }
        }
        return Array(set).sorted { items[$0].x < items[$1].x }
    }

    private func dominantBaselineNear(_ op: MItem, _ items: [MItem], S: Double) -> Double {
        // A big operator's own origin is not on the baseline: use the nearest full-size neighbour's.
        let neighbours = items.filter { !$0.big && !$0.composite && abs($0.size - S) < 0.3 && abs($0.box.midY - op.box.midY) < 1.2 * S }
        if let n = neighbours.min(by: { abs($0.x - op.right) < abs($1.x - op.right) }) { return n.y }
        return op.box.midY - 0.25 * S
    }

    private func groupFunctionNames(_ items: [MItem]) -> [MItem] {
        let sorted = items.sorted { $0.x < $1.x }
        var out: [MItem] = []
        var i = 0
        while i < sorted.count {
            let it = sorted[i]
            if !it.composite, let st = it.style, st.math == nil, let c = it.char, c.isLetter, c.isASCII {
                var j = i + 1
                var word = String(c)
                while j < sorted.count, !sorted[j].composite, let s2 = sorted[j].style, s2.math == nil,
                      let c2 = sorted[j].char, c2.isLetter, c2.isASCII, abs(sorted[j].y - it.y) < 0.2,
                      sorted[j].x - sorted[j - 1].right < 0.12 * it.size, abs(sorted[j].size - it.size) < 0.2 {
                    word.append(c2); j += 1
                }
                if Symbols.functionNames.contains(word) {
                    var box = it.box
                    for k in i..<j { box = box.union(sorted[k].box) }
                    let node = MItem(latex: "\\" + word, cls: .op, box: box, y: it.y, size: it.size)
                    node.x = it.x; node.right = sorted[j - 1].right
                    out.append(node)
                    i = j
                    continue
                }
            }
            out.append(it)
            i += 1
        }
        return out
    }

    private func attachAccents(_ itemsIn: [MItem], S: Double, depth: Int) -> [MItem] {
        var items = itemsIn
        var changed = true
        var n = 0
        while changed && n < 40 {
            changed = false; n += 1
            for (i, a) in items.enumerated() {
                guard !a.composite, let c = a.char, let cmd = Symbols.accents[c] else { continue }
                // An accent glyph sits above its base, overlapping it horizontally.
                let bases = items.indices.filter { j in
                    j != i && items[j].box.xOverlap(a.box) > 0.35 && items[j].box.maxY <= a.box.midY + 0.05 * S
                        && a.box.minY - items[j].box.maxY < 0.45 * S && a.box.minY >= items[j].box.midY
                }
                guard !bases.isEmpty else { continue }
                let wide = a.big || bases.count > 1 || a.box.width > 1.4 * (bases.map { items[$0].box.width }.max() ?? 0)
                let inner = build(bases.map { items[$0] }, [], depth: depth + 1, display: false)
                let command = wide ? (cmd == "\\hat" ? "\\widehat" : cmd == "\\tilde" ? "\\widetilde" : cmd == "\\bar" ? "\\overline" : cmd) : cmd
                var box = a.box
                for j in bases { box = box.union(items[j].box) }
                let node = MItem(latex: "\(command){\(inner)}", cls: .ord, box: box, y: items[bases[0]].y, size: items[bases[0]].size)
                node.x = bases.map { items[$0].x }.min()!; node.right = bases.map { items[$0].right }.max()!
                let taken = Set(bases + [i])
                items = items.indices.filter { !taken.contains($0) }.map { items[$0] } + [node]
                changed = true
                break
            }
        }
        return items
    }

    /// Rows of items between a pair of big delimiters (or after a lone big brace) become a matrix,
    /// cases or a binomial.
    private func buildMatrices(_ itemsIn: [MItem], S: Double, depth: Int) -> [MItem] {
        var items = itemsIn.sorted { $0.x < $1.x }
        let openers: Set<Character> = ["(", "[", "{", "|", "‖", "⟨"]
        var changed = true
        var n = 0
        while changed && n < 20 {
            changed = false; n += 1
            for (i, l) in items.enumerated() where !l.composite && l.big {
                guard let lc = l.char, openers.contains(lc) else { continue }
                // The matching closer: the next big delimiter of similar height.
                var closeIndex: Int?
                for j in (i + 1)..<items.count where !items[j].composite && items[j].big {
                    if let c = items[j].char, Symbols.delimiters.contains(c), abs(items[j].box.height - l.box.height) < 0.3 * l.box.height {
                        closeIndex = j; break
                    }
                }
                let endX = closeIndex.map { items[$0].box.minX } ?? .infinity
                let inner = items.indices.filter { k in k != i && k != closeIndex && items[k].box.midX > l.box.maxX - 0.5 && items[k].box.midX < endX
                    && items[k].box.minY >= l.box.minY - 1 && items[k].box.maxY <= l.box.maxY + 1 }
                guard inner.count >= 2 else { continue }
                let rows = clusterRows(inner.map { items[$0] }, S: S)
                guard rows.count >= 2 else { continue }
                let rc = closeIndex.flatMap { items[$0].char }
                let cells = rows.map { row in splitCells(row, S: S) }
                let columns = cells.map { $0.count }.max() ?? 1
                let body = cells.map { row in row.map { build($0, [], depth: depth + 1, display: false) }.joined(separator: " & ") }.joined(separator: " \\\\ ")
                let env: String
                var latexNode: String
                if lc == "{" && rc == nil {
                    env = "cases"
                    latexNode = "\\begin{cases} \(cells.map { row in row.map { build($0, [], depth: depth + 1, display: false) }.joined(separator: " & ") }.joined(separator: " \\\\ ")) \\end{cases}"
                } else if lc == "(" && rc == ")" && columns == 1 && rows.count == 2 {
                    env = "binom"
                    latexNode = "\\binom{\(build(rows[0], [], depth: depth + 1, display: false))}{\(build(rows[1], [], depth: depth + 1, display: false))}"
                } else {
                    switch (lc, rc) {
                    case ("(", ")"?): env = "pmatrix"
                    case ("[", "]"?): env = "bmatrix"
                    case ("{", "}"?): env = "Bmatrix"
                    case ("|", "|"?): env = "vmatrix"
                    case ("‖", "‖"?): env = "Vmatrix"
                    default: env = "matrix"
                    }
                    latexNode = "\\begin{\(env)} \(body) \\end{\(env)}"
                    if env == "matrix" {
                        let left = lc == "{" ? "\\{" : lc == "⟨" ? "\\langle" : String(lc)
                        let right = rc.map { $0 == "}" ? "\\}" : $0 == "⟩" ? "\\rangle" : String($0) } ?? "."
                        latexNode = "\\left\(left) \(latexNode) \\right\(right)"
                    }
                }
                _ = env
                var box = l.box
                for k in inner { box = box.union(items[k].box) }
                if let c = closeIndex { box = box.union(items[c].box) }
                let node = MItem(latex: latexNode, cls: .inner, box: box, y: l.box.midY - 0.25 * S, size: S)
                node.x = l.x; node.right = closeIndex.map { items[$0].right } ?? box.maxX
                var taken = Set(inner + [i])
                if let c = closeIndex { taken.insert(c) }
                items = (items.indices.filter { !taken.contains($0) }.map { items[$0] } + [node]).sorted { $0.x < $1.x }
                changed = true
                break
            }
        }
        return items
    }

    private func clusterRows(_ items: [MItem], S: Double) -> [[MItem]] {
        let anchors = items.filter { $0.size >= 0.8 * S || $0.composite }
        var ys: [Double] = []
        for y in anchors.map({ $0.y }).sorted(by: >) {
            if let last = ys.last, abs(last - y) < 0.6 * S { continue }
            ys.append(y)
        }
        guard ys.count >= 2 else { return [items] }
        var rows = [[MItem]](repeating: [], count: ys.count)
        for it in items {
            let k = ys.indices.min { abs(ys[$0] - it.box.midY + 0.25 * S) < abs(ys[$1] - it.box.midY + 0.25 * S) }!
            rows[k].append(it)
        }
        return rows.filter { !$0.isEmpty }
    }

    private func splitCells(_ row: [MItem], S: Double) -> [[MItem]] {
        let sorted = row.sorted { $0.x < $1.x }
        var cells: [[MItem]] = [[]]
        var lastRight = -Double.infinity
        for it in sorted {
            if !cells[cells.count - 1].isEmpty && it.box.minX - lastRight > 0.85 * S { cells.append([]) }
            cells[cells.count - 1].append(it)
            lastRight = max(lastRight, it.box.maxX)
        }
        return cells
    }

    // MARK: One baseline

    private struct Piece {
        var base: MItem?
        var sub: [MItem] = []
        var sup: [MItem] = []
    }

    private func linear(_ itemsIn: [MItem], depth: Int, display: Bool) -> String {
        guard !itemsIn.isEmpty else { return "" }
        let items = itemsIn.sorted { $0.x < $1.x || ($0.x == $1.x && $0.box.minY < $1.box.minY) }
        let (S, B) = dominantTop(items, depth: depth)
        // Role of each item relative to the main baseline.
        func role(_ it: MItem) -> Int {   // 0 main, 1 superscript, -1 subscript
            if it.composite {
                // A construct that spans the baseline (a fraction, a radical, an operator with
                // limits) is on it; one wholly above or below it is a script.
                if it.box.minY <= B + 0.3 * S && it.box.maxY >= B + 0.1 * S { return 0 }
                return it.box.midY > B + 0.3 * S ? 1 : -1
            }
            if it.big { return 0 }
            let dy = it.y - B
            let smaller = it.size < 0.88 * S
            if it.char == "′" || it.char == "″" { return dy > -0.1 * S ? 1 : 0 }
            if smaller {
                if dy > 0.12 * S { return 1 }
                if dy < -0.08 * S { return -1 }
                return 0
            }
            if dy > 0.3 * S { return 1 }
            if dy < -0.25 * S { return -1 }
            return 0
        }
        var pieces: [Piece] = []
        var i = 0
        while i < items.count {
            let it = items[i]
            let r = role(it)
            if r == 0 {
                pieces.append(Piece(base: it))
                i += 1
                continue
            }
            // Scripts: everything up to the next main item.
            if pieces.isEmpty || pieces[pieces.count - 1].base == nil
                || !(pieces[pieces.count - 1].sub.isEmpty && pieces[pieces.count - 1].sup.isEmpty || lastScriptsContinue(pieces[pieces.count - 1], it)) {
                pieces.append(Piece(base: nil))
            }
            if r > 0 { pieces[pieces.count - 1].sup.append(it) } else { pieces[pieces.count - 1].sub.append(it) }
            i += 1
        }
        // Emit with spacing.
        var out = ""
        var prevClass: AtomClass?
        var prevRight: Double?
        var prevWasText = false
        var prevHadScripts = false
        var textRun = ""
        var textRunEnd: Double = 0
        func flushText() {
            if !textRun.isEmpty {
                out += "\\text{\(textRun)}"
                textRun = ""
                prevClass = .ord
                prevRight = textRunEnd
            }
        }
        for (pi, p) in pieces.enumerated() {
            guard let base = p.base else {
                flushText()
                // Scripts without a base: on an empty group.
                out += "{}" + scriptLatex(p, depth: depth)
                prevClass = .ord
                prevRight = (p.sub + p.sup).map { $0.right }.max()
                continue
            }
            // Upright letters that are not function names form \text{…} or \mathrm{…}.
            if !base.composite, let st = base.style, st.math == nil, !st.mono, let c = base.char, c.isLetter,
               base.char.map({ !(Symbols.math[$0] != nil) }) ?? true, p.sub.isEmpty, p.sup.isEmpty {
                let gap = prevWasText && !textRun.isEmpty ? base.x - textRunEnd : (prevRight.map { base.x - $0 } ?? 0)
                if prevWasText && !textRun.isEmpty {
                    if gap > 0.15 * S { textRun += " " }
                    textRun.append(c); textRunEnd = base.right
                    continue
                }
                // Start of an upright run: look ahead to see whether it is a word.
                let run = uprightRun(from: base, in: pieces)
                if run >= 2 {
                    if let pr = prevRight, gap > 0 { out += explicitSpace(gap, prev: prevClass, next: .ord, S: S, display: display, depth: depth) }
                    textRun = String(c); textRunEnd = base.right; prevWasText = true
                    continue
                }
            }
            if prevWasText {
                flushText()
                prevWasText = false
                // A space between \text and what follows.
                if let pr = prevRight, base.x - pr > 0.15 * S {
                    out += base.x - pr > 0.6 * S ? "\\quad " : "\\ "
                    prevRight = base.x
                }
            }
            var cls: AtomClass
            var tok: String
            var rightClass: AtomClass? = nil
            if base.composite { tok = base.latex; cls = base.cls } else {
                (tok, cls) = glyphLatex(base)
            }
            // A construct that already has limits takes further scripts only inside braces.
            if base.composite && (!p.sub.isEmpty || !p.sup.isEmpty) && (tok.contains("_") || tok.contains("^")) { tok = "{" + tok + "}" }
            // \left( is an inner atom on its outside and an opening one inside (and the reverse for \right).
            if tok.hasPrefix("\\left") { rightClass = .open; cls = .inner }
            if tok.hasPrefix("\\right") { rightClass = .inner; cls = .close }
            // TeX turns a binary operator without a left operand into an ordinary symbol.
            if cls == .bin, prevClass == nil || [.bin, .op, .rel, .open, .punct].contains(prevClass!) { cls = .ord }
            if let pr = prevRight {
                // TeX adds \scriptspace (0.5pt) after a sub- or superscript.
                let gap = base.x - pr - (prevHadScripts ? 0.5 : 0)
                out += explicitSpace(gap, prev: prevClass, next: cls, S: S, display: display, depth: depth)
            }
            if !out.isEmpty, let last = out.last, last.isLetter, tok.first?.isLetter ?? false, out.hasSuffix(" ") == false,
               let bs = out.lastIndex(of: "\\"), out[bs...].allSatisfy({ $0 == "\\" || $0.isLetter }) {
                out += " "
            }
            // ":" set tight on its left and wide on its right is \colon (f\colon A \to B).
            if !base.composite, base.char == ":", let pr = prevRight, base.x - pr < 0.1 * S,
               pi + 1 < pieces.count, let nb = pieces[pi + 1].base, nb.x - base.right > 0.25 * S {
                tok = "\\colon"; cls = .punct
            }
            // A relation with thick space on both sides was \iff (\;\Longleftrightarrow\;).
            if tok == "\\Longleftrightarrow", out.hasSuffix("\\ ") || out.hasSuffix("\\; ") || out.hasSuffix("\\;") {
                while out.hasSuffix(" ") { out.removeLast() }
                if out.hasSuffix("\\;") || out.hasSuffix("\\ ") { out.removeLast(2) }
                tok = "\\iff"
            }
            out += tok
            out += scriptLatex(p, depth: depth)
            prevClass = rightClass ?? cls
            prevRight = max(base.right, (p.sub + p.sup).map { $0.right }.max() ?? base.right)
            prevHadScripts = !(p.sub.isEmpty && p.sup.isEmpty)
        }
        flushText()
        // Three spaced periods are an ellipsis.
        out = out.replacingOccurrences(of: "...", with: "\\dots ")
        // Big vertical bars alternate between opening and closing.
        var opened = false
        while let r = out.range(of: "\u{1}BAR") {
            // A sized bar: "\u{1}BARBig\u{2}|" → \Bigl| or \Bigr|.
            if let end = out[r.upperBound...].firstIndex(of: "\u{2}") {
                let size = String(out[r.upperBound..<end])
                out.replaceSubrange(r.lowerBound...end, with: "\\" + size + (opened ? "r" : "l"))
            } else {
                out.replaceSubrange(r, with: opened ? "\\right" : "\\left")
            }
            opened.toggle()
        }
        return out
    }

    private func lastScriptsContinue(_ p: Piece, _ it: MItem) -> Bool {
        // A second sub- or superscript right after the first (x_{ij}^{2}) stays with the same base.
        let all = p.sub + p.sup
        guard let lastRight = all.map({ $0.right }).max() else { return true }
        return it.x - lastRight < 0.5 * it.size || (p.sup.isEmpty != p.sub.isEmpty)
    }

    private func uprightRun(from base: MItem, in pieces: [Piece]) -> Int {
        guard let start = pieces.firstIndex(where: { $0.base === base }) else { return 1 }
        var n = 0
        var k = start
        var prevRight = base.x
        while k < pieces.count, let b = pieces[k].base, !b.composite, let st = b.style, st.math == nil, let c = b.char,
              c.isLetter || (n > 0 && (c == "-" || c == "'" || c == "’")), pieces[k].sub.isEmpty, pieces[k].sup.isEmpty {
            if n > 0 && b.x - prevRight > 0.6 * b.size { break }
            n += 1; prevRight = b.right; k += 1
        }
        return n
    }

    private func scriptLatex(_ p: Piece, depth: Int) -> String {
        var s = ""
        if !p.sub.isEmpty { s += "_" + group(build(p.sub, [], depth: depth + 1, display: false)) }
        if !p.sup.isEmpty {
            let primes = p.sup.allSatisfy { $0.char == "′" || $0.char == "″" || $0.char == "‴" }
            if primes && p.sub.isEmpty {
                s += p.sup.map { $0.char == "″" ? "''" : $0.char == "‴" ? "'''" : "'" }.joined()
            } else {
                s += "^" + group(build(p.sup, [], depth: depth + 1, display: false))
            }
        }
        return s
    }

    private func group(_ s: String) -> String {
        if s.count == 1 { return s }
        if s.hasPrefix("\\"), s.dropFirst().allSatisfy({ $0.isLetter }) { return s.count <= 12 ? s : "{\(s)}" }
        return "{\(s)}"
    }

    /// Space the source must spell out: the gap minus what TeX inserts between the two classes.
    private func explicitSpace(_ gap: Double, prev: AtomClass?, next: AtomClass, S: Double, display: Bool, depth: Int) -> String {
        guard let p = prev else { return "" }
        let script = S < 0.85 * topSize
        // TeX's spaces between atoms, at their most stretched: a justified line stretches
        // \medmuskip (4mu plus 2mu) and \thickmuskip (5mu plus 5mu), so a wide gap there is not an
        // explicit space.
        func auto(_ a: AtomClass, _ b: AtomClass) -> Double {
            let thin = S / 6, med = S * 7 / 18, thick = S * 10 / 18
            switch (a, b) {
            case (.ord, .op), (.op, .ord), (.op, .op), (.close, .op), (.inner, .op): return thin
            case (.ord, .inner), (.inner, .ord), (.inner, .inner), (.inner, .open), (.inner, .punct), (.punct, _),
                 (.close, .inner), (.op, .inner): return script ? 0 : thin
            case (.ord, .bin), (.bin, _), (.close, .bin), (.inner, .bin): return script ? 0 : med
            case (.ord, .rel), (.rel, .ord), (.rel, .op), (.rel, .open), (.rel, .inner), (.op, .rel), (.close, .rel), (.inner, .rel):
                return script ? 0 : thick
            default: return 0
            }
        }
        let extra = gap - auto(p, next)
        let em = S
        // Between ordinary atoms TeX adds nothing, so the measured gap is the explicit space.
        if extra < (auto(p, next) == 0 ? 0.11 : 0.18) * em { return "" }
        if extra < 0.2 * em { return "\\," }
        if extra < 0.3 * em { return "\\;" }
        if extra < 0.62 * em { return "\\ " }
        if extra < 1.45 * em { return "\\quad " }
        return "\\qquad "
    }

    // MARK: Glyph → LaTeX

    func symbolLatex(_ it: MItem) -> String { glyphLatex(it).0 }

    private func simpleLatex(_ it: MItem) -> String { it.composite ? it.latex : glyphLatex(it).0 }

    func glyphLatex(_ it: MItem) -> (String, AtomClass) {
        let t = it.text
        guard let c = t.first else { return ("", .ord) }
        let st = it.style
        // Mathematical alphanumerics (unicode-math).
        if let sc = t.unicodeScalars.first, let (alpha, letter) = Symbols.mathAlphanumeric(sc) {
            if let a = alpha {
                if a == "\\boldsymbol" { packages.insert("amsmath"); return ("\\boldsymbol{\(letter)}", .ord) }
                if a == "\\mathbb" || a == "\\mathfrak" { packages.insert("amssymb") }
                return ("\(a){\(letter)}", .ord)
            }
            return (letter, .ord)
        }
        if c.isASCII && (c.isLetter || c.isNumber) {
            let ls = String(c)
            if let s = st {
                switch s.math {
                case .symbols? where c.isUppercase: return ("\\mathcal{\(ls)}", .ord)
                case .blackboard?: packages.insert("amssymb"); return ("\\mathbb{\(ls)}", .ord)
                case .fraktur?: packages.insert("amssymb"); return ("\\mathfrak{\(ls)}", .ord)
                case .script?: packages.insert("mathrsfs"); return ("\\mathscr{\(ls)}", .ord)
                default: break
                }
                if s.bold && s.math == .italic && c.isLetter { packages.insert("amsmath"); return ("\\boldsymbol{\(ls)}", .ord) }
                if s.bold { return ("\\mathbf{\(ls)}", .ord) }
                if s.math == nil && c.isLetter && !s.mono {
                    // An italic text letter is a math letter when the document sets math in the text italic.
                    if s.italic && layout.mathItalicIsTextItalic { return (ls, .ord) }
                    if s.sans { return ("\\mathsf{\(ls)}", .ord) }
                    return ("\\mathrm{\(ls)}", .ord)
                }
                if s.mono && c.isLetter { return ("\\mathtt{\(ls)}", .ord) }
            }
            return (ls, .ord)
        }
        if let sym = Symbols.math[c] {
            if let pkg = sym.package { packages.insert(pkg) }
            var latex = sym.latex
            // Big delimiters: TeX's fixed sizes (\big, \Big, \bigg, \Bigg are 1.2, 1.8, 2.4 and 3 em
            // tall) when the height matches one, \left … \right for taller ones.
            if it.big, Symbols.delimiters.contains(c) {
                let opener = "([{⟨⌊⌈".contains(c)
                let closer = ")]}⟩⌋⌉".contains(c)
                let ratio = it.box.height / max(it.size, 1)
                let fixed: String? = ratio < 1.5 ? "big" : ratio < 2.1 ? "Big" : ratio < 2.7 ? "bigg" : ratio < 3.3 ? "Bigg" : nil
                let d = latex == "{" ? "\\{" : latex == "}" ? "\\}" : latex
                if opener { return (fixed.map { "\\\($0)l" + d } ?? "\\left" + d, .open) }
                if closer { return (fixed.map { "\\\($0)r" + d } ?? "\\right" + d, .close) }
                if c == "|" || c == "‖" {
                    let bar = c == "|" ? "|" : "\\|"
                    if let f = fixed { return ("\u{1}BAR\(f)\u{2}" + bar, .ord) }
                    return ("\u{1}BAR" + bar, .ord)
                }
            }
            if st?.bold == true && sym.cls == .ord && latex.hasPrefix("\\") { packages.insert("amsmath"); latex = "\\boldsymbol{\(latex)}" }
            return (latex, sym.cls)
        }
        if c == "̸" { return ("\\not", .rel) }
        if c.isLetter {
            // Accented or non-Latin letters: as text inside math.
            return ("\\text{\(Symbols.escapeText(t))}", .ord)
        }
        if c.isNumber { return (t, .ord) }
        return ("\\text{\(Symbols.escapeText(t))}", .ord)
    }

    /// Balances \left/\right and removes stray spaces.
    static func tidy(_ s: String) -> String {
        var out = s
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: out, range: NSRange(location: 0, length: NSString(string: out).length)) ?? 0
        }
        let lefts = count(#"\\left(?![a-zA-Z])"#)
        let rights = count(#"\\right(?![a-zA-Z])"#)
        if lefts > rights { out += String(repeating: " \\right.", count: lefts - rights) }
        if rights > lefts { out = String(repeating: "\\left. ", count: rights - lefts) + out }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
