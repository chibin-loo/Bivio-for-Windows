import Foundation

/// A horizontal or vertical rule: a thin filled rectangle or a straight stroked line.
struct Rule {
    var box: Box
    var horizontal: Bool
    var thickness: Double
    var color: RGBA
    var page: Int
    var path: VectorPath? = nil    // the stroked line it came from (part of a drawing, maybe)
    var y: Double { box.midY }
    var x: Double { box.midX }
    var length: Double { horizontal ? box.width : box.height }
}

/// A line of text: glyphs on one baseline plus the sub- and superscripts attached to them.
final class TextLine {
    var glyphs: [Glyph]          // sorted by x
    var page: Int
    var column: Int              // 0: full width or single column, 1: left, 2: right
    var baseline: Double
    var size: Double
    var box: Box
    var left: Double             // origin of the first main glyph
    var right: Double            // end of the last glyph's advance
    var used = false
    private var cachedWords: [Word]?

    init(glyphs: [Glyph], page: Int, column: Int, baseline: Double, size: Double) {
        self.glyphs = glyphs.sorted { $0.x < $1.x || ($0.x == $1.x && $0.order < $1.order) }
        self.page = page
        self.column = column
        self.baseline = baseline
        self.size = size
        var b = Box.empty
        for g in glyphs { b = b.union(g.box) }
        box = b
        left = self.glyphs.first?.x ?? 0
        right = self.glyphs.map { $0.advance }.max() ?? 0
    }

    /// Words split at gaps wider than a fraction of the font size or where PDFium saw a space.
    var words: [Word] {
        if let w = cachedWords { return w }
        var out: [Word] = []
        var start = 0
        for i in 0..<glyphs.count {
            if i > start {
                let prev = glyphs[i - 1], g = glyphs[i]
                let gap = g.x - prevEnd(i)
                let em = max(size, 1)
                let isBreak = g.forceSpaceBefore || gap > 0.17 * em || (g.spaceBefore && gap > 0.15 * em && prev.order + 1 == g.order)
                if isBreak {
                    out.append(Word(line: self, range: start..<i))
                    start = i
                }
            }
        }
        if start < glyphs.count { out.append(Word(line: self, range: start..<glyphs.count)) }
        cachedWords = out
        return out
    }

    /// The right end of the advances of the glyphs before index i (scripts can sit under each other).
    func prevEnd(_ i: Int) -> Double {
        var m = -Double.infinity
        var k = i - 1
        while k >= 0 && k >= i - 4 { m = max(m, glyphs[k].advance); k -= 1 }
        return m
    }

    var text: String { words.map { $0.text }.joined(separator: " ") }
    var width: Double { right - left }

    func invalidateWords() { cachedWords = nil }
}

struct Word {
    unowned let line: TextLine
    let range: Range<Int>
    var glyphs: ArraySlice<Glyph> { line.glyphs[range] }
    var text: String { glyphs.map { $0.text }.joined() }
    var box: Box { glyphs.reduce(Box.empty) { $0.union($1.box) } }
    var left: Double { glyphs.first!.x }
    var right: Double { glyphs.map { $0.advance }.max()! }
}

/// A group of graphics (vector paths and images) with the text inside it: becomes a figure.
final class GraphicsRegion {
    var page: Int
    var box: Box
    var paths: [VectorPath] = []
    var images: [PageImage] = []
    var lines: [TextLine] = []      // labels
    var rotated: [Glyph] = []       // rotated labels
    init(page: Int, box: Box) { self.page = page; self.box = box }
    var isImageOnly: Bool { paths.isEmpty && lines.isEmpty && rotated.isEmpty && !images.isEmpty }
}

final class PageLayout {
    let index: Int
    let width: Double, height: Double
    var lines: [TextLine] = []          // body lines in reading order
    var regions: [GraphicsRegion] = []
    var rules: [Rule] = []              // rules outside figures
    var header: [TextLine] = []
    var footer: [TextLine] = []
    var links: [LinkArea] = []
    var twoColumn = false
    var gutter: Double?
    var backgrounds: [VectorPath] = []  // large filled boxes behind text
    var frames: [Box] = []

    init(index: Int, width: Double, height: Double) {
        self.index = index; self.width = width; self.height = height
    }
}

/// Measurements of the body text, used for the class options, geometry and classification.
struct BodyMetrics {
    var size: Double = 10
    var classSize = 10            // 10, 11 or 12, or another size for extarticle
    var fontScale = 1.0           // a scaled main font (helvet [scaled] is 0.95)
    var baselineSkip: Double = 12
    var parIndent: Double = 15
    var parSkip: Double = 0
    var left: Double = 72
    var right: Double = 540       // right edge of the text block
    var top: Double = 720         // y of the first baseline on a full page
    var bottom: Double = 72       // y of the lowest baseline
    var columnWidths: [Double] = []
    var columnLefts: [Double] = []
    var columnRights: [Double] = []
    var twoColumn = false
    var columnSep: Double = 10
    var raggedRight = false
    var textWidth: Double { right - left }
}
