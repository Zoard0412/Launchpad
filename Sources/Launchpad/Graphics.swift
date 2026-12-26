import Accelerate
import AppKit

var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

func withoutAnimation(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

func animated(_ duration: TimeInterval, _ timing: CAMediaTimingFunctionName = .easeInEaseOut,
              completion: (() -> Void)? = nil, _ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(false)
    CATransaction.setAnimationDuration(duration)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: timing))
    if let completion { CATransaction.setCompletionBlock(completion) }
    body()
    CATransaction.commit()
}

/// FNV-1a: futások között is állandó kivonat a fájlnevekhez (a Swift saját Hasher-e indításonként más).
func stableHash(_ s: String) -> String {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return String(h, radix: 16)
}

/// Ikontár. Minden ikont egyszer rajzolunk ki, pontosan a kijelzett méretben, és nyers képként a gyorsítótár-mappába tesszük.
/// Onnan memóriába képezve (mmap) olvassuk: a megnyitás azonnali, a háttérben pedig nem foglal valódi memóriát.
final class IconCache {
    static let shared = IconCache()
    static let loaded = Notification.Name("LaunchpadIconLoaded")

    private let queue = DispatchQueue(label: "launchpad.icons", qos: .userInitiated)
    private let base: URL
    private var known: [String: AppEntry] = [:]
    private var open: [String: CGImage] = [:]
    private var pending = Set<String>()
    private(set) var pixels = 256
    private var style = IconCache.currentStyle()

