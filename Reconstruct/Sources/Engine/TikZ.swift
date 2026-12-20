import Foundation

/// Rebuilds a drawing as editable TikZ: recognised shapes, graph nodes and edges, arrows,
/// labels and images, with the rest as plain paths.
final class TikZBuilder {
    enum Shape {
        case circle(Point, Double)
        case ellipse(Point, Double, Double)
        case rect(Box, Double)          // corner radius
        case polyline([Point], Bool)    // closed?
        case path([PathSegment])        // general, with curves
    }

    struct Item {
        var shape: Shape
        var style: VectorPath
        var startArrow: String?
        var endArrow: String?
        var start: Point
        var end: Point
        var used = false
        var isOpen: Bool
    }

    struct Label {
        var latex: String
        var box: Box
        var anchor: Point      // (centre of the advance box, baseline)
        var size: Double
        var rotation: Double   // degrees
        var color: RGBA
        var used = false
    }

    let region: GraphicsRegion
    let rec: Reconstructor
    var origin: Point
    var lines: [String] = []
    var nodeCount = 0

    init(region: GraphicsRegion, reconstructor: Reconstructor) {
        self.region = region
        self.rec = reconstructor
        origin = Point(region.box.minX, region.box.minY)
    }

    // MARK: Coordinates and styles

    func cm(_ v: Double) -> String { (v / 28.3464567).fmt(2) }
    func coord(_ p: Point) -> String { "(\(cm(p.x - origin.x)),\(cm(p.y - origin.y)))" }

    func color(_ c: RGBA) -> String { rec.colorName(c) }

    func styleOptions(_ p: VectorPath, forFill: Bool = true, forStroke: Bool = true) -> [String] {
        var o: [String] = []
        if forStroke, let s = p.stroke {
            if !s.isBlack { o.append("draw=\(color(s))") }
            if abs(p.lineWidth - 0.4) > 0.06 { o.append("line width=\(p.lineWidth.fmt(2))bp") }
            if !p.dash.isEmpty { o.append(dashOption(p.dash)) }
            if p.lineCap == 1 { o.append("line cap=round") } else if p.lineCap == 2 { o.append("line cap=rect") }
            if p.lineJoin == 1 { o.append("line join=round") } else if p.lineJoin == 2 { o.append("line join=bevel") }
            if s.a < 250 { o.append("draw opacity=\((Double(s.a) / 255).fmt(2))") }
        }
        if forFill, let f = p.fill {
            o.append("fill=\(color(f))")
            if f.a < 250 { o.append("fill opacity=\((Double(f.a) / 255).fmt(2))") }
            if p.evenOdd { o.append("even odd rule") }
        }
        return o
    }

    func dashOption(_ d: [Double]) -> String {
        if d.count == 2 {
            let (on, off) = (d[0], d[1])
            if abs(on - 3) < 0.3 && abs(off - 3) < 0.3 { return "dashed" }
            if abs(on - 3) < 0.3 && abs(off - 2) < 0.3 { return "densely dashed" }
            if abs(on - 3) < 0.3 && abs(off - 6) < 0.3 { return "loosely dashed" }
            if on < 0.6 && abs(off - 2) < 0.3 { return "dotted" }
            if on < 0.6 && abs(off - 1) < 0.3 { return "densely dotted" }
            if on < 0.6 && abs(off - 4) < 0.3 { return "loosely dotted" }
        }
        var parts: [String] = []
        var i = 0
        while i + 1 < d.count { parts.append("on \(d[i].fmt(2))bp off \(d[i + 1].fmt(2))bp"); i += 2 }
        if d.count % 2 == 1 { parts.append("on \(d.last!.fmt(2))bp off \(d.last!.fmt(2))bp") }
        return "dash pattern=" + parts.joined(separator: " ")
    }

    // MARK: Shape recognition

    static func subpaths(_ segs: [PathSegment]) -> [[PathSegment]] {
        var out: [[PathSegment]] = []
        for s in segs {
            if s.kind == .move || out.isEmpty { out.append([]) }
            out[out.count - 1].append(s)
        }
        return out.filter { $0.count > 1 }
    }

