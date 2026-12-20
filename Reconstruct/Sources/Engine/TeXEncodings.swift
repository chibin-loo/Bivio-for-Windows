import Foundation

/// TeX's Type 1 math fonts (cmmi/cmsy/cmex and their Latin Modern twins) name many glyphs with
/// names outside the Adobe Glyph List, and a PDF reader then reports the character code itself.
/// These tables give those codes their meaning back (OML, OMS and OMX encodings).
enum TeXEncodings {
    // OMX (cmex): big delimiters, big operators, radicals and the pieces of extensible delimiters.
    static let omx: [UInt32: Character] = {
        let s: [(UInt32, String)] = [
            (0x00, "("), (0x01, ")"), (0x02, "["), (0x03, "]"), (0x04, "⌊"), (0x05, "⌋"), (0x06, "⌈"), (0x07, "⌉"),
            (0x08, "{"), (0x09, "}"), (0x0A, "⟨"), (0x0B, "⟩"), (0x0C, "|"), (0x0D, "‖"), (0x0E, "/"), (0x0F, "\\"),
            (0x10, "("), (0x11, ")"), (0x12, "("), (0x13, ")"), (0x14, "["), (0x15, "]"), (0x16, "⌊"), (0x17, "⌋"),
            (0x18, "⌈"), (0x19, "⌉"), (0x1A, "{"), (0x1B, "}"), (0x1C, "⟨"), (0x1D, "⟩"), (0x1E, "/"), (0x1F, "\\"),
            (0x20, "("), (0x21, ")"), (0x22, "["), (0x23, "]"), (0x24, "⌊"), (0x25, "⌋"), (0x26, "⌈"), (0x27, "⌉"),
            (0x28, "{"), (0x29, "}"), (0x2A, "⟨"), (0x2B, "⟩"), (0x2C, "/"), (0x2D, "\\"), (0x2E, "/"), (0x2F, "\\"),
            (0x30, "("), (0x31, ")"), (0x32, "["), (0x33, "]"), (0x34, "["), (0x35, "]"), (0x36, "["), (0x37, "]"),
            (0x38, "{"), (0x39, "}"), (0x3A, "{"), (0x3B, "}"), (0x3C, "{"), (0x3D, "}"), (0x3E, "{"), (0x3F, "|"),
            (0x40, "("), (0x41, ")"), (0x42, "("), (0x43, ")"), (0x44, "⟨"), (0x45, "⟩"), (0x46, "⨆"), (0x47, "⨆"),
            (0x48, "∮"), (0x49, "∮"), (0x4A, "⨀"), (0x4B, "⨀"), (0x4C, "⨁"), (0x4D, "⨁"), (0x4E, "⨂"), (0x4F, "⨂"),
            (0x50, "∑"), (0x51, "∏"), (0x52, "∫"), (0x53, "⋃"), (0x54, "⋂"), (0x55, "⨄"), (0x56, "⋀"), (0x57, "⋁"),
            (0x58, "∑"), (0x59, "∏"), (0x5A, "∫"), (0x5B, "⋃"), (0x5C, "⋂"), (0x5D, "⨄"), (0x5E, "⋀"), (0x5F, "⋁"),
            (0x60, "∐"), (0x61, "∐"), (0x62, "ˆ"), (0x63, "ˆ"), (0x64, "ˆ"), (0x65, "˜"), (0x66, "˜"), (0x67, "˜"),
            (0x68, "["), (0x69, "]"), (0x6A, "⌊"), (0x6B, "⌋"), (0x6C, "⌈"), (0x6D, "⌉"), (0x6E, "{"), (0x6F, "}"),
            (0x70, "√"), (0x71, "√"), (0x72, "√"), (0x73, "√"), (0x74, "√"), (0x75, "√"), (0x76, "√"), (0x77, "‖"),
            (0x78, "↑"), (0x79, "↓"), (0x7A, "⏟"), (0x7B, "⏟"), (0x7C, "⏞"), (0x7D, "⏞"), (0x7E, "⇑"), (0x7F, "⇓"),
        ]
        var d: [UInt32: Character] = [:]
        for (k, v) in s { d[k] = Character(v) }
        return d
    }()
    /// Codes of OMX glyphs that are pieces of a taller delimiter, radical or brace.
    static let omxPieces: Set<UInt32> = Set(Array(0x30...0x43) + [0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F, 0x0C, 0x0D])

