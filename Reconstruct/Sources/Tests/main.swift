import Foundation

// pdf2tex-tests: compiles every corpus document (and generated ones) with each of its engines,
// rebuilds LaTeX from the PDF, compiles the rebuild with the same engine, compares the two PDFs
// in detail, edits the rebuilt source and compiles it again, and checks every measure against a
// threshold. Exit status 0 only when every check of every case passes.
//
//   pdf2tex-tests [--corpus dir] [--out dir] [--only regex] [--engines a,b] [--generate N] [--seed S]
//                 [--tectonic /path/to/tectonic --tectonic-cache dir] [--jobs N] [--skip-corpus]
//                 [--known a,b]   cases whose failures are reported but don't fail the run
//                 [--force-engine tectonic]   every document with this engine, whatever it names

#if !os(Windows)
setvbuf(stdout, nil, _IOLBF, 0)
#endif
let args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let corpus = URL(fileURLWithPath: option("--corpus") ?? "Reconstruct/Tests/corpus", relativeTo: root).standardizedFileURL
let out = URL(fileURLWithPath: option("--out") ?? "build/reconstruct-tests", relativeTo: root).standardizedFileURL
let onlyPattern = option("--only").flatMap { try? NSRegularExpression(pattern: $0) }
let engineFilter = option("--engines").map { Set($0.split(separator: ",").map(String.init)) }
let jobs = Int(option("--jobs") ?? "4") ?? 4
let tectonicPath = option("--tectonic")
let forcedEngine = option("--force-engine")
let knownFailures = Set((option("--known") ?? "").split(separator: ",").map(String.init))
let tectonicCache = option("--tectonic-cache")

/// PDFium is not thread-safe: everything that reads PDFs takes this lock.
let pdfLock = NSLock()

struct Case {
    var name: String
    var source: URL          // the .tex file
    var engine: String
    var assets: [String]
    var expectations: [String: (String, Double)]   // metric → (op, value)
    var sources: [String]    // LaTeX the rebuilt source must have, spaces aside
}

// MARK: Thresholds

/// Checks every case must pass unless its document says otherwise.
let defaults: [String: (String, Double)] = [
    "compiled": (">=", 1),
    "repairFree": (">=", 1),
    "wordSimilarity": (">=", 0.95),
    "charSimilarity": (">=", 0.95),
    "pageCountRatio": (">=", 0.75),
    "pageWordSimilarity": (">=", 0.75),
    "styleAgreement": (">=", 0.95),
    "sizeAgreement": (">=", 0.9),
    "fontDistributionSimilarity": (">=", 0.85),
    "mathSimilarity": (">=", 0.85),
    "headingSimilarity": (">=", 0.85),
    "visualInkF1": (">=", 0.5),
    "sourceTextCoverage": (">=", 0.9),
    "noPageSnapshots": (">=", 1),
    "noAbsolutePositioning": (">=", 1),
    "forcedBreaksPerParagraph": ("<=", 0.15),
    "imagePixelSimilarity": (">=", 0.9),
    "figureInkF1": (">=", 0.45),
    "metadataPackagesKept": (">=", 1),
    "structureCounts": (">=", 0.8),
    "editCompiles": (">=", 1),
    "editVisible": (">=", 1),
    "editStable": (">=", 0.95),
]

func parseCase(_ url: URL, engineOverride: String? = nil, assets extra: [String] = []) -> [Case] {
    // A checkout on Windows can have CRLF line ends.
    guard let text = (try? String(contentsOf: url, encoding: .utf8))?.replacingOccurrences(of: "\r\n", with: "\n") else { return [] }
    var engines = ["pdflatex"]
    var assets = extra
    var expect: [String: (String, Double)] = [:]
    var sources: [String] = []
    for line in text.components(separatedBy: "\n") where line.hasPrefix("% pdf2tex-test:") {
        let body = line.dropFirst("% pdf2tex-test:".count).trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("engines=") { engines = body.dropFirst(8).split(separator: ",").map(String.init) }
        if body.hasPrefix("assets=") { assets = body.dropFirst(7).split(separator: ",").map(String.init) }
        if body.hasPrefix("source ") { sources.append(String(body.dropFirst(7))) }
        if body.hasPrefix("expect ") {
            for item in body.dropFirst(7).split(separator: " ") {
                for op in [">=", "<="] where item.contains(op) {
                    let parts = item.components(separatedBy: op)
                    if parts.count == 2, let v = Double(parts[1]) { expect[parts[0]] = (op, v) }
                }
            }
        }
    }
    if let e = engineOverride { engines = [e] }
    let base = url.deletingPathExtension().lastPathComponent
    return engines.map { Case(name: "\(base)-\($0)", source: url, engine: $0, assets: assets, expectations: expect, sources: sources) }
}

