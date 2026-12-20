import Foundation

/// A TeX engine to check the reconstruction with: a TeX Live program, or Tectonic.
struct CompileEngine {
    var kind: String            // pdflatex, xelatex, lualatex, tectonic
    var path: String            // executable
    var environment: [String: String] = [:]
    var extraArguments: [String] = []
    var timeout: TimeInterval = 180

    static func find(_ kind: String) -> CompileEngine? {
        if kind.hasPrefix("tectonic:") {
            let path = String(kind.dropFirst("tectonic:".count))
            return FileManager.default.isExecutableFile(atPath: path) ? CompileEngine(kind: "tectonic", path: path) : nil
        }
        for dir in ["/Library/TeX/texbin", "/usr/local/texlive/2026/bin/universal-darwin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let p = dir + "/" + kind
            if FileManager.default.isExecutableFile(atPath: p) { return CompileEngine(kind: kind, path: p) }
        }
        return nil
    }
}

struct CompileResult {
    var ok: Bool
    var log: String
    var pdf: URL?
    var seconds: Double
}

enum Compiler {
    static func run(_ engine: CompileEngine, texFile: URL, passes: Int = 2) -> CompileResult {
        let dir = texFile.deletingLastPathComponent()
        let start = Date()
        var log = ""
        var ok = true
        let runs = engine.kind == "tectonic" ? 1 : passes
        for _ in 0..<runs {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: engine.path)
            p.currentDirectoryURL = dir
            if engine.kind == "tectonic" {
                p.arguments = engine.extraArguments + ["--keep-logs", texFile.lastPathComponent]
            } else {
                p.arguments = ["-interaction=nonstopmode", "-halt-on-error", "-file-line-error", texFile.lastPathComponent]
            }
            var env = ProcessInfo.processInfo.environment
            for (k, v) in engine.environment { env[k] = v }
            p.environment = env
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            var data = Data()
            let reader = DispatchQueue(label: "pdf2tex.compile.read")
            let done = DispatchSemaphore(value: 0)
            reader.async {
                data = pipe.fileHandleForReading.readDataToEndOfFile()
                done.signal()
            }
            do { try p.run() } catch { return CompileResult(ok: false, log: "Can't run \(engine.path): \(error)", pdf: nil, seconds: 0) }
            let deadline = Date().addingTimeInterval(engine.timeout)
            while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if p.isRunning { p.terminate(); ok = false; log += "\n[timed out after \(Int(engine.timeout)) s]" }
            p.waitUntilExit()
            _ = done.wait(timeout: .now() + 5)
            log += String(decoding: data, as: UTF8.self)
            let texLog = dir.appendingPathComponent(texFile.deletingPathExtension().lastPathComponent + ".log")
            if let l = try? String(contentsOf: texLog, encoding: .utf8) ?? String(contentsOf: texLog, encoding: .isoLatin1) { log += "\n" + l }
            if p.terminationStatus != 0 { ok = false; break }
        }
        let pdf = dir.appendingPathComponent(texFile.deletingPathExtension().lastPathComponent + ".pdf")
        let exists = FileManager.default.fileExists(atPath: pdf.path)
        return CompileResult(ok: ok && exists, log: log, pdf: exists ? pdf : nil, seconds: Date().timeIntervalSince(start))
    }
}

/// Compiles the reconstruction and repairs what fails: missing packages are commented out,
/// unknown commands get a harmless definition, and a block that still breaks is turned into
/// plain text. Every repair is recorded.
enum Repair {
    struct Outcome {
        var tex: String
        var compiled: Bool
        var repairs: [String]
        var log: String
        var pdf: URL?
    }

    static func compileAndRepair(tex: String, in dir: URL, mainName: String, engine: CompileEngine, maxRounds: Int = 14) -> Outcome {
        var tex = tex
        var repairs: [String] = []
        let file = dir.appendingPathComponent(mainName)
        var lastLog = ""
        var seen = Set<String>()
        for _ in 0..<maxRounds {
            try? tex.write(to: file, atomically: true, encoding: .utf8)
            let r = Compiler.run(engine, texFile: file)
            lastLog = r.log
            if r.ok { return Outcome(tex: tex, compiled: true, repairs: repairs, log: r.log, pdf: r.pdf) }
            guard let fix = diagnose(r.log, tex: tex, mainName: mainName), !seen.contains(fix.key) else { break }
            seen.insert(fix.key)
            tex = fix.tex
            repairs.append(fix.note)
        }
        return Outcome(tex: tex, compiled: false, repairs: repairs, log: lastLog, pdf: nil)
    }