    static func recognise(_ segs: [PathSegment]) -> Shape {
        let closed = segs.last?.kind == .close
        let draw = segs.filter { $0.kind != .close }
        let pts = draw.map { $0.p }
        let curves = draw.filter { $0.kind == .curve }
        let linesOnly = draw.dropFirst().allSatisfy { $0.kind == .line }
        let box = draw.reduce(Box.empty) { b, s in
            var b = b; b.add(s.p); if s.kind == .curve { b.add(s.c1); b.add(s.c2) }; return b
        }
        // Circle or ellipse: four (or eight) curves around a centre.
        if (curves.count == 4 || curves.count == 8), draw.count == curves.count + 1 || draw.count == curves.count {
            let c = Point(box.midX, box.midY)
            let rx = box.width / 2, ry = box.height / 2
            if rx > 0.3 && ry > 0.3 {
                let ok = pts.allSatisfy { p in
                    let v = ((p.x - c.x) / rx) * ((p.x - c.x) / rx) + ((p.y - c.y) / ry) * ((p.y - c.y) / ry)
                    return abs(v - 1) < 0.08
                }
                // Mid-curve points must be on the ellipse too (not a rounded square).
                let midsOk = curves.allSatisfy { s in
                    let idx = draw.firstIndex { $0.p == s.p } ?? 0
                    let p0 = idx > 0 ? draw[idx - 1].p : draw.last!.p
                    let mid = Point(0.125 * p0.x + 0.375 * s.c1.x + 0.375 * s.c2.x + 0.125 * s.p.x,
                                    0.125 * p0.y + 0.375 * s.c1.y + 0.375 * s.c2.y + 0.125 * s.p.y)
                    let v = ((mid.x - c.x) / rx) * ((mid.x - c.x) / rx) + ((mid.y - c.y) / ry) * ((mid.y - c.y) / ry)
                    return abs(v - 1) < 0.06
                }
                if ok && midsOk {
                    if abs(rx - ry) < 0.03 * max(rx, ry) { return .circle(c, (rx + ry) / 2) }
                    return .ellipse(c, rx, ry)
                }
            }
        }
        // Rectangle.
        if linesOnly, (draw.count == 4 && closed) || draw.count == 5 && pts[0].distance(to: pts[4]) < 0.05 {
            let p4 = Array(pts.prefix(4))
            let axis = zip(p4, p4.dropFirst() + [p4[0]]).allSatisfy { abs($0.x - $1.x) < 0.05 || abs($0.y - $1.y) < 0.05 }
            if axis { return .rect(box, 0) }
        }
        // Rounded rectangle: four lines and four corner curves.
        if curves.count == 4, draw.filter({ $0.kind == .line }).count >= 3, closed || pts.first!.distance(to: pts.last!) < 0.1 {
            let radius = curves.map { s -> Double in
                let idx = draw.firstIndex { $0.p == s.p } ?? 1
                let p0 = draw[max(0, idx - 1)].p
                return min(abs(s.p.x - p0.x), abs(s.p.y - p0.y))
            }.max() ?? 0
            let lines = draw.filter { $0.kind == .line }
            let axis = lines.indices.allSatisfy { k in
                let idx = draw.firstIndex { $0.p == lines[k].p } ?? 1
                let p0 = draw[max(0, idx - 1)].p
                return abs(lines[k].p.x - p0.x) < 0.05 || abs(lines[k].p.y - p0.y) < 0.05
            }
            if axis && radius > 0.2 { return .rect(box, radius) }
        }
        if linesOnly { return .polyline(pts, closed) }
        return .path(segs)
    }

    // MARK: Build

