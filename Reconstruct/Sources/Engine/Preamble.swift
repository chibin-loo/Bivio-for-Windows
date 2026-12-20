import Foundation

extension Reconstructor {
    /// Packages that choose the text or math fonts.
    static let fontPackages: Set<String> = [
        "lmodern", "times", "mathptmx", "newtxtext", "newtxmath", "txfonts", "mathpazo", "palatino", "newpxtext", "newpxmath",
        "pxfonts", "helvet", "courier", "charter", "XCharter", "libertine", "libertinus", "fourier", "utopia", "ebgaramond",
        "kpfonts", "tgtermes", "tgpagella", "tgheros", "tgcursor", "fontspec", "unicode-math", "mathpple", "bookman",
        "newcent", "avant", "cmbright", "inconsolata", "sourcecodepro", "sourceserifpro", "sourcesanspro", "lato", "roboto",
        "FiraSans", "FiraMono", "beramono", "bera", "concrete", "euler", "eulervm", "stix", "stix2", "garamondx", "mlmodern",
    ]

    /// Packages a document can lose without failing (cosmetics) — dropped first when a build fails.
    static let optionalPackages: Set<String> = ["microtype", "lipsum", "blindtext", "showframe", "todonotes", "hyperref"]

    /// Packages that cannot be loaded by a given engine.
    func compatible(_ p: String, engine: String) -> Bool {
        switch engine {
        case "pdflatex": return !SourceMetadata.xetexOnly.contains(p) && !SourceMetadata.luatexOnly.contains(p)
        case "xelatex": return !SourceMetadata.luatexOnly.contains(p) && p != "inputenc"
        case "lualatex": return !["xeCJK", "xltxtra", "xunicode", "inputenc"].contains(p)
        default: return true
        }
    }

