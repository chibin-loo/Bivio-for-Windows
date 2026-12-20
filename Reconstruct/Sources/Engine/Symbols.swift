import Foundation

/// TeX's math atom classes, which decide the automatic spacing between atoms.
enum AtomClass { case ord, op, bin, rel, open, close, punct, inner }

struct MathSymbol {
    var latex: String
    var cls: AtomClass
    var package: String? = nil   // a package the command needs, e.g. amssymb
}

enum Symbols {
    static let listBullets: Set<String> = ["•", "–", "—", "-", "∗", "*", "·", "◦", "▪", "■", "►", "▶", "✓", "○", "●", "⋆", "∘", "⊳", "▸"]
    /// Unicode → math command and class. Letters and digits are handled separately.
    static let math: [Character: MathSymbol] = {
        var m: [Character: MathSymbol] = [:]
        func add(_ cls: AtomClass, _ pairs: [(String, String)], _ pkg: String? = nil) {
            for (u, l) in pairs { m[Character(u)] = MathSymbol(latex: l, cls: cls, package: pkg) }
        }
        add(.rel, [("=", "="), ("<", "<"), (">", ">"), ("≤", "\\leq"), ("≥", "\\geq"), ("≠", "\\neq"), ("≈", "\\approx"),
                   ("≡", "\\equiv"), ("∼", "\\sim"), ("≃", "\\simeq"), ("≅", "\\cong"), ("∝", "\\propto"), ("∈", "\\in"),
                   ("∉", "\\notin"), ("∋", "\\ni"), ("⊂", "\\subset"), ("⊆", "\\subseteq"), ("⊃", "\\supset"), ("⊇", "\\supseteq"),
                   ("→", "\\to"), ("←", "\\leftarrow"), ("↔", "\\leftrightarrow"), ("⇒", "\\Rightarrow"), ("⇐", "\\Leftarrow"),
                   ("⇔", "\\Leftrightarrow"), ("↦", "\\mapsto"), ("⟶", "\\longrightarrow"), ("⟵", "\\longleftarrow"),
                   ("⟹", "\\Longrightarrow"), ("⟸", "\\Longleftarrow"), ("⟺", "\\Longleftrightarrow"), ("⟼", "\\longmapsto"),
                   ("↑", "\\uparrow"), ("↓", "\\downarrow"), ("⇑", "\\Uparrow"), ("⇓", "\\Downarrow"), ("↗", "\\nearrow"),
                   ("↘", "\\searrow"), ("↙", "\\swarrow"), ("↖", "\\nwarrow"), ("≪", "\\ll"), ("≫", "\\gg"), ("≺", "\\prec"),
                   ("≻", "\\succ"), ("⪯", "\\preceq"), ("⪰", "\\succeq"), ("⊢", "\\vdash"), ("⊣", "\\dashv"), ("⊨", "\\models"),
                   ("⊥", "\\perp"), ("∣", "\\mid"), ("≢", "\\not\\equiv"), ("⊄", "\\not\\subset"), ("⟷", "\\longleftrightarrow"), ("≍", "\\asymp"), ("≐", "\\doteq"), ("⋈", "\\bowtie"),
                   ("⊏", "\\sqsubset"), ("⊑", "\\sqsubseteq"), ("⊒", "\\sqsupseteq"), ("⌣", "\\smile"), ("⌢", "\\frown"),
                   ("↪", "\\hookrightarrow"), ("↩", "\\hookleftarrow"), ("⇀", "\\rightharpoonup"), ("↼", "\\leftharpoonup"),
                   ("⇌", "\\rightleftharpoons"), ("∶", ":"), ("≔", "\\coloneqq")])
        add(.rel, [("≤", "\\leq")])
        add(.rel, [("⩽", "\\leqslant"), ("⩾", "\\geqslant"), ("≲", "\\lesssim"), ("≳", "\\gtrsim"), ("≜", "\\triangleq"),
                   ("⊊", "\\subsetneq"), ("⊋", "\\supsetneq"), ("∴", "\\therefore"), ("∵", "\\because"), ("≦", "\\leqq"),
                   ("≧", "\\geqq"), ("⊩", "\\Vdash"), ("⊸", "\\multimap"), ("↠", "\\twoheadrightarrow"), ("⇝", "\\rightsquigarrow"),
                   ("≊", "\\approxeq"), ("∽", "\\backsim"), ("⋖", "\\lessdot"), ("≬", "\\between"), ("⋔", "\\pitchfork"),
                   ("⊲", "\\vartriangleleft"), ("⊳", "\\vartriangleright"), ("⊴", "\\trianglelefteq"), ("⊵", "\\trianglerighteq"),
                   ("≮", "\\nless"), ("≯", "\\ngtr"), ("≰", "\\nleq"), ("≱", "\\ngeq"), ("⊈", "\\nsubseteq"), ("⊉", "\\nsupseteq"),
                   ("∤", "\\nmid"), ("∦", "\\nparallel"), ("⇏", "\\nRightarrow"), ("↛", "\\nrightarrow")], "amssymb")
        add(.bin, [("+", "+"), ("−", "-"), ("-", "-"), ("±", "\\pm"), ("∓", "\\mp"), ("×", "\\times"), ("÷", "\\div"),
                   ("·", "\\cdot"), ("⋅", "\\cdot"), ("∘", "\\circ"), ("•", "\\bullet"), ("∙", "\\bullet"), ("⊕", "\\oplus"),
                   ("⊖", "\\ominus"), ("⊗", "\\otimes"), ("⊘", "\\oslash"), ("⊙", "\\odot"), ("∪", "\\cup"), ("∩", "\\cap"),
                   ("⊎", "\\uplus"), ("⊓", "\\sqcap"), ("⊔", "\\sqcup"), ("∧", "\\wedge"), ("∨", "\\vee"), ("∖", "\\setminus"),
                   ("†", "\\dagger"), ("‡", "\\ddagger"), ("∗", "\\ast"), ("⋆", "\\star"), ("⋄", "\\diamond"), ("◦", "\\circ"),
                   ("△", "\\bigtriangleup"), ("▽", "\\bigtriangledown"), ("◁", "\\triangleleft"), ("▷", "\\triangleright"),
                   ("≀", "\\wr"), ("⨿", "\\amalg"), ("*", "*")])
        add(.bin, [("⊠", "\\boxtimes"), ("⊞", "\\boxplus"), ("⊡", "\\boxdot"), ("⋉", "\\ltimes"), ("⋊", "\\rtimes"),
                   ("⋒", "\\Cap"), ("⋓", "\\Cup"), ("⊺", "\\intercal"), ("∔", "\\dotplus"), ("⋏", "\\curlywedge"), ("⋎", "\\curlyvee")], "amssymb")
        add(.op, [("∑", "\\sum"), ("∏", "\\prod"), ("∐", "\\coprod"), ("∫", "\\int"), ("∮", "\\oint"), ("⋃", "\\bigcup"),
                  ("⋂", "\\bigcap"), ("⨁", "\\bigoplus"), ("⨂", "\\bigotimes"), ("⨀", "\\bigodot"), ("⋁", "\\bigvee"),
                  ("⋀", "\\bigwedge"), ("⨄", "\\biguplus"), ("⨆", "\\bigsqcup")])
        add(.op, [("∬", "\\iint"), ("∭", "\\iiint")], "amsmath")
        add(.open, [("(", "("), ("[", "["), ("{", "\\{"), ("⟨", "\\langle"), ("⌊", "\\lfloor"), ("⌈", "\\lceil"), ("〈", "\\langle")])
        add(.close, [(")", ")"), ("]", "]"), ("}", "\\}"), ("⟩", "\\rangle"), ("⌋", "\\rfloor"), ("⌉", "\\rceil"), ("〉", "\\rangle"),
                     ("!", "!"), ("?", "?")])
        add(.punct, [(",", ","), (";", ";"), (".", ".")])
        add(.rel, [(":", ":")])
        add(.ord, [("∞", "\\infty"), ("∂", "\\partial"), ("∇", "\\nabla"), ("∀", "\\forall"), ("∃", "\\exists"), ("∄", "\\nexists"),
                   ("¬", "\\neg"), ("∅", "\\emptyset"), ("ℓ", "\\ell"), ("ℏ", "\\hbar"), ("ℜ", "\\Re"), ("ℑ", "\\Im"),
                   ("ℵ", "\\aleph"), ("℘", "\\wp"), ("′", "'"), ("″", "''"), ("‴", "'''"), ("∠", "\\angle"), ("⊤", "\\top"),
                   ("△", "\\triangle"), ("♠", "\\spadesuit"), ("♡", "\\heartsuit"), ("♢", "\\diamondsuit"), ("♣", "\\clubsuit"),
                   ("♭", "\\flat"), ("♮", "\\natural"), ("♯", "\\sharp"), ("…", "\\ldots"), ("⋯", "\\cdots"), ("⋮", "\\vdots"),
                   ("⋱", "\\ddots"), ("|", "|"), ("‖", "\\|"), ("∥", "\\|"), ("∆", "\\Delta"), ("Ω", "\\Omega"), ("/", "/"), ("\\", "\\backslash"), ("'", "'"), ("√", "\\surd"),
                   ("ı", "\\imath"), ("ȷ", "\\jmath"), ("%", "\\%"), ("#", "\\#"), ("&", "\\&"), ("$", "\\$"), ("°", "^\\circ"),
                   ("∡", "\\measuredangle"), ("ð", "\\eth")])
        add(.ord, [("□", "\\square"), ("■", "\\blacksquare"), ("◊", "\\lozenge"), ("★", "\\bigstar"), ("∁", "\\complement"),
                   ("ℸ", "\\daleth"), ("ℶ", "\\beth"), ("ℷ", "\\gimel"), ("ϝ", "\\digamma"), ("ϰ", "\\varkappa"),
                   ("∢", "\\sphericalangle"), ("⧫", "\\blacklozenge"), ("▲", "\\blacktriangle"), ("▼", "\\blacktriangledown"),
                   ("✓", "\\checkmark"), ("✠", "\\maltese"), ("Ⓢ", "\\circledS"), ("ℏ", "\\hbar")], "amssymb")
        // Greek
        let greek: [(String, String)] = [
            ("α", "\\alpha"), ("β", "\\beta"), ("γ", "\\gamma"), ("δ", "\\delta"), ("ϵ", "\\epsilon"), ("ε", "\\varepsilon"),
            ("ζ", "\\zeta"), ("η", "\\eta"), ("θ", "\\theta"), ("ϑ", "\\vartheta"), ("ι", "\\iota"), ("κ", "\\kappa"),
            ("λ", "\\lambda"), ("μ", "\\mu"), ("µ", "\\mu"), ("ν", "\\nu"), ("ξ", "\\xi"), ("ο", "o"), ("π", "\\pi"), ("ϖ", "\\varpi"),
            ("ρ", "\\rho"), ("ϱ", "\\varrho"), ("σ", "\\sigma"), ("ς", "\\varsigma"), ("τ", "\\tau"), ("υ", "\\upsilon"),
            ("ϕ", "\\phi"), ("φ", "\\varphi"), ("χ", "\\chi"), ("ψ", "\\psi"), ("ω", "\\omega"),
            ("Γ", "\\Gamma"), ("Δ", "\\Delta"), ("Θ", "\\Theta"), ("Λ", "\\Lambda"), ("Ξ", "\\Xi"), ("Π", "\\Pi"),
            ("Σ", "\\Sigma"), ("Υ", "\\Upsilon"), ("Φ", "\\Phi"), ("Ψ", "\\Psi"), ("Ω", "\\Omega"), ("ϒ", "\\Upsilon"),
            ("Α", "A"), ("Β", "B"), ("Ε", "E"), ("Ζ", "Z"), ("Η", "H"), ("Ι", "I"), ("Κ", "K"), ("Μ", "M"), ("Ν", "N"),
            ("Ο", "O"), ("Ρ", "P"), ("Τ", "T"), ("Χ", "X"),
        ]
        add(.ord, greek)
        return m
    }()

