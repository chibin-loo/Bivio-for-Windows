import Foundation

/// A seeded generator of random but valid LaTeX documents, mixing the features the hand-written
/// corpus has in combinations nobody wrote by hand.
struct SeededRandom {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
    mutating func chance(_ p: Double) -> Bool { Double(next() % 10000) / 10000 < p }
    mutating func pick<T>(_ xs: [T]) -> T { xs[int(0...(xs.count - 1))] }
}

enum DocumentGenerator {
    /// Reconstruct/Tests/corpus/corpusmeta.sty, for documents generated outside the repository: it
    /// records the packages a document names in its PDF Info dictionary (pdfTeX, XeTeX, LuaTeX).
    static let corpusMetaStyle = """
    \\NeedsTeXFormat{LaTeX2e}
    \\ProvidesPackage{corpusmeta}[2026/12/05 Records a document's packages in its PDF metadata]
    \\RequirePackage{iftex}
    \\newcommand\\corpus@write[1]{%
      \\ifPDFTeX \\pdfinfo{/Packages (#1)}%
      \\else\\ifLuaTeX \\pdfextension info{/Packages (#1)}%
      \\else \\special{pdf:docinfo << /Packages (#1) >>}\\fi\\fi}
    \\newcommand\\RecordPackages[1]{\\AtBeginDocument{\\corpus@write{#1}}}
    \\endinput

    """