    func preamble() -> String {
        let engine = chosenEngine
        var lines: [String] = []
        lines.append("% Reconstructed from \(SourceMetadata.comment(source.url.lastPathComponent)) by pdf2tex. Edit freely: the text, structure,")
        lines.append("% equations, tables and drawings are ordinary LaTeX; images are in \(options.imageFolder)/.")
        let producer = SourceMetadata.comment([meta.producer, meta.creator].compactMap { $0 }.joined(separator: ", "))
        lines.append("% Engine: \(engine)\(producer.isEmpty ? "" : " (the PDF says: \(producer))")")
        lines.append("% !TEX program = \(engine)")

        // Class and options.
        let pages = layout.pages
        let pw = pages.first?.width ?? 612, ph = pages.first?.height ?? 792
        var cls = meta.documentClass ?? (hasChapters ? "report" : "article")
        let known: Set<String> = ["article", "report", "book", "amsart", "amsbook", "amsproc", "scrartcl", "scrreprt", "scrbook",
                                  "memoir", "IEEEtran", "llncs", "extarticle", "extreport", "extbook", "letter", "proc", "minimal"]
        if !known.contains(cls) { warnings.append("The PDF names class \(cls); article is used instead."); cls = hasChapters ? "report" : "article" }
        if hasChapters && ["article", "extarticle", "amsart", "scrartcl"].contains(cls) { cls = cls == "scrartcl" ? "scrreprt" : "report" }
        var opts: [String] = []
        let size = layout.metrics.classSize
        if [10, 11, 12].contains(size) {
            if size != 10 || meta.classOptions.contains("10pt") { opts.append("\(size)pt") }
        } else if [8, 9, 14, 17, 20].contains(size), cls == "article" || cls == "report" {
            cls = "ext" + cls; opts.append("\(size)pt")
        }
        let paper: String? = abs(pw - 612) < 1 && abs(ph - 792) < 1 ? "letterpaper"
            : abs(pw - 595.28) < 1.5 && abs(ph - 841.89) < 1.5 ? "a4paper"
            : abs(pw - 612) < 1 && abs(ph - 1008) < 1 ? "legalpaper"
            : abs(pw - 498.9) < 1.5 && abs(ph - 708.66) < 1.5 ? "b5paper"
            : abs(pw - 419.53) < 1.5 && abs(ph - 595.28) < 1.5 ? "a5paper" : nil
        if let p = paper { opts.append(p) }
        if layout.metrics.twoColumn { opts.append("twocolumn") }
        for o in meta.classOptions where !opts.contains(o) && !o.hasSuffix("pt") && !o.hasSuffix("paper") && o != "twocolumn" {
            opts.append(o)
        }
        // A title alone on the first page.
        if let t = titleElement, case .title = t.kind, pages.count > 1, !hasChapters,
           !elements.contains(where: { $0.page == 0 && $0 !== t }), !opts.contains("titlepage") {
            opts.append("titlepage")
        }
        lines.append("\\documentclass\(opts.isEmpty ? "" : "[" + opts.joined(separator: ",") + "]"){\(cls)}")

        // Packages named by the PDF's metadata come first, as the author loaded them.
        var used = Set<String>()
        var out: [String] = []
        let metaNames = Set(meta.packages.map { $0.name })
        let metaGeometry = meta.packages.first { $0.name == "geometry" && $0.options != nil }
        for p in meta.packages where compatible(p.name, engine: engine) {
            if p.name == "geometry" && p.options == nil { continue }   // written below, with the measured layout
            if p.name == "hyperref" { continue }   // last
            if ["inputenc"].contains(p.name) && engine != "pdflatex" { continue }
            let declaration = "\\usepackage\(p.options.map { "[\($0)]" } ?? ""){\(p.name)}"
            let required = packages.union(math.packages).union(inline.packages).union(["geometry", "fontspec", "unicode-math"])
            if required.contains(p.name) {
                out.append(declaration)
            } else {
                // Metadata often names private style files or source-only utilities. They are
                // advisory unless recovered content needs them; preserve them when available.
                out.append("\\IfFileExists{\(p.name).sty}{\(declaration)}{\\PackageWarningNoLine{Bivio}{Metadata package \(p.name) unavailable; skipped}}")
            }
            used.insert(p.name)
        }

        // Geometry: the metadata's own options, nothing when the class's default layout is what the
        // page shows, otherwise the measured text block.
        if metaGeometry != nil {
            used.insert("geometry")
        } else if let g = geometryLine(paper: paper, pw: pw, ph: ph, cls: cls, opts: opts) {
            out.insert(g, at: 0)
            used.insert("geometry")
        }

        // Fonts: the packages unless the metadata already loads font packages; the font choices
        // (\setmainfont, the default family) either way.
        let (fontPackages, fontSetup) = fontLines(engine: engine)
        if metaNames.isDisjoint(with: Reconstructor.fontPackages) {
            out += fontPackages
        } else {
            if let i = out.firstIndex(of: "\\usepackage{helvet}"), layout.metrics.fontScale < 0.99 { out[i] = "\\usepackage[scaled]{helvet}" }
            if fontSetup.contains(where: { $0.contains("\\set") }) && !out.contains(where: { $0.contains("{fontspec}") }) && !metaNames.contains("fontspec") {
                out.append("\\usepackage{fontspec}")
            }
        }
        out += fontSetup

        // What the content needs.
        var needed = packages.union(math.packages).union(inline.packages)
        if needed.contains("listings") || needed.contains("tikz") || !colorDefinitions.isEmpty { needed.insert("xcolor") }
        let order = ["amsmath", "amssymb", "mathrsfs", "graphicx", "xcolor", "booktabs", "listings", "tikz", "url"]
        for p in order where needed.contains(p) && !used.contains(p) {
            if p == "amssymb" && (metaNames.contains("amsfonts") && !needed.contains("amssymb")) { continue }
            if (p == "amsmath" || p == "amssymb") && (metaNames.contains("newtxmath") || metaNames.contains("unicode-math")) && p == "amssymb" { continue }
            out.append("\\usepackage{\(p)}"); used.insert(p)
        }
        if !tikzLibraries.isEmpty && (used.contains("tikz") || metaNames.contains("tikz")) {
            out.append("\\usetikzlibrary{\(tikzLibraries.sorted().joined(separator: ","))}")
        }
        // Colours used by drawings and listings.
        for (name, c) in colorDefinitions.sorted(by: { $0.key < $1.key }) {
            out.append("\\definecolor{\(name)}{RGB}{\(c.r),\(c.g),\(c.b)}")
        }
        // Paragraph shape.
        let mtr = layout.metrics
        if noIndentDocument {
            out.append("\\setlength{\\parindent}{0pt}")
            let gap = median(parskipGaps)
            if gap > 1 { out.append("\\setlength{\\parskip}{\(gap.fmt(1))bp}") }
        } else {
            // The standard classes' \parindent: 15pt, 17pt and 1.5em of cmr12.
            let def = size == 11 ? 17.0 : size == 12 ? 17.61 : 15.0
            if abs(pt(mtr.parIndent) - def) > 0.6 && mtr.parIndent > 0.5 && [10, 11, 12].contains(size) {
                out.append("\\setlength{\\parindent}{\(mtr.parIndent.fmt(2))bp}")
            }
        }
        let defSkip = size == 11 ? 13.6 : size == 12 ? 14.5 : 12
        if [10, 11, 12].contains(size), abs(pt(mtr.baselineSkip) - defSkip) > 0.4 {
            out.append("\\linespread{\((pt(mtr.baselineSkip) / defSkip).fmt(3))}")
        }
        if mtr.raggedRight { out.append("\\AtBeginDocument{\\raggedright}") }
        if numberWithinSection && !hasChapters { out.append("\\numberwithin{equation}{section}") }
        out += pageStyleLines(&used)
        // hyperref last.
        let links = pages.contains { !$0.links.isEmpty }
        if metaNames.contains("hyperref") || links || needed.contains("hyperref") || (meta.creator ?? "").contains("hyperref") {
            let opt = meta.packages.first { $0.name == "hyperref" }?.options
            let border = pages.contains { $0.links.contains { $0.hasBorder } }
            out.append("\\usepackage" + (opt.map { "[\($0)]" } ?? (border ? "" : "[hidelinks]")) + "{hyperref}")
        }
        lines += out
        // Title block.
        if let (t, a, d) = titleLatex {
            lines.append("")
            lines.append("\\title{\(t)}")
            lines.append("\\author{\(a)}")
            lines.append("\\date{\(d)}")
        }
        return lines.joined(separator: "\n")
    }