    func build() -> String {
        var items: [Item] = []
        for p in region.paths {
            for sp in TikZBuilder.subpaths(p.segments) {
                let shape = TikZBuilder.recognise(sp)
                let draw = sp.filter { $0.kind != .close }
                let closed = sp.last?.kind == .close
                var open = !closed
                if case .circle = shape { open = false }
                if case .ellipse = shape { open = false }
                if case .rect = shape { open = false }
                items.append(Item(shape: shape, style: p, startArrow: nil, endArrow: nil,
                                  start: draw.first!.p, end: draw.last!.p, isOpen: open && p.fill == nil))
            }
        }
        if items.count > rec.options.maxPathsPerFigure {
            rec.warnings.append("A figure on page \(region.page + 1) has \(items.count) paths; only the first \(rec.options.maxPathsPerFigure) were kept.")
            items = Array(items.prefix(rec.options.maxPathsPerFigure))
        }
        detectArrows(&items)
        var labels = makeLabels()

        // Nodes: closed shapes holding a label (or small shapes that edges connect).
        struct Node { var name: String; var shape: Shape; var style: VectorPath; var label: String?; var center: Point; var box: Box }
        var nodes: [Node] = []
        for (i, it) in items.enumerated() where !it.used {
            var nodeBox: Box?
            var center = Point(0, 0)
            switch it.shape {
            case .circle(let c, let r): nodeBox = Box(minX: c.x - r, minY: c.y - r, maxX: c.x + r, maxY: c.y + r); center = c
            case .ellipse(let c, let rx, let ry): nodeBox = Box(minX: c.x - rx, minY: c.y - ry, maxX: c.x + rx, maxY: c.y + ry); center = c
            case .rect(let b, _): nodeBox = b; center = Point(b.midX, b.midY)
            default: break
            }
            // A shape that encloses other shapes is a frame around a drawing, not a node.
            guard let nb = nodeBox, !items.enumerated().contains(where: { j, o in j != i && !o.isOpen && nb.contains(boxOf(o.shape), tolerance: -1) }) else { continue }
            let inside = labels.indices.filter { !labels[$0].used && nb.contains(labels[$0].box, tolerance: 1.5) && labels[$0].rotation == 0 }
            // A node holds its labels; an empty small shape connected by edges is a node too.
            if inside.isEmpty && !(nb.width < 40 && nb.height < 40 && connects(items, to: nb)) { continue }
            let text = inside.sorted { labels[$0].anchor.y > labels[$1].anchor.y }.map { labels[$0].latex }.joined(separator: "\\\\ ")
            for k in inside { labels[k].used = true }
            nodeCount += 1
            items[i].used = true
            nodes.append(Node(name: "n\(nodeCount)", shape: it.shape, style: it.style, label: inside.count > 1 ? text : (inside.first.map { labels[$0].latex } ?? ""),
                              center: center, box: nb))
            if inside.count > 1 { nodes[nodes.count - 1].label = text; multiLine.insert("n\(nodeCount)") }
        }
        // Emit nodes.
        for n in nodes {
            var o: [String] = []
            switch n.shape {
            case .circle(_, let r): o.append("circle"); o.append("minimum size=\((2 * r / 28.3464567).fmt(2))cm")
            case .ellipse(_, let rx, let ry):
                rec.tikzLibraries.insert("shapes.geometric")
                o.append("ellipse"); o.append("minimum width=\((2 * rx / 28.3464567).fmt(2))cm"); o.append("minimum height=\((2 * ry / 28.3464567).fmt(2))cm")
            case .rect(let b, let radius):
                o.append("rectangle"); o.append("minimum width=\(cm(b.width))cm"); o.append("minimum height=\(cm(b.height))cm")
                if radius > 0.2 { o.append("rounded corners=\(radius.fmt(1))bp") }
            default: break
            }
            if n.style.stroke != nil { o.insert(n.style.stroke!.isBlack ? "draw" : "draw=\(color(n.style.stroke!))", at: 0) }
            o += styleOptions(n.style).filter { !$0.hasPrefix("draw=") }
            if multiLine.contains(n.name) { o.append("align=center") }
            if let lab = labelStyle(nodeLabelSize(n.label)) { o.append(lab) }
            lines.append("\\node[\(o.joined(separator: ", "))] (\(n.name)) at \(coord(n.center)) {\(n.label ?? "")};")
        }
        // Edges between nodes, then everything else.
        for (i, it) in items.enumerated() where !it.used {
            guard it.isOpen else { continue }
            let a = nodes.first { onBorder(it.start, $0.shape) }
            let b = nodes.first { onBorder(it.end, $0.shape) }
            guard a != nil || b != nil else { continue }
            var o = styleOptions(it.style, forFill: false)
            if let arrow = arrowSpec(it) { o.insert(arrow, at: 0) }
            let opts = o.isEmpty ? "" : "[\(o.joined(separator: ", "))]"
            func endpoint(_ p: Point, _ n: Node?) -> String {
                guard let n = n else { return coord(p) }
                let ang = atan2(p.y - n.center.y, p.x - n.center.x) * 180 / .pi
                return "(\(n.name).\(Int(ang.rounded())))"
            }
            switch it.shape {
            case .polyline(let pts, _) where pts.count == 2:
                // Aimed at both centres: let TikZ find the borders.
                if let na = a, let nb = b, lineThrough(na.center, nb.center, it.start, it.end) {
                    lines.append("\\draw\(opts) (\(na.name)) -- (\(nb.name));")
                } else {
                    lines.append("\\draw\(opts) \(endpoint(it.start, a)) -- \(endpoint(it.end, b));")
                }
            case .path(let segs) where segs.filter({ $0.kind == .curve }).count == 1 && segs.count == 2:
                let c = segs[1]
                if let na = a, let nb = b, let bend = bendAngle(it.start, c.c1, c.c2, it.end) {
                    lines.append("\\draw\(opts) (\(na.name)) to[\(bend)] (\(nb.name));")
                } else {
                    lines.append("\\draw\(opts) \(endpoint(it.start, a)) .. controls \(coord(c.c1)) and \(coord(c.c2)) .. \(endpoint(it.end, b));")
                }
            default:
                lines.append("\\draw\(opts) " + pathString(it.shape, start: endpoint(it.start, a), end: endpoint(it.end, b)) + ";")
            }
            items[i].used = true
        }
        for it in items where !it.used {
            var o = styleOptions(it.style, forFill: !it.isOpen || it.style.fill != nil, forStroke: it.style.stroke != nil)
            if let arrow = arrowSpec(it) { o.insert(arrow, at: 0) }
            let cmd = it.style.stroke != nil && it.style.fill != nil ? "\\filldraw" : it.style.fill != nil ? "\\fill" : "\\draw"
            if cmd == "\\fill" { o.removeAll { $0.hasPrefix("fill=") }; if let f = it.style.fill, !f.isBlack { o.insert(color(f), at: 0) } }
            let opts = o.isEmpty ? "" : "[\(o.joined(separator: ", "))]"
            lines.append("\(cmd)\(opts) \(pathString(it.shape, start: nil, end: nil));")
        }
        // Images.
        for img in region.images {
            guard let path = rec.saveImage(img) else { continue }
            lines.append("\\node[inner sep=0pt, anchor=south west] at \(coord(Point(img.rect.minX, img.rect.minY))) {\\includegraphics[width=\(img.rect.width.fmt(2))bp, height=\(img.rect.height.fmt(2))bp]{\(path)}};")
        }
        // Free labels: exactly where they were, on their baseline.
        for l in labels where !l.used {
            var o = ["anchor=base"]
            if l.rotation != 0 { o = ["anchor=base", "rotate=\(Int(l.rotation.rounded()))"] }
            if let s = labelStyle(l.size) { o.append(s) }
            if !l.color.isBlack { o.append("text=\(color(l.color))") }
            lines.append("\\node[\(o.joined(separator: ", "))] at \(coord(l.anchor)) {\(l.latex)};")
        }
        rec.packages.insert("tikz")
        rec.stats["tikzNodes", default: 0] += nodes.count
        rec.stats["tikzCommands", default: 0] += lines.count
        return lines.joined(separator: "\n")
    }

