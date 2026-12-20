import Foundation

enum Align { case justified, center, right, quote }

struct DisplayRow {
    var glyphs: [Glyph]
    var number: String?
    var alignX: Double?      // x of the relation the rows align on
}

final class DisplayBlock {
    var rows: [DisplayRow]
    var rules: [Rule]
    var box: Box
    var page: Int
    init(rows: [DisplayRow], rules: [Rule], box: Box, page: Int) { self.rows = rows; self.rules = rules; self.box = box; self.page = page }
}

final class ListItem {
    var label: String
    var lines: [TextLine]
    var children: [ListBlock] = []
    init(label: String, lines: [TextLine]) { self.label = label; self.lines = lines }
}

final class ListBlock {
    enum Kind { case itemize, enumerate, description }
    var kind: Kind
    var items: [ListItem] = []
    var textX: Double
    var level: Int
    init(kind: Kind, textX: Double, level: Int) { self.kind = kind; self.textX = textX; self.level = level }
}

final class TableBlock {
    var rows: [[[TextLine]]] = []             // rows → cells → lines
    var spans: [[Int]] = []                   // column span of each cell
    var columns: [String] = []                // l, c, r
    var verticalRules: [Int] = []             // column boundaries with a rule (0 … n)
    var ruleKinds: [Int: [String]] = [:]      // before row i: top/mid/bottom/hline/cline commands
    var box: Box
    var caption: [TextLine] = []
    var captionAbove = true
    var booktabs = false
    var number: String?
    init(box: Box) { self.box = box }
}

final class FigureBlock {
    var regions: [GraphicsRegion]
    var caption: [TextLine] = []
    var captionAbove = false
    var number: String?
    var subcaptions: [[TextLine]] = []
    var framed: (lines: [TextLine], box: Box)?
    init(regions: [GraphicsRegion]) { self.regions = regions }
    var box: Box { regions.reduce(framed?.box ?? Box.empty) { $0.union($1.box) } }
}

final class CodeBlock {
    var lines: [TextLine]
    var frame: Box?
    var background: RGBA?
    var numbered = false
    var numberGlyphs: [TextLine] = []
    init(lines: [TextLine]) { self.lines = lines }
}

/// A run of body content between blank lines in the source: text, displays and lists that read
/// as one paragraph.
enum ParagraphPart {
    case text([TextLine])
    case display(DisplayBlock)
    case list(ListBlock)
    case code(CodeBlock)
    case float(Element)
}

final class Element {
    enum Kind {
        case title(title: [TextLine], authors: [[[TextLine]]], date: [TextLine]?)
        case abstract([[TextLine]])
        case heading(level: Int, numbered: Bool, lines: [TextLine])
        case paragraph(parts: [ParagraphPart], indent: Bool, align: Align)
        case table(TableBlock)
        case figure(FigureBlock)
        case code(CodeBlock)
        case toc(String)
        case bibliography(heading: [TextLine], items: [(label: String, lines: [TextLine])])
        case framed(lines: [TextLine], box: Box)
        case newpage
        case runInHeading(title: [Glyph], line: TextLine)
    }
    var kind: Kind
    var page: Int
    var top: Double
    var label: String?
    var number: String?
    var floatSpec: String = "htbp"
    var wide = false
    init(_ kind: Kind, page: Int, top: Double) { self.kind = kind; self.page = page; self.top = top }

    var isFloat: Bool {
        switch kind {
        case .figure: return true
        case .table(let t): return !t.caption.isEmpty
        default: return false
        }
    }
}
