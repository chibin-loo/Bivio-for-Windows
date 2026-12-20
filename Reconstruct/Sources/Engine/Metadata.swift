import Foundation

struct PackageUse: Hashable {
    var name: String
    var options: String?
}

/// What the PDF's metadata says about its source: packages, class, engine, title.
struct SourceMetadata {
    var packages: [PackageUse] = []
    var documentClass: String?
    var classOptions: [String] = []
    var preamble: String?          // a whole preamble, when the metadata carries one
    var engine: String?            // pdflatex, xelatex or lualatex
    var producer: String?
    var creator: String?
    var title: String?
    var author: String?
    var subject: String?
    var keywords: String?
    var fromLaTeX: Bool { engine != nil || (creator ?? "").lowercased().contains("latex") || (producer ?? "").lowercased().contains("tex") }

    /// Packages a document must not load by hand: loaded internally by other packages or not packages at all.
    static let internalPackages: Set<String> = [
        "pgfcore", "pgfsys", "pgfrcs", "pgfkeys", "pgfmath", "pgffor", "pgfcomp-version-0-65", "pgfcomp-version-1-18",
        "pgfbase", "pgfutil-common", "pgfutil-latex", "pgfsys-common-pdf", "pgf", "tikzlibrarytopaths",
        "keyval", "kvoptions", "kvsetkeys", "kvdefinekeys", "ltxcmds", "infwarerr", "pdftexcmds", "etexcmds", "intcalc",
        "bitset", "bigintcalc", "atbegshi", "atbegshi-ltx", "atveryend", "atveryend-ltx", "rerunfilecheck", "uniquecounter",
        "refcount", "gettitlestring", "hycolor", "letltxmacro", "auxhook", "nameref", "epstopdf-base", "iftex", "ifpdf",
        "ifvtex", "ifxetex", "ifluatex", "expl3", "l3keys2e", "amsgen", "amsbsy", "amsopn", "amstext", "trig", "graphics",
        "color", "pdfescape", "hobsub-hyperref", "hobsub-generic", "hobsub", "stringenc", "pdfcolfoot", "pdfcol",
        "kvsetkeys", "xkvltxp", "xxcolor", "ifthen-x", "everyshi", "everyhook", "svn-prov", "zref-base", "lstmisc",
        "lstpatch", "lstlang1", "lstlang2", "lstlang3", "mathtools-x", "mhsetup", "fontspec-xetex", "fontspec-luatex",
        "xparse-x", "l3backend", "tikz-cd-x", "pgfplots.revision", "pgfplotscore", "pgfplotsliststructure",
        "pgfplotsliststructureext", "pgfplotsarray", "pgfplotsmatrix", "pgfplotstableshared", "pgfplotsdeque",
        "pgfplotsbinary", "pgfplotsbinary.data", "pgfplotsutil", "pgfplotsutil.code", "pgfplotscoordprocessing",
        "pgfplotscolor", "pgfplotsstackedplots", "pgfplotsplothandlers", "pgfplotsmeshplothandler", "pgfplotsmeshplotimage",
        "pgfplots.scaling", "pgfplotscolormap", "pgfplotsticks", "pgfplots.paths", "tikzlibraryplotmarks",
        "fp", "fp-basic", "fp-addons", "fp-snap", "fp-exp", "fp-trigo", "fp-pas", "fp-random", "fp-eqn", "fp-upn",
        "fp-eval", "caption3", "ltxcmds-x", "inputenc-x", "url-x", "bm-x", "unicode-math-xetex", "unicode-math-luatex",
        "xunicode", "xltxtra", "realscripts", "metalogo", "translator", "tabu", "naturalnames",
    ]

