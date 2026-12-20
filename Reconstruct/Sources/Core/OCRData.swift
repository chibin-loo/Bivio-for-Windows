import Foundation

/// Native Vision results. Coordinates are normalized PDF rectangles, bottom-left origin.
/// This data crosses into the strict PDF parser sandbox; it is never executable TeX.
struct PDFOCRWord: Codable {
    var text: String
    var x: Double, width: Double
}
struct PDFOCRLine: Codable {
    var text: String
    var x: Double, y: Double, width: Double, height: Double
    var confidence: Double
    var words: [PDFOCRWord]? = nil
    var fontSize: Double? = nil
    var baseline: Double? = nil
    var bold: Bool? = nil
}
struct PDFOCRPage: Codable {
    static let maxEncodedBytes = 16_000_000
    var index: Int
    var lines: [PDFOCRLine]
}