    // OMS (cmsy): symbols. Only codes a reader cannot have reported correctly are listed.
    static let oms: [UInt32: Character] = {
        let s: [(UInt32, String)] = [
            (0x00, "−"), (0x01, "⋅"), (0x02, "×"), (0x03, "∗"), (0x04, "÷"), (0x05, "⋄"), (0x06, "±"), (0x07, "∓"),
            (0x08, "⊕"), (0x09, "⊖"), (0x0A, "⊗"), (0x0B, "⊘"), (0x0C, "⊙"), (0x0D, "◯"), (0x0E, "∘"), (0x0F, "•"),
            (0x10, "≍"), (0x11, "≡"), (0x12, "⊆"), (0x13, "⊇"), (0x14, "≤"), (0x15, "≥"), (0x16, "⪯"), (0x17, "⪰"),
            (0x18, "∼"), (0x19, "≈"), (0x1A, "⊂"), (0x1B, "⊃"), (0x1C, "≪"), (0x1D, "≫"), (0x1E, "≺"), (0x1F, "≻"),
            (0x20, "←"), (0x21, "→"), (0x22, "↑"), (0x23, "↓"), (0x24, "↔"), (0x25, "↗"), (0x26, "↘"), (0x27, "≃"),
            (0x28, "⇐"), (0x29, "⇒"), (0x2A, "⇑"), (0x2B, "⇓"), (0x2C, "⇔"), (0x2D, "↖"), (0x2E, "↙"), (0x2F, "∝"),
            (0x30, "′"), (0x31, "∞"), (0x32, "∈"), (0x33, "∋"), (0x34, "△"), (0x35, "▽"), (0x36, "̸"), (0x37, "↦"),
            (0x38, "∀"), (0x39, "∃"), (0x3A, "¬"), (0x3B, "∅"), (0x3C, "ℜ"), (0x3D, "ℑ"), (0x3E, "⊤"), (0x3F, "⊥"),
            (0x40, "ℵ"), (0x5B, "∪"), (0x5C, "∩"), (0x5D, "⊎"), (0x5E, "∧"), (0x5F, "∨"), (0x60, "⊢"), (0x61, "⊣"),
            (0x62, "⌊"), (0x63, "⌋"), (0x64, "⌈"), (0x65, "⌉"), (0x66, "{"), (0x67, "}"), (0x68, "⟨"), (0x69, "⟩"),
            (0x6B, "‖"), (0x6C, "↕"), (0x6D, "⇕"), (0x6F, "≀"), (0x70, "√"), (0x71, "⨿"), (0x72, "∇"),
            (0x73, "∫"), (0x74, "⊔"), (0x75, "⊓"), (0x76, "⊑"), (0x77, "⊒"), (0x78, "§"), (0x79, "†"), (0x7A, "‡"),
            (0x7B, "¶"), (0x7C, "♣"), (0x7D, "♢"), (0x7E, "♡"), (0x7F, "♠"),
        ]
        var d: [UInt32: Character] = [:]
        for (k, v) in s { d[k] = Character(v) }
        return d
    }()

    // OML (cmmi): Greek and a few symbols. Letters and old-style digits read correctly already.
    static let oml: [UInt32: Character] = {
        let s: [(UInt32, String)] = [
            (0x00, "Γ"), (0x01, "Δ"), (0x02, "Θ"), (0x03, "Λ"), (0x04, "Ξ"), (0x05, "Π"), (0x06, "Σ"), (0x07, "Υ"),
            (0x08, "Φ"), (0x09, "Ψ"), (0x0A, "Ω"), (0x0B, "α"), (0x0C, "β"), (0x0D, "γ"), (0x0E, "δ"), (0x0F, "ϵ"),
            (0x10, "ζ"), (0x11, "η"), (0x12, "θ"), (0x13, "ι"), (0x14, "κ"), (0x15, "λ"), (0x16, "μ"), (0x17, "ν"),
            (0x18, "ξ"), (0x19, "π"), (0x1A, "ρ"), (0x1B, "σ"), (0x1C, "τ"), (0x1D, "υ"), (0x1E, "ϕ"), (0x1F, "χ"),
            (0x20, "ψ"), (0x21, "ω"), (0x22, "ε"), (0x23, "ϑ"), (0x24, "ϖ"), (0x25, "ϱ"), (0x26, "ς"), (0x27, "φ"),
            (0x28, "↼"), (0x29, "↽"), (0x2A, "⇀"), (0x2B, "⇁"), (0x2E, "▷"), (0x2F, "◁"),
            (0x3F, "⋆"), (0x40, "∂"), (0x5B, "♭"), (0x5C, "♮"), (0x5D, "♯"), (0x5E, "⌣"), (0x5F, "⌢"), (0x60, "ℓ"),
            (0x7B, "ı"), (0x7C, "ȷ"), (0x7D, "℘"), (0x7E, "⃗"), (0x7F, "⁀"),
        ]
        var d: [UInt32: Character] = [:]
        for (k, v) in s { d[k] = Character(v) }
        return d
    }()