    private var multiLine = Set<String>()

    private func nodeLabelSize(_ label: String?) -> Double {
        // Node labels use the size of their glyphs, recorded per label.
        labelSizes[label ?? ""] ?? rec.layout.metrics.size
    }
    private var labelSizes: [String: Double] = [:]

    func labelStyle(_ size: Double) -> String? {
        let base = rec.layout.metrics.size
        guard abs(size - base) > 0.3 else { return nil }
        if let c = SizeCommands.command(for: size, base: rec.layout.metrics.classSize) { return "font=\(c)" }
        return "font=\\fontsize{\(pt(size).fmt(1))}{\((pt(size) * 1.2).fmt(1))}\\selectfont"
    }

    private func connects(_ items: [Item], to b: Box) -> Bool {
        let e = b.expanded(2.5)
        return items.contains { $0.isOpen && (e.contains($0.start) || e.contains($0.end)) && !(b.contains($0.start) && b.contains($0.end)) }
    }

    private func onBorder(_ p: Point, _ s: Shape) -> Bool {
        let tol = 3.0
        switch s {
        case .circle(let c, let r): return abs(p.distance(to: c) - r) < tol
        case .ellipse(let c, let rx, let ry):
            let v = ((p.x - c.x) / rx) * ((p.x - c.x) / rx) + ((p.y - c.y) / ry) * ((p.y - c.y) / ry)
            return abs(v.squareRoot() - 1) * min(rx, ry) < tol
        case .rect(let b, _):
            return b.expanded(tol).contains(p) && !b.insetBy(tol).contains(p)
        default: return false
        }
    }