    /// No paragraph starts indented, and paragraphs are separated by space instead (parskip style).
    var noIndentDocument: Bool { indentEvidence == 0 && parskipGaps.count >= 2 }

    /// The text block of the standard classes (article, report; one-sided), computed as their
    /// size10/11/12.clo files do, in bp: left margin, text width, top of the text block, text height.
    static func standardLayout(size: Int, paperWidth pwBP: Double, paperHeight phBP: Double, twoColumn: Bool) -> (left: Double, width: Double, top: Double, height: Double)? {
        guard [10, 11, 12].contains(size) else { return nil }
        let k = 72.27 / 72
        let pw = pwBP * k, ph = phBP * k, inch = 72.27
        let base: Double = size == 10 ? 345 : size == 11 ? 360 : 390
        let skip: Double = size == 10 ? 12 : size == 11 ? 13.6 : 14.5
        let topskip = Double(size)
        var tw = twoColumn ? min(2 * base, pw - 2 * inch) : min(base, pw - 2 * inch)
        tw = tw.rounded(.towardZero)
        let n = ((ph - 3.5 * inch) / skip).rounded(.towardZero)
        let th = n * skip + topskip
        let odd = ((pw - tw) / 2 - inch).rounded(.towardZero)
        var tm = ph - 2 * inch - 12 - 25 - th - 30
        tm = (tm / 2).rounded(.towardZero)
        return ((inch + odd) / k, tw / k, (inch + tm + 12 + 25) / k, th / k)
    }