    /// Is this a TeX Type 1 math font in one of the classic encodings?
    static func isClassic(_ s: FontStyle) -> Bool {
        guard s.math != nil, s.math != .unicode, !s.opentype, !s.trustUnicode else { return false }
        switch s.family {
        case .computerModern, .latinModern: return true
        default: return s.name.uppercased().hasPrefix("CM") || s.name.uppercased().hasPrefix("LMMATH")
        }
    }

    /// Pieces of extensible delimiters: Unicode's own (⎛⎜⎝…) and the private-use codes of Adobe's
    /// Symbol font that readers give TeX's cmex pieces (parenlefttp → U+F8EB …).
    static let pieces: [UInt32: Character] = {
        var d: [UInt32: Character] = [:]
        let s: [(ClosedRange<UInt32>, Character)] = [
            (0x239B...0x239D, "("), (0x239E...0x23A0, ")"), (0x23A1...0x23A3, "["), (0x23A4...0x23A6, "]"),
            (0x23A7...0x23A9, "{"), (0x23AA...0x23AA, "{"), (0x23AB...0x23AD, "}"), (0x23AE...0x23AE, "∫"),
            (0x2320...0x2321, "∫"), (0x23B7...0x23B7, "√"),
            (0xF8EB...0xF8ED, "("), (0xF8F6...0xF8F8, ")"), (0xF8EE...0xF8F0, "["), (0xF8F9...0xF8FB, "]"),
            (0xF8F1...0xF8F4, "{"), (0xF8FC...0xF8FE, "}"), (0xF8E6...0xF8E7, "|"), (0xF8E5...0xF8E5, "√"), (0xF8F5...0xF8F5, "∫"),
        ]
        for (r, c) in s { for v in r { d[v] = c } }
        return d
    }()

    /// Fixes one glyph's text. Returns the new text and whether it is a piece of a bigger delimiter.
    static func decode(_ text: String, style s: FontStyle) -> (String, Bool) {
        if let sc = text.unicodeScalars.first, text.unicodeScalars.count == 1, let c = pieces[sc.value] { return (String(c), true) }

        guard isClassic(s), let scalar = text.unicodeScalars.first, text.unicodeScalars.count == 1 else { return (text, false) }
        let v = scalar.value
        switch s.math {
        case .bigSymbols?:
            if v < 0x80, let c = omx[v] { return (String(c), omxPieces.contains(v)) }
        case .symbols?:
            // A reader that knew the glyph name gives Unicode; ASCII here is the bare code, except for
            // the four names that do map to ASCII: bar, backslash, braceleft and braceright.
            if v < 0x20, let c = oms[v] { return (String(c), false) }
            if v >= 0x20 && v < 0x80 {
                let isLetter = (0x41...0x5A).contains(v)
                if !isLetter && ![0x7C, 0x5C, 0x7B, 0x7D].contains(v), let c = oms[v] { return (String(c), false) }
            }
        case .italic?:
            // cmmi's comma, period, slash and angle brackets have standard names; only codes whose
            // names are not standard come through as the code.
            if v < 0x20, let c = oml[v] { return (String(c), false) }
            if [0x28, 0x29, 0x2A, 0x2B, 0x3F, 0x40, 0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60, 0x7B, 0x7C, 0x7D, 0x7E, 0x7F].contains(v), let c = oml[v] {
                return (String(c), false)
            }
            // The Adobe names give TeX's \phi (ϕ) and \varphi (φ) the other one's code point.
            if text == "φ" { return ("ϕ", false) }
            if text == "ϕ" { return ("φ", false) }
        default:
            break
        }
        return (text, false)
    }
}
