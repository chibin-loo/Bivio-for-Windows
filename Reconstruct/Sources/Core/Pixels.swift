#if !canImport(CoreGraphics)
import CMiniz
import Foundation

/// Pixels of an image, for systems without CoreGraphics: what PDFSource makes from a PDFium bitmap,
/// and what it writes as a PNG file.
struct Pixels {
    var width: Int, height: Int
    var channels: Int      // 1 grey, 3 RGB, 4 RGBA with straight alpha
    var bytes: [UInt8]     // rows from the top, without padding

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// The image as a PNG file, 8 bits a channel.
    func png() -> Data? {
        guard width > 0, height > 0, [1, 3, 4].contains(channels), bytes.count == width * height * channels,
              let packed = compressed() else { return nil }
        var out = Data(Pixels.signature)
        func chunk(_ type: String, _ body: [UInt8]) {
            var part = Array(type.utf8)
            part += body
            let crc = part.withUnsafeBufferPointer { UInt32(truncatingIfNeeded: mz_crc32(0, $0.baseAddress, $0.count)) }
            out.append(contentsOf: Pixels.bigEndian(UInt32(body.count)))
            out.append(contentsOf: part)
            out.append(contentsOf: Pixels.bigEndian(crc))
        }
        let colour: UInt8 = channels == 1 ? 0 : channels == 3 ? 2 : 6
        chunk("IHDR", Pixels.bigEndian(UInt32(width)) + Pixels.bigEndian(UInt32(height)) + [8, colour, 0, 0, 0])
        if channels > 1 { chunk("sRGB", [0]) }
        chunk("IDAT", packed)
        chunk("IEND", [])
        return out
    }

    private static func bigEndian(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }

    private static func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        return pa <= pb && pa <= pc ? a : pb <= pc ? b : c
    }

    /// The rows as a zlib stream, each with the PNG filter that leaves the smallest differences.
    private func compressed() -> [UInt8]? {
        var z = mz_stream()
        guard mz_deflateInit(&z, 6) == 0 else { return nil }
        defer { mz_deflateEnd(&z) }
        let stride = width * channels, bpp = channels
        var out: [UInt8] = [], buffer = [UInt8](repeating: 0, count: 1 << 16)
        // One candidate row per filter (none, sub, up, Paeth), each led by its filter's number.
        var rows = [0, 1, 2, 4].map { (f: UInt8) in [f] + [UInt8](repeating: 0, count: stride) }
        var failed = false

        func feed(_ row: [UInt8], finish: Bool) {
            row.withUnsafeBufferPointer { input in
                z.next_in = input.baseAddress
                z.avail_in = UInt32(input.count)
                while true {
                    let (status, produced): (Int32, Int) = buffer.withUnsafeMutableBufferPointer { b in
                        z.next_out = b.baseAddress
                        z.avail_out = UInt32(b.count)
                        let s = mz_deflate(&z, finish ? 4 /* MZ_FINISH */ : 0 /* MZ_NO_FLUSH */)
                        return (s, b.count - Int(z.avail_out))
                    }
                    out.append(contentsOf: buffer[0..<produced])
                    if status == 1 { return }                       // MZ_STREAM_END
                    if status < 0 { failed = true; return }
                    if !finish && z.avail_in == 0 { return }
                }
            }
        }

        bytes.withUnsafeBufferPointer { src in
            for y in 0..<height where !failed {
                let line = y * stride
                var sums = [0, 0, 0, 0]
                for x in 0..<stride {
                    let v = Int(src[line + x])
                    let a = x >= bpp ? Int(src[line + x - bpp]) : 0
                    let b = y > 0 ? Int(src[line - stride + x]) : 0
                    let c = x >= bpp && y > 0 ? Int(src[line - stride + x - bpp]) : 0
                    let options = (v, v - a, v - b, v - Pixels.paeth(a, b, c))
                    let f0 = UInt8(truncatingIfNeeded: options.0), f1 = UInt8(truncatingIfNeeded: options.1)
                    let f2 = UInt8(truncatingIfNeeded: options.2), f3 = UInt8(truncatingIfNeeded: options.3)
                    rows[0][x + 1] = f0; rows[1][x + 1] = f1; rows[2][x + 1] = f2; rows[3][x + 1] = f3
                    sums[0] += abs(Int(Int8(bitPattern: f0))); sums[1] += abs(Int(Int8(bitPattern: f1)))
                    sums[2] += abs(Int(Int8(bitPattern: f2))); sums[3] += abs(Int(Int8(bitPattern: f3)))
                }
                let best = sums.indices.min { sums[$0] < sums[$1] } ?? 0
                feed(rows[best], finish: y == height - 1)
            }
        }
        return failed ? nil : out
    }

    /// Reads a PNG that `png()` wrote (8 bits a channel, not interlaced), to compare images.
    init?(png data: Data) {
        let d = [UInt8](data)
        guard d.count > 45, Array(d[0..<8]) == Pixels.signature else { return nil }
        func number(_ i: Int) -> Int { Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3]) }
        var w = 0, h = 0, n = 0, packed: [UInt8] = [], i = 8
        while i + 12 <= d.count {
            let length = number(i), type = String(decoding: d[(i + 4)..<(i + 8)], as: UTF8.self)
            guard length <= d.count - i - 12 else { return nil }
            let body = i + 8
            if type == "IHDR" {
                guard length == 13, d[body + 8] == 8, d[body + 12] == 0 else { return nil }
                w = number(body); h = number(body + 4)
                n = [0: 1, 2: 3, 6: 4][Int(d[body + 9])] ?? 0
            } else if type == "IDAT" {
                packed += d[body..<(body + length)]
            }
            i = body + length + 4
        }
        guard w > 0, h > 0, n > 0, w <= 16000, h <= 16000, w * h <= 40_000_000 else { return nil }
        let stride = w * n
        guard let rows = packed.withUnsafeBufferPointer({ p in p.baseAddress.flatMap { PDFObjects.inflate($0, p.count, limit: (stride + 1) * h) } }),
              rows.count == (stride + 1) * h else { return nil }
        var out = [UInt8](repeating: 0, count: stride * h)
        for y in 0..<h {
            let filter = rows[y * (stride + 1)]
            for x in 0..<stride {
                let v = Int(rows[y * (stride + 1) + 1 + x])
                let a = x >= n ? Int(out[y * stride + x - n]) : 0
                let b = y > 0 ? Int(out[(y - 1) * stride + x]) : 0
                let c = x >= n && y > 0 ? Int(out[(y - 1) * stride + x - n]) : 0
                let add: Int
                switch filter {
                case 0: add = 0
                case 1: add = a
                case 2: add = b
                case 3: add = (a + b) / 2
                case 4: add = Pixels.paeth(a, b, c)
                default: return nil
                }
                out[y * stride + x] = UInt8(truncatingIfNeeded: v + add)
            }
        }
        width = w; height = h; channels = n; bytes = out
    }

    init(width: Int, height: Int, channels: Int, bytes: [UInt8]) {
        self.width = width; self.height = height; self.channels = channels; self.bytes = bytes
    }

    /// Red, green, blue and alpha of every pixel, the colours multiplied by the alpha.
    var premultipliedRGBA: [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            let o = i * channels
            for c in 0..<3 { out[i * 4 + c] = bytes[channels == 1 ? o : o + c] }
            if channels == 4 {
                let alpha = Int(bytes[o + 3])
                out[i * 4 + 3] = UInt8(alpha)
                for c in 0..<3 { out[i * 4 + c] = UInt8((Int(out[i * 4 + c]) * alpha + 127) / 255) }
            }
        }
        return out
    }
}
#endif
