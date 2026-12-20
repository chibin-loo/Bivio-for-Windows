import Foundation

/// A rectangle in PDF user space: origin at the bottom left, y grows upwards, units are points.
struct Box: Hashable, Codable {
    var minX: Double, minY: Double, maxX: Double, maxY: Double

    static let empty = Box(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

    init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    init(points: [Point]) {
        self = .empty
        for p in points { add(p) }
    }

    var width: Double { max(0, maxX - minX) }
    var height: Double { max(0, maxY - minY) }
    var midX: Double { (minX + maxX) / 2 }
    var midY: Double { (minY + maxY) / 2 }
    var isEmpty: Bool { minX > maxX || minY > maxY }
    var area: Double { width * height }

    mutating func add(_ p: Point) {
        minX = min(minX, p.x); maxX = max(maxX, p.x)
        minY = min(minY, p.y); maxY = max(maxY, p.y)
    }
    func union(_ o: Box) -> Box {
        if isEmpty { return o }
        if o.isEmpty { return self }
        return Box(minX: min(minX, o.minX), minY: min(minY, o.minY), maxX: max(maxX, o.maxX), maxY: max(maxY, o.maxY))
    }
    func intersection(_ o: Box) -> Box {
        Box(minX: max(minX, o.minX), minY: max(minY, o.minY), maxX: min(maxX, o.maxX), maxY: min(maxY, o.maxY))
    }
    func intersects(_ o: Box) -> Bool { !intersection(o).isEmpty }
    func insetBy(_ d: Double) -> Box { Box(minX: minX + d, minY: minY + d, maxX: maxX - d, maxY: maxY - d) }
    func expanded(_ d: Double) -> Box { insetBy(-d) }
    func contains(_ p: Point, tolerance t: Double = 0) -> Bool {
        p.x >= minX - t && p.x <= maxX + t && p.y >= minY - t && p.y <= maxY + t
    }
    func contains(_ b: Box, tolerance t: Double = 0) -> Bool {
        b.minX >= minX - t && b.maxX <= maxX + t && b.minY >= minY - t && b.maxY <= maxY + t
    }
    /// Intersection over union, 0 when either box is empty.
    func iou(_ o: Box) -> Double {
        let i = intersection(o)
        if i.isEmpty { return 0 }
        let u = area + o.area - i.area
        return u > 0 ? i.area / u : 0
    }
    /// Horizontal overlap as a fraction of the narrower box.
    func xOverlap(_ o: Box) -> Double {
        let w = min(maxX, o.maxX) - max(minX, o.minX)
        let d = min(width, o.width)
        return d > 0 ? max(0, w) / d : (w >= 0 ? 1 : 0)
    }
    func yOverlap(_ o: Box) -> Double {
        let h = min(maxY, o.maxY) - max(minY, o.minY)
        let d = min(height, o.height)
        return d > 0 ? max(0, h) / d : (h >= 0 ? 1 : 0)
    }
    /// Distance between the two boxes (0 when they touch or overlap).
    func distance(to o: Box) -> Double {
        let dx = max(0, max(o.minX - maxX, minX - o.maxX))
        let dy = max(0, max(o.minY - maxY, minY - o.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }
}

struct Point: Hashable, Codable {
    var x: Double, y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    static func - (a: Point, b: Point) -> Point { Point(a.x - b.x, a.y - b.y) }
    static func + (a: Point, b: Point) -> Point { Point(a.x + b.x, a.y + b.y) }
    func distance(to o: Point) -> Double { ((x - o.x) * (x - o.x) + (y - o.y) * (y - o.y)).squareRoot() }
    var length: Double { (x * x + y * y).squareRoot() }
}

/// A PDF transformation matrix [a b c d e f]: x' = a x + c y + e, y' = b x + d y + f.
struct Matrix: Hashable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0
    static let identity = Matrix()
    func apply(_ p: Point) -> Point { Point(a * p.x + c * p.y + e, b * p.x + d * p.y + f) }
    /// self, then `o` (self is the inner transform).
    func then(_ o: Matrix) -> Matrix {
        Matrix(a: a * o.a + b * o.c, b: a * o.b + b * o.d,
               c: c * o.a + d * o.c, d: c * o.b + d * o.d,
               e: e * o.a + f * o.c + o.e, f: e * o.b + f * o.d + o.f)
    }
    /// Average linear scale, used to turn a line width into page units.
    var scale: Double { abs(a * d - b * c).squareRoot() }
}

extension Double {
    /// A short decimal for generated LaTeX: at most `digits` decimals, no trailing zeros.
    func fmt(_ digits: Int = 2) -> String {
        if !isFinite { return "0" }
        let p = pow(10.0, Double(digits))
        var v = (self * p).rounded() / p
        if v == 0 { v = 0 }   // no "-0"
        var s = String(format: "%.\(digits)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }
}

/// PDF user space is in big points (1/72 in); TeX's pt is 1/72.27 in.
func pt(_ bp: Double) -> Double { bp * 72.27 / 72 }

func median(_ xs: [Double]) -> Double {
    if xs.isEmpty { return 0 }
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

func percentile(_ xs: [Double], _ p: Double) -> Double {
    if xs.isEmpty { return 0 }
    let s = xs.sorted()
    let i = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
    return s[i]
}

/// The most common value after rounding to `step`, with ties going to the smaller value.
func mode(_ xs: [Double], step: Double) -> Double? {
    guard !xs.isEmpty else { return nil }
    var counts: [Int: Int] = [:]
    for x in xs { counts[Int((x / step).rounded()), default: 0] += 1 }
    let best = counts.max { l, r in l.value != r.value ? l.value < r.value : l.key > r.key }!
    // Average the members of the winning bucket for a value finer than the step.
    let members = xs.filter { Int(($0 / step).rounded()) == best.key }
    return members.reduce(0, +) / Double(members.count)
}
