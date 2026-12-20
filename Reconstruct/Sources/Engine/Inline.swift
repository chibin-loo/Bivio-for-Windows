import Foundation

/// Styles of a run of text glyphs, compared to the surrounding text.
struct TextStyle: Equatable {
    var bold = false
    var italic = false
    var slanted = false
    var mono = false
    var sans = false
    var smallCaps = false
    var color: RGBA?
    var sizeCommand: String?
}

/// Where a footnote mark in the text should become \footnote{…}.
struct FootnoteRef {
    var page: Int
    var mark: String
    var latex: String
    var used = false
}

/// Turns lines of text into LaTeX: words, styles, inline math, footnotes, links and references.
final class InlineRenderer {
    let layout: DocumentLayout
    let math: MathBuilder
    var bodySize: Double
    var classSize: Int
    var mainFamilySans = false
    var footnotes: [FootnoteRef] = []
    var packages = Set<String>()
    var colors: [RGBA: String] = [:]
    /// Resolves an internal link (page, y) to a \ref-like command, given the link text.
    var resolveInternal: ((LinkArea, String) -> String?)?
    var hyphenated = Set<String>()     // words seen with a hyphen inside a line
    var plainWords = Set<String>()     // words seen whole
    var consumedRules = Set<Int>()     // indices into a page's rules used by inline math

    init(layout: DocumentLayout, math: MathBuilder) {
        self.layout = layout
        self.math = math
        bodySize = layout.metrics.size
        classSize = layout.metrics.classSize
        // Words for de-hyphenation.
        for p in layout.pages {
            for l in p.lines {
                let ws = l.words
                for (i, w) in ws.enumerated() {
                    let t = Symbols.expandLigatures(w.text).trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-")))
                    if i < ws.count - 1 || !t.hasSuffix("-") {
                        if t.contains("-") { hyphenated.insert(t.lowercased()) } else { plainWords.insert(t.lowercased()) }
                    }
                }
            }
        }
    }

    // MARK: Glyph classes

    enum Kind { case math, neutral, text, mark }

    private static let neutralChars: Set<Character> = Set("0123456789=+-()[]/,.;:<>!|*'")
    private static let operatorChars: Set<Character> = Set("=+-<>/*|×·−±≤≥≠≈")

    private func kind(_ g: Glyph, line: TextLine) -> Kind {
        if layout.isMathGlyph(g) { return .math }
        let st = layout.style(g)
        let raised = g.y - line.baseline
        let smaller = g.size < 0.85 * line.size
        guard let c = g.text.first else { return .text }
        if smaller && abs(raised) > 0.12 * line.size {
            // A raised or lowered small glyph: a script (math) unless it is a footnote-like mark
            // after text (a raised digit right after a math glyph is an exponent).
            if raised > 0 && (c.isNumber || "*†‡§¶∗".contains(c) || c.isLetter) && !st.mono {
                if let i = line.glyphs.firstIndex(where: { $0.order == g.order && $0.x == g.x }), i > 0 {
                    let prev = line.glyphs[i - 1]
                    let gap = g.x - prev.advance
                    // A mark is attached to its word; after a space it is part of a formula.
                    if gap > 0.15 * line.size { return .math }
                    if gap < 0.15 * line.size && (layout.isMathGlyph(prev) || (prev.y - line.baseline) > 0.12 * line.size && prev.size < 0.85 * line.size && kindIsMath(prev, line)) { return .math }
                    if gap < 0.15 * line.size && prev.text.first?.isNumber == true && c != "*" && !"†‡§¶∗".contains(c) && c.isNumber { return .math }
                }
                return .mark
            }
            return .math
        }
        if g.text.count == 1, InlineRenderer.neutralChars.contains(c), !st.mono { return .neutral }
        // An upright Greek letter on its own (TeX sets \Gamma … in the roman font) is math.
        if InlineRenderer.isGreek(c), let w = line.words.first(where: { $0.glyphs.contains { $0.order == g.order && $0.x == g.x } }),
           w.glyphs.filter({ $0.text.first.map(InlineRenderer.isGreek) ?? false }).count == 1 {
            return .math
        }
        // Math letters set in the text italic: a letter in a word with math or neutral glyphs
        // (f(x), an), or a lone letter next to math.
        if layout.mathItalicIsTextItalic, st.italic, c.isLetter, c.isASCII, let w = line.words.first(where: { $0.glyphs.contains { $0.order == g.order && $0.x == g.x } }) {
            let others = w.glyphs.filter { !($0.order == g.order && $0.x == g.x) }
            if others.contains(where: { o in layout.isMathGlyph(o) || (o.text.count == 1 && InlineRenderer.neutralChars.contains(o.text.first!)) || abs(o.y - line.baseline) > 0.12 * line.size }) {
                return .math
            }
            if w.glyphs.count == 1, let wi = line.words.firstIndex(where: { $0.range == w.range }) {
                let near = [wi - 1, wi + 1].filter { line.words.indices.contains($0) }.map { line.words[$0] }
                if near.contains(where: { nw in nw.glyphs.contains { layout.isMathGlyph($0) } || nw.glyphs.allSatisfy { InlineRenderer.operatorChars.contains($0.text.first ?? " ") } }) {
                    return .math
                }
            }
        }
        return .text
    }