    /// Engine-specific packages.
    static let xetexOnly: Set<String> = ["fontspec", "unicode-math", "polyglossia", "xunicode", "xltxtra", "xeCJK", "mathspec", "fontsetup"]
    static let luatexOnly: Set<String> = ["luacode", "luatextra", "luaotfload", "lua-visual-debug", "luatexja", "lualatex-math", "luacolor"]
    static let pdftexOnly: Set<String> = ["pdftexcmds-x"]

    static func read(_ src: PDFSource) -> SourceMetadata {
        var m = SourceMetadata()
        let info = src.info
        func get(_ k: String) -> String? {
            info.first { $0.key.caseInsensitiveCompare(k) == .orderedSame }?.value
        }
        m.producer = get("Producer"); m.creator = get("Creator"); m.title = get("Title")
        m.author = get("Author"); m.subject = get("Subject"); m.keywords = get("Keywords")
        let prod = (m.producer ?? "") + " " + (m.creator ?? "")
        let pl = prod.lowercased()
        if pl.contains("xetex") || pl.contains("xdvipdfmx") || pl.contains("tectonic") { m.engine = "xelatex" }
        else if pl.contains("luatex") || pl.contains("lualatex") || pl.contains("luahbtex") { m.engine = "lualatex" }
        else if pl.contains("pdftex") || pl.contains("pdflatex") { m.engine = "pdflatex" }
        else if pl.contains("dvips") || pl.contains("dvipdfm") { m.engine = "pdflatex" }

        // Every Info key that names packages, a class or a preamble.
        for (key, value) in info.sorted(by: { $0.key < $1.key }) {
            let k = key.lowercased()
            if k.contains("preamble") { m.preamble = value; continue }
            if k.contains("package") || k.contains("usepackage") || k == "sty" || k == "files" || k == "filelist" {
                m.absorb(list: value)
            } else if k == "documentclass" || k == "class" || k == "doclass" || k == "latexclass" {
                m.absorb(classSpec: value)
            } else if k == "classoptions" || k == "documentclassoptions" {
                m.classOptions += value.split(whereSeparator: { ",; ".contains($0) }).map { String($0) }
            }
        }
        // "Packages: a, b" inside Keywords or Subject.
        for text in [m.keywords, m.subject].compactMap({ $0 }) {
            if let r = text.range(of: #"(?i)packages?\s*[:=]\s*"#, options: .regularExpression) {
                let rest = text[r.upperBound...]
                let end = rest.firstIndex(of: "\n") ?? rest.endIndex
                m.absorb(list: String(rest[..<end]))
            }
        }
        // XMP: any element or attribute whose local name mentions packages.
        if let xmp = src.xmp {
            m.absorbXMP(xmp)
        }
        if let p = m.preamble { m.absorb(preamble: p) }
        m.packages = SourceMetadata.dedupe(m.packages)
        // Metadata is data, never executable TeX. Keep only simple declarative options.
        m.packages = m.packages.prefix(128).map { PackageUse(name: $0.name, options: safeOptions($0.options)) }
        m.classOptions = m.classOptions.filter { safeOptions($0) == $0 }.prefix(32).map { $0 }
        return m
    }

    static func safeOptions(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 1024,
              value.range(of: #"^[A-Za-z0-9 ,.=:+/_-]+$"#, options: .regularExpression) != nil else { return nil }
        return value
    }

    static func comment(_ value: String) -> String {
        value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0.value == 0x2028 || $0.value == 0x2029 ? " " : String($0) }.joined()
    }

