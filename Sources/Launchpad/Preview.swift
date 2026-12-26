import AppKit
import SwiftUI

/// Képek a felületről képernyőfelvétel nélkül – a valódi appokkal, de ideiglenes adatmappával.
enum Preview {
    static func render(to dir: URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("launchpad-elonezet-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let real = AppLibrary.defaultDirectory.appendingPathComponent("layout.json")
        try? FileManager.default.copyItem(at: real, to: tmp.appendingPathComponent("layout.json"))
        setenv("LAUNCHPAD_DATA", tmp.path, 1)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let screen = NSScreen.main else { print("nincs képernyő"); return }

        let lib = AppLibrary(directory: tmp)
        let v = LauncherView(library: lib)
        let f = screen.frame, vis = screen.visibleFrame
        let insets = NSEdgeInsets(top: f.maxY - vis.maxY, left: vis.minX - f.minX, bottom: vis.minY - f.minY, right: f.maxX - vis.maxX)
        v.configure(size: f.size, insets: insets, scale: 2)
        lib.loadNow()
        // Mintának egy „frissen telepített” app a kék pöttyel.
        var sample = lib.layout
        if let last = sample.pages.last?.last(where: { !$0.isFolder }) { sample.fresh = [last.key] }
        lib.set(sample)
        v.refresh(animate: false)
        v.prepareToShow()
        IconCache.shared.waitUntilIdle()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        for g in [v.rootGrid, v.resultGrid] { g.reloadImages() }
        let back = Wallpaper.blurred(for: screen, dark: true)

        func shot(_ name: String) {
            v.folder?.grid.reloadImages()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            guard let img = draw(v, back) else { return }
            write(img, dir.appendingPathComponent(name + ".png"))
        }
        shot("1-fooldal")
        if v.rootGrid.pages.count > 1 {
            v.rootGrid.scroll(to: 1, animate: false)
            shot("2-masodik-oldal")
            v.rootGrid.scroll(to: 0, animate: false)
        }
        if let id = lib.layout.pages.flatMap({ $0 }).compactMap(\.folder).first?.id {
            v.openFolder(id)
            shot("3-mappa")
            v.closeFolder(animate: false)
        }
        v.setQuery("ter")
        shot("4-kereses")
        v.setQuery("")
        v.setEditing(true, sticky: true)
        shot("5-szerkesztes")
        v.setEditing(false)

        let host = NSHostingView(rootView: SettingsView(library: lib))
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 860)
        let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            if let c = rep.cgImage { write(c, dir.appendingPathComponent("6-beallitasok.png")) }
        }
        print("kész: \(dir.path)")
    }

    private static func draw(_ v: LauncherView, _ back: CGImage?) -> CGImage? {
        let s: CGFloat = 1, w = Int(v.bounds.width * s), h = Int(v.bounds.height * s)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.scaleBy(x: s, y: s)
        let r = v.bounds
        if let back { ctx.draw(back, in: r) } else { ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(r) }
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.24))
        ctx.fill(r)
        for sub in v.subviews where !sub.isHidden {
            ctx.saveGState()
            if let l = sub.layer, l.sublayers?.isEmpty == false, sub !== v.searchBox, sub !== v.titleField {
                l.render(in: ctx)
            } else if let rep = sub.bitmapImageRepForCachingDisplay(in: sub.bounds) {
                sub.cacheDisplay(in: sub.bounds, to: rep)
                let o = CGRect(x: sub.frame.minX, y: r.height - sub.frame.maxY, width: sub.frame.width, height: sub.frame.height)
                if sub === v.searchBox {
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.13))
                    ctx.addPath(CGPath(roundedRect: o, cornerWidth: 8, cornerHeight: 8, transform: nil))
                    ctx.fillPath()
                }
                if let c = rep.cgImage { ctx.draw(c, in: o) }
            }
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    private static func write(_ img: CGImage, _ url: URL) {
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
    }
}