    /// A math-font glyph, or an operator (a raised + in an exponent is set in the text font).
    private func kindIsMath(_ g: Glyph, _ line: TextLine) -> Bool {
        layout.isMathGlyph(g) || (g.text.first.map { InlineRenderer.operatorChars.contains($0) } ?? false)
    }

    static func isGreek(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x391...0x3A9).contains(v) || (0x3B1...0x3C9).contains(v) || [0x2206, 0x2126, 0x3D5, 0x3D1, 0x3F5, 0x3D6, 0x3F1].contains(v)
    }

    /// The style a context already sets (a heading's size and weight, the abstract's size), so that
    /// only departures from it are written.
    func contextStyle(_ lines: [TextLine]) -> TextStyle {
        var bold = 0, italic = 0, n = 0
        var sizes: [Double] = []
        for l in lines { for g in l.glyphs where !layout.isMathGlyph(g) && abs(g.y - l.baseline) < 0.5 {
            let st = layout.style(g)
            n += 1; if st.bold { bold += 1 }; if st.italic && !st.mono { italic += 1 }
            sizes.append(g.size)
        } }
        var t = TextStyle()
        guard n > 0 else { return t }
        t.bold = bold * 2 > n
        t.italic = italic * 2 > n
        if let s = mode(sizes, step: 0.1), abs(s - bodySize) > 0.3 { t.sizeCommand = SizeCommands.command(for: s, base: classSize) }
        return t
    }

    // MARK: Paragraphs

    /// LaTeX for lines that read as one paragraph (or one heading, caption, list item, cell…).
    func render(_ lines: [TextLine], rules: [Rule], baseStyle: TextStyle = TextStyle(), joinWith: String = " ") -> String {
        var tokens: [Token] = []
        for (li, line) in lines.enumerated() {
            let lineTokens = tokenize(line, rules: rules)
            if li > 0, !tokens.isEmpty {
                // De-hyphenate across the line break.
                if case .text(var prevGlyphs, let st, let link) = tokens.last!, let last = prevGlyphs.last,
                   last.text == "-" || last.text == "‐", prevGlyphs.count >= 2,
                   case .text(let nextGlyphs, _, _)? = lineTokens.first, let first = nextGlyphs.first?.text.first, first.isLowercase {
                    let before = prevGlyphs.dropLast().map { $0.text }.joined()
                    let after = nextGlyphs.prefix { !($0.text.first.map { $0.isPunctuation } ?? false) || $0.text == "-" }.map { $0.text }.joined()
                    let word = (lastWord(before) + "-" + after).lowercased()
                    let joined = (lastWord(before) + after).lowercased()
                    if !hyphenated.contains(word) || plainWords.contains(Symbols.expandLigatures(joined)) {
                        prevGlyphs.removeLast()
                        tokens[tokens.count - 1] = .text(prevGlyphs, st, link)
                        tokens.append(.join)
                        tokens += lineTokens
                        continue
                    }
                    tokens.append(.join)
                    tokens += lineTokens
                    continue
                }
                // A formula broken at the end of a line is one formula.
                if case .math(let a, let glued)? = tokens.last, case .math(let b, _)? = lineTokens.first {
                    tokens[tokens.count - 1] = .math(a + " " + b, glued)
                    tokens += lineTokens.dropFirst()
                    continue
                }
                tokens.append(.space)
            }
            tokens += lineTokens
        }
        return emit(tokens, base: baseStyle)
    }

    private func lastWord(_ s: String) -> String {
        String(s.reversed().prefix { $0.isLetter }.reversed())
    }

    /// LaTeX for an image set inside the text, by its glyph order.
    var inlineImage: ((Int) -> String?)?

    enum Token {
        case image(Int)
        case text([Glyph], TextStyle, LinkArea?)
        case math(String, Bool)           // latex, attached to the previous word (no space before)
        case space
        case join                          // no space (hyphenation removed)
        case mark(String, Glyph, Int)     // text, first glyph, page of its line
    }

    private func textStyle(_ g: Glyph) -> TextStyle {
        let st = layout.style(g)
        var t = TextStyle()
        t.bold = st.bold
        t.italic = st.italic && !st.mono
        t.slanted = st.slanted
        t.mono = st.mono
        t.sans = st.sans && !mainFamilySans
        t.smallCaps = st.smallCaps
        if !g.color.isBlack { t.color = g.color }
        if abs(g.size - bodySize) > 0.3 { t.sizeCommand = SizeCommands.command(for: g.size, base: classSize) }
        return t
    }

    /// Splits a line into text runs (by style), math runs and footnote marks.
    func tokenize(_ line: TextLine, rules: [Rule]) -> [Token] {
        let gs = line.glyphs
        guard !gs.isEmpty else { return [] }
        var kinds = gs.map { kind($0, line: line) }
        let words = line.words
        var wordOf = [Int](repeating: 0, count: gs.count)
        for (wi, w) in words.enumerated() { for i in w.range { wordOf[i] = wi } }

        // Upright function names (sin x, cos² θ, log₂ n, exp(x), lim with its subscript) and single
        // letters inside a formula word (‖v‖ with a bold v).
        for (wi, w) in words.enumerated() {
            let base = w.range.filter { abs(gs[$0].y - line.baseline) < 0.12 * line.size && gs[$0].size > 0.85 * line.size }
            var prefix = ""
            var n = 0
            for i in base { guard let c = gs[i].text.first, c.isLetter, c.isASCII, !layout.isMathGlyph(gs[i]) else { break }; prefix.append(c); n += 1 }
            let name = Symbols.functionNames.contains(prefix) ? prefix : nil
            if let nm = name {
                let restOfWord = w.range.dropFirst(nm.count)
                let attached = restOfWord.contains { kinds[$0] == .math || kinds[$0] == .neutral || kinds[$0] == .mark || abs(gs[$0].y - line.baseline) > 0.12 * line.size }
                let nextMath = wi + 1 < words.count && words[wi + 1].range.contains { kinds[$0] == .math }
                let prevMath = wi > 0 && words[wi - 1].range.contains { kinds[$0] == .math }
                if attached || nextMath || prevMath || restOfWord.isEmpty && (nextMath || prevMath) {
                    for i in w.range where kinds[i] != .neutral || attached { kinds[i] = .math }
                }
            }
            if w.range.contains(where: { kinds[$0] == .math }) {
                // A letter alone between formula glyphs of the same word is a formula letter.
                for i in w.range where kinds[i] == .text {
                    let left = i > w.range.lowerBound ? gs[i - 1].text.first : nil
                    let right = i + 1 < w.range.upperBound ? gs[i + 1].text.first : nil
                    let lone = !(left?.isLetter ?? false && kinds[i - 1] == .text) && !(right?.isLetter ?? false && kinds[i + 1] == .text)
                    if lone && gs[i].text.first?.isLetter == true { kinds[i] = .math }
                }
            }
        }
        // Glyphs stacked over and under a fraction bar on the math axis are one formula, upright
        // function names in a numerator (\log) included.
        for r in rules where r.horizontal && r.length < 0.5 * max(line.width, 1)
            && abs(r.y - (line.baseline + 0.25 * line.size)) < 0.15 * line.size {
            let over = gs.indices.filter { gs[$0].box.midX > r.box.minX && gs[$0].box.midX < r.box.maxX }
            let above = over.filter { gs[$0].box.minY >= r.y - 0.3 }, below = over.filter { gs[$0].box.maxY <= r.y + 0.3 }
            guard !above.isEmpty, !below.isEmpty, above.count + below.count == over.count else { continue }
            for i in over { kinds[i] = .math }
        }
        // Grow math runs over neutral glyphs.
        var inMath = kinds.map { $0 == .math }
        var changed = true
        var rounds = 0
        while changed && rounds < 50 {
            changed = false; rounds += 1
            for i in gs.indices where !inMath[i] && kinds[i] == .neutral {
                let c = gs[i].text.first!
                let leftMath = i > 0 && inMath[i - 1]
                let rightMath = i + 1 < gs.count && inMath[i + 1]
                let sameWordLeft = leftMath && wordOf[i - 1] == wordOf[i]
                let sameWordRight = rightMath && wordOf[i + 1] == wordOf[i]
                if sameWordLeft || sameWordRight {
                    // Inside one word: "(x)", "x+1", "2x". Punctuation at the end of a word stays text.
                    if ".,;:!".contains(c) && (i + 1 == gs.count || wordOf[i + 1] != wordOf[i]) && !sameWordRight { continue }
                    if c == ")" && !sameWordLeft { continue }
                    if c == "(" && !sameWordRight { continue }
                    inMath[i] = true; changed = true
                    continue
                }
                // Across a space: operators join math on either side; numbers join when an operator links them.
                let w = words[wordOf[i]]
                let wordIsNeutral = w.range.allSatisfy { kinds[$0] == .neutral || inMath[$0] }
                guard wordIsNeutral else { continue }
                let prevWord = wordOf[i] > 0 ? words[wordOf[i] - 1] : nil
                let nextWord = wordOf[i] + 1 < words.count ? words[wordOf[i] + 1] : nil
                let prevIsMath = prevWord.map { pw in inMath[pw.range.upperBound - 1] } ?? false
                let nextIsMath = nextWord.map { nw in inMath[nw.range.lowerBound] } ?? false
                let wordIsOperator = w.range.allSatisfy { InlineRenderer.operatorChars.contains(gs[$0].text.first!) }
                let prevEndsWithOperator = prevWord.map { pw in InlineRenderer.operatorChars.contains(gs[pw.range.upperBound - 1].text.first!) && inMath[pw.range.upperBound - 1] } ?? false
                let nextStartsWithOperator = nextWord.map { nw in InlineRenderer.operatorChars.contains(gs[nw.range.lowerBound].text.first!) || (inMath[nw.range.lowerBound] && Symbols.math[gs[nw.range.lowerBound].text.first!].map { $0.cls == .rel || $0.cls == .bin } == true) } ?? false
                let prevMathOp = prevWord.map { pw in inMath[pw.range.upperBound - 1] && kinds[pw.range.upperBound - 1] == .math
                    && Symbols.math[gs[pw.range.upperBound - 1].text.first!].map { $0.cls == .rel || $0.cls == .bin || $0.cls == .punct } == true } ?? false
                let joiner = w.range.count == 1 && [":", ";", "|"].contains(gs[w.range.lowerBound].text) && prevIsMath && nextIsMath
                if (wordIsOperator && (prevIsMath || nextIsMath)) || prevEndsWithOperator || prevMathOp || (nextStartsWithOperator && nextIsMath) || joiner {
                    for k in w.range where kinds[k] == .neutral { inMath[k] = true }
                    changed = true
                }
            }
        }
        // Trailing punctuation and unbalanced parentheses at the edges of math runs go back to text.
        var i = 0
        while i < gs.count {
            guard inMath[i] else { i += 1; continue }
            var j = i
            while j + 1 < gs.count && inMath[j + 1] { j += 1 }
            var changedEdge = true
            while changedEdge && j >= i {
                changedEdge = false
                let s = (i...j).map { gs[$0].text }.joined()
                let opens = s.filter { $0 == "(" }.count, closes = s.filter { $0 == ")" }.count
                let lastC = gs[j].text.first!
                if kinds[j] != .math && (".,;:".contains(lastC) || (lastC == ")" && closes > opens)) {
                    inMath[j] = false; j -= 1; changedEdge = true; continue
                }
                let firstC = gs[i].text.first!
                if kinds[i] != .math && firstC == "(" && opens > closes {
                    inMath[i] = false; i += 1; changedEdge = true; continue
                }
            }
            i = j + 1
        }

        // Build tokens.
        var tokens: [Token] = []
        var k = 0
        while k < gs.count {
            let startsWord = k == 0 || wordOf[k] != wordOf[k - 1]
            if startsWord && k > 0 { tokens.append(.space) }
            if inMath[k] {
                var e = k
                while e + 1 < gs.count && inMath[e + 1] { e += 1 }
                let run = Array(gs[k...e])
                let box = run.reduce(Box.empty) { $0.union($1.box) }.expanded(1.0)
                let radicals = run.filter { $0.text == "√" }
                let rs = rules.filter { r in
                    guard r.horizontal else { return false }
                    if box.contains(r.box, tolerance: 0.5) { return r.length < box.width + 2 }
                    // A fraction bar is as wide as its numerator's or denominator's box, which can reach
                    // past their ink: to a radical bar's end, or a nested fraction's null delimiter space.
                    let pad = 0.25 * line.size
                    if r.box.minX >= box.minX - pad, r.box.maxX <= box.maxX + pad, r.box.minY >= box.minY - 0.5, r.box.maxY <= box.maxY + 0.5 {
                        let over = run.filter { $0.box.midX > r.box.minX && $0.box.midX < r.box.maxX }
                        if over.contains(where: { $0.box.minY >= r.y - 0.3 }) && over.contains(where: { $0.box.maxY <= r.y + 0.3 }) { return true }
                    }
                    // A radical's bar spans the radicand's advance box, with a fraction's null delimiter
                    // space, so it can end a little past the last glyph's ink.
                    return radicals.contains { g in abs(g.box.maxX - r.box.minX) < 2.2 && abs(g.box.maxY - r.box.maxY) < 2.2 }
                        && r.box.maxX <= box.maxX + 0.3 * line.size && r.box.minY >= box.minY - 0.5 && r.box.maxY <= box.maxY + 0.5
                }
                let latex = math.latex(glyphs: run, rules: rs, display: false, baseline: line.baseline, size: line.size)
                // A space inside a math run between words stays inside; the token is glued to the left.
                tokens.append(.math(latex, !startsWord))
                k = e + 1
                continue
            }
            if gs[k].text == DocumentLayout.inlineImageMark {
                tokens.append(.image(gs[k].order))
                k += 1
                continue
            }
            if kinds[k] == .mark {
                var e = k
                while e + 1 < gs.count && kinds[e + 1] == .mark && wordOf[e + 1] == wordOf[k] { e += 1 }
                let markText = gs[k...e].map { $0.text }.joined()
                tokens.append(.mark(markText, gs[k], line.page))
                k = e + 1
                continue
            }
            // A text run: same word or following words with the same style (spaces become .space).
            let st = textStyle(gs[k])
            let link = linkAt(gs[k], page: line.page)
            var e = k
            while e + 1 < gs.count && !inMath[e + 1] && kinds[e + 1] != .mark && wordOf[e + 1] == wordOf[k]
                    && gs[e + 1].text != DocumentLayout.inlineImageMark
                    && textStyle(gs[e + 1]) == st && linkAt(gs[e + 1], page: line.page)?.rect == link?.rect {
                e += 1
            }
            tokens.append(.text(Array(gs[k...e]), st, link))
            k = e + 1
        }
        // Visible spaces of \verb or listings.
        return tokens
    }

    private func linkAt(_ g: Glyph, page: Int) -> LinkArea? {
        guard page < layout.pages.count else { return nil }
        let p = Point(g.box.midX, g.box.midY)
        return layout.pages[page].links.first { $0.rect.contains(p, tolerance: 0.5) }
    }

    // MARK: Emission

    private func wrap(_ s: String, _ st: TextStyle, base: TextStyle) -> String {
        var out = s
        if st.mono && !base.mono { out = "\\texttt{\(out)}" }
        if st.smallCaps && !base.smallCaps { out = "\\textsc{\(out)}" }
        if st.sans && !base.sans { out = "\\textsf{\(out)}" }
        if st.slanted && !base.slanted { out = "\\textsl{\(out)}" }
        if st.italic && !base.italic { out = (base.italic ? "\\textit{" : "\\emph{") + out + "}" }
        if !st.italic && base.italic && !st.mono { out = "\\textup{\(out)}" }
        if st.bold && !base.bold { out = "\\textbf{\(out)}" }
        if !st.bold && base.bold { out = "\\textmd{\(out)}" }
        if let c = st.color, c != base.color { out = "\\textcolor\(colorSpec(c)){\(out)}"; packages.insert("xcolor") }
        if let sc = st.sizeCommand, sc != base.sizeCommand { out = "{\(sc) \(out)}" }
        return out
    }

    func colorSpec(_ c: RGBA) -> String {
        if let name = ColorNames.name(for: c) { return "{\(name)}" }
        return "[RGB]{\(c.r),\(c.g),\(c.b)}"
    }

    private func textLatex(_ glyphs: [Glyph], mono: Bool) -> String {
        let s = glyphs.map { $0.text }.joined()
        if mono {
            return Symbols.escapeCode(s.replacingOccurrences(of: "␣", with: "\u{1}VS").replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "‘", with: "`")).replacingOccurrences(of: "\u{1}VS", with: "\\textvisiblespace{}")
        }
        return Symbols.escapeText(s)
    }

    private func emit(_ tokens: [Token], base: TextStyle) -> String {
        // Merge adjacent text tokens of the same style and link (spaces included) before wrapping.
        var out = ""
        var i = 0
        while i < tokens.count {
            switch tokens[i] {
            case .space:
                if !out.isEmpty && !out.hasSuffix(" ") { out += " " }
                i += 1
            case .join:
                i += 1
            case .image(let order):
                if let s = inlineImage?(order) { out += s }
                i += 1
            case .math(let latex, let glued):
                if glued, out.hasSuffix(" ") { out.removeLast() }
                if latex.isEmpty { i += 1; continue }
                out += "$" + latex + "$"
                i += 1
            case .mark(let m, _, let page):
                // The footnote on the mark's page; TeX can also carry it over to the next page.
                if let idx = footnotes.firstIndex(where: { !$0.used && $0.page == page && $0.mark == m })
                    ?? footnotes.firstIndex(where: { !$0.used && $0.page == page + 1 && $0.mark == m }) {
                    footnotes[idx].used = true
                    if out.hasSuffix(" ") { out.removeLast() }
                    out += "\\footnote{\(footnotes[idx].latex)}"
                } else {
                    if out.hasSuffix(" ") { out.removeLast() }
                    out += "\\textsuperscript{\(Symbols.escapeText(m))}"
                }
                i += 1
            case .text(let gs, let st, let link):
                var glyphs = gs
                var j = i + 1
                var spaced: [[Glyph]] = [glyphs]
                // Gather following words with the same style and link.
                while j + 1 < tokens.count, case .space = tokens[j], case .text(let g2, let st2, let l2) = tokens[j + 1],
                      st2 == st, l2?.rect == link?.rect {
                    spaced.append(g2); glyphs += g2; j += 2
                }
                while j < tokens.count, case .join = tokens[j], j + 1 < tokens.count, case .text(let g2, let st2, let l2) = tokens[j + 1],
                      st2 == st, l2?.rect == link?.rect {
                    spaced[spaced.count - 1] += g2; glyphs += g2; j += 2
                }
                var body = spaced.map { textLatex($0, mono: st.mono) }.joined(separator: " ")
                let plain = spaced.map { $0.map { $0.text }.joined() }.joined(separator: " ")
                if let l = link {
                    if let uri = l.uri {
                        let norm = uri.replacingOccurrences(of: "mailto:", with: "")
                        if plain == uri || plain == norm || "http://" + plain == uri || "https://" + plain == uri {
                            packages.insert("hyperref")
                            body = plain == uri ? "\\url{\(InlineRenderer.urlEscape(uri))}" : "\\href{\(InlineRenderer.urlEscape(uri))}{\(body)}"
                            // \url sets its own typewriter font.
                            var st2 = st; st2.mono = false
                            out += wrap(body, st2, base: base)
                            i = j
                            continue
                        }
                        packages.insert("hyperref")
                        body = "\\href{\(InlineRenderer.urlEscape(uri))}{\(body)}"
                    } else if let r = resolveInternal?(l, plain) {
                        body = r
                    }
                }
                out += wrap(body, st, base: base)
                i = j
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }


    static func urlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "#", with: "\\#")
            .replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "}", with: "\\}")
    }
}