    struct Fix { var key: String; var tex: String; var note: String }

    static func diagnose(_ log: String, tex: String, mainName: String) -> Fix? {
        var lines = tex.components(separatedBy: "\n")
        // Missing package or class file.
        if let m = log.range(of: #"File `([^']+)\.(sty|cls)' not found"#, options: .regularExpression) {
            let s = String(log[m])
            let name = s.drop { $0 != "`" }.dropFirst().prefix { $0 != "." }
            let pkg = String(name)
            var changed = false
            for (i, l) in lines.enumerated() where l.hasPrefix("\\usepackage") && l.range(of: "\\{([^}]*,)?\(NSRegularExpression.escapedPattern(for: pkg))(,[^}]*)?\\}", options: .regularExpression) != nil {
                lines[i] = "% " + l + "  % not available to this compiler"
                changed = true
            }
            if changed { return Fix(key: "pkg:" + pkg, tex: lines.joined(separator: "\n"), note: "Commented out \\usepackage{\(pkg)}: the compiler doesn't have it.") }
        }
        // tectonic's "not found" wording.
        if let m = log.range(of: #"(?:error|warning): .*?`?([A-Za-z0-9\-]+)\.sty`? .*not found"#, options: .regularExpression) {
            let s = String(log[m])
            if let pm = s.range(of: #"[A-Za-z0-9\-]+\.sty"#, options: .regularExpression) {
                let pkg = String(s[pm].dropLast(4))
                for (i, l) in lines.enumerated() where l.hasPrefix("\\usepackage") && l.contains("{\(pkg)}") { lines[i] = "% " + l + "  % not available" }
                return Fix(key: "pkg2:" + pkg, tex: lines.joined(separator: "\n"), note: "Commented out \\usepackage{\(pkg)}.")
            }
        }
        // A character this engine can't set: replace it, keep the rest.
        if let m = log.range(of: #"Unicode character (.) \(U\+([0-9A-F]{4,6})\)"#, options: .regularExpression) {
            let s = String(log[m])
            if let hr = s.range(of: #"U\+[0-9A-F]+"#, options: .regularExpression), let v = UInt32(s[hr].dropFirst(2), radix: 16),
               let scalar = Unicode.Scalar(v) {
                let ch = String(Character(scalar))
                let body = lines.joined(separator: "\n")
                if body.contains(ch) {
                    return Fix(key: "char:\(v)", tex: body.replacingOccurrences(of: ch, with: "?"),
                               note: "Replaced U+\(String(v, radix: 16, uppercase: true)), which the compiler can't set, with ?.")
                }
            }
        }
        // A font fontspec can't find.
        if log.contains("fontspec error") || log.contains("The font \"") && log.contains("cannot be found") {
            var changed = false
            for (i, l) in lines.enumerated() where l.contains("\\setmainfont") || l.contains("\\setmonofont") || l.contains("\\setsansfont") {
                lines[i] = "% " + l; changed = true
            }
            if changed { return Fix(key: "font", tex: lines.joined(separator: "\n"), note: "Dropped a font the compiler can't find.") }
        }
        // The first error and its line.
        guard let errLine = firstErrorLine(log, mainName: mainName) else { return nil }
        let message = errLine.message
        let ln = errLine.line
        if message.contains("Undefined control sequence"), let cs = undefinedCommand(log) {
            // Give it an empty definition after \documentclass.
            if let di = lines.firstIndex(where: { $0.hasPrefix("\\documentclass") }) {
                lines.insert("\\providecommand{\(cs)}{}", at: di + 1)
                return Fix(key: "cs:" + cs, tex: lines.joined(separator: "\n"), note: "Defined \(cs) as empty: the compiler doesn't know it.")
            }
        }
        guard ln > 0, ln <= lines.count else { return nil }
        // Turn the block around the error into plain text.
        let begin = lines.firstIndex(where: { $0.hasPrefix("\\begin{document}") }) ?? 0
        guard ln - 1 > begin else { return nil }
        var a = ln - 1, b = ln - 1
        while a > begin + 1 && !lines[a - 1].trimmingCharacters(in: .whitespaces).isEmpty { a -= 1 }
        while b + 1 < lines.count - 1 && !lines[b + 1].trimmingCharacters(in: .whitespaces).isEmpty && !lines[b + 1].hasPrefix("\\end{document}") { b += 1 }
        let block = lines[a...b].joined(separator: "\n")
        let plain = plainify(block)
        lines.replaceSubrange(a...b, with: ["% pdf2tex: this block did not compile (\(message.prefix(60))); kept as plain text.", plain])
        return Fix(key: "block:\(a):\(message.prefix(40))", tex: lines.joined(separator: "\n"), note: "Simplified the block at line \(ln) (\(message.prefix(80))) to plain text.")
    }

    static func firstErrorLine(_ log: String, mainName: String) -> (message: String, line: Int)? {
        // -file-line-error form: ./main.tex:42: message
        let re = try! NSRegularExpression(pattern: #"(?:^|\n)(?:\./)?\#(NSRegularExpression.escapedPattern(for: mainName)):(\d+): ([^\n]*)"#)
        let ns = NSString(string: log)
        if let m = re.firstMatch(in: log, range: NSRange(location: 0, length: ns.length)) {
            return (ns.substring(with: m.range(at: 2)), Int(ns.substring(with: m.range(at: 1))) ?? 0)
        }
        // Classic form: "! message" … "l.42"
        if let bang = log.range(of: "\n! ") {
            let msgEnd = log[bang.upperBound...].firstIndex(of: "\n") ?? log.endIndex
            let msg = String(log[bang.upperBound..<msgEnd])
            if let lm = log[bang.upperBound...].range(of: #"\nl\.(\d+)"#, options: .regularExpression) {
                let num = log[lm].filter { $0.isNumber }
                return (msg, Int(num) ?? 0)
            }
            return (msg, 0)
        }
        // Tectonic: "error: main.tex:42: message"
        let tre = try! NSRegularExpression(pattern: #"error: (?:\./)?[^:\n]*\.tex:(\d+): ([^\n]*)"#)
        if let m = tre.firstMatch(in: log, range: NSRange(location: 0, length: ns.length)) {
            return (ns.substring(with: m.range(at: 2)), Int(ns.substring(with: m.range(at: 1))) ?? 0)
        }
        return nil
    }

    /// The command TeX printed last before "l.N" in an "Undefined control sequence" error.
    static func undefinedCommand(_ log: String) -> String? {
        guard let r = log.range(of: "Undefined control sequence") else { return nil }
        let after = log[r.upperBound...]
        // The context line ends with the undefined command: "l.12 ... \foo"
        guard let lr = after.range(of: #"\n(l\.\d+|[^\n]*\.tex:\d+:)[^\n]*"#, options: .regularExpression) else { return nil }
        let context = String(after[lr])
        guard let cm = context.range(of: #"\\[A-Za-z@]+$"#, options: .regularExpression) else {
            // TeX may print the command at the end of the line before the next one.
            if let cm2 = context.range(of: #"\\[A-Za-z@]+\s*$"#, options: .regularExpression) { return context[cm2].trimmingCharacters(in: .whitespaces) }
            return nil
        }
        let cs = String(context[cm])
        if ["\\begin", "\\end", "\\item", "\\section", "\\usepackage"].contains(cs) { return nil }
        return cs
    }

    /// Text without LaTeX: what a broken block still says, in a form that always compiles.
    static func plainify(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: #"\\begin\{[^}]*\}(\[[^\]]*\])?(\{[^}]*\})?"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\end\{[^}]*\}"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\(label|ref|eqref|cite|tag)\{[^}]*\}"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\[A-Za-z]+\*?"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\."#, with: " ", options: .regularExpression)
        let specials: Set<Character> = ["$", "&", "#", "%", "_", "^", "{", "}", "~", "\\"]
        t = String(t.map { specials.contains($0) ? " " : $0 }.filter { $0 == "\n" || !($0.unicodeScalars.first.map { $0.value < 0x20 || ($0.value >= 0xE000 && $0.value < 0xF900) } ?? false) })
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
