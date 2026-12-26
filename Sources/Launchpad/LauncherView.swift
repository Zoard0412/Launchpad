import AppKit

protocol LauncherDelegate: AnyObject {
    func launcherWantsClose()
    func launcherOpen(_ entry: AppEntry)
    func launcherShowSettings()
    func launcherQuit()
    /// Párbeszédablak úgy, hogy közben a Launchpad ne záródjon be.
    func launcherAlert(_ alert: NSAlert) -> NSApplication.ModalResponse
}

/// Megnyitott mappa a képernyő közepén.
final class FolderPanel {
    let id: String
    let group = CALayer()
    let box = CALayer()
    let grid = PagedGrid()
    let dots = PageDots()
    var frame = CGRect.zero

    init(id: String) {
        self.id = id
        box.backgroundColor = CGColor(gray: 1, alpha: 0.16)
        box.borderColor = CGColor(gray: 1, alpha: 0.18)
        box.borderWidth = 1
        box.cornerCurve = .continuous
        box.cornerRadius = 36
        grid.layer.masksToBounds = true
        grid.layer.cornerRadius = 36
        grid.layer.cornerCurve = .continuous
        group.addSublayer(box)
        group.addSublayer(grid.layer)
        group.addSublayer(dots.layer)
    }
}

/// A Launchpad teljes felülete. A koordináták bal felső sarokból indulnak.
final class LauncherView: NSView, GridSource, NSTextFieldDelegate {
    /// A rétegeket tartó nézet; az egéreseményeket a szülője kapja.
    private final class Canvas: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    let library: AppLibrary
    weak var delegate: LauncherDelegate?

    private let canvas = Canvas()
    private let flip = CALayer()
    private let stage = CALayer()
    let rootGrid = PagedGrid()
    let resultGrid = PagedGrid()
    private let dots = PageDots()
    let searchBox = SearchBox()
    let titleField = TitleField()
    private(set) var folder: FolderPanel?
    private(set) var query = ""
    private(set) var editing = false
    private var stickyEditing = false
    private var insets = NSEdgeInsets()
    private(set) var scale: CGFloat = 2
    private var link: CADisplayLink?
    var drag: Drag?