/// The colours xcolor knows by name, matched exactly.
enum ColorNames {
    static let table: [(String, RGBA)] = [
        ("red", RGBA(r: 255, g: 0, b: 0, a: 255)), ("green", RGBA(r: 0, g: 255, b: 0, a: 255)), ("blue", RGBA(r: 0, g: 0, b: 255, a: 255)),
        ("cyan", RGBA(r: 0, g: 255, b: 255, a: 255)), ("magenta", RGBA(r: 255, g: 0, b: 255, a: 255)), ("yellow", RGBA(r: 255, g: 255, b: 0, a: 255)),
        ("black", RGBA(r: 0, g: 0, b: 0, a: 255)), ("white", RGBA(r: 255, g: 255, b: 255, a: 255)), ("gray", RGBA(r: 128, g: 128, b: 128, a: 255)),
        ("darkgray", RGBA(r: 64, g: 64, b: 64, a: 255)), ("lightgray", RGBA(r: 191, g: 191, b: 191, a: 255)),
        ("orange", RGBA(r: 255, g: 128, b: 0, a: 255)), ("violet", RGBA(r: 128, g: 0, b: 128, a: 255)), ("purple", RGBA(r: 191, g: 0, b: 64, a: 255)),
        ("brown", RGBA(r: 191, g: 128, b: 64, a: 255)), ("teal", RGBA(r: 0, g: 128, b: 128, a: 255)), ("olive", RGBA(r: 128, g: 128, b: 0, a: 255)),
        ("lime", RGBA(r: 191, g: 255, b: 0, a: 255)), ("pink", RGBA(r: 255, g: 191, b: 191, a: 255)),
    ]
    static func name(for c: RGBA) -> String? {
        table.first { $0.1.distance(c) <= 3 }?.0
    }
}