    private func geometryLine(paper: String?, pw: Double, ph: Double, cls: String, opts: [String]) -> String? {
        let mtr = layout.metrics
        // The class's own layout needs no geometry.
        if ["article", "report"].contains(cls), paper != nil,
           let std = Reconstructor.standardLayout(size: mtr.classSize, paperWidth: pw, paperHeight: ph, twoColumn: mtr.twoColumn) {
            let topskip = Double(mtr.classSize) * 72 / 72.27
            let measuredTop = ph - (mtr.top + topskip)
            // Pages that all open with a chapter heading don't show where the text block starts.
            let topKnown = layout.pages.contains { p in p.lines.first.map { $0.size < 1.5 * mtr.size } ?? false }
            let footers = layout.pages.compactMap { $0.footer.first?.baseline }
            let stdFooter = ph - std.top - std.height - 30 * 72 / 72.27
            let footerOK = footers.isEmpty || abs(median(footers) - stdFooter) < 1.5
            if abs(mtr.left - std.left) < 0.7 && abs((mtr.right - mtr.left) - std.width) < 1.2 && (!topKnown || abs(measuredTop - std.top) < 1.2) && footerOK {
                return nil
            }
        }
        let pages = layout.pages
        let topskip = Double(mtr.classSize <= 10 ? 10 : mtr.classSize) * 72 / 72.27   // in bp
        // y of the top of the text block, from the first baselines of the pages.
        let bodyTop = mtr.top + topskip
        let footers = pages.compactMap { $0.footer.first?.baseline }
        let (bottomY, footskip) = measuredTextBottom()
        var textHeight = bodyTop - bottomY
        textHeight = max(textHeight, 5 * mtr.baselineSkip)
        var o: [String] = []
        if let p = paper { o.append(p) } else { o.append("paperwidth=\(pw.fmt(2))bp"); o.append("paperheight=\(ph.fmt(2))bp") }
        let left = mtr.left
        let width = mtr.right - mtr.left
        // Margins in round units (margin=30mm) when the measurements are that close to them: what
        // the author most likely wrote, and exact, where a page filled to its last point would
        // otherwise lose a line to a measurement a fraction of a point short.
        let margins = [left, pw - mtr.right, ph - bodyTop, bottomY]
        let nice = footers.isEmpty ? [] : margins.compactMap { Reconstructor.niceLength($0) }
        if nice.count == 4 {
            if Set(nice).count == 1 { o.append("margin=\(nice[0])") }
            else if nice[0] == nice[1] && nice[2] == nice[3] { o.append("hmargin=\(nice[0])"); o.append("vmargin=\(nice[2])") }
            else { o += ["left=\(nice[0])", "right=\(nice[1])", "top=\(nice[2])", "bottom=\(nice[3])"] }
        } else {
            o.append("left=\(left.fmt(2))bp")
            o.append("textwidth=\(width.fmt(2))bp")
            o.append("top=\((ph - bodyTop).fmt(2))bp")
            // Half a point of slack: never less room than the original had, never room for a line more.
            o.append("textheight=\((textHeight + 0.5).fmt(2))bp")
        }
        if let fs = footskip, fs > 5, fs < 120, abs(fs - 30 * 72 / 72.27) > 0.15 {
            o.append("footskip=" + (Reconstructor.niceLength(fs) ?? "\(fs.fmt(2))bp"))
        }
        if let hy = pages.compactMap({ $0.header.first?.baseline }).first {
            let sep = hy - bodyTop - 0 // distance from the header's baseline to the top of the body
            if sep > 2 { o.append("headsep=\((sep - 2).fmt(2))bp"); o.append("headheight=14pt") }
        }
        if mtr.twoColumn { o.append("columnsep=\(mtr.columnSep.fmt(2))bp") }
        return "\\usepackage[\(o.joined(separator: ","))]{geometry}"
    }