    private func lineThrough(_ a: Point, _ b: Point, _ p: Point, _ q: Point) -> Bool {
        // Both centres lie on the line through p and q.
        func dist(_ x: Point) -> Double {
            let dx = q.x - p.x, dy = q.y - p.y
            let len = (dx * dx + dy * dy).squareRoot()
            guard len > 0 else { return 0 }
            return abs(dy * (x.x - p.x) - dx * (x.y - p.y)) / len
        }
        return dist(a) < 1.2 && dist(b) < 1.2
    }

    /// TikZ's `bend left=θ` uses out=θ, in=180-θ relative to the chord, with control points at 0.3915 of it.
    private func bendAngle(_ p0: Point, _ c1: Point, _ c2: Point, _ p3: Point) -> String? {
        let chord = atan2(p3.y - p0.y, p3.x - p0.x)
        let a1 = atan2(c1.y - p0.y, c1.x - p0.x) - chord
        let a2 = atan2(c2.y - p3.y, c2.x - p3.x) - (chord + .pi)
        func norm(_ a: Double) -> Double { var a = a; while a > .pi { a -= 2 * .pi }; while a < -.pi { a += 2 * .pi }; return a }
        let t1 = norm(a1) * 180 / .pi, t2 = norm(a2) * 180 / .pi
        guard abs(t1 + t2) < 6 else { return nil }   // symmetric bend
        let theta = (t1 - t2) / 2
        guard abs(theta) > 3 && abs(theta) < 89 else { return nil }
        return theta > 0 ? "bend left=\(Int(theta.rounded()))" : "bend right=\(Int((-theta).rounded()))"
    }

    private func pathString(_ s: Shape, start: String?, end: String?) -> String {
        switch s {
        case .circle(let c, let r): return "\(coord(c)) circle (\((r / 28.3464567).fmt(3))cm)"
        case .ellipse(let c, let rx, let ry): return "\(coord(c)) ellipse (\((rx / 28.3464567).fmt(3))cm and \((ry / 28.3464567).fmt(3))cm)"
        case .rect(let b, let r):
            let rc = r > 0.2 ? "[rounded corners=\(r.fmt(1))bp] " : ""
            return "\(rc)\(coord(Point(b.minX, b.minY))) rectangle \(coord(Point(b.maxX, b.maxY)))"
        case .polyline(let pts, let closed):
            var cs = pts.map { coord($0) }
            if let s = start { cs[0] = s }
            if let e = end, !closed { cs[cs.count - 1] = e }
            if pts.count > 12 && !closed { return "plot coordinates {" + cs.joined(separator: " ") + "}" }
            return cs.joined(separator: " -- ") + (closed ? " -- cycle" : "")
        case .path(let segs):
            var out = ""
            for (k, s) in segs.enumerated() {
                switch s.kind {
                case .move: out += (k == 0 ? (start ?? coord(s.p)) : " " + coord(s.p))
                case .line: out += " -- " + (k == segs.count - 1 ? (end ?? coord(s.p)) : coord(s.p))
                case .curve: out += " .. controls \(coord(s.c1)) and \(coord(s.c2)) .. " + (k == segs.count - 1 ? (end ?? coord(s.p)) : coord(s.p))
                case .close: out += " -- cycle"
                }
            }
            return out
        }
    }

    // MARK: Arrows