    static let words = """
    the of and a to in is was that for on as with by at from this which be are an it or not have has
    model system data method result value function equation measure process structure surface layer
    signal energy network sample error change rate time space field theory analysis approach problem
    small large simple general linear smooth stable random direct total partial local global careful
    shows gives leads follows depends remains defines describes reduces increases compares estimates
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init)

    static func sentence(_ r: inout SeededRandom, styled: Bool) -> String {
        let n = r.int(8...18)
        var ws: [String] = []
        for i in 0..<n {
            var w = r.pick(words)
            if i == 0 { w = w.prefix(1).uppercased() + w.dropFirst() }
            if styled && r.chance(0.05) { w = r.pick(["\\textbf{\(w)}", "\\emph{\(w)}", "\\texttt{\(w)}"]) }
            ws.append(w)
        }
        if styled && r.chance(0.35) { ws.insert("$" + expression(&r, depth: 0) + "$", at: r.int(1...(ws.count - 1))) }
        return ws.joined(separator: " ") + r.pick([".", ".", ".", ";", ":"]).replacingOccurrences(of: ":", with: ".").replacingOccurrences(of: ";", with: ".")
    }

    static func paragraph(_ r: inout SeededRandom) -> String {
        (0..<r.int(3...6)).map { _ in sentence(&r, styled: true) }.joined(separator: " ")
    }

    static func atom(_ r: inout SeededRandom) -> String {
        r.pick(["x", "y", "z", "a", "b", "n", "k", "t", "\\alpha", "\\beta", "\\lambda", "\\theta", "\\pi", "1", "2", "3", "10"])
    }

    static func expression(_ r: inout SeededRandom, depth: Int) -> String {
        if depth > 2 { return atom(&r) }
        switch r.int(0...9) {
        case 0: return "\\frac{\(expression(&r, depth: depth + 1))}{\(expression(&r, depth: depth + 1))}"
        case 1: return "\(atom(&r))^{\(r.pick(["2", "n", "k+1", "-1"]))}"
        case 2: return "\(atom(&r))_{\(r.pick(["i", "0", "n", "ij"]))}"
        case 3: return "\\sqrt{\(expression(&r, depth: depth + 1))}"
        case 4: return "\(r.pick(["\\sin", "\\cos", "\\log", "\\exp"]))(\(atom(&r)))"
        case 5: return "\(expression(&r, depth: depth + 1)) \(r.pick(["+", "-", "=", "\\le", "\\cdot"])) \(expression(&r, depth: depth + 1))"
        default: return "\(atom(&r)) \(r.pick(["+", "-", "="])) \(atom(&r))"
        }
    }

    static func display(_ r: inout SeededRandom) -> String {
        switch r.int(0...3) {
        case 0: return "\\begin{equation}\n  \(expression(&r, depth: 0)) = \(expression(&r, depth: 1))\n\\end{equation}"
        case 1: return "\\[\n  \\sum_{k=1}^{n} \(expression(&r, depth: 1)) = \(expression(&r, depth: 1))\n\\]"
        case 2: return "\\begin{align}\n  \(atom(&r)) &= \(expression(&r, depth: 1)) \\\\\n  \(atom(&r)) &= \(expression(&r, depth: 1))\n\\end{align}"
        default: return "\\begin{equation}\n  \\int_0^{1} \(expression(&r, depth: 1))\\,dx = \\frac{\(atom(&r))}{\(atom(&r))}\n\\end{equation}"
        }
    }

    static func list(_ r: inout SeededRandom) -> String {
        let env = r.pick(["itemize", "enumerate"])
        var s = "\\begin{\(env)}\n"
        for _ in 0..<r.int(2...4) {
            s += "  \\item \(sentence(&r, styled: true))\n"
            if r.chance(0.25) {
                s += "  \\begin{itemize}\n    \\item \(sentence(&r, styled: false))\n    \\item \(sentence(&r, styled: false))\n  \\end{itemize}\n"
            }
        }
        return s + "\\end{\(env)}"
    }

    static func table(_ r: inout SeededRandom, n: Int, booktabs: Bool) -> String {
        let cols = r.int(2...5), rows = r.int(2...6)
        let spec = (0..<cols).map { i in i == 0 ? "l" : r.pick(["c", "r"]) }.joined()
        var s = "\\begin{table}[h]\n\\centering\n\\caption{\(sentence(&r, styled: false).dropLast())}\n"
        s += booktabs ? "\\begin{tabular}{\(spec)}\n\\toprule\n" : "\\begin{tabular}{|\(spec.map { String($0) }.joined(separator: "|"))|}\n\\hline\n"
        s += (0..<cols).map { i in i == 0 ? "Name" : r.pick(words).capitalized }.joined(separator: " & ") + " \\\\\n"
        s += booktabs ? "\\midrule\n" : "\\hline\n"
        for _ in 0..<rows {
            s += (0..<cols).map { i in i == 0 ? r.pick(words) : String(format: "%.\(r.int(0...2))f", Double(r.int(1...9999)) / 100) }.joined(separator: " & ") + " \\\\\n"
        }
        s += booktabs ? "\\bottomrule\n" : "\\hline\n"
        return s + "\\end{tabular}\n\\end{table}"
    }

    static func graph(_ r: inout SeededRandom) -> String {
        let n = r.int(3...6)
        var s = "\\begin{figure}[h]\n\\centering\n\\begin{tikzpicture}\n"
        var pos: [(Double, Double)] = []
        for i in 0..<n {
            let x = Double(i % 3) * 2.5 + (i / 3 == 1 ? 1.2 : 0), y = Double(i / 3) * -2.0
            pos.append((x, y))
            let shape = r.pick(["circle", "circle", "rectangle"])
            s += "  \\node[draw, \(shape), minimum size=0.9cm] (v\(i)) at (\(String(format: "%.1f", x)),\(String(format: "%.1f", y))) {$v_{\(i)}$};\n"
        }
        for i in 1..<n {
            let j = r.int(0...(i - 1))
            s += "  \\draw[\(r.pick(["->", "-", "->"]))] (v\(j)) -- (v\(i));\n"
        }
        s += "\\end{tikzpicture}\n\\caption{A graph with \(n) vertices.}\n\\end{figure}"
        return s
    }

    /// One document. Returns (filename, source, engine, assets).
    static func document(seed: UInt64) -> (String, String, String, [String]) {
        var r = SeededRandom(seed)
        let size = r.pick(["10pt", "11pt", "12pt"])
        let paper = r.pick(["letterpaper", "a4paper"])
        let font = r.pick(["", "", "mathptmx", "mathpazo", "lmodern"])
        let engine = r.chance(0.25) ? "xelatex" : "pdflatex"
        var packages = ["amsmath", "amssymb", "graphicx"]
        let useBooktabs = r.chance(0.6)
        if useBooktabs { packages.append("booktabs") }
        let useTikz = r.chance(0.5)
        if useTikz { packages.append("tikz") }
        if !font.isEmpty { packages.append(font) }
        let geometry = r.pick(["", "[margin=1in]", "[margin=2.5cm]", "[left=3cm,right=2cm,top=2.5cm,bottom=2.5cm]"])
        if !geometry.isEmpty { packages.append(geometry + "geometry") }
        var s = "% generated by pdf2tex-tests, seed \(seed)\n\\documentclass[\(size),\(paper)]{article}\n"
        s += "\\usepackage{corpusmeta}\\RecordPackages{\(packages.joined(separator: ", "))}\n"
        s += "\\usepackage{amsmath,amssymb,graphicx}\n"
        if useBooktabs { s += "\\usepackage{booktabs}\n" }
        if useTikz { s += "\\usepackage{tikz}\n" }
        if !font.isEmpty { s += "\\usepackage{\(font)}\n" }
        if !geometry.isEmpty { s += "\\usepackage\(geometry){geometry}\n" }
        let titled = r.chance(0.6)
        if titled { s += "\\title{\(sentence(&r, styled: false).dropLast())}\n\\author{\(r.pick(["Example Author", "Sample Author", "Test Author"]))}\n\\date{}\n" }
        s += "\\begin{document}\n"
        if titled { s += "\\maketitle\n" }
        var assets: [String] = []
        for sec in 0..<r.int(2...4) {
            s += "\\section{\(r.pick(words).capitalized) \(r.pick(words))}\n"
            for _ in 0..<r.int(1...3) {
                s += paragraph(&r)
                if r.chance(0.2) { s += "\\footnote{\(sentence(&r, styled: false))}" }
                s += "\n\n"
                switch r.int(0...9) {
                case 0, 1: s += display(&r) + "\n"
                case 2: s += list(&r) + "\n\n"
                case 3: s += table(&r, n: sec, booktabs: useBooktabs) + "\n\n"
                case 4 where useTikz: s += graph(&r) + "\n\n"
                case 5:
                    let img = r.pick(["photo.jpg", "diagram.png"])
                    if !assets.contains(img) { assets.append(img) }
                    s += "\\begin{figure}[h]\n\\centering\n\\includegraphics[width=\(r.pick(["0.4", "0.5", "0.7"]))\\linewidth]{\(img)}\n\\caption{\(sentence(&r, styled: false).dropLast())}\n\\end{figure}\n\n"
                default: break
                }
            }
            if r.chance(0.4) {
                s += "\\subsection{\(r.pick(words).capitalized) \(r.pick(words))}\n\(paragraph(&r))\n\n"
            }
        }
        s += "\\end{document}\n"
        return (String(format: "gen-%04llu.tex", seed), s, engine, assets)
    }
}
