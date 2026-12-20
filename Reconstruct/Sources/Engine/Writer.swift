import Foundation
import CryptoKit

extension Reconstructor {
    // MARK: Images

    func saveImage(_ img: PageImage) -> String? {
        guard !img.data.isEmpty else { return nil }
        let key = SHA256.hash(data: img.data).map { String(format: "%02x", $0) }.joined()
        if let existing = imagePaths[key] { return existing }
        let n = imagePaths.count + 1
        let path = "\(options.imageFolder)/image\(n).\(img.fileExtension)"
        files.append((path, img.data))
        imagePaths[key] = path
        packages.insert("graphicx")
        stats["images", default: 0] += 1
        return path
    }

    // MARK: Document

    func write() -> String {
        inline.resolveInternal = { [weak self] link, text in self?.resolveLink(link, text: text) }
        inline.inlineImage = { [weak self] order in
            guard let self = self, let img = self.layout.inlineImages[order], let path = self.saveImage(img) else { return nil }
            return "\\includegraphics[height=\(img.rect.height.fmt(2))bp]{\(path)}"
        }
        var body: [String] = []
        var counters = [Int](repeating: 0, count: 6)
        var appendixStarted = false
        var lastWasHeading = false
        for (k, e) in elements.enumerated() {
            switch e.kind {
            case .title(let title, let authors, let date):
                titleLatex = (render(title, joined: " \\\\ ", inContext: true),
                              authors.map { a in a.map { render($0, joined: " ", inContext: true) }.joined(separator: " \\\\ ") }
                                .joined(separator: " \\and ").replacingOccurrences(of: "\\footnote{", with: "\\thanks{"),
                              date.map { render($0, joined: " ", inContext: true) } ?? "")
                body.append("\\maketitle")
                if layout.pages.first?.footer.isEmpty == true && layout.pages.count > 1 && !(layout.pages.dropFirst().allSatisfy { $0.footer.isEmpty }) {
                    body.append("\\thispagestyle{empty}")
                }
                lastWasHeading = true
            case .abstract(let paras):
                let text = paras.map { render($0, joined: " ", inContext: true) }.joined(separator: "\n\n")
                body.append("\\begin{abstract}\n\(wrap(text))\n\\end{abstract}")
                lastWasHeading = true
            case .heading(let level, let numbered, let lines):
                let title = render(lines, joined: " ", inContext: true).replacingOccurrences(of: "\\\\", with: " ")
                let cmds = ["\\chapter", "\\section", "\\subsection", "\\subsubsection", "\\paragraph", "\\subparagraph"]
                let effLevel = hasChapters ? level : max(1, level)
                let cmd = cmds[min(effLevel, 5)]
                var pre = ""
                if numbered, let num = e.number {
                    let comps = num.split(separator: ".").map(String.init)
                    if let first = comps.first, first.count == 1, first.first!.isLetter, !appendixStarted, comps.count == (hasChapters ? 1 : 1) || level <= 1 {
                        pre += "\\appendix\n"; appendixStarted = true
                        counters[effLevel] = 0
                    }
                    if let last = comps.last, let v = Int(last) {
                        if v != counters[effLevel] + 1 { pre += "\\setcounter{\(cmd.dropFirst())}{\(v - 1)}\n" }
                        counters[effLevel] = v
                    } else if let last = comps.last, last.count == 1, let c = last.first, c.isASCII, c.isLetter {
                        let v = Int(c.asciiValue! - (c.isUppercase ? 64 : 96))
                        if v != counters[effLevel] + 1 { pre += "\\setcounter{\(cmd.dropFirst())}{\(v - 1)}\n" }
                        counters[effLevel] = v
                    }
                    for d in (effLevel + 1)..<counters.count { counters[d] = 0 }
                }
                let star = numbered ? "" : "*"
                let label = numbered ? (e.label.map { "\\label{\($0)}" } ?? "") : ""
                body.append("\(pre)\(cmd)\(star){\(title)}\(label)")
                lastWasHeading = true
            case .paragraph(let parts, let indent, let align):
                let text = paragraphLatex(parts, indent: indent, align: align, afterHeading: lastWasHeading, page: e.page)
                if !text.isEmpty { body.append(text) }
                lastWasHeading = false
            case .table(let t):
                body.append(tableLatex(t, element: e))
                lastWasHeading = false
            case .figure(let f):
                body.append(figureLatex(f, element: e))
                lastWasHeading = false
            case .code(let c):
                body.append(codeLatex(c))
                lastWasHeading = false
            case .toc(let kind):
                body.append("\\\(kind)")
            case .bibliography(let heading, let items):
                body.append(bibliographyLatex(heading, items))
            case .framed(let lines, let box):
                body.append(framedLatex(lines, box: box))
                lastWasHeading = false
            case .newpage:
                // A chapter starts its own page anyway.
                if k + 1 < elements.count, case .heading(let level, _, _) = elements[k + 1].kind, level == 0, hasChapters { break }
                body.append("\\clearpage")
            case .runInHeading:
                break
            }
            _ = k
        }
        // Even a completely blank PDF should produce a buildable document with its pages.
        if body.isEmpty { body = (0..<layout.pages.count).map { _ in "\\null" }; body = [body.joined(separator: "\n\\clearpage\n")] }
        let pre = preamble()
        var doc = pre + "\n\\begin{document}\n\n" + body.joined(separator: "\n\n") + "\n\n\\end{document}\n"
        doc = doc.replacingOccurrences(of: "\n\n\n", with: "\n\n")
        return doc
    }