    init(library: AppLibrary) {
        self.library = library
        super.init(frame: .zero)
        let backing = CALayer()
        canvas.layer = backing
        canvas.wantsLayer = true
        flip.isGeometryFlipped = true
        flip.anchorPoint = .zero
        backing.addSublayer(flip)
        flip.addSublayer(stage)
        for l in [rootGrid.layer, resultGrid.layer, dots.layer] { stage.addSublayer(l) }
        resultGrid.layer.isHidden = true
        for g in [rootGrid, resultGrid] {
            g.source = self
            g.onPageChange = { [weak self] in self?.updateDots() }
        }
        addSubview(canvas)
        addSubview(searchBox)
        addSubview(titleField)
        titleField.isHidden = true
        searchBox.field.delegate = self
        titleField.delegate = self
        searchBox.onClear = { [weak self] in self?.setQuery("") }
        registerForDraggedTypes([.fileURL, Self.folderType])
        NotificationCenter.default.addObserver(forName: IconCache.loaded, object: nil, queue: .main) { [weak self] n in
            guard let self, let path = n.object as? String else { return }
            for g in self.grids { g.iconArrived(path) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var grids: [PagedGrid] { [rootGrid, resultGrid] + (folder.map { [$0.grid] } ?? []) }
    var activeGrid: PagedGrid { folder?.grid ?? (query.isEmpty ? rootGrid : resultGrid) }
    var capacity: Int { library.capacity }

    // MARK: Elrendezés

    private var searchFrame = CGRect.zero
    private var gridArea = CGRect.zero
    private var dotsCenter = CGPoint.zero

    /// Megnyitás előtt hívjuk az aktuális képernyő adataival. Az `insets` a menüsor és a Dock helye.
    func configure(size: CGSize, insets: NSEdgeInsets, scale: CGFloat) {
        setFrameSize(size)
        self.insets = insets
        self.scale = scale
        relayout()
    }

    private func relayout() {
        let w = bounds.width, h = bounds.height
        withoutAnimation {
            canvas.frame = bounds
            flip.bounds = bounds
            stage.bounds = bounds
            stage.position = CGPoint(x: w / 2, y: h / 2)
        }
        searchFrame = CGRect(x: ((w - 250) / 2).rounded(), y: (insets.top + max(10, h * 0.017)).rounded(), width: 250, height: 30)
        searchBox.frame = searchFrame
        dotsCenter = CGPoint(x: w / 2, y: (h - insets.bottom - 22).rounded())
        let top = searchFrame.maxY + max(16, h * 0.026)
        let side = max(24, w * 0.07)
        gridArea = CGRect(x: insets.left + side, y: top, width: w - insets.left - insets.right - 2 * side, height: dotsCenter.y - 16 - top)
        let m = metrics(for: gridArea, columns: Prefs.shared.columns, rows: Prefs.shared.rows)
        IconCache.shared.setPixels(max(32, Int((m.icon * scale).rounded())))
        refresh(animate: false, metrics: m)
    }

    private func metrics(for area: CGRect, columns: Int, rows: Int) -> GridMetrics {
        var m = GridMetrics()
        m.page = bounds.size
        m.origin = area.origin
        m.columns = columns
        m.rows = rows
        m.scale = scale
        m.cell = CGSize(width: area.width / CGFloat(columns), height: area.height / CGFloat(rows))
        // A felirat mérete az ikonéval együtt változik, ezért két lépésben számolunk.
        let raw = min(m.cell.width * 0.66, (m.cell.height - 26) * 0.84, 128) * Prefs.shared.iconScale
        m.font = min(max((raw * 0.112 * 2).rounded() / 2, 11), 14)
        let limit = min(m.cell.width - 6, m.cell.height - m.labelHeight - GridMetrics.labelGap - 2)
        m.icon = max(24, min(raw, limit).rounded())
        return m
    }

    /// A képernyőn látszó elrendezés: húzás közben az ideiglenes, egyébként a mentett.
    var shownLayout: Layout {
        drag.map { $0.working(capacity: capacity) } ?? library.layout.normalized(capacity: capacity)
    }

    func refresh(animate: Bool, metrics m: GridMetrics? = nil) {
        let l = shownLayout
        let m = m ?? rootGrid.metrics
        rootGrid.update(l.pages, metrics: m, animate: animate)
        if !query.isEmpty { updateResults() }
        if let f = folder {
            if let data = l.folder(f.id) { layoutFolder(f, data, animate: animate) } else { closeFolder() }
        }
        markLifted()
        updateDots()
    }

    private func updateDots() {
        let g = query.isEmpty ? rootGrid : resultGrid
        dots.update(count: g.pages.count, current: g.page, center: dotsCenter)
        if let f = folder {
            f.dots.update(count: f.grid.pages.count, current: f.grid.page, center: CGPoint(x: f.frame.width / 2, y: f.frame.height - 20))
        }
    }

    // MARK: GridSource

    func title(of item: Item) -> String {
        switch item {
        case .app(let a): return library.entries[a.path]?.name ?? URL(fileURLWithPath: a.path).deletingPathExtension().lastPathComponent
        case .folder(let f): return f.name
        }
    }

    func isNew(_ item: Item) -> Bool {
        let fresh = library.layout.fresh
        return !fresh.isEmpty && item.apps.contains { fresh.contains($0.path) }
    }

    func canDelete(_ item: Item) -> Bool {
        guard case .app(let a) = item, let e = library.entries[a.path] else { return false }
        return !e.isSystem
    }

    // MARK: Megnyitás és bezárás

    /// Tiszta lap: nincs keresés, nyitott mappa, szerkesztés vagy kijelölés.
    func prepareToShow() {
        endDragIfNeeded()
        rootGrid.live = true
        resultGrid.live = true
        setEditing(false)
        if folder != nil { closeFolder(animate: false) }
        if !query.isEmpty || !searchBox.field.stringValue.isEmpty { setQuery("") }
        rootGrid.select(nil)
        withoutAnimation {
            rootGrid.layer.opacity = 1
            stage.transform = CATransform3DIdentity
        }
        rootGrid.scroll(to: rootGrid.page, animate: false)
        updateDots()
    }

    func zoom(from a: CGFloat, to b: CGFloat, duration: TimeInterval) {
        guard !reduceMotion else { return }
        let z = CABasicAnimation(keyPath: "transform.scale")
        z.fromValue = a
        z.toValue = b
        z.duration = duration
        z.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.25, 1)
        z.fillMode = .both
        z.isRemovedOnCompletion = a > b ? true : false   // kifelé nagyítva a bezárás végéig úgy marad
        stage.add(z, forKey: "zoom")
    }

    func didHide() {
        stopLink()
        fingersDown = false
        wheelGrid = nil
        stage.removeAnimation(forKey: "zoom")
        setEditing(false)
        holdTimer?.cancel()
        press = nil
    }

    /// Háttérben: minden kép elengedése. A következő megnyitás a gyorsítótár-fájlokból tölti vissza.
    func releaseImages() {
        grids.forEach { $0.unload() }
        IconCache.shared.purge()
        LabelRenderer.purge()
    }

    // MARK: Lapozás – képernyő-órajel csak addig fut, amíg az ujjad a lapot viszi

    private var fingersDown = false
    private var sendTime: TimeInterval = 0
    private lazy var sender: DispatchSourceTimer = {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        t.setEventHandler { [weak self] in
            // A kitűzött időpont számít, nem az, hogy az időzítő egy hajszállal később szólt-e.
            if let self { self.grids.forEach { $0.follow(self.sendTime) } }
        }
        t.activate()
        return t
    }()

    private func startLink() {
        guard link == nil, window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    /// A rendszer épp most zárja a képkockát, ezért nem itt küldünk, hanem a képkocka közepén (lásd `PagedGrid`).
    @objc private func tick(_ l: CADisplayLink) {
        guard fingersDown || grids.contains(where: \.isTracking) else { return stopLink() }
        sendTime = l.timestamp + (l.targetTimestamp - l.timestamp) * PagedGrid.sendPoint
        sender.schedule(deadline: .now() + max(0, sendTime - CACurrentMediaTime()))
    }

    func turnPage(_ grid: PagedGrid, to p: Int) {
        grid.scroll(to: p, animate: window != nil)      // ablak nélkül (teszt) azonnal a végállapot
        updateDots()
    }

    /// Mikor történt az esemény. Ha az időbélyege nem a képernyő órájához illik, a beérkezés ideje is megteszi.
    private func moment(_ e: NSEvent) -> TimeInterval {
        let now = CACurrentMediaTime()
        return abs(now - e.timestamp) < 0.2 ? e.timestamp : now
    }

    /// Elengedted a lapot: a helyére csúszik.
    private func letGo(_ grid: PagedGrid, _ velocity: CGFloat) {
        withoutAnimation {
            grid.endTracking(velocity: velocity)
            updateDots()
        }
    }

    // MARK: Keresés

    func setQuery(_ q: String) {
        if searchBox.field.stringValue != q { searchBox.field.stringValue = q }
        searchBox.updateClear()
        let trimmed = q.trimmingCharacters(in: .whitespaces)
        guard trimmed != query else { return }
        if folder != nil { closeFolder(animate: false) }
        setEditing(false)
        query = trimmed
        let searching = !query.isEmpty
        withoutAnimation {
            rootGrid.layer.isHidden = searching
            resultGrid.layer.isHidden = !searching
        }
        if searching {
            updateResults()
            resultGrid.scroll(to: 0, animate: false)
            resultGrid.select(resultGrid.pages.first?.first?.key)
        } else {
            resultGrid.update([[]], metrics: rootGrid.metrics, animate: false)
        }
        updateDots()
    }

    private func updateResults() {
        let found = Search.run(query, in: library.visibleEntries).map { Item.app($0.ref) }
        resultGrid.update(found.chunked(capacity), metrics: rootGrid.metrics, animate: false)
    }

    // MARK: Szerkesztő mód (rezgő ikonok)

    func setEditing(_ on: Bool, sticky: Bool = false) {
        stickyEditing = on && (sticky || stickyEditing)
        guard on != editing else { return }
        editing = on
        grids.forEach { $0.setEditing(on) }
    }

    /// Az Option nyomva tartása ideiglenesen rezgeti az ikonokat, mint régen.
    func optionKey(_ down: Bool) {
        if down { if query.isEmpty && drag == nil { setEditing(true) } }
        else if editing && !stickyEditing { setEditing(false) }
    }

    // MARK: Mappák

    private func layoutFolder(_ f: FolderPanel, _ data: AppFolder, animate: Bool) {
        let base = rootGrid.metrics
        let n = max(1, data.apps.count)
        let cols = min(base.columns, max(4, Int(ceil(sqrt(Double(n) * 1.8)))))
        let rows = min(max(2, base.rows - 1), (n + cols - 1) / cols)
        let pages = data.apps.map { Item.app($0) }.chunked(cols * rows)
        var m = base
        m.columns = cols
        m.rows = rows
        m.cell = CGSize(width: (base.cell.width * 0.94).rounded(), height: (base.cell.height * 0.97).rounded())
        let padX: CGFloat = 26, padY: CGFloat = 20, foot: CGFloat = pages.count > 1 ? 24 : 0
        let size = CGSize(width: CGFloat(cols) * m.cell.width + 2 * padX, height: CGFloat(rows) * m.cell.height + 2 * padY + foot)
        m.page = size
        m.origin = CGPoint(x: padX, y: padY)
        let cy = gridArea.midY + 20
        f.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: (cy - size.height / 2).rounded(), width: size.width, height: size.height)
        withoutAnimation {
            f.group.bounds = CGRect(origin: .zero, size: size)
            f.group.position = CGPoint(x: f.frame.midX, y: f.frame.midY)
            f.box.frame = f.group.bounds
        }
        f.grid.update(pages, metrics: m, animate: animate)
        titleField.frame = CGRect(x: f.frame.midX - 260, y: f.frame.minY - 54, width: 520, height: 38)
    }

    func openFolder(_ id: String, rename: Bool = false) {
        guard folder == nil, let data = shownLayout.folder(id) else { return }
        let f = FolderPanel(id: id)
        f.grid.source = self
        f.grid.live = true
        f.grid.onPageChange = { [weak self] in self?.updateDots() }
        folder = f
        layoutFolder(f, data, animate: false)
        f.grid.setEditing(editing)
        withoutAnimation { stage.addSublayer(f.group) }
        updateDots()
        let from = folderOrigin(f)
        rootGrid.select(nil)
        titleField.stringValue = data.name
        titleField.isHidden = false
        titleField.alphaValue = 0
        let d = reduceMotion ? 0 : 0.28
        fly(f, from: from, opening: true, duration: d)
        animated(d) {
            rootGrid.layer.opacity = 0
            dots.layer.opacity = 0
        }
        NSAnimationContext.runAnimationGroup { $0.duration = d; titleField.animator().alphaValue = 1 }
        if rename {
            window?.makeFirstResponder(titleField)
            titleField.currentEditor()?.selectAll(nil)
        }
    }

    /// Honnan nő ki a mappa: az ikonjának közepe és a hozzá tartozó kicsinyítés.
    private func folderOrigin(_ f: FolderPanel) -> (CGPoint, CGFloat) {
        let r = rootGrid.iconFrame("folder:" + f.id) ?? CGRect(x: bounds.midX - 40, y: bounds.midY - 40, width: 80, height: 80)
        return (CGPoint(x: r.midX, y: r.midY), ItemNode.plateSide(r.width) / f.frame.width)
    }

    private func fly(_ f: FolderPanel, from: (CGPoint, CGFloat), opening: Bool, duration: TimeInterval, completion: (() -> Void)? = nil) {
        let small = CATransform3DConcat(CATransform3DMakeScale(from.1, from.1, 1),
                                        CATransform3DMakeTranslation(from.0.x - f.frame.midX, from.0.y - f.frame.midY, 0))
        let t = CABasicAnimation(keyPath: "transform")
        t.fromValue = opening ? small : CATransform3DIdentity
        t.toValue = opening ? CATransform3DIdentity : small
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = opening ? 0.2 : 1
        o.toValue = opening ? 1 : 0
        let g = CAAnimationGroup()
        g.animations = [t, o]
        g.duration = duration
        g.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        if !opening { f.group.opacity = 0 }
        if duration > 0 { f.group.add(g, forKey: "fly") }
        CATransaction.commit()
    }

    func closeFolder(animate: Bool = true) {
        guard let f = folder else { return }
        // A folyamatban lévő átnevezés mentése, mielőtt a mappa eltűnik.
        if titleField.currentEditor() != nil { window?.makeFirstResponder(searchBox.field) }
        folder = nil
        titleField.isHidden = true
        let d = animate && !reduceMotion && window != nil ? 0.24 : 0
        if d > 0 {
            fly(f, from: folderOrigin(f), opening: false, duration: d) { withoutAnimation { f.group.removeFromSuperlayer() } }
            animated(d) {
                rootGrid.layer.opacity = 1
                dots.layer.opacity = 1
            }
        } else {
            withoutAnimation {
                f.group.removeFromSuperlayer()
                rootGrid.layer.opacity = 1
                dots.layer.opacity = 1
            }
        }
        updateDots()
    }

    private func commitTitle() {
        guard let f = folder, let old = library.layout.folder(f.id) else { return }
        let name = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { titleField.stringValue = old.name; return }
        guard name != old.name else { return }
        var l = library.layout
        l.rename(folder: f.id, to: name)
        library.set(l)
    }

    // MARK: Billentyűzet – a keresőmezőn át érkezik, így az ékezetes betűk is rendesen működnek

    func controlTextDidChange(_ n: Notification) {
        if n.object as? NSTextField === searchBox.field { setQuery(searchBox.field.stringValue) }
    }

    func controlTextDidEndEditing(_ n: Notification) {
        guard n.object as? NSTextField === titleField else { return }
        commitTitle()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === titleField {
            switch sel {
            case #selector(NSResponder.insertNewline(_:)):
                window?.makeFirstResponder(searchBox.field)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                titleField.stringValue = folder.flatMap { library.layout.folder($0.id)?.name } ?? ""
                window?.makeFirstResponder(searchBox.field)
                return true
            default: return false
            }
        }
        return command(sel)
    }

    /// A keresőmezőből érkező parancsbillentyűk. Igaz, ha itt elintéztük.
    func command(_ sel: Selector) -> Bool {
        let g = activeGrid
        switch sel {
        case #selector(NSResponder.moveLeft(_:)): arrow(.left)
        case #selector(NSResponder.moveRight(_:)): arrow(.right)
        case #selector(NSResponder.moveUp(_:)): arrow(.up)
        case #selector(NSResponder.moveDown(_:)): arrow(.down)
        case #selector(NSResponder.moveToLeftEndOfLine(_:)), #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            turnPage(g, to: g.page - 1)
        case #selector(NSResponder.moveToRightEndOfLine(_:)), #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            turnPage(g, to: g.page + 1)
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)): turnPage(g, to: 0)
        case #selector(NSResponder.scrollToEndOfDocument(_:)): turnPage(g, to: g.pages.count - 1)
        case #selector(NSResponder.insertNewline(_:)):
            if let s = g.selected, let item = g.items.first(where: { $0.key == s }) { activate(item, in: g) }
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        case #selector(NSResponder.cancelOperation(_:)): escape()
        default: return false
        }
        return true
    }

