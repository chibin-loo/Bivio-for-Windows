import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Images the corpus documents include, drawn here so the test is reproducible.
enum TestAssets {
    static func write(to dir: URL) throws {
        try writeImage(photo(), to: dir.appendingPathComponent("photo.jpg"), type: .jpeg)
        try writeImage(diagram(), to: dir.appendingPathComponent("diagram.png"), type: .png)
        try writeImage(logo(), to: dir.appendingPathComponent("logo.png"), type: .png)
    }

    static func writeImage(_ image: CGImage, to url: URL, type: UTType) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "pdf2tex-tests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Can't write \(url.path)"])
        }
        let props: [CFString: Any] = type == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "pdf2tex-tests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Can't encode \(url.path)"])
        }
    }

    static func context(_ w: Int, _ h: Int, alpha: Bool = false) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    }

    /// A smooth, photograph-like picture: gradients and soft discs.
    static func photo() -> CGImage {
        let w = 640, h = 400
        let c = context(w, h)
        let colors = [CGColor(srgbRed: 0.10, green: 0.25, blue: 0.55, alpha: 1), CGColor(srgbRed: 0.95, green: 0.70, blue: 0.35, alpha: 1)] as CFArray
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
        c.drawLinearGradient(g, start: CGPoint(x: 0, y: 0), end: CGPoint(x: w, y: h), options: [])
        for k in 0..<7 {
            let r = CGFloat(30 + k * 9)
            let x = CGFloat(60 + k * 85), y = CGFloat(120 + (k % 3) * 70)
            let inner = [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.8), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray
            let rg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: inner, locations: [0, 1])!
            c.drawRadialGradient(rg, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
        }
        return c.makeImage()!
    }

    /// Flat shapes with sharp edges, as a diagram exported from another program.
    static func diagram() -> CGImage {
        let w = 400, h = 300
        let c = context(w, h)
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.setFillColor(CGColor(srgbRed: 0.85, green: 0.2, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 30, y: 40, width: 120, height: 90))
        c.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.85, alpha: 1)); c.fillEllipse(in: CGRect(x: 200, y: 120, width: 150, height: 150))
        c.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); c.setLineWidth(6)
        c.move(to: CGPoint(x: 20, y: 260)); c.addLine(to: CGPoint(x: 380, y: 20)); c.strokePath()
        c.setFillColor(CGColor(srgbRed: 0.2, green: 0.7, blue: 0.3, alpha: 1))
        c.move(to: CGPoint(x: 60, y: 180)); c.addLine(to: CGPoint(x: 160, y: 180)); c.addLine(to: CGPoint(x: 110, y: 270)); c.closePath(); c.fillPath()
        return c.makeImage()!
    }

    /// A small mark on a transparent background.
    static func logo() -> CGImage {
        let c = context(64, 64, alpha: true)
        c.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
        c.setFillColor(CGColor(srgbRed: 0.55, green: 0.15, blue: 0.65, alpha: 1)); c.fillEllipse(in: CGRect(x: 6, y: 6, width: 52, height: 52))
        c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); c.fillEllipse(in: CGRect(x: 22, y: 22, width: 20, height: 20))
        return c.makeImage()!
    }
}
#else
/// The same pictures, drawn beforehand: Tests/assets.
enum TestAssets {
    static func write(to dir: URL) throws {
        let folder = URL(fileURLWithPath: "Reconstruct/Tests/assets")
        for name in ["photo.jpg", "diagram.png", "logo.png"] {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
    }
}
#endif