    func render(_ lines: [TextLine], joined: String, inContext: Bool = false) -> String {
        guard !lines.isEmpty else { return "" }
        let base = inContext ? inline.contextStyle(lines) : TextStyle()
        if joined == " " { return inline.render(lines, rules: rulesFor(lines), baseStyle: base) }
        return lines.map { inline.render([$0], rules: rulesFor([$0]), baseStyle: base) }.joined(separator: joined)
    }

    func rulesFor(_ lines: [TextLine]) -> [Rule] {
        var out: [Rule] = []
        for p in Set(lines.map { $0.page }) {
            let used = consumedRules[p] ?? []
            out += layout.pages[p].rules.enumerated().filter { !used.contains($0.offset) }.map { $0.element }
        }
        return out
    }

    // MARK: Paragraphs

    private func paragraphLatex(_ parts: [ParagraphPart], indent: Bool, align: Align, afterHeading: Bool, page: Int) -> String {
        if align == .quote {
            var lines: [TextLine] = []
            for p in parts { if case .text(let ls) = p { lines += ls } }
            return "\\begin{quote}\n" + wrap(linkReferences(inline.render(lines, rules: rulesFor(lines)))) + "\n\\end{quote}"
        }
        if align == .center {
            var lines: [TextLine] = []
            for p in parts { if case .text(let ls) = p { lines += ls } }
            let text = lines.map { inline.render([$0], rules: rulesFor([$0])) }.joined(separator: " \\\\\n")
            return "\\begin{center}\n\(text)\n\\end{center}"
        }
        var out: [String] = []
        for (i, part) in parts.enumerated() {
            switch part {
            case .text(let lines):
                var text = ""
                // Run-in heading: bold words, a wide gap, then ordinary text.
                if i == 0, let first = lines.first, let runIn = runInTitle(first) {
                    let titleLine = subLine(first, runIn)
                    let rest = Array(first.glyphs.dropFirst(runIn.count))
                    let title = inline.render([titleLine], rules: []).replacingOccurrences(of: "\\textbf{", with: "{")
                    var restLines = lines
                    restLines[0] = subLine(first, rest)
                    text = "\\paragraph{\(trimBraces(title))} " + inline.render(restLines, rules: rulesFor(lines))
                } else {
                    text = inline.render(lines, rules: rulesFor(lines))
                }
                text = linkReferences(text)
                if i == 0 && !indent && !afterHeading && !text.hasPrefix("\\paragraph") && globalParIndent { text = "\\noindent " + text }
                out.append(wrap(text))
            case .display(let d):
                out.append(displayLatex(d))
            case .list(let l):
                out.append(listLatex(l, depth: 0))
            case .code(let c):
                out.append(codeLatex(c))
            case .float(let e):
                switch e.kind {
                case .figure(let f): out.append(figureLatex(f, element: e))
                case .table(let t): out.append(tableLatex(t, element: e))
                case .framed(let lines, let box): out.append(framedLatex(lines, box: box))
                default: break
                }
            }
        }
        return out.joined(separator: "\n")
    }