    private func arrow(_ d: PagedGrid.Direction) {
        let g = activeGrid
        if let p = g.moveSelection(d), p != g.page { turnPage(g, to: p) }
    }

    private func escape() {
        if editing { setEditing(false) }
        else if folder != nil { closeFolder() }
        else if !searchBox.field.stringValue.isEmpty { setQuery("") }
        else { delegate?.launcherWantsClose() }
    }

    func activate(_ item: Item, in grid: PagedGrid) {
        switch item {
        case .folder(let f): openFolder(f.id)
        case .app(let a):
            guard let e = library.entries[a.path] else { return }
            if !reduceMotion { grid.node(item.key)?.launchAnimation() }
            delegate?.launcherOpen(e)
        }
    }

    // MARK: Egér

    private enum Target {
        case item(PagedGrid, PagedGrid.Hit)
        case dot(PagedGrid, Int)
        case folderBackground
        case background
    }

    private struct Press {
        var start: CGPoint
        var last: CGPoint
        var target: Target
        var event: NSEvent
        var paging: PagedGrid?
        var samples = Velocity()
        var consumed = false
    }

    private var press: Press?
    private var holdTimer: DispatchWorkItem?

    private func target(at p: CGPoint) -> Target {
        if let f = folder {
            guard f.frame.contains(p) else { return .background }
            let q = CGPoint(x: p.x - f.frame.minX, y: p.y - f.frame.minY)
            if let i = f.dots.hit(q) { return .dot(f.grid, i) }
            if let h = f.grid.hit(q) { return .item(f.grid, h) }
            return .folderBackground
        }
        let g = activeGrid
        if let i = dots.hit(p) { return .dot(g, i) }
        if let h = g.hit(p) { return .item(g, h) }
        return .background
    }

