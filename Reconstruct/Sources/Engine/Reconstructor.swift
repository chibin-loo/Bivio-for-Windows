import Foundation

struct ReconstructOptions {
    var imageFolder = "images"
    var mainName = "main.tex"
    var maxPages = 2000
    var maxPathsPerFigure = 6000
    var engine: String?               // force pdflatex / xelatex / lualatex for the preamble
}

struct ReconstructionOutput {
    var tex: String
    var files: [(path: String, data: Data)]
    var engine: String
    var report: [String: Any]
}

/// The whole pipeline: layout → elements → LaTeX.
final class Reconstructor {
    let source: PDFSource
    let layout: DocumentLayout
    let meta: SourceMetadata
    let math: MathBuilder
    let inline: InlineRenderer
    let options: ReconstructOptions
    var elements: [Element] = []
    var files: [(path: String, data: Data)] = []
    var warnings: [String] = []
    var packages = Set<String>()
    var colorDefinitions: [String: RGBA] = [:]
    var hasChapters = false
    var titleElement: Element?
    var equationCounter = 0
    var footnoteRuleY: [Int: Double] = [:]
    var footnoteSpan: [Int: (top: Double, bottom: Double)] = [:]   // page → first and last footnote baselines
    var consumedRules: [Int: Set<Int>] = [:]     // page → indices of rules used up
    var blankBeforeDisplays = false              // what the clear cases show, for the unclear ones
    var undecidedDisplays: [DisplayBlock] = []
    var textBlockMemo: (top: Double, height: Double)?   // see textBlock (it reads every page)    // displays neither placement nor page tells, settled by page breaks
    var headingStyles: [String: Int] = [:]       // font style key → level
    var bibLabels: [String: String] = [:]        // "[3]" → key
    var stats: [String: Int] = [:]
    var imagePaths: [Data: String] = [:]   // image file → where it is written
    var titleLatex: (String, String, String)?
    var equationLabels = Set<String>()
    var equationCounterReset: (Int, Int)?
    var tikzLibraries = Set<String>()
    var indentEvidence = 0
    var parskipGaps: [Double] = []

    /// Equation numbers like (2.3): numbered within sections.
    lazy var numberWithinSection: Bool = {
        for e in elements {
            guard case .paragraph(let parts, _, _) = e.kind else { continue }
            for p in parts {
                if case .display(let d) = p, let n = d.rows.compactMap({ $0.number }).first {
                    return n.range(of: #"^[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
                }
            }
        }
        return false
    }()

    init(url: URL, options: ReconstructOptions = ReconstructOptions()) throws {
        source = try PDFSource(url: url)
        guard source.pageCount > 0, source.pageCount <= options.maxPages else { throw PDFSourceError.cannotOpen(url.path, 6) }
        self.options = options
        layout = DocumentLayout(source: source, withImages: true, maxPages: options.maxPages)
        meta = SourceMetadata.read(source)
        math = MathBuilder(layout: layout)
        SizeCommands.scale = layout.metrics.fontScale
        inline = InlineRenderer(layout: layout, math: math)
    }

    func run() -> ReconstructionOutput {
        if layout.raw.allSatisfy({ $0.glyphs.isEmpty }) { warnings.append("No extractable text was found. This PDF may be blank, a poor-quality scan or outlined text. Text recognition could not recover editable prose; review the retained images and paths.") }
        if layout.raw.contains(where: { $0.shadings > 0 }) { warnings.append("PDF gradient shadings cannot yet be reconstructed as editable TikZ.") }
        if layout.raw.contains(where: { $0.images.contains(where: { $0.rotated }) }) { warnings.append("Some images are rotated or skewed; their bounding rectangles are approximated.") }
        if !source.ocrPages.isEmpty {
            warnings.append("Text recognition was used on pages \(source.ocrPages.sorted().map { String($0 + 1) }.joined(separator: ", ")). Check spelling, math, reading order and inferred font sizes. Full-page scans are reference assets, not page images in the LaTeX.")
            for page in layout.raw { for image in page.referenceScans { _ = saveImage(image); stats["referenceScans", default: 0] += 1 } }
        }
        analyze()
        var tex = write()
        if math.failures > 0 { warnings.append("\(math.failures) math fragments could not be fully reconstructed; review the formulas.") }
        if !warnings.isEmpty { tex = warnings.map { "% Import notice: " + SourceMetadata.comment($0) }.joined(separator: "\n") + "\n" + tex }
        var report: [String: Any] = [:]
        report["pages"] = layout.pages.count
        report["engine"] = chosenEngine
        report["packages"] = Array(packages).sorted()
        report["metadataPackages"] = meta.packages.map { $0.name }
        report["warnings"] = warnings
        report["stats"] = stats
        report["bodySize"] = layout.metrics.size
        report["ocrPages"] = source.ocrPages.sorted().map { $0 + 1 }
        report["mathFailures"] = math.failures
        return ReconstructionOutput(tex: tex, files: files, engine: chosenEngine, report: report)
    }

    var chosenEngine: String {
        if let e = options.engine { return e }
        if let e = meta.engine { return e }
        // OpenType fonts other than Latin Modern mean fontspec, hence XeLaTeX.
        if layout.styles.contains(where: { $0.opentype && $0.math == nil }) { return "xelatex" }
        return "pdflatex"
    }
}