    var globalParIndent: Bool { layout.metrics.parIndent > 0.5 && !noIndentDocument }

    private func runInTitle(_ l: TextLine) -> [Glyph]? {
        let ws = l.words
        var k = 0
        while k < ws.count && ws[k].glyphs.allSatisfy({ layout.style($0).bold }) { k += 1 }
        guard k > 0, k < ws.count, ws[k].left - ws[k - 1].right > 0.8 * l.size, abs(indentOf(l)) < 1 else { return nil }
        let n = ws[k - 1].range.upperBound
        return Array(l.glyphs.prefix(n))
    }

    private func trimBraces(_ s: String) -> String {
        if s.hasPrefix("{") && s.hasSuffix("}") { return String(s.dropFirst().dropLast()) }
        return s
    }

    /// "Figure 2" → Figure~\ref{fig:2}, "[3]" → \cite{ref3}, outside math only.
    func linkReferences(_ text: String) -> String {
        var segments: [(String, Bool)] = []   // (text, isMath)
        var cur = ""
        var inMath = false
        var prev: Character = " "
        for ch in text {
            if ch == "$" && prev != "\\" {
                if !cur.isEmpty || inMath { segments.append((inMath ? "$" + cur + "$" : cur, inMath)) }
                cur = ""; inMath.toggle()
            } else { cur.append(ch) }
            prev = ch
        }
        if !cur.isEmpty { segments.append((inMath ? "$" + cur : cur, inMath)) }
        let labels = Set(elements.compactMap { $0.label })
        func replace(_ s: String) -> String {
            var t = s
            let patterns: [(String, String, String)] = [
                (#"\b(Figure|Fig\.|figure|fig\.)\s+([0-9]+(\.[0-9]+)*)"#, "fig:", "~\\\\ref"),
                (#"\b(Table|table|Tab\.)\s+([0-9]+(\.[0-9]+)*)"#, "tab:", "~\\\\ref"),
                (#"\b(Section|section|Sec\.|sec\.|§)\s+([0-9]+(\.[0-9]+)*)"#, "sec|subsec", "~\\\\ref"),
                (#"\b(Chapter|chapter|Chap\.)\s+([0-9]+)"#, "chap:", "~\\\\ref"),
                (#"\b(Appendix|appendix)\s+([A-Z](\.[0-9]+)*)"#, "sec|subsec", "~\\\\ref"),
            ]
            for (pat, prefix, cmd) in patterns {
                guard let re = try? NSRegularExpression(pattern: pat) else { continue }
                let ns = t as NSString
                var result = ""
                var last = 0
                for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                    let word = ns.substring(with: m.range(at: 1)), num = ns.substring(with: m.range(at: 2))
                    let candidates = prefix.contains("|") ? ["sec:" + slug(num), "subsec:" + slug(num), "app:" + slug(num)] : [prefix + slug(num)]
                    guard let label = candidates.first(where: { labels.contains($0) }) else { continue }
                    result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    result += word + cmd.replacingOccurrences(of: "\\\\", with: "\\") + "{\(label)}"
                    last = m.range.location + m.range.length
                }
                result += ns.substring(from: last)
                t = result
            }
            // Equations: "Equation (3)", "Eq. (3)", "eq. (3)".
            if let re = try? NSRegularExpression(pattern: #"\b(Equation|equation|Eq\.|eq\.|Eqs\.|eqs\.)\s+\(([0-9]+(\.[0-9]+)*[a-z]?)\)"#) {
                let ns = t as NSString
                var result = ""
                var last = 0
                for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                    let label = "eq:" + slug(ns.substring(with: m.range(at: 2)))
                    guard labels.contains(label) || equationLabels.contains(label) else { continue }
                    result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    result += ns.substring(with: m.range(at: 1)) + "~\\eqref{\(label)}"
                    last = m.range.location + m.range.length
                }
                result += ns.substring(from: last)
                t = result
            }
            // Citations.
            if !bibLabels.isEmpty, let re = try? NSRegularExpression(pattern: #"\[([^\[\]]{1,40})\]"#) {
                let ns = t as NSString
                var result = ""
                var last = 0
                for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                    let inner = ns.substring(with: m.range(at: 1))
                    let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    var keys: [String] = []
                    for p in parts {
                        if let k = bibLabels["[\(p)]"] { keys.append(k) }
                        else if let r = p.range(of: #"^(\d+)[–-](\d+)$"#, options: .regularExpression), r.lowerBound == p.startIndex {
                            let ab = p.split(whereSeparator: { $0 == "–" || $0 == "-" }).compactMap { Int($0) }
                            if ab.count == 2, ab[0] <= ab[1], ab[1] - ab[0] < 30 {
                                for v in ab[0]...ab[1] { if let k = bibLabels["[\(v)]"] { keys.append(k) } }
                            }
                        }
                    }
                    guard !keys.isEmpty, keys.count >= parts.count else { continue }
                    result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    result += "\\cite{\(keys.joined(separator: ","))}"
                    last = m.range.location + m.range.length
                }
                result += ns.substring(from: last)
                t = result
            }
            return t
        }
        return segments.map { $0.1 ? $0.0 : replace($0.0) }.joined()
    }

    /// An internal link (hyperref) to an element we labelled becomes a reference command.
    func resolveLink(_ link: LinkArea, text: String) -> String? {
        guard let page = link.destPage else { return nil }
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]"), let k = bibLabels[t] { return "\\cite{\(k)}" }
        let isNumber = t.range(of: #"^\(?[0-9A-Z]+(\.[0-9]+)*[a-z]?\)?$"#, options: .regularExpression) != nil
        guard isNumber else { return nil }
        let bare = t.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        // The labelled element with this number nearest to the destination.
        let cands = elements.filter { $0.label != nil && $0.number == bare }
        if let e = cands.min(by: { abs($0.page - page) < abs($1.page - page) }) {
            return t.hasPrefix("(") && e.label!.hasPrefix("eq:") ? "\\eqref{\(e.label!)}" : "\\ref{\(e.label!)}"
        }
        if t.hasPrefix("("), equationLabels.contains("eq:" + slug(bare)) { return "\\eqref{eq:\(slug(bare))}" }
        return nil
    }

    // MARK: Displays

    func displayLatex(_ d: DisplayBlock) -> String {
        let numbered = d.rows.contains { $0.number != nil }
        let rules = d.rules
        func rowLatex(_ glyphs: [Glyph]) -> String {
            let b = glyphs.reduce(Box.empty) { $0.union($1.box) }.expanded(1.5)
            return math.latex(glyphs: glyphs, rules: rules.filter { b.contains($0.box, tolerance: 1) }, display: true)
        }
        func numberSuffix(_ n: String?) -> String {
            guard let n = n else { return numbered ? " \\notag" : "" }
            equationCounter += 1
            let label = "eq:" + slug(n)
            equationLabels.insert(label)
            if n != String(equationCounter) {
                if let v = Int(n) { equationCounterReset = (equationCounter, v); equationCounter = v; return " \\tag{\(n)}\\label{\(label)}" }
                if n.contains("."), let last = n.split(separator: ".").last, let v = Int(last), numberWithinSection {
                    equationCounter = v; return "\\label{\(label)}"
                }
                return " \\tag{\(n)}\\label{\(label)}"
            }
            return "\\label{\(label)}"
        }
        if d.rows.count == 1 {
            let r = d.rows[0]
            let body = rowLatex(r.glyphs)
            if let n = r.number {
                let suffix = numberSuffix(n)
                return "\\begin{equation}\(suffix.hasPrefix(" \\tag") ? "" : suffix)\n  \(body)\(suffix.hasPrefix(" \\tag") ? suffix : "")\n\\end{equation}"
            }
            return "\\[\n  \(body)\n\\]"
        }
        let aligns = d.rows.compactMap { $0.alignX }
        let aligned = aligns.count >= 2 && (aligns.max()! - aligns.min()!) < 2.0
        let env = (aligned ? "align" : "gather") + (numbered ? "" : "*")
        var rows: [String] = []
        for r in d.rows {
            var s: String
            if aligned, let ax = r.alignX {
                let left = r.glyphs.filter { $0.box.midX < ax - 0.05 }
                let right = r.glyphs.filter { $0.box.midX >= ax - 0.05 }
                s = (left.isEmpty ? "" : rowLatex(left)) + " &" + rowLatex(right)
                s = s.replacingOccurrences(of: "&=", with: "&= ")
            } else {
                s = rowLatex(r.glyphs)
            }
            if numbered { s += numberSuffix(r.number) }
            rows.append("  " + s)
        }
        return "\\begin{\(env)}\n" + rows.joined(separator: " \\\\\n") + "\n\\end{\(env)}"
    }

    // MARK: Lists

    func listLatex(_ l: ListBlock, depth: Int) -> String {
        let env: String
        switch l.kind { case .itemize: env = "itemize"; case .enumerate: env = "enumerate"; case .description: env = "description" }
        let defaults: [[String]] = [["•"], ["–", "-"], ["∗", "*"], ["·"]]
        var out = "\\begin{\(env)}\n"
        for (i, it) in l.items.enumerated() {
            var label = ""
            if l.kind == .itemize {
                if !(defaults[min(depth, 3)].contains(it.label)) { label = "[\(Symbols.escapeText(it.label))]" }
            } else if l.kind == .enumerate {
                if it.label != expectedEnumLabel(i + 1, depth: depth) { label = "[\(Symbols.escapeText(it.label))]" }
            }
            let text = linkReferences(inline.render(it.lines, rules: rulesFor(it.lines)))
            out += "  \\item\(label) " + wrap(text, indent: "    ")
            for c in it.children { out += "\n" + listLatex(c, depth: depth + 1).split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }.joined(separator: "\n") }
            out += "\n"
        }
        return out + "\\end{\(env)}"
    }

    private func expectedEnumLabel(_ n: Int, depth: Int) -> String {
        switch depth {
        case 0: return "\(n)."
        case 1: return "(\(Character(Unicode.Scalar(UInt8(96 + min(n, 26))))))"
        case 2: return roman(n) + "."
        default: return "\(Character(Unicode.Scalar(UInt8(64 + min(n, 26)))))."
        }
    }

    private func roman(_ n: Int) -> String {
        let vals = [(10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var n = n, s = ""
        for (v, r) in vals { while n >= v { s += r; n -= v } }
        return s
    }

    // MARK: Tables

    func tableLatex(_ t: TableBlock, element e: Element) -> String {
        if t.booktabs { packages.insert("booktabs") }
        var spec = ""
        for c in 0...t.columns.count {
            if t.verticalRules.contains(c) { spec += "|" }
            if c < t.columns.count { spec += t.columns[c] }
        }
        var rows: [String] = []
        for (ri, row) in t.rows.enumerated() {
            for cmd in t.ruleKinds[ri] ?? [] { rows.append(cmd) }
            var cells: [String] = []
            for (ci, cell) in row.enumerated() {
                var s = cell.isEmpty ? "" : linkReferences(inline.render(cell, rules: rulesFor(cell)))
                let span = t.spans[ri][ci]
                if span > 1 { s = "\\multicolumn{\(span)}{c}{\(s)}" }
                cells.append(s)
            }
            // Trailing empty cells can go.
            while cells.count > 1 && cells.last == "" && t.spans[ri].count == cells.count { cells.removeLast() }
            rows.append(cells.joined(separator: " & ") + " \\\\")
        }
        for cmd in t.ruleKinds[t.rows.count] ?? [] { rows.append(cmd) }
        let tabular = "\\begin{tabular}{\(spec)}\n" + rows.joined(separator: "\n") + "\n\\end{tabular}"
        guard !t.caption.isEmpty else {
            return "\\begin{center}\n\(tabular)\n\\end{center}"
        }
        let caption = captionLatex(t.caption)
        let env = e.wide ? "table*" : "table"
        let label = e.label.map { "\\label{\($0)}" } ?? ""
        var parts = ["\\begin{\(env)}[\(e.floatSpec == "p" ? "p" : e.floatSpec)]", "\\centering"]
        if t.captionAbove { parts.append("\\caption{\(caption)}\(label)") }
        parts.append(tabular)
        if !t.captionAbove { parts.append("\\caption{\(caption)}\(label)") }
        parts.append("\\end{\(env)}")
        return parts.joined(separator: "\n")
    }

    /// The caption's text without its "Figure 3:" prefix.
    func captionLatex(_ lines: [TextLine]) -> String {
        guard let first = lines.first else { return "" }
        let ws = first.words
        var skip = 0
        if ws.count >= 2 {
            skip = ws[1].range.upperBound
            // "Figure 3:" or "Figure 3." or "Fig. 3".
        }
        var ls = lines
        let rest = Array(first.glyphs.dropFirst(skip))
        if rest.isEmpty { ls.removeFirst() } else { ls[0] = subLine(first, rest) }
        return linkReferences(inline.render(ls, rules: rulesFor(ls), baseStyle: inline.contextStyle(ls)))
    }

    // MARK: Figures

    func figureLatex(_ f: FigureBlock, element e: Element) -> String {
        var content: [String] = []
        let (left, right) = columnBounds(page: e.page, box: f.box)
        let lineWidth = right - left
        if let fr = f.framed { content.append(framedLatex(fr.lines, box: fr.box, bare: true)) }
        for (i, r) in f.regions.enumerated() {
            var piece: String
            if r.isImageOnly && r.images.count == 1 {
                let img = r.images[0]
                guard let path = saveImage(img) else { continue }
                // In a panel (a minipage as wide as the image) \linewidth is the image's width.
                let width = f.regions.count > 1 ? "width=\\linewidth" : widthSpec(img.rect.width, lineWidth: lineWidth)
                piece = "\\includegraphics[\(width)\(aspectSpec(img))]{\(path)}"
            } else {
                let tikz = TikZBuilder(region: r, reconstructor: self)
                var code = tikz.build()
                // Keep the drawing where it was: a bounding box centred like the column.
                let center = (left + right) / 2
                let half = max(center - r.box.minX, r.box.maxX - center)
                if f.regions.count == 1 && half < lineWidth / 2 + 1 && abs(r.box.midX - center) > 2 {
                    code = "\\path[use as bounding box] (\(tikz.cm(center - half - r.box.minX)),0) rectangle (\(tikz.cm(center + half - r.box.minX)),\(tikz.cm(r.box.height)));\n" + code
                }
                piece = "\\begin{tikzpicture}\n" + code.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n") + "\n\\end{tikzpicture}"
            }
            if f.regions.count > 1 {
                let w = r.box.width
                let sub = i < f.subcaptions.count ? "\\\\[2pt]\n" + inline.render(f.subcaptions[i], rules: []) : ""
                piece = "\\begin{minipage}[b]{\((w / lineWidth).fmt(3))\\linewidth}\n\\centering\n\(piece)\(sub)\n\\end{minipage}"
                if i < f.regions.count - 1 { piece += "\\hfill" }
            }
            content.append(piece)
        }
        if f.caption.isEmpty {
            var spacing = ""
            let page = layout.pages[e.page]
            if page.lines.count < 4, let before = page.lines.filter({ $0.baseline > f.box.maxY }).map({ $0.baseline }).min() {
                let gap = before - f.box.maxY - layout.metrics.baselineSkip
                if gap > 2 * layout.metrics.baselineSkip { spacing = "\\vspace{\(gap.fmt(2))bp}\n" }
            }
            return spacing + "\\begin{center}\n" + content.joined(separator: "\n") + "\n\\end{center}"
        }
        let caption = captionLatex(f.caption)
        let env = e.wide ? "figure*" : "figure"
        let label = e.label.map { "\\label{\($0)}" } ?? ""
        var parts = ["\\begin{\(env)}[\(e.floatSpec)]", "\\centering"]
        if f.captionAbove { parts.append("\\caption{\(caption)}\(label)") }
        parts += content
        if !f.captionAbove { parts.append("\\caption{\(caption)}\(label)") }
        parts.append("\\end{\(env)}")
        return parts.joined(separator: "\n")
    }

    private func widthSpec(_ w: Double, lineWidth: Double) -> String {
        let frac = w / lineWidth
        for step in [0.05, 0.01] {
            let r = (frac / step).rounded() * step
            if abs(frac - r) * lineWidth < 0.6 && r > 0 && r <= 1.0001 {
                return r == 1 ? "width=\\linewidth" : "width=\(r.fmt(2))\\linewidth"
            }
        }
        return "width=\(w.fmt(2))bp"
    }

    private func aspectSpec(_ img: PageImage) -> String {
        guard img.pixelWidth > 0, img.pixelHeight > 0 else { return "" }
        let a1 = img.rect.height / max(img.rect.width, 0.01)
        let a2 = Double(img.pixelHeight) / Double(img.pixelWidth)
        return abs(a1 - a2) / a2 > 0.01 ? ", height=\(img.rect.height.fmt(2))bp" : ""
    }

    // MARK: Code

    func codeLatex(_ c: CodeBlock) -> String {
        let content = c.lines.map { codeContent($0).glyphs }
        let mono = content.flatMap { $0 }.filter { layout.style($0).mono }
        let size = mode(mono.map { $0.size }, step: 0.1) ?? m.size
        // The character pitch: the usual distance between neighbouring characters (listings' fixed
        // columns are wider than the font's own characters).
        var steps: [Double] = []
        for gs in content { for (a, b) in zip(gs, gs.dropFirst()) where b.x > a.x { steps.append(b.x - a.x) } }
        let small = steps.filter { $0 < 0.8 * size }
        let pitch = mode(small, step: 0.02) ?? (mono.first.map { $0.advance - $0.x } ?? 0.525 * size)
        let left = content.compactMap { $0.first?.x }.min() ?? c.lines[0].left
        var out: [String] = []
        var prevBaseline: Double?
        let skip = c.lines.count > 1 ? (mode(zip(c.lines, c.lines.dropFirst()).filter { $0.page == $1.page }.map { $0.baseline - $1.baseline }, step: 0.1) ?? size * 1.2) : size * 1.2
        for (l, gs) in zip(c.lines, content) {
            if let pb = prevBaseline, pb - l.baseline > 1.6 * skip {
                let blanks = Int(((pb - l.baseline) / skip).rounded()) - 1
                for _ in 0..<min(blanks, 5) { out.append("") }
            }
            prevBaseline = l.baseline
            var s = ""
            var col = 0
            for g in gs {
                // Each character goes to its column.
                let target = pitch > 0 ? Int(((g.x - left) / pitch).rounded()) : col
                if target > col { s += String(repeating: " ", count: target - col); col = target }
                var t = g.text
                if t == "␣" { t = " " }
                if t == "’" { t = "'" } else if t == "‘" { t = "`" } else if t == "−" { t = "-" } else if t == "∗" { t = "*" }
                t = Symbols.expandLigatures(t)
                s += t
                col += t.count
            }
            out.append(s)
        }
        let sizeCmd = abs(size - m.size) > 0.3 ? SizeCommands.command(for: size, base: m.classSize) : nil
        if c.frame != nil || c.numbered || c.background != nil {
            packages.insert("listings")
            var o: [String] = ["basicstyle=\\ttfamily\(sizeCmd ?? "")"]
            // listings sets characters in fixed columns 0.6 em wide; flexible columns use the font's own width.
            if pitch / size < 0.56 { o.append("columns=fullflexible"); o.append("keepspaces=true") }
            if c.frame != nil { o.append("frame=single") }
            if c.numbered { o.append("numbers=left") }
            if let bg = c.background { o.append("backgroundcolor=\\color{\(colorName(bg))}") }
            return "\\begin{lstlisting}[\(o.joined(separator: ", "))]\n" + out.joined(separator: "\n") + "\n\\end{lstlisting}"
        }
        let v = "\\begin{verbatim}\n" + out.joined(separator: "\n") + "\n\\end{verbatim}"
        if let sc = sizeCmd { return "{\(sc)\n\(v)}" }
        return v
    }

    // MARK: Bibliography, frames

    func bibliographyLatex(_ heading: [TextLine], _ items: [(label: String, lines: [TextLine])]) -> String {
        let title = heading.map { $0.text }.joined(separator: " ")
        var pre = ""
        let expected = hasChapters ? "Bibliography" : "References"
        if title != expected { pre = "\\renewcommand{\\\(hasChapters ? "bibname" : "refname")}{\(Symbols.escapeText(title))}\n" }
        let numeric = items.enumerated().allSatisfy { $0.element.label == String($0.offset + 1) }
        let widest = items.map { $0.label }.max { $0.count < $1.count } ?? "9"
        var out = pre + "\\begin{thebibliography}{\(numeric ? String(repeating: "9", count: String(items.count).count) : Symbols.escapeText(widest))}\n"
        for (k, it) in items.enumerated() {
            let lab = numeric ? "" : "[\(Symbols.escapeText(it.label))]"
            out += "\\bibitem\(lab){ref\(k + 1)} " + wrap(inline.render(it.lines, rules: [])) + "\n"
        }
        return out + "\\end{thebibliography}"
    }

    func framedLatex(_ lines: [TextLine], box: Box, bare: Bool = false) -> String {
        let inner = box.width - 2 * 3 - 2 * 0.4
        let centered = lines.allSatisfy { abs(($0.left + $0.right) / 2 - box.midX) < 2 }
        let text = lines.map { inline.render([$0], rules: rulesFor([$0])) }.joined(separator: "\\\\\n")
        let fbox = "\\fbox{\\parbox{\(inner.fmt(1))bp}{\(centered ? "\\centering " : "")\(text)}}"
        if bare { return fbox }
        let (left, right) = columnBounds(page: lines[0].page, box: box)
        if abs(box.midX - (left + right) / 2) < 3 { return "\\begin{center}\n\(fbox)\n\\end{center}" }
        return "\\noindent\(fbox)"
    }

    // MARK: Text wrapping

    func wrap(_ s: String, width: Int = 96, indent: String = "") -> String {
        var out = ""
        for (pi, para) in s.components(separatedBy: "\n").enumerated() {
            if pi > 0 { out += "\n" }
            var line = ""
            for word in para.split(separator: " ", omittingEmptySubsequences: false) {
                if line.count + word.count + 1 > width && !line.isEmpty {
                    out += line + "\n" + indent
                    line = String(word)
                } else {
                    line += (line.isEmpty ? "" : " ") + word
                }
            }
            out += line
        }
        return out
    }
}