    mutating func absorb(classSpec: String) {
        let s = classSpec.trimmingCharacters(in: .whitespacesAndNewlines)
        // "[11pt,a4paper]{article}", "article[11pt]", "article"
        if let m = s.range(of: #"^\[([^\]]*)\]\s*\{([^}]*)\}"#, options: .regularExpression) {
            let inner = String(s[m])
            let opts = inner.drop(while: { $0 != "[" }).dropFirst().prefix(while: { $0 != "]" })
            let name = inner.drop(while: { $0 != "{" }).dropFirst().prefix(while: { $0 != "}" })
            documentClass = String(name); classOptions += opts.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else if let open = s.firstIndex(of: "["), let close = s.firstIndex(of: "]"), open < close {
            documentClass = String(s[..<open]).trimmingCharacters(in: .whitespaces)
            classOptions += s[s.index(after: open)..<close].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        } else {
            documentClass = s.trimmingCharacters(in: CharacterSet(charactersIn: "{} "))
        }
    }

    /// A list of packages in any of the usual spellings: "a, b; c", "a[opt] b", "\usepackage[o]{a,b}",
    /// "[o]{a}", or LaTeX's own file list ("article.cls size11.clo amsmath.sty …").
    mutating func absorb(list: String) {
        var text = list
        // \usepackage[...]{a,b} commands.
        let cmd = try! NSRegularExpression(pattern: #"\\(?:usepackage|RequirePackage)\s*(?:\[([^\]]*)\])?\s*\{([^}]*)\}"#)
        let ns = NSString(string: text)
        var found = false
        for match in cmd.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            found = true
            let opts = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : nil
            for name in ns.substring(with: match.range(at: 2)).split(separator: ",") {
                add(String(name), options: opts)
            }
        }
        if let dc = try? NSRegularExpression(pattern: #"\\documentclass\s*(\[[^\]]*\])?\s*\{([^}]*)\}"#),
           let match = dc.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            absorb(classSpec: ns.substring(with: match.range).replacingOccurrences(of: "\\documentclass", with: ""))
        }
        if found { return }
        // Never mistake braces belonging to an arbitrary TeX command for a package name.
        // A raw preamble may contain anything; only explicit package/class declarations count.
        if text.contains("\\") {
            let simple = text.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
            for item in simple.split(whereSeparator: { ",; \t\r\n".contains($0) }) {
                let token = String(item)
                if !token.contains("\\"), !token.contains("{"), !token.contains("}") { add(token, options: nil) }
            }
            return
        }
        // "[opts]{name}" items.
        let braced = try! NSRegularExpression(pattern: #"(?:\[([^\]]*)\])?\{([^}]*)\}"#)
        let bm = braced.matches(in: text, range: NSRange(location: 0, length: ns.length))
        if !bm.isEmpty {
            for match in bm {
                let opts = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : nil
                for name in ns.substring(with: match.range(at: 2)).split(separator: ",") { add(String(name), options: opts) }
            }
            return
        }
        // Plain names, possibly with [options] or (options) after them. Separators: , ; whitespace.
        text = text.replacingOccurrences(of: "\n", with: " ")
        var i = text.startIndex
        var name = ""
        var pending: String?    // "[opts]name": options written before the name
        func flush(_ opts: String?) {
            let n = name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { add(n, options: opts ?? pending); pending = nil }
            name = ""
        }
        while i < text.endIndex {
            let c = text[i]
            if c == "[" || c == "(" {
                let close: Character = c == "[" ? "]" : ")"
                if let end = text[i...].firstIndex(of: close) {
                    let inner = String(text[text.index(after: i)..<end])
                    if name.trimmingCharacters(in: .whitespaces).isEmpty { pending = inner } else { flush(inner) }
                    i = text.index(after: end)
                    continue
                }
            }
            if c == "," || c == ";" || c == " " || c == "\t" { flush(nil) } else { name.append(c) }
            i = text.index(after: i)
        }
        flush(nil)
    }

    private mutating func add(_ raw: String, options: String?) {
        var n = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'{}"))
        guard !n.isEmpty else { return }
        let lower = n.lowercased()
        // LaTeX file lists: classes, size options and package files.
        if lower.hasSuffix(".cls") {
            if documentClass == nil { documentClass = String(n.dropLast(4)) }
            return
        }
        if lower.hasSuffix(".clo") {
            let base = String(lower.dropLast(4))
            if let r = base.range(of: #"(size|bk|art|rep)(\d+)$"#, options: .regularExpression) {
                let digits = base[r].filter { $0.isNumber }
                if !classOptions.contains("\(digits)pt") { classOptions.append("\(digits)pt") }
            }
            return
        }
        if lower.hasSuffix(".sty") { n = String(n.dropLast(4)) }
        else if lower.contains(".") { return }   // .def, .cfg, .fd, .tex …: not packages
        guard n.range(of: #"^[A-Za-z][A-Za-z0-9\-_]*$"#, options: .regularExpression) != nil else { return }
        if SourceMetadata.internalPackages.contains(n) { return }
        if n.hasPrefix("tikzlibrary") || n.hasPrefix("pgflibrary") || n.hasPrefix("pgfplotslibrary") { return }
        packages.append(PackageUse(name: n, options: options?.trimmingCharacters(in: .whitespaces).nilIfEmpty))
    }

    mutating func absorb(preamble p: String) {
        let declarations = try! NSRegularExpression(pattern: #"\\(?:usepackage|RequirePackage|documentclass)\s*(?:\[[^\]]*\])?\s*\{[^}]*\}"#)
        let ns = NSString(string: p)
        for match in declarations.matches(in: p, range: NSRange(location: 0, length: ns.length)) { absorb(list: ns.substring(with: match.range)) }
    }

    mutating func absorbXMP(_ xmp: String) {
        // Elements: <ns:LaTeXPackages>…</ns:LaTeXPackages>, possibly with rdf:li children.
        let el = try! NSRegularExpression(pattern: #"<([A-Za-z0-9_\-]+:)?([A-Za-z0-9_\-]*[Pp]ackages?[A-Za-z0-9_\-]*)(\s[^>]*)?>([\s\S]*?)</\1?\2>"#)
        let ns = NSString(string: xmp)
        for match in el.matches(in: xmp, range: NSRange(location: 0, length: ns.length)) {
            var body = ns.substring(with: match.range(at: 4))
            body = body.replacingOccurrences(of: #"<[^>]+>"#, with: ",", options: .regularExpression)
            absorb(list: SourceMetadata.unescapeXML(body))
        }
        let attr = try! NSRegularExpression(pattern: #"\s([A-Za-z0-9_\-]+:)?([A-Za-z0-9_\-]*[Pp]ackages?)\s*=\s*"([^"]*)""#)
        for match in attr.matches(in: xmp, range: NSRange(location: 0, length: ns.length)) {
            absorb(list: SourceMetadata.unescapeXML(ns.substring(with: match.range(at: 3))))
        }
        let pre = try! NSRegularExpression(pattern: #"<([A-Za-z0-9_\-]+:)?([A-Za-z]*[Pp]reamble)(\s[^>]*)?>([\s\S]*?)</\1?\2>"#)
        if let match = pre.firstMatch(in: xmp, range: NSRange(location: 0, length: ns.length)), preamble == nil {
            preamble = SourceMetadata.unescapeXML(ns.substring(with: match.range(at: 4)))
        }
        let cls = try! NSRegularExpression(pattern: #"<([A-Za-z0-9_\-]+:)?(DocumentClass|documentclass|Class)(\s[^>]*)?>([^<]*)</"#)
        if let match = cls.firstMatch(in: xmp, range: NSRange(location: 0, length: ns.length)), documentClass == nil {
            absorb(classSpec: SourceMetadata.unescapeXML(ns.substring(with: match.range(at: 4))))
        }
    }

    static func unescapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#xA;", with: "\n").replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func dedupe(_ ps: [PackageUse]) -> [PackageUse] {
        var seen: [String: Int] = [:]
        var out: [PackageUse] = []
        for p in ps {
            if let i = seen[p.name] {
                if out[i].options == nil, let o = p.options { out[i].options = o }
                continue
            }
            seen[p.name] = out.count
            out.append(p)
        }
        return out
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
