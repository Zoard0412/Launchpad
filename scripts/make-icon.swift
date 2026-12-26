// Az alkalmazás ikonja: sötét lap színes csempékkel, a régi Launchpad hangulatában.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> CGImage {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let sp = CGColorSpace(name: CGColorSpace.sRGB)!
    func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }
    func rounded(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
    func fill(_ path: CGPath, _ a: CGColor, _ b: CGColor) {
        let r = path.boundingBox
        c.saveGState()
        c.addPath(path); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: sp, colors: [a, b] as CFArray, locations: [0, 1])!,
                             start: CGPoint(x: r.midX, y: r.maxY), end: CGPoint(x: r.midX, y: r.minY), options: [])
        c.restoreGState()
    }
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824), shape = rounded(plate, 186)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.4))
    c.addPath(shape); c.setFillColor(color(0x1B1C20)); c.fillPath()
    c.restoreGState()
    fill(shape, color(0x323338), color(0x121316))
    // Vékony, felül világosabb perem, hogy sötét háttéren is látsszon a lap széle – mint a rendszer sötét ikonjain.
    let rim = CGMutablePath()
    rim.addPath(shape)
    rim.addPath(rounded(plate.insetBy(dx: 5, dy: 5), 181))
    c.saveGState()
    c.addPath(rim); c.clip(using: .evenOdd)
    c.drawLinearGradient(CGGradient(colorsSpace: sp, colors: [color(0xFFFFFF, 0.3), color(0xFFFFFF, 0.07)] as CFArray, locations: [0, 1])!,
                         start: CGPoint(x: plate.midX, y: plate.maxY), end: CGPoint(x: plate.midX, y: plate.minY), options: [])
    c.restoreGState()

    let tiles: [(UInt32, UInt32)] = [
        (0xFF6B5E, 0xE8392B), (0xFFB340, 0xF58A07), (0xFFE04A, 0xF6BE0B),
        (0x6EDC5F, 0x2DB13B), (0x4FD8E0, 0x12A5BE), (0x55A8FF, 0x1769E8),
        (0x9A7BFF, 0x6540E0), (0xFF77B7, 0xE7347F), (0xC3CAD4, 0x8791A0),
    ]
    let side: CGFloat = 176, gap: CGFloat = 50, start = 512 - (3 * side + 2 * gap) / 2
    for (i, t) in tiles.enumerated() {
        let r = CGRect(x: start + CGFloat(i % 3) * (side + gap), y: start + CGFloat(2 - i / 3) * (side + gap), width: side, height: side)
        let p = rounded(r, 44)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x000000, 0.45))
        c.addPath(p); c.setFillColor(color(t.1)); c.fillPath()
        c.restoreGState()
        fill(p, color(t.0), color(t.1))
    }
    return c.makeImage()!
}

for base in [16, 32, 128, 256, 512] {
    for k in [1, 2] {
        let name = "icon_\(base)x\(base)\(k == 2 ? "@2x" : "").png"
        try! NSBitmapImageRep(cgImage: draw(base * k)).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
    }
}