    /// The bottom of the text block (y): from the page numbers (the standard classes' \footskip is
    /// 30pt), unless an ordinary line sits lower; otherwise from the lowest ordinary line. And the
    /// \footskip that gives, when the page numbers tell.
    func measuredTextBottom() -> (y: Double, footskip: Double?) {
        let mtr = layout.metrics, pages = layout.pages
        var ordinary: Double?
        for p in pages {
            let ys = p.lines.filter { abs($0.size - mtr.size) < 0.5 && $0.glyphs.count >= 3 && !$0.glyphs.contains { layout.style($0).math == .bigSymbols } }
                .map { $0.baseline }
            if let b = ys.min() { ordinary = min(ordinary ?? b, b) }
        }
        let footers = pages.compactMap { $0.footer.first?.baseline }
        if !footers.isEmpty {
            let footerY = median(footers)
            var bottomY = footerY + 30 * 72 / 72.27
            if let o = ordinary, o < bottomY - 1 { bottomY = o }
            return (bottomY, bottomY - footerY)
        }
        var bottomY = ordinary ?? mtr.bottom
        // Graphics can be much lower than the last line of prose on sparse pages.
        for region in pages.flatMap({ $0.regions }) {
            bottomY = min(bottomY, region.box.minY - 2 * mtr.baselineSkip)
        }
        return (bottomY, nil)
    }

    /// A length written in a round unit when the measurement (in bp) is within 0.12 bp of one:
    /// whole or half millimetres, eighths of an inch, tenths of a centimetre, whole points.
    static func niceLength(_ bp: Double) -> String? {
        let units: [(String, Double, Double)] = [("in", 72, 0.125), ("cm", 72 / 2.54, 0.1), ("mm", 72 / 25.4, 0.5), ("pt", 72 / 72.27, 1)]
        var best: (String, Double)?
        for (unit, per, step) in units {
            let v = bp / per
            let snapped = (v / step).rounded() * step
            let err = abs(snapped - v) * per
            if snapped > 0, err < 0.12, best == nil || err < best!.1 - 0.01 { best = (snapped.fmt(3) + unit, err) }
        }
        return best?.0
    }

    /// TeX Gyre and other OpenType families loaded by file name, so fontspec finds them in a TeX
    /// distribution as well as among the system's fonts.
    static func fontspecFamily(_ fontName: String) -> String? {
        let n = fontName.uppercased().replacingOccurrences(of: " ", with: "")
        for fam in ["PAGELLA", "TERMES", "HEROS", "CURSOR", "BONUM", "SCHOLA", "ADVENTOR", "CHORUS"] where n.hasPrefix("TEXGYRE" + fam) {
            let stem = "texgyre" + fam.lowercased()
            return "\(stem)}[Extension=.otf, UprightFont=*-regular, BoldFont=*-bold, ItalicFont=*-italic, BoldItalicFont=*-bolditalic]"
        }
        return nil
    }

    static func mathFontFile(_ fontName: String) -> String? {
        let n = fontName.uppercased()
        for fam in ["PAGELLA", "TERMES", "BONUM", "SCHOLA", "DEJAVU"] where n.hasPrefix("TEXGYRE" + fam) && n.contains("MATH") {
            return "texgyre\(fam.lowercased())-math.otf"
        }
        if n.hasPrefix("STIXTWOMATH") { return "STIXTwoMath-Regular.otf" }
        if n.hasPrefix("LIBERTINUSMATH") { return "LibertinusMath-Regular.otf" }
        if n.hasPrefix("XITSMATH") { return "XITSMath-Regular.otf" }
        return nil
    }