func engine(_ kind: String) -> CompileEngine? {
    if kind == "tectonic" {
        guard let p = tectonicPath, var e = CompileEngine.find("tectonic:" + p) else { return nil }
        if let c = tectonicCache { e.environment["TECTONIC_CACHE_DIR"] = c }
        return e
    }
    return CompileEngine.find(kind)
}

// MARK: One case

struct CaseResult {
    var name: String
    var passed: Bool
    var failures: [String]
    var metrics: [String: Double]
    var notes: [String]
    var seconds: Double
}

func run(_ c: Case) -> CaseResult {
    let start = Date()
    var metrics: [String: Double] = [:]
    var notes: [String] = []
    func finish(_ fails: [String]) -> CaseResult {
        CaseResult(name: c.name, passed: fails.isEmpty, failures: fails, metrics: metrics, notes: notes, seconds: Date().timeIntervalSince(start))
    }
    guard let eng = engine(c.engine) else { return finish(["no \(c.engine) on this computer"]) }
    let dir = out.appendingPathComponent(c.name)
    try? fm.removeItem(at: dir)
    let orig = dir.appendingPathComponent("original"), rebuilt = dir.appendingPathComponent("rebuilt")
    do {
        try fm.createDirectory(at: orig, withIntermediateDirectories: true)
        try fm.createDirectory(at: rebuilt, withIntermediateDirectories: true)
        for f in try fm.contentsOfDirectory(at: c.source.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            where f.pathExtension == "sty" || f.lastPathComponent.hasPrefix("long-text") {
            try fm.copyItem(at: f, to: orig.appendingPathComponent(f.lastPathComponent))
        }
        try fm.copyItem(at: c.source, to: orig.appendingPathComponent("doc.tex"))
        if !c.assets.isEmpty { try TestAssets.write(to: orig) }
    } catch { return finish(["setup: \(error)"]) }

    // 1. The original.
    let first = Compiler.run(eng, texFile: orig.appendingPathComponent("doc.tex"), passes: 3)
    guard first.ok, let origPDF = first.pdf else {
        try? first.log.write(to: dir.appendingPathComponent("original.log"), atomically: true, encoding: .utf8)
        return finish(["the original did not compile (see \(dir.path)/original.log)"])
    }
    // 2. Rebuild from the PDF.
    pdfLock.lock()
    let output: ReconstructionOutput
    do {
        let rec = try Reconstructor(url: origPDF)
        output = rec.run()
    } catch {
        pdfLock.unlock()
        return finish(["reconstruct: \(error)"])
    }
    pdfLock.unlock()
    for f in output.files {
        let u = rebuilt.appendingPathComponent(f.path)
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? f.data.write(to: u)
    }
    let outcome = Repair.compileAndRepair(tex: output.tex, in: rebuilt, mainName: "main.tex", engine: eng)
    try? outcome.tex.write(to: rebuilt.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
    metrics["compiled"] = outcome.compiled ? 1 : 0
    metrics["repairs"] = Double(outcome.repairs.count)
    notes += outcome.repairs
    notes += (output.report["warnings"] as? [String]) ?? []
    guard outcome.compiled, let rebuiltPDF = outcome.pdf else {
        try? outcome.log.write(to: dir.appendingPathComponent("rebuilt.log"), atomically: true, encoding: .utf8)
        return finish(["the rebuilt source did not compile (see \(dir.path)/rebuilt.log)"])
    }
    // 3. Compare.
    pdfLock.lock()
    let cmp = try? PDFComparison.compare(original: origPDF, rebuilt: rebuiltPDF, tex: rebuilt.appendingPathComponent("main.tex"),
                                        pngFolder: dir.appendingPathComponent("pages"))
    pdfLock.unlock()
    guard let r = cmp else { return finish(["compare failed"]) }
    for (k, v) in r.metrics { metrics[k] = v }
    // Structure: the same number of headings, displays, tables, figures, lists and footnotes.
    var agree = 0.0, total = 0.0
    for (k, v) in r.counts where k.hasPrefix("structure.") && !k.hasSuffix("paragraphs") {
        total += 1
        let a = Double(v[0]), b = Double(v[1])
        agree += a == b ? 1 : (max(a, b) == 0 ? 1 : min(a, b) / max(a, b))
        if v[0] != v[1] { notes.append("\(k): \(v[0]) → \(v[1])") }
    }
    metrics["structureCounts"] = total == 0 ? 1 : agree / total
    // Packages the metadata names (that the engine can load) are in the rebuilt preamble.
    pdfLock.lock()
    let meta = (try? PDFSource(url: origPDF)).map { SourceMetadata.read($0) }
    pdfLock.unlock()
    if let meta = meta {
        let preamble = outcome.tex.components(separatedBy: "\\begin{document}").first ?? ""
        let want = meta.packages.map { $0.name }.filter { !["inputenc", "corpusmeta", "iftex"].contains($0) }
        let missing = want.filter { p in preamble.range(of: "\\\\usepackage(\\[[^\\]]*\\])?\\{([^}]*,)?\(NSRegularExpression.escapedPattern(for: p))(,[^}]*)?\\}", options: .regularExpression) == nil }
        metrics["metadataPackagesKept"] = want.isEmpty ? 1 : Double(want.count - missing.count) / Double(want.count)
        if !missing.isEmpty { notes.append("metadata packages missing from the preamble: \(missing.joined(separator: ", "))") }
    }
    // 4. Edit the rebuilt source and compile again: the edit shows, the rest stays.
    let edited = dir.appendingPathComponent("edited")
    try? fm.copyItem(at: rebuilt, to: edited)
    let marker = "Inserted sentence for the edit check."
    var lines = outcome.tex.components(separatedBy: "\n")
    if let begin = lines.firstIndex(where: { $0.hasPrefix("\\begin{document}") }),
       let k = lines.indices.first(where: { $0 > begin && !lines[$0].isEmpty && !lines[$0].hasPrefix("\\") && !lines[$0].hasPrefix("%")
                                           && !lines[$0].hasPrefix(" ") && !lines[$0].contains("&") && lines[$0].count > 30 }) {
        lines[k] += " " + marker
        let editedTex = lines.joined(separator: "\n")
        try? editedTex.write(to: edited.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        let e = Compiler.run(eng, texFile: edited.appendingPathComponent("main.tex"))
        metrics["editCompiles"] = e.ok ? 1 : 0
        if e.ok, let pdf = e.pdf {
            pdfLock.lock()
            if let s1 = try? PDFSource(url: pdf), let s0 = try? PDFSource(url: rebuiltPDF) {
                let w1 = PDFComparison.words(DocumentLayout(source: s1, withImages: false)).map { $0.text }
                let w0 = PDFComparison.words(DocumentLayout(source: s0, withImages: false)).map { $0.text }
                let joined = w1.joined(separator: " ")
                metrics["editVisible"] = joined.contains(marker) ? 1 : 0
                // The rest of the document is unchanged: compare without the inserted words.
                let mw = marker.split(separator: " ").map(String.init)
                var rest = w1
                if let at = (0...max(0, w1.count - mw.count)).first(where: { Array(w1[$0..<min(w1.count, $0 + mw.count)]) == mw }) {
                    rest.removeSubrange(at..<(at + mw.count))
                }
                metrics["editStable"] = PDFComparison.similarity(w0, rest)
            }
            pdfLock.unlock()
        }
    } else {
        notes.append("no paragraph line to edit")
        metrics["editCompiles"] = 1; metrics["editVisible"] = 1; metrics["editStable"] = 1
    }
    // 5. Thresholds.
    var failures: [String] = []
    var expect = defaults
    for (k, v) in c.expectations { expect[k] = v }
    for (k, (op, v)) in expect.sorted(by: { $0.key < $1.key }) {
        guard let actual = metrics[k] else { continue }   // a measure that does not apply (no images, no math …)
        let ok = op == ">=" ? actual >= v - 1e-9 : actual <= v + 1e-9
        if !ok { failures.append("\(k) = \(actual.fmt(3)) (needs \(op) \(v))") }
    }
    let compact = { (s: String) in s.components(separatedBy: .whitespacesAndNewlines).joined() }
    let rebuiltSource = compact(outcome.tex)
    for s in c.sources where !rebuiltSource.contains(compact(s)) { failures.append("the rebuilt source has no \(s)") }
    // Keep the details of every case.
    var report: [String: Any] = ["metrics": metrics, "failures": failures, "notes": notes, "counts": r.counts, "pages": r.pages]
    report["engine"] = c.engine
    if let d = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: dir.appendingPathComponent("result.json"))
    }
    return finish(failures)
}

// MARK: Collect the cases

var cases: [Case] = []
if !args.contains("--skip-corpus") {
    let docs = ((try? fm.contentsOfDirectory(at: corpus, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "tex" && $0.lastPathComponent.first?.isNumber == true }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    for d in docs { cases += parseCase(d, engineOverride: forcedEngine) }
}
if let n = Int(option("--generate") ?? "0"), n > 0 {
    let seed = UInt64(option("--seed") ?? "1") ?? 1
    let genDir = out.appendingPathComponent("generated-sources")
    try? fm.createDirectory(at: genDir, withIntermediateDirectories: true)
    try? fm.removeItem(at: genDir.appendingPathComponent("corpusmeta.sty"))
    try? fm.copyItem(at: corpus.appendingPathComponent("corpusmeta.sty"), to: genDir.appendingPathComponent("corpusmeta.sty"))
    for k in 0..<n {
        let (name, src, eng, assets) = DocumentGenerator.document(seed: seed + UInt64(k))
        let url = genDir.appendingPathComponent(name)
        try? src.write(to: url, atomically: true, encoding: .utf8)
        cases += parseCase(url, engineOverride: forcedEngine ?? eng, assets: assets.isEmpty ? [] : ["photo.jpg"])
    }
}
if let ef = engineFilter { cases = cases.filter { ef.contains($0.engine) } }
if let re = onlyPattern { cases = cases.filter { re.firstMatch(in: $0.name, range: NSRange(location: 0, length: NSString(string: $0.name).length)) != nil } }
try? fm.createDirectory(at: out, withIntermediateDirectories: true)
print("pdf2tex-tests: \(cases.count) cases, \(jobs) at a time, results in \(out.path)")

// MARK: Run

var results = [CaseResult?](repeating: nil, count: cases.count)
let resultsLock = NSLock()
let queue = OperationQueue()
queue.maxConcurrentOperationCount = max(1, jobs)
for (i, c) in cases.enumerated() {
    queue.addOperation {
        let r = run(c)
        resultsLock.lock()
        results[i] = r
        resultsLock.unlock()
        let status = r.passed ? "PASS" : knownFailures.contains(r.name) ? "KNOWN" : "FAIL"
        let key = ["wordSimilarity", "pageWordSimilarity", "visualInkF1", "mathSimilarity"].compactMap { k in r.metrics[k].map { "\(k)=\($0.fmt(3))" } }.joined(separator: " ")
        print("\(status) \(c.name) (\(r.seconds.fmt(1)) s) \(key)")
        for f in r.failures { print("     - \(f)") }
    }
}
queue.waitUntilAllOperationsAreFinished()

// MARK: Report

let done = results.compactMap { $0 }
let passed = done.filter { $0.passed }.count
var md = "# pdf2tex corpus results\n\n\(passed) of \(done.count) cases pass every check.\n\n"
md += "| case | result | words | page words | ink F1 | SSIM | math | styles | structure | text in source | repairs | seconds |\n"
md += "|---|---|---|---|---|---|---|---|---|---|---|---|\n"
for r in done.sorted(by: { $0.name < $1.name }) {
    func v(_ k: String) -> String { r.metrics[k].map { $0.fmt(3) } ?? "–" }
    md += "| \(r.name) | \(r.passed ? "pass" : "**fail**") | \(v("wordSimilarity")) | \(v("pageWordSimilarity")) | \(v("visualInkF1")) | \(v("visualSSIM")) | \(v("mathSimilarity")) | \(v("styleAgreement")) | \(v("structureCounts")) | \(v("sourceTextCoverage")) | \(v("repairs")) | \(r.seconds.fmt(1)) |\n"
}
let failing = done.filter { !$0.passed }
if !failing.isEmpty {
    md += "\n## Failures\n\n"
    for r in failing.sorted(by: { $0.name < $1.name }) {
        md += "- **\(r.name)**: " + r.failures.joined(separator: "; ") + "\n"
    }
}
// Averages over all cases.
var sums: [String: (Double, Int)] = [:]
for r in done { for (k, v) in r.metrics { sums[k, default: (0, 0)].0 += v; sums[k, default: (0, 0)].1 += 1 } }
md += "\n## Averages\n\n" + sums.sorted { $0.key < $1.key }.map { "- \($0.key): \(($0.value.0 / Double($0.value.1)).fmt(4))" }.joined(separator: "\n") + "\n"
try? md.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
print("\n\(passed) of \(done.count) cases pass. Report: \(out.appendingPathComponent("report.md").path)")
exit(done.allSatisfy { $0.passed || knownFailures.contains($0.name) } ? 0 : 1)
