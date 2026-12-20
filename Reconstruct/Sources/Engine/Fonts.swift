import Foundation

/// Which LaTeX font setup a PDF font comes from.
enum FontFamily: Hashable {
    case computerModern, ecFonts, latinModern, times, palatino, helvetica, courier, charter,
         libertine, utopia, garamond, kpfonts, other(String)

    var key: String {
        switch self {
        case .computerModern: return "cm"
        case .ecFonts: return "ec"
        case .latinModern: return "lm"
        case .times: return "times"
        case .palatino: return "palatino"
        case .helvetica: return "helvetica"
        case .courier: return "courier"
        case .charter: return "charter"
        case .libertine: return "libertine"
        case .utopia: return "utopia"
        case .garamond: return "garamond"
        case .kpfonts: return "kpfonts"
        case .other(let s): return "other:" + s
        }
    }
}

/// Math alphabets that tell a glyph came from math mode.
enum MathAlphabet: Hashable {
    case italic        // cmmi, LM math italic, NewTX math italic
    case symbols       // cmsy
    case bigSymbols    // cmex (big operators and delimiters)
    case blackboard    // msbm
    case ams           // msam
    case fraktur       // eufm
    case script        // rsfs
    case unicode       // one OpenType math font (unicode-math)
}

struct FontStyle: Hashable {
    var family: FontFamily
    var bold = false
    var italic = false
    var slanted = false
    var smallCaps = false
    var mono = false
    var sans = false
    var math: MathAlphabet?
    var opentype = false   // an OpenType or TrueType font (XeTeX/LuaTeX through fontspec)
    var trustUnicode = false   // the PDF maps its codes to Unicode (a ToUnicode map)
    var name: String

    var isText: Bool { math == nil }
}