    private func arrowSpec(_ it: Item) -> String? {
        switch (it.startArrow, it.endArrow) {
        case (nil, nil): return nil
        case (nil, let e?): return "-\(e)"
        case (let s?, nil): return "\(s)-"
        case (let s?, let e?): return "\(s)-\(e)"
        }
    }

    /// Small shapes at the end of an open path are its arrow tips.
    private func detectArrows(_ items: inout [Item]) {
        let opens = items.indices.filter { items[$0].isOpen }
        for (ti, tip) in items.enumerated() where !tip.used {
            let b = boxOf(tip.shape)
            let lwRef = opens.map { items[$0].style.lineWidth }.max() ?? 0.4
            guard b.width < max(9, 12 * lwRef) && b.height < max(9, 12 * lwRef), b.width + b.height > 1 else { continue }
            for li in opens where li != ti && !items[li].used {
                let line = items[li]
                let lineBox = boxOf(line.shape)
                if lineBox.width < b.width && lineBox.height < b.height { continue }   // the line is smaller than the tip
                for atEnd in [true, false] {
                    let p = atEnd ? line.end : line.start
                    guard b.expanded(1.2 + line.style.lineWidth).contains(p) else { continue }
                    // The tip points away from the line: its farthest point from the line's interior.
                    let filled = tip.style.fill != nil
                    let spec = filled ? "latex" : ">"
                    let sp = spec == ">" ? (atEnd ? ">" : "<") : (atEnd ? "latex" : "latex")
                    if atEnd { items[li].endArrow = sp } else { items[li].startArrow = sp }
                    // Move the end to the apex.
                    let interior = atEnd ? pointBefore(line, end: true) : pointBefore(line, end: false)
                    let apex = tipPoints(tip.shape).max { $0.distance(to: interior) < $1.distance(to: interior) } ?? p
                    if atEnd { items[li].end = apex } else { items[li].start = apex }
                    items[li].shape = replaceEnd(items[li].shape, atEnd: atEnd, with: apex)
                    items[ti].used = true
                    break
                }
                if items[ti].used { break }
            }
        }
        items.removeAll { $0.used }
    }

    private func pointBefore(_ it: Item, end: Bool) -> Point {
        switch it.shape {
        case .polyline(let pts, _): return end ? pts[max(0, pts.count - 2)] : pts[min(1, pts.count - 1)]
        case .path(let segs):
            if end { let s = segs.last!; return s.kind == .curve ? s.c2 : segs[max(0, segs.count - 2)].p }
            return segs.count > 1 ? (segs[1].kind == .curve ? segs[1].c1 : segs[1].p) : segs[0].p
        default: return end ? it.start : it.end
        }
    }

    private func replaceEnd(_ s: Shape, atEnd: Bool, with p: Point) -> Shape {
        switch s {
        case .polyline(var pts, let c):
            if atEnd { pts[pts.count - 1] = p } else { pts[0] = p }
            return .polyline(pts, c)
        case .path(var segs):
            if atEnd { segs[segs.count - 1].p = p } else { segs[0].p = p }
            return .path(segs)
        default: return s
        }
    }

    private func tipPoints(_ s: Shape) -> [Point] {
        switch s {
        case .polyline(let pts, _): return pts
        case .path(let segs): return segs.map { $0.p }
        case .rect(let b, _): return [Point(b.minX, b.minY), Point(b.maxX, b.maxY)]
        case .circle(let c, _), .ellipse(let c, _, _): return [c]
        }
    }

    func boxOf(_ s: Shape) -> Box {
        switch s {
        case .circle(let c, let r): return Box(minX: c.x - r, minY: c.y - r, maxX: c.x + r, maxY: c.y + r)
        case .ellipse(let c, let rx, let ry): return Box(minX: c.x - rx, minY: c.y - ry, maxX: c.x + rx, maxY: c.y + ry)
        case .rect(let b, _): return b
        case .polyline(let pts, _): return Box(points: pts)
        case .path(let segs): return Box(points: segs.flatMap { $0.kind == .curve ? [$0.p, $0.c1, $0.c2] : [$0.p] })
        }
    }

    // MARK: Labels