    /// Characters that are delimiters when they appear enlarged.
    static let delimiters: Set<Character> = ["(", ")", "[", "]", "{", "}", "|", "‖", "⟨", "⟩", "⌊", "⌋", "⌈", "⌉", "〈", "〉", "/", "\\"]
    static let bigOperators: Set<Character> = ["∑", "∏", "∐", "∫", "∮", "∬", "∭", "⋃", "⋂", "⨁", "⨂", "⨀", "⋁", "⋀", "⨄", "⨆"]
    /// Operators whose limits go above and below in display style (integrals take them as scripts).
    static let limitOperators: Set<Character> = ["∑", "∏", "∐", "⋃", "⋂", "⨁", "⨂", "⨀", "⋁", "⋀", "⨄", "⨆"]

    static let functionNames: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
        "log", "ln", "lg", "exp", "lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "dim", "ker", "deg",
        "arg", "gcd", "hom", "Pr", "mod", "argmax", "argmin",
    ]
    /// Function names that take limits below in display style.
    static let limitFunctions: Set<String> = ["lim", "liminf", "limsup", "max", "min", "sup", "inf", "det", "gcd", "Pr", "argmax", "argmin"]

    /// Math accents: the spacing or combining accent character → command.
    static let accents: [Character: String] = [
        "ˆ": "\\hat", "^": "\\hat", "\u{302}": "\\hat", "˜": "\\tilde", "~": "\\tilde", "\u{303}": "\\tilde",
        "¯": "\\bar", "\u{304}": "\\bar", "ˉ": "\\bar", "˙": "\\dot", "\u{307}": "\\dot", "¨": "\\ddot", "\u{308}": "\\ddot",
        "˘": "\\breve", "\u{306}": "\\breve", "ˇ": "\\check", "\u{30C}": "\\check", "´": "\\acute", "\u{301}": "\\acute",
        "`": "\\grave", "\u{300}": "\\grave", "\u{20D7}": "\\vec", "→": "\\vec", "˚": "\\mathring",
    ]

    /// Mathematical Alphanumeric Symbols (U+1D400…) → (alphabet command or nil for italic, ASCII letter or digit).
    static func mathAlphanumeric(_ scalar: Unicode.Scalar) -> (String?, String)? {
        let v = Int(scalar.value)
        // Letterlike holes in the block.
        let holes: [Int: (String?, String)] = [
            0x210E: (nil, "h"), 0x212C: ("\\mathcal", "B"), 0x2130: ("\\mathcal", "E"), 0x2131: ("\\mathcal", "F"),
            0x210B: ("\\mathcal", "H"), 0x2110: ("\\mathcal", "I"), 0x2112: ("\\mathcal", "L"), 0x2133: ("\\mathcal", "M"),
            0x211B: ("\\mathcal", "R"), 0x212F: ("\\mathcal", "e"), 0x210A: ("\\mathcal", "g"), 0x2134: ("\\mathcal", "o"),
            0x2102: ("\\mathbb", "C"), 0x210D: ("\\mathbb", "H"), 0x2115: ("\\mathbb", "N"), 0x2119: ("\\mathbb", "P"),
            0x211A: ("\\mathbb", "Q"), 0x211D: ("\\mathbb", "R"), 0x2124: ("\\mathbb", "Z"),
            0x212D: ("\\mathfrak", "C"), 0x210C: ("\\mathfrak", "H"), 0x2111: ("\\mathfrak", "I"), 0x211C: ("\\mathfrak", "R"),
            0x2128: ("\\mathfrak", "Z"),
        ]
        if let h = holes[v] { return h }
        if v >= 0x1D400 && v <= 0x1D6A3 {
            let styles: [String?] = ["\\mathbf", nil, "\\boldsymbol", "\\mathcal", "\\mathcal", "\\mathfrak", "\\mathbb",
                                     "\\mathfrak", "\\mathsf", "\\mathsf", "\\mathsf", "\\mathsf", "\\mathtt"]
            let offset = v - 0x1D400
            let style = offset / 52, idx = offset % 52
            guard style < styles.count else { return nil }
            let letter = idx < 26 ? Character(Unicode.Scalar(UInt8(65 + idx))) : Character(Unicode.Scalar(UInt8(97 + idx - 26)))
            return (styles[style], String(letter))
        }
        if v >= 0x1D7CE && v <= 0x1D7FF {
            let styles: [String?] = ["\\mathbf", "\\mathbb", "\\mathsf", "\\mathsf", "\\mathtt"]
            let offset = v - 0x1D7CE
            return (styles[offset / 10], String(offset % 10))
        }
        // Greek italic and bold italic (U+1D6A8…): map back through the plain Greek block.
        if v >= 0x1D6A8 && v <= 0x1D7C9 {
            let offset = (v - 0x1D6A8) % 58
            let bold = (v - 0x1D6A8) / 58 == 0 || (v - 0x1D6A8) / 58 == 2
            let base = offset < 25 ? 0x391 + offset : 0x3B1 + (offset - 26)
            guard offset != 25, let s = Unicode.Scalar(base) else { return nil }
            let ch = Character(s)
            if let sym = math[ch] { return (bold ? "\\boldsymbol" : nil, sym.latex) }
            return (nil, String(ch))
        }
        return nil
    }

    /// Text characters that need a command (beyond the ten specials).
    static let text: [Character: String] = [
        "“": "``", "”": "''", "‘": "`", "’": "'", "„": ",,", "–": "--", "—": "---", "…": "\\ldots{}",
        "\u{A0}": "~", "ﬁ": "fi", "ﬂ": "fl", "ﬀ": "ff", "ﬃ": "ffi", "ﬄ": "ffl", "ﬅ": "st", "ﬆ": "st",
        "€": "\\texteuro{}", "£": "\\pounds{}", "§": "\\S{}", "¶": "\\P{}", "©": "\\copyright{}", "®": "\\textregistered{}",
        "™": "\\texttrademark{}", "†": "\\dag{}", "‡": "\\ddag{}", "•": "\\textbullet{}", "·": "\\textperiodcentered{}",
        "°": "\\textdegree{}", "∗": "\\textasteriskcentered{}", "◦": "\\textopenbullet{}", "<": "\\textless{}", ">": "\\textgreater{}", "|": "\\textbar{}", "\"": "\\textquotedbl{}",
        "«": "\\guillemotleft{}", "»": "\\guillemotright{}", "‹": "\\guilsinglleft{}", "›": "\\guilsinglright{}",
        "¡": "!`", "¿": "?`", "−": "\\textminus{}", "×": "\\texttimes{}", "÷": "\\textdiv{}", "±": "\\textpm{}",
        "µ": "\\textmu{}", "¢": "\\textcent{}", "¥": "\\textyen{}", "‰": "\\textperthousand{}", "←": "\\textleftarrow{}",
        "→": "\\textrightarrow{}", "↑": "\\textuparrow{}", "↓": "\\textdownarrow{}", "ˆ": "\\^{}", "˜": "\\~{}",
        "\u{2009}": "\\,", "\u{2002}": "\\enspace{}", "\u{2003}": "\\quad{}", "\u{200B}": "", "\u{AD}": "",
        "ß": "\\ss{}", "æ": "\\ae{}", "Æ": "\\AE{}", "œ": "\\oe{}", "Œ": "\\OE{}", "ø": "\\o{}", "Ø": "\\O{}",
        "å": "\\aa{}", "Å": "\\AA{}", "ł": "\\l{}", "Ł": "\\L{}", "ı": "\\i{}", "ȷ": "\\j{}",
    ]

    /// Escapes text for LaTeX (outside math). Letters with accents stay UTF-8.
    static func escapeText(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "\\": out += "\\textbackslash{}"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "$": out += "\\$"
            case "&": out += "\\&"
            case "#": out += "\\#"
            case "%": out += "\\%"
            case "_": out += "\\_"
            case "^": out += "\\^{}"
            case "~": out += "\\textasciitilde{}"
            default:
                if let t = text[ch] { out += t } else { out.append(ch) }
            }
        }
        return out
    }

    /// Escapes text for \texttt or verbatim-like contexts that still go through TeX.
    static func escapeCode(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "\\": out += "\\textbackslash{}"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "$": out += "\\$"
            case "&": out += "\\&"
            case "#": out += "\\#"
            case "%": out += "\\%"
            case "_": out += "\\_"
            case "^": out += "\\^{}"
            case "~": out += "\\textasciitilde{}"
            case "<": out += "\\textless{}"
            case ">": out += "\\textgreater{}"
            case "|": out += "\\textbar{}"
            case "\"": out += "\\textquotedbl{}"
            case "-": out += "-{}"
            case "'": out += "\\textquotesingle{}"
            case "`": out += "\\textasciigrave{}"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Unicode ligatures expanded, for comparisons and plain text.
    static func expandLigatures(_ s: String) -> String {
        var out = ""
        for ch in s {
            switch ch {
            case "ﬁ": out += "fi"
            case "ﬂ": out += "fl"
            case "ﬀ": out += "ff"
            case "ﬃ": out += "ffi"
            case "ﬄ": out += "ffl"
            case "ﬅ", "ﬆ": out += "st"
            default: out.append(ch)
            }
        }
        return out
    }

    /// Spacing accent characters (as TeX's OT1 fonts draw them) → combining marks.
    static let combiningForSpacing: [Character: Character] = [
        "´": "\u{301}", "`": "\u{300}", "ˆ": "\u{302}", "^": "\u{302}", "˜": "\u{303}", "~": "\u{303}", "¨": "\u{308}",
        "¯": "\u{304}", "ˉ": "\u{304}", "˘": "\u{306}", "˙": "\u{307}", "˚": "\u{30A}", "ˇ": "\u{30C}", "¸": "\u{327}",
        "˝": "\u{30B}", "˛": "\u{328}",
    ]
}