    private init() {
        if let p = ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] {
            base = URL(fileURLWithPath: p).appendingPathComponent("icons")
        } else {
            base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("\(ownBundleID)/icons")
        }
    }

    /// A macOS ikonstílusa (alap, sötét, átlátszó, színezett) – ha változik, az ikonokat újra kell rajzolni.
    private static func currentStyle() -> String {
        let d = UserDefaults.standard
        return (d.string(forKey: "AppleIconAppearanceTheme") ?? "-") + "|" + (d.string(forKey: "AppleInterfaceStyle") ?? "-")
            + "|" + (d.string(forKey: "AppleIconAppearanceTintColor") ?? "-")
    }

    private var directory: URL { base.appendingPathComponent("\(pixels)-\(stableHash(style))", isDirectory: true) }

    private func file(_ e: AppEntry) -> URL {
        directory.appendingPathComponent(stableHash("\(e.path)|\(e.modified.timeIntervalSince1970)") + ".raw")
    }

    /// `changed`: azok az appok, amelyeknek a tartalma változott (friss telepítés, frissítés).
    func setEntries(_ entries: [AppEntry], changed: Set<String> = []) {
        let new = Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        for (path, e) in new where known[path]?.modified != e.modified || changed.contains(path) {
            if known[path] != nil { open[path] = nil }
            if changed.contains(path) { try? FileManager.default.removeItem(at: file(e)) }
        }
        open = open.filter { new[$0.key] != nil }
        known = new
        fill()
    }

    func setPixels(_ px: Int) {
        guard px != pixels else { return }
        pixels = px
        open.removeAll()
        fill()
    }

    /// Megnyitáskor hívjuk; igaz, ha a rendszer ikonstílusa közben megváltozott.
    func refreshStyle() -> Bool {
        let now = Self.currentStyle()
        guard now != style else { return false }
        style = now
        open.removeAll()
        fill()
        return true
    }

    func image(_ path: String) -> CGImage? {
        if let i = open[path] { return i }
        guard let e = known[path] else { return nil }
        if let i = Self.map(file(e), pixels) {
            open[path] = i
            return i
        }
        render(e)
        return nil
    }

    /// A memóriában tartott képek elengedése (a fájlok maradnak).
    func purge() { open.removeAll() }

    /// Háttérben megrajzolja, ami még nincs a tárban, majd kitakarítja a feleslegessé vált fájlokat.
    private func fill() {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for e in known.values where !FileManager.default.fileExists(atPath: file(e).path) { render(e) }
        let valid = Set(known.values.map { file($0).lastPathComponent })
        guard !valid.isEmpty else { return }
        queue.async { [base] in
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !valid.contains(name) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
            // Más méretű/stílusú készletből a legutóbbi kettő marad meg (pl. külső kijelző), a többi mehet.
            let others = ((try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { $0.lastPathComponent != dir.lastPathComponent }
                .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                .sorted { $0.1 > $1.1 }
            for (url, _) in others.dropFirst(2) { try? fm.removeItem(at: url) }
        }
    }

    private func render(_ e: AppEntry) {
        let target = file(e), px = pixels
        guard pending.insert(target.path).inserted else { return }
        queue.async {
            let ok = autoreleasepool { Self.draw(e.path, px, to: target) }
            DispatchQueue.main.async {
                self.pending.remove(target.path)
                if ok { NotificationCenter.default.post(name: Self.loaded, object: e.path) }
            }
        }
    }

    /// Csak tesztekhez: megvárja, amíg minden ikon elkészül.
    func waitUntilIdle() { queue.sync {} }

    private static func rowBytes(_ px: Int) -> Int { (px * 4 + 63) & ~63 }
    private static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

    private static func draw(_ path: String, _ px: Int, to url: URL) -> Bool {
        let icon = NSWorkspace.shared.icon(forFile: path)
        let row = rowBytes(px)
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: row,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo.rawValue),
              let data = ctx.data else { return false }
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        do {
            try Data(bytesNoCopy: data, count: row * px, deallocator: .none).write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    private static func map(_ url: URL, _ px: Int) -> CGImage? {
        let row = rowBytes(px)
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count == row * px,
              let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo, provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Feliratok előre kirajzolva, beleégetett árnyékkal – így lapozás közben nincs árnyékszámítás.
enum LabelRenderer {
    struct Label { var image: CGImage; var size: CGSize }
    private struct Key: Hashable { var text: String; var width: Int; var size: Int; var scale: Int; var dot: Bool }
    private static var cache: [Key: Label] = [:]

    static func height(_ fontSize: CGFloat) -> CGFloat { ceil(fontSize * 1.75) }
    static func purge() { cache.removeAll() }

    /// `dot`: kék pont a név előtt – frissen telepített, még el nem indított app.
    static func label(_ text: String, maxWidth: CGFloat, fontSize: CGFloat, scale: CGFloat, dot: Bool) -> Label? {
        let key = Key(text: text, width: Int(maxWidth), size: Int(fontSize * 10), scale: Int(scale * 10), dot: dot)
        if let c = cache[key] { return c }
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 3 * scale
        shadow.shadowOffset = NSSize(width: 0, height: -1 * scale)
        let s = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium), .foregroundColor: NSColor.white,
            .paragraphStyle: para, .shadow: shadow,
        ])
        let dotSpace: CGFloat = dot ? fontSize * 0.95 : 0
        let natural = s.size()
        let w = min(maxWidth, ceil(natural.width) + 10 + dotSpace), h = height(fontSize)
        guard let ctx = CGContext(data: nil, width: Int(w * scale), height: Int(h * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let th = ceil(natural.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        s.draw(with: NSRect(x: 4 + dotSpace, y: (h - th) / 2, width: w - 8 - dotSpace, height: th),
               options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        NSGraphicsContext.restoreGraphicsState()
        if dot {
            let d = fontSize * 0.6
            ctx.setFillColor(CGColor(srgbRed: 0.25, green: 0.62, blue: 1, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 4, y: (h - d) / 2, width: d, height: d))
        }
        guard let img = ctx.makeImage() else { return nil }
        let l = Label(image: img, size: CGSize(width: CGFloat(img.width) / scale, height: CGFloat(img.height) / scale))
        cache[key] = l
        return l
    }
}

/// Az aktuális háttérkép elmosva. Képernyőfelvételi engedély nem kell hozzá, mert a képfájlt olvassuk.
enum Wallpaper {
    private static var cache: (key: String, image: CGImage)?

    private static func key(_ url: URL, _ size: CGSize, _ dark: Bool) -> String {
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(mod)|\(dark)|\(size)"
    }

    static func blurred(for screen: NSScreen, dark: Bool) -> CGImage? {
        guard let url = source(for: screen) else { return nil }
        let size = screen.frame.size, k = key(url, size, dark)
        if let c = cache, c.key == k { return c.image }
        guard let img = blur(url, aspect: size.width / size.height, dark: dark) else { return nil }
        cache = (k, img)
        return img
    }

    /// Induláskor a háttérben elkészíti, hogy már az első megnyitás is azonnali legyen.
    static func prepare(for screen: NSScreen, dark: Bool) {
        guard let url = source(for: screen) else { return }
        let size = screen.frame.size, k = key(url, size, dark)
        guard cache?.key != k else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let img = blur(url, aspect: size.width / size.height, dark: dark) else { return }
            DispatchQueue.main.async { cache = (k, img) }
        }
    }

    /// Mozgó („aerial”) háttérnél a rendszer csak egy helyettesítő képet ad vissza, ezért ott az előnézeti képet keressük meg.
    static func source(for screen: NSScreen) -> URL? {
        let store = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.apple.wallpaper")
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        guard url.lastPathComponent == "DefaultDesktop.heic" else {
            return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
        }
        if let data = try? Data(contentsOf: store.appendingPathComponent("Store/Index.plist")),
           let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let id = aerialID(root) {
            let thumb = store.appendingPathComponent("aerials/thumbnails/\(id).png")
            return FileManager.default.isReadableFile(atPath: thumb.path) ? thumb : nil
        }
        return url
    }

    private static func aerialID(_ root: [String: Any]) -> String? {
        func search(_ node: Any, inDesktop: Bool) -> String? {
            if let dict = node as? [String: Any] {
                if inDesktop, dict["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
                   let conf = dict["Configuration"] as? Data,
                   let p = try? PropertyListSerialization.propertyList(from: conf, format: nil) as? [String: Any],
                   let id = p["assetID"] as? String { return id }
                for (k, v) in dict.sorted(by: { $0.key < $1.key }) where k != "Idle" {
                    if let r = search(v, inDesktop: inDesktop || k == "Desktop" || k == "Linked") { return r }
                }
            } else if let list = node as? [Any] {
                for v in list { if let r = search(v, inDesktop: inDesktop) { return r } }
            }
            return nil
        }
        for k in ["Displays", "AllSpacesAndDisplays", "SystemDefault"] {
            if let n = root[k], let r = search(n, inDesktop: false) { return r }
        }
        return nil
    }

    /// Kis méretben, processzorral mosunk el: pár ezredmásodperc, és nem húzza be a teljes Core Image/Metal gépezetet a memóriába.
    private static func blur(_ url: URL, aspect: CGFloat, dark: Bool) -> CGImage? {
        let w = 480, h = max(1, Int((480 / aspect).rounded()))
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 640,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let small = CGImageSourceCreateThumbnailAtIndex(src, variant(src, dark: dark), opts as CFDictionary),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let pixels = ctx.data else { return nil }
        ctx.interpolationQuality = .high
        let s = max(CGFloat(w) / CGFloat(small.width), CGFloat(h) / CGFloat(small.height))
        let dw = CGFloat(small.width) * s, dh = CGFloat(small.height) * s
        ctx.draw(small, in: CGRect(x: (CGFloat(w) - dw) / 2, y: (CGFloat(h) - dh) / 2, width: dw, height: dh))

        // Három dobozszűrő egymás után gyakorlatilag Gauss-elmosás.
        let count = w * h * 4
        let spare = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 64)
        defer { spare.deallocate() }
        var a = vImage_Buffer(data: pixels, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        var b = vImage_Buffer(data: spare, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
        for _ in 0..<2 {
            vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, 33, 33, nil, vImage_Flags(kvImageEdgeExtend))
            vImageBoxConvolve_ARGB8888(&b, &a, nil, 0, 0, 33, 33, nil, vImage_Flags(kvImageEdgeExtend))
        }
        // Kicsit élénkebb színek, ahogy a régi Launchpad hátterén is látszott.
        let p = pixels.bindMemory(to: UInt8.self, capacity: count)
        for i in stride(from: 0, to: count, by: 4) {
            let bl = Float(p[i]), g = Float(p[i + 1]), r = Float(p[i + 2])
            let l = 0.0722 * bl + 0.7152 * g + 0.2126 * r
            p[i] = UInt8(min(max(l + (bl - l) * 1.25, 0), 255))
            p[i + 1] = UInt8(min(max(l + (g - l) * 1.25, 0), 255))
            p[i + 2] = UInt8(min(max(l + (r - l) * 1.25, 0), 255))
        }
        return ctx.makeImage()
    }

    /// Világos/sötét változatú .heic háttereknél a megfelelő kép sorszáma.
    private static func variant(_ src: CGImageSource, dark: Bool) -> Int {
        let n = CGImageSourceGetCount(src)
        guard n > 1, let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil),
              let tags = CGImageMetadataCopyTags(meta) as? [CGImageMetadataTag] else { return 0 }
        for t in tags where CGImageMetadataTagCopyPrefix(t) as String? == "apple_desktop" {
            guard let v = CGImageMetadataTagCopyValue(t) as? String, let data = Data(base64Encoded: v),
                  let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            let ap = (p["ap"] as? [String: Any]) ?? p
            if let i = (ap[dark ? "d" : "l"] as? NSNumber)?.intValue, i >= 0, i < n { return i }
        }
        return 0
    }
}