    private func node(_ t: Target) -> ItemNode? {
        if case .item(let g, let h) = t { return g.node(h.key) }
        return nil
    }

    func location(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseDown(with e: NSEvent) {
        let p = location(e)
        // Átnevezés közben a máshová kattintás csak a szerkesztést zárja le.
        if titleField.currentEditor() != nil {
            window?.makeFirstResponder(searchBox.field)
            if case .background = target(at: p) {} else { return }
        }
        let t = target(at: p)
        press = Press(start: p, last: p, target: t, event: e)
        withoutAnimation { node(t)?.dimmed = true }
        if case .item = t, !editing, query.isEmpty {
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.press != nil else { return }
                self.press?.consumed = true
                withoutAnimation { self.node(t)?.dimmed = false }
                self.setEditing(true, sticky: true)
            }
            holdTimer = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        guard var pr = press else { return }
        let p = location(e)
        if let g = pr.paging {
            let dx = p.x - pr.last.x
            pr.last = p
            pr.samples.add(-dx, e.timestamp)
            press = pr
            g.track(-dx, at: moment(e))
            return
        }
        guard hypot(p.x - pr.start.x, p.y - pr.start.y) > 5 else { return }
        holdTimer?.cancel()
        switch pr.target {
        case .item(let g, let h):
            withoutAnimation { g.node(h.key)?.dimmed = false }
            press = nil
            startDrag(h, in: g, event: pr.event)
        case .folderBackground, .background, .dot:
            // Üres helyen húzva az oldalak lapoznak.
            let g = activeGrid
            g.beginTracking(from: moment(e))
            startLink()
            pr.paging = g
            pr.last = p
            press = pr
        }
    }

    override func mouseUp(with e: NSEvent) {
        holdTimer?.cancel()
        guard let pr = press else { return }
        press = nil
        withoutAnimation { node(pr.target)?.dimmed = false }
        if let g = pr.paging {
            letGo(g, pr.samples.value(e.timestamp))
            return
        }
        if pr.consumed { return }
        click(pr.target)
    }

    func click(at p: CGPoint) { click(target(at: p)) }

    private func click(_ t: Target) {
        switch t {
        case .item(let g, let h):
            guard let item = g.items.first(where: { $0.key == h.key }) else { return }
            if h.onBadge { confirmTrash(item) }
            else if editing && !item.isFolder { return }
            else { activate(item, in: g) }
        case .dot(let g, let i): turnPage(g, to: i)
        case .folderBackground: break
        case .background:
            if folder != nil { closeFolder() }
            else if stickyEditing { setEditing(false) }
            else { delegate?.launcherWantsClose() }
        }
    }

    override func rightMouseDown(with e: NSEvent) {
        guard let menu = menu(at: location(e)) else { return }
        NSMenu.popUpContextMenu(menu, with: e, for: self)
    }

    func menu(at p: CGPoint) -> NSMenu? {
        let menu = NSMenu()
        if case .item(let g, let h) = target(at: p), let item = g.items.first(where: { $0.key == h.key }) {
            switch item {
            case .app(let a):
                guard let e = library.entries[a.path] else { return nil }
                menu.addItem(ActionItem(L("Megnyitás"), symbol: "arrow.up.forward.app") { [weak self] in self?.activate(item, in: g) })
                menu.addItem(ActionItem(L("Megjelenítés a Finderben"), symbol: "folder") { [weak self] in
                    self?.delegate?.launcherWantsClose()
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.path)])
                })
                menu.addItem(.separator())
                menu.addItem(ActionItem(L("Elrejtés a Launchpadből"), symbol: "eye.slash") { [weak self] in self?.library.setHidden(a.path, true) })
                if !e.isSystem {
                    menu.addItem(ActionItem(L("Áthelyezés a Kukába…"), symbol: "trash") { [weak self] in self?.confirmTrash(item) })
                }
            case .folder(let f):
                menu.addItem(ActionItem(L("Megnyitás"), symbol: "folder") { [weak self] in self?.openFolder(f.id) })
                menu.addItem(ActionItem(L("Átnevezés…"), symbol: "pencil") { [weak self] in self?.openFolder(f.id, rename: true) })
                menu.addItem(ActionItem(L("Mappa felbontása"), symbol: "square.grid.3x3") { [weak self] in self?.dissolve(f.id) })
            }
            return menu
        }
        menu.addItem(ActionItem(editing ? L("Szerkesztés befejezése") : L("Ikonok szerkesztése"), symbol: "square.grid.3x3") { [weak self] in
            guard let self else { return }
            self.setEditing(!self.editing, sticky: true)
        })
        menu.addItem(ActionItem(L("Beállítások…"), symbol: "gearshape") { [weak self] in self?.delegate?.launcherShowSettings() })
        menu.addItem(.separator())
        menu.addItem(ActionItem(L("Kilépés a Launchpadből"), symbol: "power") { [weak self] in self?.delegate?.launcherQuit() })
        return menu
    }

    private func dissolve(_ id: String) {
        var l = library.layout.normalized(capacity: capacity)
        guard let pos = l.position(of: "folder:" + id), let f = l.folder(id) else { return }
        l.pages[pos.page].replaceSubrange(pos.index...pos.index, with: f.apps.map { .app($0) })
        library.set(l)
    }

    private func confirmTrash(_ item: Item) {
        guard case .app(let a) = item, let e = library.entries[a.path], !e.isSystem else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("A Kukába helyezed ezt: „%@”?", e.name)
        alert.informativeText = L("Az alkalmazás a Kukából még visszatehető, amíg ki nem üríted.")
        alert.icon = NSWorkspace.shared.icon(forFile: e.path)
        alert.addButton(withTitle: L("Áthelyezés a Kukába")).hasDestructiveAction = true
        alert.addButton(withTitle: L("Mégsem")).keyEquivalent = "\u{1b}"
        guard delegate?.launcherAlert(alert) == .alertFirstButtonReturn else { return }
        let url = URL(fileURLWithPath: e.path)
        NSWorkspace.shared.recycle([url]) { [weak self] _, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    let a = NSAlert()
                    a.messageText = L("Nem sikerült a Kukába helyezni: „%@”", e.name)
                    a.informativeText = error.localizedDescription
                    a.addButton(withTitle: L("Rendben"))
                    a.addButton(withTitle: L("Megjelenítés a Finderben"))
                    if self.delegate?.launcherAlert(a) == .alertSecondButtonReturn {
                        self.delegate?.launcherWantsClose()
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                self.library.rescan(qos: .userInitiated)
            }
        }
    }

    // MARK: Görgetés: két ujjas lapozás, illetve egérgörgő

    private var wheelGrid: PagedGrid?
    private var wheelSamples = Velocity()
    private var wheelAxis: Bool?          // igaz = vízszintes
    private var wheelSum: CGFloat = 0
    private var wheelLast: TimeInterval = 0

    override func scrollWheel(with e: NSEvent) {
        let lifted = e.phase.contains(.ended) || e.phase.contains(.cancelled)
        if lifted { fingersDown = false }
        guard drag == nil, press?.paging == nil else { return }
        if e.phase.isEmpty && e.momentumPhase.isEmpty { return wheelStep(e) }
        if !e.momentumPhase.isEmpty { return }      // a lendületet a saját rugónk adja
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {
            wheelAxis = nil
            wheelSamples = Velocity()
            if let g = wheelGrid { letGo(g, 0) }       // az előző mozdulat vége elveszett
            wheelGrid = nil
            fingersDown = true
            startLink()        // mire megmozdul a lap, az órajel már jár
        }
        if e.phase.contains(.began) || e.phase.contains(.changed) {
            let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
            if wheelAxis == nil && (dx != 0 || dy != 0) {
                wheelAxis = abs(dx) >= abs(dy)
                if wheelAxis == true {
                    wheelGrid = activeGrid
                    activeGrid.beginTracking(from: moment(e) - 0.008)
                }
            }
            if let g = wheelGrid {
                wheelSamples.add(-dx, e.timestamp)
                g.track(-dx, at: moment(e))
            }
        }
        if lifted, let g = wheelGrid {
            wheelGrid = nil
            letGo(g, wheelSamples.value(e.timestamp))
        }
    }

    /// Hagyományos egérgörgő: egy kattanás egy oldal, de egy lendületes görgetés se szaladjon végig mindenen.
    private func wheelStep(_ e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? e.scrollingDeltaX : e.scrollingDeltaY
        guard d != 0 else { return }
        if e.timestamp - wheelLast > 0.35 { wheelSum = 0 }
        wheelSum += d
        let need: CGFloat = e.hasPreciseScrollingDeltas ? 30 : 0.1
        guard abs(wheelSum) >= need, e.timestamp - wheelLast > 0.28 else { return }
        wheelLast = e.timestamp
        let g = activeGrid
        turnPage(g, to: g.page + (wheelSum > 0 ? -1 : 1))
        wheelSum = 0
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        let g = activeGrid
        let shift = folder?.frame.origin ?? .zero
        var out: [Any] = [searchBox.field]
        if folder != nil { out.append(titleField) }
        guard let window, g.pages.indices.contains(g.page) else { return out }
        for item in g.pages[g.page] {
            guard let r = g.iconFrame(item.key) else { continue }
            let el = IconElement()
            el.setAccessibilityRole(.button)
            el.setAccessibilityParent(self)
            el.setAccessibilityLabel(title(of: item) + (item.isFolder ? ", " + L("mappa") : ""))
            el.setAccessibilityFrame(window.convertToScreen(convert(r.offsetBy(dx: shift.x, dy: shift.y), to: nil)))
            el.press = { [weak self] in self?.activate(item, in: g) }
            out.append(el)
        }
        return out
    }
}

/// Az utolsó pár mozdulatból számolt sebesség.
struct Velocity {
    private var samples: [(CGFloat, TimeInterval)] = []
    mutating func add(_ d: CGFloat, _ t: TimeInterval) {
        samples.append((d, t))
        if samples.count > 12 { samples.removeFirst() }
    }
    func value(_ now: TimeInterval) -> CGFloat {
        let recent = samples.filter { now - $0.1 < 0.09 }
        guard let first = recent.first, now - first.1 > 0.004 else { return 0 }
        return recent.reduce(0) { $0 + $1.0 } / CGFloat(now - first.1)
    }
}

extension Array {
    func chunked(_ n: Int) -> [[Element]] {
        guard !isEmpty else { return [[]] }
        return stride(from: 0, to: count, by: Swift.max(1, n)).map { Array(self[$0..<Swift.min($0 + Swift.max(1, n), count)]) }
    }
}