    /// The font packages (pdfLaTeX) or fontspec lines (XeLaTeX, LuaLaTeX), and the font choices.
    private func fontLines(engine: String) -> (packages: [String], setup: [String]) {
        // The families by how much text they set.
        var counts: [String: (FontStyle, Int)] = [:]
        var monoCounts: [String: (FontStyle, Int)] = [:]
        var mathFamilies: [String: Int] = [:]
        var mathFonts: [String: Int] = [:]
        for p in layout.pages {
            for l in p.lines {
                for g in l.glyphs {
                    let s = layout.style(g)
                    if s.math != nil { mathFamilies[s.family.key, default: 0] += 1; mathFonts[s.name, default: 0] += 1; continue }
                    if s.mono { monoCounts[s.family.key, default: (s, 0)].1 += 1 }
                    else { counts[s.family.key, default: (s, 0)].1 += 1 }
                }
            }
        }
        var pkgs: [String] = [], setup: [String] = []
        guard let main = counts.max(by: { $0.value.1 < $1.value.1 })?.value.0 else { return (pkgs, setup) }
        let unicodeEngine = engine != "pdflatex"
        let gyre = main.name.uppercased().hasPrefix("TEXGYRE")
        if unicodeEngine, let fam = Reconstructor.fontspecFamily(main.name) {
            pkgs.append("\\usepackage{fontspec}")
            setup.append("\\setmainfont{" + fam)
        } else {
            switch main.family {
            case .computerModern: break
            case .ecFonts: pkgs.append("\\usepackage[T1]{fontenc}")
            case .latinModern:
                if engine == "pdflatex" { pkgs.append("\\usepackage[T1]{fontenc}"); pkgs.append("\\usepackage{lmodern}") }
                // XeLaTeX and LuaLaTeX set Latin Modern text by default, with Computer Modern math;
                // Latin Modern math fonts mean the lmodern package was loaded.
                else if mathFonts.keys.contains(where: { $0.uppercased().hasPrefix("LMMATH") }) { pkgs.append("\\usepackage{lmodern}") }
            case .times:
                if gyre { pkgs.append("\\usepackage{tgtermes}") }
                else if mathFamilies["times"] != nil && !mathFonts.keys.contains(where: { $0.uppercased().hasPrefix("STANDARDSYM") }) { pkgs.append("\\usepackage{newtxtext,newtxmath}") }
                else { pkgs.append("\\usepackage{mathptmx}") }
            case .palatino:
                if gyre { pkgs.append("\\usepackage{tgpagella}") }
                else { pkgs.append(mathFamilies["palatino"] != nil && !mathFonts.keys.contains(where: { $0.uppercased().hasPrefix("STANDARDSYM") }) ? "\\usepackage{newpxtext,newpxmath}" : "\\usepackage{mathpazo}") }
            case .helvetica:
                if unicodeEngine && !gyre {
                    pkgs.append("\\usepackage{fontspec}")
                    setup.append("\\IfFontExistsTF{Helvetica}{\\setsansfont{Helvetica}}{}")
                } else {
                    pkgs.append(gyre ? "\\usepackage{tgheros}" : layout.metrics.fontScale < 0.99 ? "\\usepackage[scaled]{helvet}" : "\\usepackage{helvet}")
                }
                setup.append("\\renewcommand{\\familydefault}{\\sfdefault}")
                inline.mainFamilySans = true
            case .charter: pkgs.append("\\usepackage{charter}")
            case .libertine: pkgs.append("\\usepackage{libertine}")
            case .utopia: pkgs.append("\\usepackage{fourier}")
            case .garamond: pkgs.append("\\usepackage{ebgaramond}")
            case .kpfonts: pkgs.append("\\usepackage{kpfonts}")
            case .courier: pkgs.append("\\usepackage{courier}"); setup.append("\\renewcommand{\\familydefault}{\\ttdefault}")
            case .other(let name) where name.range(of: #"^[A-Za-z0-9 ._-]+$"#, options: .regularExpression) != nil:
                if unicodeEngine {
                    pkgs.append("\\usepackage{fontspec}")
                    setup.append("\\IfFontExistsTF{\(name)}{\\setmainfont{\(name)}}{}")
                }
            case .other: break
            }
        }
        // unicode-math's font.
        if unicodeEngine, let mathName = mathFonts.filter({ $0.key.uppercased().contains("MATH") }).max(by: { $0.value < $1.value })?.key,
           layout.styles.contains(where: { $0.name == mathName && $0.math == .unicode }) {
            if !pkgs.contains("\\usepackage{fontspec}") { pkgs.append("\\usepackage{fontspec}") }
            pkgs.append("\\usepackage{unicode-math}")
            if let file = Reconstructor.mathFontFile(mathName) { setup.append("\\setmathfont{\(file)}") }
        }
        if let mono = monoCounts.max(by: { $0.value.1 < $1.value.1 })?.value.0, mono.family != main.family {
            switch mono.family {
            case .courier: if main.family != .times || mathFamilies["times"] == nil { pkgs.append("\\usepackage{courier}") }
            case .other(let name) where unicodeEngine && name.range(of: #"^[A-Za-z0-9 ._-]+$"#, options: .regularExpression) != nil:
                if !pkgs.contains("\\usepackage{fontspec}") { pkgs.append("\\usepackage{fontspec}") }
                setup.append("\\IfFontExistsTF{\(name)}{\\setmonofont{\(name)}}{}")
            default: break
            }
        }
        return (pkgs, setup)
    }

    private func pageStyleLines(_ used: inout Set<String>) -> [String] {
        let pages = layout.pages
        guard pages.count > 0 else { return [] }
        let withFooter = pages.filter { !$0.footer.isEmpty }.count
        let withHeader = pages.filter { !$0.header.isEmpty }.count
        if withHeader == 0 && withFooter == 0 { return ["\\pagestyle{empty}"] }
        guard withHeader > 0 else {
            // Page numbers only: plain style is the default, centred at the bottom.
            let center: Double = (layout.metrics.left + layout.metrics.right) / 2
            let footers: [TextLine] = pages.compactMap { $0.footer.first }
            let off = footers.filter { (l: TextLine) -> Bool in abs((l.left + l.right) / 2 - center) > 10 }
            if off.count > withFooter / 2 {
                used.insert("fancyhdr")
                return ["\\usepackage{fancyhdr}", "\\pagestyle{fancy}", "\\fancyhf{}", "\\renewcommand{\\headrulewidth}{0pt}",
                        "\\fancyfoot[R]{\\thepage}"]
            }
            return []
        }
        // Running heads: fancyhdr with the text where it was.
        used.insert("fancyhdr")
        var out = ["\\usepackage{fancyhdr}", "\\pagestyle{fancy}", "\\fancyhf{}"]
        let mid = (layout.metrics.left + layout.metrics.right) / 2
        func slot(_ l: TextLine) -> String {
            let c = (l.left + l.right) / 2
            if abs(c - mid) < 15 { return "C" }
            return c < mid ? "L" : "R"
        }
        func content(_ l: TextLine) -> String {
            let t = l.text.trimmingCharacters(in: .whitespaces)
            if t.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil { return "\\thepage" }
            return Symbols.escapeText(t).replacingOccurrences(of: #"[0-9]+$"#, with: "\\\\thepage", options: .regularExpression)
        }
        if let h = pages.dropFirst().first(where: { !$0.header.isEmpty })?.header ?? pages.first(where: { !$0.header.isEmpty })?.header {
            for l in h { out.append("\\fancyhead[\(slot(l))]{\(content(l))}") }
        }
        if let f = pages.first(where: { !$0.footer.isEmpty })?.footer {
            for l in f { out.append("\\fancyfoot[\(slot(l))]{\(content(l))}") }
        }
        let headerRule = pages.contains { p in
            guard let h = p.header.first else { return false }
            return p.rules.contains { $0.horizontal && $0.y < h.baseline && $0.y > h.baseline - 12 && $0.length > 0.6 * layout.metrics.textWidth }
        }
        if !headerRule { out.append("\\renewcommand{\\headrulewidth}{0pt}") }
        return out
    }
}
