import AppKit

/// Egy folyamatban lévő áthelyezés. Az idő mindig paraméterként érkezik, így a teljes viselkedés tesztelhető.
final class Drag {
    enum Place: Equatable {
        case slot(Int, Int)       // oldal, hely
        case inFolder(Int)
        case into(String)         // ráejtés erre az elemre
    }

    let item: Item
    var base: Layout              // a húzott elem nélkül; az üres oldalak is megmaradnak
    var folder: String?           // épp ezen a nyitott mappán belül járunk
    var place: Place?
    var pending: Place?
    var pendingSince: TimeInterval = 0
    var edge = 0
    var edgeSince: TimeInterval = 0
    var outsideSince: TimeInterval?
    var target: String?           // kiemelt ejtési cél

    init(item: Item, base: Layout, folder: String?, place: Place) {
        self.item = item
        self.base = base
        self.folder = folder
        self.place = place
    }

    func working(capacity: Int) -> Layout {
        var l = base
        switch place {
        case .slot(let p, let i): l.insert(item, page: p, index: i)
        case .inFolder(let i):
            if case .app(let a) = item, let f = folder { l.addApp(a, toFolder: f, index: i) }
        case .into, nil: break
        }
        return l.normalized(capacity: capacity, keepEmptyPages: true)
    }
}

extension LauncherView: NSDraggingSource {
    static let folderType = NSPasteboard.PasteboardType("hu.szotyi.launchpad.folder")

    func startDrag(_ h: PagedGrid.Hit, in g: PagedGrid, event: NSEvent) {
        guard let item = g.items.first(where: { $0.key == h.key }), let frame = g.iconFrame(h.key) else { return }
        // Az alkalmazás fájlként is utazik, így a Dockra is rá lehet húzni.
        let writer: NSPasteboardWriting
        if case .app(let a) = item {
            writer = NSURL(fileURLWithPath: a.path)
        } else {
            let p = NSPasteboardItem()
            p.setString(item.key, forType: Self.folderType)
            writer = p
        }
        let shift = folder?.frame.origin ?? .zero
        let image = dragImage(item)
        let d = NSDraggingItem(pasteboardWriter: writer)
        let grow = frame.width * 0.05
        d.setDraggingFrame(frame.offsetBy(dx: shift.x, dy: shift.y).insetBy(dx: -grow, dy: -grow), contents: image)
        if query.isEmpty { beginDrag(h, in: g) }
        // A keresőmező szövegként fogadná a ráejtett appot (beírná az útvonalát), ezért húzáskor kivesszük a célok közül.
        searchBox.field.currentEditor()?.unregisterDraggedTypes()
        let s = beginDraggingSession(with: [d], event: event, source: self)
        s.animatesToStartingPositionsOnCancelOrFail = !query.isEmpty
    }