enum FontClassifier {
    static func classify(_ f: FontFace) -> FontStyle {
        let name = f.name
        let n = name.uppercased()
        var s = FontStyle(family: .other(familyName(name)), name: name)
        let flags = Int(f.flags)
        s.mono = flags & 1 != 0
        if flags & 0x40000 != 0 { s.bold = true }

        // Computer Modern (Type 1, OT1 and OMS/OML/OMX).
        if let m = n.range(of: #"^CM([A-Z]+)(\d+)$"#, options: .regularExpression) {
            let code = String(n[m].dropFirst(2).prefix { $0.isLetter })
            s.family = .computerModern
            applyCMCode(code, to: &s)
            return s
        }
        // AMS and other TeX math fonts.
        if n.hasPrefix("MSBM") { s.family = .computerModern; s.math = .blackboard; return s }
        if n.hasPrefix("MSAM") { s.family = .computerModern; s.math = .ams; return s }
        if n.hasPrefix("EUFM") || n.hasPrefix("EUFB") { s.family = .computerModern; s.math = .fraktur; s.bold = n.hasPrefix("EUFB"); return s }
        if n.hasPrefix("RSFS") { s.family = .computerModern; s.math = .script; return s }
        // EC / cm-super fonts (T1 encoding): SFRM1000, SFBX1200 …
        if let m = n.range(of: #"^SF([A-Z]{2})\d+$"#, options: .regularExpression) {
            let code = String(n[m].dropFirst(2).prefix(2))
            s.family = .ecFonts
            switch code {
            case "BX", "BI": s.bold = true; s.italic = code == "BI"
            case "TI": s.italic = true
            case "SL": s.slanted = true
            case "CC": s.smallCaps = true
            case "XC": s.smallCaps = true; s.bold = true
            case "SS": s.sans = true
            case "SX": s.sans = true; s.bold = true
            case "SI": s.sans = true; s.slanted = true
            case "TT": s.mono = true
            case "IT": s.mono = true; s.italic = true
            default: break
            }
            return s
        }
        // Latin Modern (Type 1 from lmodern, or OpenType from fontspec).
        if n.hasPrefix("LM") || n.hasPrefix("LATINMODERN") {
            s.family = .latinModern
            if n.contains("MATH") {
                if n.contains("LATINMODERNMATH") || n.hasPrefix("LATINMODERN") { s.math = .unicode; s.opentype = true }
                else if n.contains("ITALIC") { s.math = .italic }
                else if n.contains("SYMBOLS") { s.math = .symbols }
                else if n.contains("EXTENSION") { s.math = .bigSymbols }
                else { s.math = .italic }
                return s
            }
            if n.contains("MONO") { s.mono = true }
            if n.contains("SANS") { s.sans = true }
            if n.contains("CAPS") { s.smallCaps = true }
            if n.contains("BOLD") || n.contains("DEMI") || n.contains("DUNHILL") && n.contains("BOLD") { s.bold = true }
            if n.contains("ITALIC") || n.contains("OBLIQUE") { s.italic = true }
            if n.contains("SLANTED") { s.slanted = true }
            return s
        }
        // OpenType / TrueType math fonts used through unicode-math.
        if n.contains("MATH") && (n.contains("STIX") || n.contains("XITS") || n.contains("TEXGYRE") || n.contains("CAMBRIA")
                                  || n.contains("LIBERTINUS") || n.contains("FIRA") || n.contains("ASANA") || n.contains("EULER")
                                  || n.contains("GARAMOND") || n.contains("NEWCM") || n.contains("NEWCOMPUTERMODERN")) {
            s.math = .unicode; s.opentype = true
            s.family = n.contains("TERMES") || n.contains("STIX") || n.contains("XITS") ? .times
                : n.contains("PAGELLA") ? .palatino : n.contains("NEWCM") || n.contains("NEWCOMPUTERMODERN") ? .latinModern : s.family
            return s
        }
        // Math fonts of newtx/newpx/mathptmx/mathpazo/txfonts/pxfonts.
        if n.hasPrefix("NEWTXMI") || n.hasPrefix("NEWPXMI") || n.hasPrefix("TXMI") || n.hasPrefix("PXMI") || n.hasPrefix("RTXMI")
            || n.hasPrefix("ZTMMI") || n.hasPrefix("PAZOMATH") && n.contains("ITALIC") || n.hasPrefix("RPXMI") || n.hasPrefix("ZPLMI") {
            s.family = n.contains("PX") || n.contains("PAZO") || n.contains("ZPL") ? .palatino : .times
            s.math = .italic; s.bold = n.contains("BOLD") || n.contains("MIB"); return s
        }
        if n.hasPrefix("TXSYS") || n.hasPrefix("PXSYS") || n.hasPrefix("TXSY") || n.hasPrefix("PXSY") || n.hasPrefix("NEWTXSY")
            || n.hasPrefix("ZTMSY") || n.hasPrefix("ZPLSY") || n == "PAZOMATH" || n.hasPrefix("PAZOMATH-") {
            s.family = n.contains("PX") || n.contains("PAZO") || n.contains("ZPL") ? .palatino : .times
            s.math = .symbols; return s
        }
        if n.hasPrefix("TXEX") || n.hasPrefix("PXEX") || n.hasPrefix("ZTMEX") || n.hasPrefix("ZPLEX") || n.hasPrefix("NEWTXEX") {
            s.family = n.contains("PX") || n.contains("ZPL") ? .palatino : .times; s.math = .bigSymbols; return s
        }
        if n.hasPrefix("TXMIA") || n.hasPrefix("PXMIA") || n.hasPrefix("TXSYA") || n.hasPrefix("PXSYA") || n.hasPrefix("TXSYB") || n.hasPrefix("PXSYB") {
            s.family = n.contains("PX") ? .palatino : .times; s.math = .ams; return s
        }
        if n.hasPrefix("SYMBOL") || n.hasPrefix("STANDARDSYM") || n.hasPrefix("USYMBOL") || n == "SYMBOLMT" {
            // Adobe's Symbol font (mathptmx, mathpazo): Greek and symbols with standard names.
            s.math = .symbols; s.trustUnicode = true; return s
        }

        // Text families by name.
        let families: [(String, FontFamily)] = [
            ("NIMBUSROMNO9L", .times), ("NIMBUSROMAN", .times), ("TEXGYRETERMES", .times), ("TIMES", .times),
            ("NEWTX", .times), ("STIXTWOTEXT", .times), ("STIX", .times), ("NIMBUSROM", .times),
            ("URWPALLADIO", .palatino), ("P052", .palatino), ("TEXGYREPAGELLA", .palatino), ("PALATINO", .palatino),
            ("NEWPX", .palatino), ("PALLADIO", .palatino),
            ("NIMBUSSANL", .helvetica), ("NIMBUSSANS", .helvetica), ("TEXGYREHEROS", .helvetica), ("HELVETICA", .helvetica),
            ("ARIAL", .helvetica),
            ("NIMBUSMONL", .courier), ("NIMBUSMONO", .courier), ("TEXGYRECURSOR", .courier), ("COURIER", .courier),
            ("CHARTER", .charter), ("XCHARTER", .charter),
            ("LINLIBERTINE", .libertine), ("LIBERTINUS", .libertine), ("LIBERTINE", .libertine),
            ("UTOPIA", .utopia), ("FOURIER", .utopia),
            ("EBGARAMOND", .garamond), ("GARAMOND", .garamond),
            ("KPROMAN", .kpfonts), ("KPMONO", .kpfonts), ("KPSANS", .kpfonts),
        ]
        for (prefix, fam) in families where n.replacingOccurrences(of: " ", with: "").hasPrefix(prefix) {
            s.family = fam
            break
        }
        if case .other = s.family {
            if n.contains("MONO") || n.contains("CODE") || n.contains("MENLO") || n.contains("CONSOL") || n.contains("INCONSOLATA") { s.mono = true }
            if n.contains("SANS") || n.contains("HELV") || n.contains("ARIAL") { s.sans = true }
            s.opentype = true
        }
        if s.family == .helvetica { s.sans = true }
        if s.family == .courier { s.mono = true }
        if n.contains("MONO") || n.contains("KPMONO") { s.mono = true }
        if n.contains("SANS") && s.family != .helvetica { s.sans = true }
        // Weight and shape from the style part of the name.
        let style = n.components(separatedBy: CharacterSet(charactersIn: "-,")).dropFirst().joined()
        let whole = style.isEmpty ? n : style
        if whole.range(of: #"BOLD|BLACK|HEAVY|SEMIBOLD|DEMI|MEDI(?!UM)|BD\b|-B$"#, options: .regularExpression) != nil
            || f.weight >= 600 { s.bold = true }
        if whole.range(of: #"ITAL|OBLIQUE|SLANT|\bIT\b|-I$|ITA$|KURSIV"#, options: .regularExpression) != nil || f.italicAngle != 0 {
            if whole.contains("SLANT") || whole.contains("OBLIQUE") { s.slanted = true } else { s.italic = true }
        }
        if whole.contains("CAPS") || whole.hasSuffix("SC") || whole.contains("SMALLCAP") { s.smallCaps = true }
        return s
    }

    private static func applyCMCode(_ code: String, to s: inout FontStyle) {
        switch code {
        case "R", "U": if code == "U" { s.italic = true }
        case "BX", "B": s.bold = true
        case "TI": s.italic = true
        case "BXTI": s.bold = true; s.italic = true
        case "SL": s.slanted = true
        case "BXSL": s.bold = true; s.slanted = true
        case "SS": s.sans = true
        case "SSBX", "SSDC": s.sans = true; s.bold = true
        case "SSI": s.sans = true; s.slanted = true
        case "TT", "VTT": s.mono = true
        case "ITT": s.mono = true; s.italic = true
        case "SLTT": s.mono = true; s.slanted = true
        case "TCSC", "CSC": s.smallCaps = true
        case "MI": s.math = .italic
        case "MIB": s.math = .italic; s.bold = true
        case "SY": s.math = .symbols
        case "BSY": s.math = .symbols; s.bold = true
        case "EX": s.math = .bigSymbols
        case "FIB", "FF", "DUNH", "INCH", "TEX": break
        default: break
        }
    }

    static func familyName(_ name: String) -> String {
        var base = name
        if let dash = base.firstIndex(of: "-") { base = String(base[..<dash]) }
        if let comma = base.firstIndex(of: ",") { base = String(base[..<comma]) }
        // "SourceSerifPro" → "Source Serif Pro"
        var out = ""
        for (i, ch) in base.enumerated() {
            if i > 0, ch.isUppercase, let last = out.last, last.isLowercase { out.append(" ") }
            out.append(ch)
        }
        return out
    }
}

/// Font sizes of the standard classes, \tiny … \Huge, for 10, 11 and 12 pt.
enum SizeCommands {
    /// The main font's scale (helvet's [scaled] sets text at 0.95 of the nominal size).
    static var scale = 1.0
    static let names = ["\\tiny", "\\scriptsize", "\\footnotesize", "\\small", "\\normalsize", "\\large", "\\Large", "\\LARGE", "\\huge", "\\Huge"]
    static func table(base: Int) -> [Double] {
        switch base {
        case 11: return [6, 8, 9, 10, 10.95, 12, 14.4, 17.28, 20.74, 24.88]
        case 12: return [6, 8, 10, 10.95, 12, 14.4, 17.28, 20.74, 24.88, 24.88]
        default: return [5, 7, 8, 9, 10, 12, 14.4, 17.28, 20.74, 24.88]
        }
    }
    /// The size command for `size` points, or nil when no standard size is within tolerance.
    /// `size` is in PDF units (bp), as measured.
    static func command(for sizeBP: Double, base: Int, tolerance: Double = 0.25) -> String? {
        let size = pt(sizeBP) / scale
        let t = table(base: base)
        var best: (Int, Double)?
        for (i, v) in t.enumerated() {
            let d = abs(v - size)
            if d <= tolerance, best == nil || d < best!.1 { best = (i, d) }
        }
        return best.map { names[$0.0] }
    }
    /// The index of \normalsize is 4.
    static func index(for sizeBP: Double, base: Int, tolerance: Double = 0.25) -> Int? {
        let size = pt(sizeBP) / scale
        let t = table(base: base)
        return t.enumerated().filter { abs($0.element - size) <= tolerance }.min { abs($0.element - size) < abs($1.element - size) }?.offset
    }
}