    private func makeLabels() -> [Label] {
        var out: [Label] = []
        for l in region.lines {
            // Split a line at wide gaps: separate labels that share a baseline.
            var groups: [[Glyph]] = [[]]
            var lastEnd = -Double.infinity
            for g in l.glyphs {
                if !groups[groups.count - 1].isEmpty && g.x - lastEnd > 1.1 * l.size && abs(g.y - l.baseline) < 0.5 { groups.append([]) }
                groups[groups.count - 1].append(g)
                lastEnd = max(lastEnd, g.advance)
            }
            for gs in groups where !gs.isEmpty {
                let sub = rec.subLine(l, gs)
                var base = TextStyle()
                if let first = gs.first(where: { !rec.layout.isMathGlyph($0) }), abs(first.size - rec.layout.metrics.size) > 0.3 {
                    base.sizeCommand = SizeCommands.command(for: first.size, base: rec.layout.metrics.classSize)
                }
                let latex = rec.inline.render([sub], rules: rec.rulesFor([sub]), baseStyle: base)
                let main = gs.filter { abs($0.y - l.baseline) < 0.5 }
                let left = (main.first ?? gs[0]).x, right = (main.map { $0.advance }.max() ?? gs.last!.advance)
                let size = mode(main.map { $0.size }, step: 0.1) ?? l.size
                out.append(Label(latex: latex, box: sub.box, anchor: Point((left + right) / 2, l.baseline), size: size, rotation: 0, color: gs[0].color))
                labelSizes[latex] = size
            }
        }
        // Rotated text: group by angle and closeness along the reading direction.
        let rot = region.rotated.sorted { $0.order < $1.order }
        var groups: [[Glyph]] = []
        for g in rot {
            if let last = groups.last?.last, abs(last.angle - g.angle) < 0.02, last.box.distance(to: g.box) < 0.6 * g.size {
                groups[groups.count - 1].append(g)
            } else { groups.append([g]) }
        }
        for gs in groups {
            let text = gs.map { $0.text }.joined()
            let deg = gs[0].angle * 180 / .pi
            let box = gs.reduce(Box.empty) { $0.union($1.box) }
            // The baseline of rotated text: through the glyph origins.
            let first = gs.first!, last = gs.last!
            let mid = Point((first.x + last.x) / 2, (first.y + last.y) / 2)
            let rotation = deg > 180 ? deg - 360 : deg
            // Origins run along the baseline; the centre of the advance is near the middle of them.
            out.append(Label(latex: Symbols.escapeText(text), box: box, anchor: mid, size: gs[0].size,
                             rotation: abs(rotation - 90) < 2 ? 90 : abs(rotation + 90) < 2 ? -90 : rotation, color: gs[0].color))
        }
        return out
    }
}

extension Reconstructor {
    var colorDefinitionsByColor: [RGBA: String] {
        var d: [RGBA: String] = [:]
        for (k, v) in colorDefinitions { d[v] = k }
        return d
    }

    /// A name for a colour: xcolor's own when it matches, otherwise one defined in the preamble.
    func colorName(_ c: RGBA) -> String {
        if let n = ColorNames.name(for: c) { return n }
        // A tint of a named colour, as xcolor writes it: blue!20 is 20% blue and 80% white.
        for (name, base) in ColorNames.table where !["white", "black", "gray", "lightgray", "darkgray"].contains(name) {
            for pct in stride(from: 5, through: 95, by: 5) {
                let p = Double(pct) / 100
                func mix(_ v: UInt8) -> Double { p * Double(v) + (1 - p) * 255 }
                if abs(mix(base.r) - Double(c.r)) < 1.6 && abs(mix(base.g) - Double(c.g)) < 1.6 && abs(mix(base.b) - Double(c.b)) < 1.6 {
                    packages.insert("xcolor")
                    return "\(name)!\(pct)"
                }
            }
        }
        if c.isGray {
            let pct = Int((Double(c.r) / 255 * 100).rounded())
            if abs(Double(pct) * 2.55 - Double(c.r)) < 1.5 { return "black!\(100 - pct)" }
        }
        let opaque = RGBA(r: c.r, g: c.g, b: c.b, a: 255)
        if let n = colorDefinitionsByColor[opaque] { return n }
        let name = String(format: "c%02X%02X%02X", c.r, c.g, c.b)
        colorDefinitions[name] = opaque
        packages.insert("xcolor")
        return name
    }
}