    private func dragImage(_ item: Item) -> NSImage {
        let side = rootGrid.metrics.icon
        let size = NSSize(width: side, height: side)
        func icon(_ path: String) -> NSImage {
            IconCache.shared.image(path).map { NSImage(cgImage: $0, size: size) } ?? NSWorkspace.shared.icon(forFile: path)
        }
        guard case .folder(let f) = item else { return icon(item.apps[0].path) }
        return NSImage(size: size, flipped: true) { _ in
            let ps = ItemNode.plateSide(side), o = (side - ps) / 2
            NSColor.white.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: NSRect(x: o, y: o, width: ps, height: ps), xRadius: ps * 0.235, yRadius: ps * 0.235).fill()
            let pad = ps * 0.105, step = (ps - 2 * pad) / 3
            for (i, a) in f.apps.prefix(9).enumerated() {
                icon(a.path).draw(in: NSRect(x: o + pad + CGFloat(i % 3) * step, y: o + pad + CGFloat(i / 3) * step, width: step, height: step),
                                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            return true
        }
    }

    // MARK: A húzás menete

    func beginDrag(_ h: PagedGrid.Hit, in g: PagedGrid) {
        guard let item = g.items.first(where: { $0.key == h.key }) else { return }
        var base = library.layout.normalized(capacity: capacity)
        if let f = folder, g === f.grid {
            let index = h.page * g.metrics.capacity + h.index
            base.removeApp(h.key, fromFolder: f.id)
            drag = Drag(item: item, base: base, folder: f.id, place: .inFolder(index))
        } else {
            guard let pos = base.position(of: h.key) else { return }
            base.remove(h.key)
            drag = Drag(item: item, base: base, folder: nil, place: .slot(pos.page, pos.index))
        }
        activeGrid.select(nil)
        markLifted()
    }

    /// A húzott elem helye üresen látszik (magát az ikont az egér viszi).
    func markLifted() {
        guard let d = drag else { return }
        withoutAnimation {
            rootGrid.node(d.item.key)?.lifted = true
            folder?.grid.node(d.item.key)?.lifted = true
        }
    }

    func dragMoved(to p: CGPoint, now: TimeInterval) {
        guard let d = drag else { return }
        if let id = d.folder {
            guard let f = folder, f.id == id else { leaveFolder(d); return }
            if f.frame.insetBy(dx: -28, dy: -28).contains(p) {
                d.outsideSince = nil
                moveInFolder(d, f, CGPoint(x: p.x - f.frame.minX, y: p.y - f.frame.minY), now)
            } else {
                propose(nil, d, now)
                if let since = d.outsideSince { if now - since > 0.25 { leaveFolder(d) } } else { d.outsideSince = now }
            }
        } else {
            moveInRoot(d, p, now)
        }
    }

    private func moveInFolder(_ d: Drag, _ f: FolderPanel, _ q: CGPoint, _ now: TimeInterval) {
        let g = f.grid, m = g.metrics
        if g.pages.count > 1, atEdge(d, g, x: q.x, low: 26, high: f.frame.width - 26, now: now) { return }
        let items = g.pages[g.page]
        let own = items.firstIndex { $0.key == d.item.key }
        guard let i = slotIndex(near: q, m, count: items.count, own: own) else { propose(nil, d, now); return }
        propose(.inFolder(g.page * m.capacity + i), d, now)
    }

    private func moveInRoot(_ d: Drag, _ p: CGPoint, _ now: TimeInterval) {
        let g = rootGrid, m = g.metrics
        if atEdge(d, g, x: p.x, low: 56, high: bounds.width - 56, now: now) { return }
        guard g.pages.indices.contains(g.page) else { return }
        let items = g.pages[g.page]
        let own = items.firstIndex { $0.key == d.item.key }
        let s = m.slot(near: p)
        if !d.item.isFolder, s < items.count, s != own {
            let c = m.iconCenter(s)
            if hypot(p.x - c.x, p.y - c.y) < m.icon * 0.4 { propose(.into(items[s].key), d, now); return }
        }
        guard let i = slotIndex(near: p, m, count: items.count, own: own) else { propose(nil, d, now); return }
        propose(.slot(g.page, i), d, now)
    }

    /// Hová kerülne az elem, ha itt engednénk el. `nil`: ott van, ahol lennie kell.
    private func slotIndex(near p: CGPoint, _ m: GridMetrics, count: Int, own: Int?) -> Int? {
        let s = m.slot(near: p)
        let right = p.x > m.center(s).x
        let i: Int
        if let o = own {
            if s == o { return nil }
            if s >= count { i = count - 1 }
            else if s > o { i = right ? s : s - 1 }
            else { i = right ? s + 1 : s }
            return i == o ? nil : i
        }
        i = s >= count ? count : (right ? s + 1 : s)
        return min(i, m.capacity - 1)
    }

    /// Rövid kivárás, hogy átvonuláskor ne ugráljon minden ikon.
    private func propose(_ new: Drag.Place?, _ d: Drag, _ now: TimeInterval) {
        if new != d.pending {
            d.pending = new
            d.pendingSince = now
            setTarget(nil, d)
        }
        guard let new else { return }
        let wait: TimeInterval
        if case .into(let k) = new { wait = k.hasPrefix("folder:") ? 0.08 : 0.28 } else { wait = 0.14 }
        guard now - d.pendingSince >= wait else { return }
        if case .into(let k) = new { setTarget(k, d); return }
        d.place = new
        d.pending = nil
        refresh(animate: true)
    }

    private func setTarget(_ key: String?, _ d: Drag) {
        guard key != d.target else { return }
        animated(0.18) {
            if let t = d.target { rootGrid.node(t)?.setTargeted(false) }
            if let k = key { rootGrid.node(k)?.setTargeted(true) }
        }
        d.target = key
    }

    /// A képernyő (vagy a mappa) szélénél kivárva lapoz; az utolsó oldalon túl új oldalt nyit.
    private func atEdge(_ d: Drag, _ g: PagedGrid, x: CGFloat, low: CGFloat, high: CGFloat, now: TimeInterval) -> Bool {
        let dir = x < low ? -1 : (x > high ? 1 : 0)
        guard dir != 0 else { d.edge = 0; return false }
        propose(nil, d, now)
        if d.edge != dir { d.edge = dir; d.edgeSince = now; return true }
        guard now - d.edgeSince > 0.6 else { return true }
        d.edgeSince = now + 0.2
        let next = g.page + dir
        guard next >= 0 else { return true }
        if g === rootGrid {
            if next >= d.base.pages.count {
                guard next == d.base.pages.count, !(d.base.pages.last?.isEmpty ?? true) else { return true }
                d.base.pages.append([])
            }
            d.place = .slot(next, min(d.base.pages[next].count, capacity - 1))
        } else {
            guard next < g.pages.count else { return true }
            let total = d.folder.flatMap { d.base.folder($0) }?.apps.count ?? 0
            d.place = .inFolder(min(next * g.metrics.capacity, total))
        }
        refresh(animate: true)
        turnPage(g, to: next)
        return true
    }

    private func leaveFolder(_ d: Drag) {
        d.folder = nil
        d.outsideSince = nil
        d.pending = nil
        d.place = nil
        closeFolder()
        refresh(animate: true)
    }

    func dragDropped(at p: CGPoint) {
        guard let d = drag else { return }
        // Amit a felhasználó már egyértelműen megcélzott, azt kivárás nélkül is elfogadjuk.
        switch d.pending {
        case .slot, .inFolder: d.place = d.pending
        case .into(let k) where k.hasPrefix("folder:"): d.target = k
        default: break
        }
        var l = d.base
        var created: String?
        if let t = d.target, case .app(let a) = d.item {
            if t.hasPrefix("folder:") {
                l.addApp(a, toFolder: String(t.dropFirst("folder:".count)))
            } else {
                let id = UUID().uuidString
                l.makeFolder(target: t, dragged: a, name: FolderNaming.name(target: t, dragged: a.path), id: id)
                created = id
            }
        } else if d.place == nil {
            l.insert(d.item, page: rootGrid.page, index: .max)
        } else {
            l = d.working(capacity: capacity)
        }
        finish(d, landing: d.target == nil ? p : nil)
        l.dissolveSmallFolders()
        l = l.normalized(capacity: capacity)
        // Ha húzás közben települt vagy tűnt el app, az se vesszen el.
        l.reconcile(installed: Array(library.entries.values), capacity: capacity, markNew: true)
        library.set(l)
        if let id = created { openFolder(id) }
    }

    func dragCancelled() {
        guard let d = drag else { return }
        finish(d, landing: nil)
        refresh(animate: true)
    }

    func endDragIfNeeded() { if drag != nil { dragCancelled() } }

    private func finish(_ d: Drag, landing: CGPoint?) {
        setTarget(nil, d)
        drag = nil
        let shift = folder?.frame.origin ?? .zero
        withoutAnimation {
            for g in [rootGrid, folder?.grid].compactMap({ $0 }) {
                guard let n = g.node(d.item.key) else { continue }
                n.lifted = false
                // Az ikon az elengedés helyéről csúszik a helyére.
                if let p = landing, !reduceMotion {
                    let from = g === rootGrid ? p : CGPoint(x: p.x - shift.x, y: p.y - shift.y)
                    n.land(from: CGPoint(x: from.x + g.offset, y: from.y))
                }
            }
        }
    }

    // MARK: AppKit-illesztés

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .withinApplication ? [.move, .generic] : [.copy, .link, .generic]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) {
        if drag != nil { dragCancelled() }
    }

    private func isOurs(_ i: NSDraggingInfo) -> Bool { drag != nil && i.draggingSource as? LauncherView === self }

    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }

    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation {
        guard isOurs(i) else { return [] }
        dragMoved(to: convert(i.draggingLocation, from: nil), now: CACurrentMediaTime())
        return .move
    }

    override func prepareForDragOperation(_ i: NSDraggingInfo) -> Bool { isOurs(i) }

    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        guard isOurs(i) else { return false }
        dragDropped(at: convert(i.draggingLocation, from: nil))
        return true
    }
}

private extension ItemNode {
    func land(from p: CGPoint) {
        let a = CABasicAnimation(keyPath: "position")
        a.fromValue = CGPoint(x: p.x, y: p.y + GridMetrics.labelGap + 8)
        a.duration = 0.22
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(a, forKey: "land")
    }
}
