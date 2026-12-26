import AppKit

/// Egy oldal beosztása: hol van a rács, mekkorák a cellák és az ikonok. A koordináták bal felső sarokból indulnak.
struct GridMetrics: Equatable {
    var page = CGSize(width: 100, height: 100)
    var origin = CGPoint.zero
    var cell = CGSize(width: 10, height: 10)
    var columns = 7
    var rows = 5
    var icon: CGFloat = 64
    var font: CGFloat = 13
    var scale: CGFloat = 2

    var capacity: Int { columns * rows }
    var labelHeight: CGFloat { LabelRenderer.height(font) }
    static let labelGap: CGFloat = 4

    func center(_ slot: Int) -> CGPoint {
        CGPoint(x: origin.x + (CGFloat(slot % columns) + 0.5) * cell.width, y: origin.y + (CGFloat(slot / columns) + 0.5) * cell.height)
    }

    /// Az ikon közepe (a felirat miatt a cella közepe fölött van).
    func iconCenter(_ slot: Int) -> CGPoint {
        let c = center(slot)
        return CGPoint(x: c.x, y: c.y - (labelHeight + Self.labelGap) / 2)
    }

    /// A ponthoz legközelebbi cella.
    func slot(near p: CGPoint) -> Int {
        let c = min(max(Int(floor((p.x - origin.x) / cell.width)), 0), columns - 1)
        let r = min(max(Int(floor((p.y - origin.y) / cell.height)), 0), rows - 1)
        return r * columns + c
    }
}

protocol GridSource: AnyObject {
    func title(of item: Item) -> String
    func isNew(_ item: Item) -> Bool
    func canDelete(_ item: Item) -> Bool
}

/// Egy ikon (app vagy mappa) a felirattal együtt.
final class ItemNode {
    let layer = CALayer()
    private let box = CALayer()        // az ikon és ami vele mozog
    private let ring = CALayer()       // kijelölés
    private let plate = CALayer()      // mappa háttere, illetve ejtési cél jelzése
    private let icon = CALayer()
    private let label = CALayer()
    private var minis: [CALayer] = []
    private var badge: CALayer?
    private(set) var item: Item
    private(set) var title = ""
    private(set) var isNew = false
    private var m = GridMetrics()
    private(set) var isLoaded = false
    private var targeted = false

    init(_ item: Item) {
        self.item = item
        for l in [box, label] { layer.addSublayer(l) }
        for l in [ring, plate, icon] { box.addSublayer(l) }
        ring.backgroundColor = CGColor(gray: 1, alpha: 0.2)
        ring.borderColor = CGColor(gray: 1, alpha: 0.35)
        ring.borderWidth = 1
        ring.opacity = 0
        ring.cornerCurve = .continuous
        plate.cornerCurve = .continuous
        plate.backgroundColor = CGColor(gray: 1, alpha: 0.24)
        plate.borderColor = CGColor(gray: 1, alpha: 0.12)
        plate.borderWidth = 0.5
        icon.contentsGravity = .resize
        icon.minificationFilter = .trilinear
    }

    /// A mappa lapjának mérete az ikonhoz képest (az ikonképeknek kb. 10% saját margójuk van).
    static func plateSide(_ icon: CGFloat) -> CGFloat { (icon * 0.82).rounded() }

    func configure(_ new: Item, title: String, isNew: Bool, metrics: GridMetrics) {
        let sizeChanged = metrics != m
        let changed = new != item || title != self.title || isNew != self.isNew || sizeChanged || minis.isEmpty && new.isFolder
        guard changed else { return }
        item = new
        self.title = title
        self.isNew = isNew
        m = metrics
        let side = m.icon
        let blockH = side + GridMetrics.labelGap + m.labelHeight
        layer.bounds = CGRect(x: 0, y: 0, width: m.cell.width, height: m.cell.height)
        box.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        box.position = CGPoint(x: m.cell.width / 2, y: (m.cell.height - blockH) / 2 + side / 2)
        let mid = CGPoint(x: side / 2, y: side / 2)
        icon.bounds = box.bounds
        icon.position = mid
        ring.bounds = CGRect(x: 0, y: 0, width: side * 1.04, height: side * 1.04)
        ring.position = mid
        ring.cornerRadius = side * 0.22
        let ps = Self.plateSide(side)
        plate.bounds = CGRect(x: 0, y: 0, width: ps, height: ps)
        plate.position = mid
        plate.cornerRadius = ps * 0.235
        plate.opacity = new.isFolder ? 1 : 0
        icon.isHidden = new.isFolder
        minis.forEach { $0.removeFromSuperlayer() }
        minis = []
        if let f = new.folder {
            let pad = ps * 0.105, step = (ps - 2 * pad) / 3
            for i in 0..<min(9, f.apps.count) {
                let l = CALayer()
                l.contentsGravity = .resize
                l.minificationFilter = .trilinear
                l.bounds = CGRect(x: 0, y: 0, width: step * 1.06, height: step * 1.06)
                l.position = CGPoint(x: pad + (CGFloat(i % 3) + 0.5) * step, y: pad + (CGFloat(i / 3) + 0.5) * step)
                plate.addSublayer(l)
                minis.append(l)
            }
        }
        badge?.position = badgeCenter
        if isLoaded { load() }
    }

    /// A képek hozzárendelése. Csak a látható és a szomszédos oldalakra hívjuk.
    func load() {
        isLoaded = true
        switch item {
        case .app(let a):
            if let i = IconCache.shared.image(a.path) { icon.contents = i }
        case .folder(let f):
            for (l, a) in zip(minis, f.apps) { if let i = IconCache.shared.image(a.path) { l.contents = i } }
        }
        if let l = LabelRenderer.label(title, maxWidth: m.cell.width - 6, fontSize: m.font, scale: m.scale, dot: isNew) {
            label.contents = l.image
            label.bounds = CGRect(origin: .zero, size: l.size)
            let blockH = m.icon + GridMetrics.labelGap + m.labelHeight
            let top = (m.cell.height - blockH) / 2 + m.icon + GridMetrics.labelGap
            // Egész képpontra igazítva, hogy a betűk élesek maradjanak.
            let x = ((m.cell.width - l.size.width) / 2 * m.scale).rounded() / m.scale
            label.position = CGPoint(x: x + l.size.width / 2, y: (top * m.scale).rounded() / m.scale + l.size.height / 2)
        }
    }

    func unload() {
        isLoaded = false
        icon.contents = nil
        label.contents = nil
        minis.forEach { $0.contents = nil }
    }

    func uses(_ path: String) -> Bool { item.apps.contains { $0.path == path } }

    var dimmed = false { didSet { box.opacity = dimmed ? 0.55 : 1 } }
    var selected = false { didSet { ring.opacity = selected ? 1 : 0 } }
    var lifted = false { didSet { layer.opacity = lifted ? 0 : 1 } }

    /// Ejtési célként: app mögött megjelenik egy mappa lapja, a mappa pedig kicsit megnő.
    func setTargeted(_ on: Bool) {
        guard on != targeted else { return }
        targeted = on
        plate.opacity = on || item.isFolder ? 1 : 0
        plate.transform = on ? CATransform3DMakeScale(1.2, 1.2, 1) : CATransform3DIdentity
        if !item.isFolder { icon.transform = on ? CATransform3DMakeScale(0.7, 0.7, 1) : CATransform3DIdentity }
    }

    private var badgeCenter: CGPoint {
        let inset = (m.icon - Self.plateSide(m.icon)) / 2
        return CGPoint(x: inset + 2, y: inset + 2)
    }
    static let badgeSize: CGFloat = 24

    func setEditing(_ on: Bool, deletable: Bool) {
        if on {
            if box.animation(forKey: "jiggle") == nil && !reduceMotion {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = -0.022
                a.toValue = 0.022
                a.duration = Double.random(in: 0.12...0.15)
                a.timeOffset = Double.random(in: 0...0.15)
                a.autoreverses = true
                a.repeatCount = .infinity
                box.add(a, forKey: "jiggle")
            }
            if deletable && badge == nil {
                let b = CALayer()
                b.contents = Self.badgeImage
                b.bounds = CGRect(x: 0, y: 0, width: Self.badgeSize, height: Self.badgeSize)
                b.position = badgeCenter
                box.addSublayer(b)
                badge = b
            }
        } else {
            box.removeAnimation(forKey: "jiggle")
            badge?.removeFromSuperlayer()
            badge = nil
        }
    }

    /// `p` a node rétegén belül. Az ikon és a felirat is kattintható.
    func contains(_ p: CGPoint) -> Bool {
        let b = box.frame.insetBy(dx: -4, dy: -4)
        let l = label.frame.insetBy(dx: -4, dy: 0)
        return b.contains(p) || l.contains(p)
    }

    func isOnBadge(_ p: CGPoint) -> Bool {
        guard badge != nil else { return false }
        let q = CGPoint(x: p.x - box.frame.minX, y: p.y - box.frame.minY), c = badgeCenter
        return hypot(q.x - c.x, q.y - c.y) <= Self.badgeSize * 0.6
    }

    var iconFrame: CGRect { box.frame }

    /// Indításkor az ikon a néző felé „ugrik” és elhalványul.
    func launchAnimation() {
        layer.zPosition = 10
        let z = CABasicAnimation(keyPath: "transform.scale")
        z.fromValue = 1; z.toValue = 1.9
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 1; o.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [z, o]
        g.duration = 0.28
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        box.add(g, forKey: "launch")
    }

    private static let badgeImage: CGImage? = {
        let px = 72
        guard let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let r = CGRect(x: 6, y: 6, width: 60, height: 60)
        c.setShadow(offset: CGSize(width: 0, height: -1), blur: 5, color: CGColor(gray: 0, alpha: 0.5))
        c.setFillColor(CGColor(gray: 0.86, alpha: 1))
        c.fillEllipse(in: r)
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.setStrokeColor(CGColor(gray: 0.2, alpha: 1))
        c.setLineWidth(6)
        c.setLineCap(.round)
        for (a, b) in [(CGPoint(x: 26, y: 26), CGPoint(x: 46, y: 46)), (CGPoint(x: 26, y: 46), CGPoint(x: 46, y: 26))] {
            c.move(to: a); c.addLine(to: b)
        }
        c.strokePath()
        return c.makeImage()
    }()
}

/// Lapozható ikonrács – ugyanez az osztály szolgálja ki a főoldalt, a mappákat és a keresési találatokat.
final class PagedGrid {
    struct Hit { var key: String; var page: Int; var index: Int; var onBadge: Bool }

    let layer = CALayer()
    private let content = CALayer()
    weak var source: GridSource?
    private(set) var pages: [[Item]] = [[]]
    private(set) var metrics = GridMetrics()
    private var nodes: [String: ItemNode] = [:]
    private(set) var page = 0
    private(set) var selected: String?
    private(set) var editing = false
    var onPageChange: (() -> Void)?
    /// Amíg a Launchpad nincs a képernyőn, a rács nem tölt be képeket.
    var live = false

    init() {
        layer.anchorPoint = .zero
        content.anchorPoint = .zero
        layer.addSublayer(content)
    }

    var items: [Item] { pages.flatMap { $0 } }
    func node(_ key: String) -> ItemNode? { nodes[key] }

    // MARK: Tartalom

    func update(_ new: [[Item]], metrics m: GridMetrics, animate: Bool) {
        let resized = m != metrics
        pages = new.isEmpty ? [[]] : new
        metrics = m
        withoutAnimation {
            layer.bounds = CGRect(origin: .zero, size: m.page)
            content.bounds = CGRect(x: 0, y: 0, width: m.page.width * CGFloat(pages.count), height: m.page.height)
        }
        var keep = Set<String>()
        let place = { [self] in
            for (p, items) in pages.enumerated() {
                for (i, item) in items.enumerated() {
                    let key = item.key
                    keep.insert(key)
                    var c = m.center(i)
                    c.x += CGFloat(p) * m.page.width
                    let title = source?.title(of: item) ?? "", isNew = source?.isNew(item) ?? false
                    if let n = nodes[key] {
                        withoutAnimation { n.configure(item, title: title, isNew: isNew, metrics: m) }
                        if n.layer.position != c { n.layer.position = c }
                    } else {
                        let n = ItemNode(item)
                        nodes[key] = n
                        withoutAnimation {
                            n.configure(item, title: title, isNew: isNew, metrics: m)
                            n.layer.position = c
                            content.addSublayer(n.layer)
                            if editing { n.setEditing(true, deletable: source?.canDelete(item) ?? false) }
                        }
                        if animate { n.fadeIn() }
                    }
                }
            }
        }
        if animate { animated(0.26, .easeInEaseOut, place) } else { withoutAnimation(place) }
        for (key, n) in nodes where !keep.contains(key) {
            nodes[key] = nil
            withoutAnimation { n.layer.removeFromSuperlayer() }
        }
        if let s = selected, !keep.contains(s) { selected = nil }
        if resized || page >= pages.count {
            page = min(page, pages.count - 1)
            isTracking = false
            self.place(CGFloat(page) * m.page.width)
        }
        loadVisible()
    }

    /// Csak a mostani és a két szomszédos oldal képei vannak betöltve.
    func loadVisible() {
        guard live else { return }
        let w = max(metrics.page.width, 1)
        let here = Int((offset / w).rounded())
        // Távolabbi oldalra ugráskor (pöttyre kattintás) az útba eső oldalak is kellenek.
        let range = (spring == nil ? here : min(here, page)) - 1 ... (spring == nil ? here : max(here, page)) + 1
        withoutAnimation {
            for (p, items) in pages.enumerated() {
                let near = range.contains(p)
                for item in items {
                    guard let n = nodes[item.key] else { continue }
                    if near && !n.isLoaded { n.load() }
                    n.layer.isHidden = !near
                }
            }
        }
    }

    func iconArrived(_ path: String) {
        withoutAnimation { for n in nodes.values where n.isLoaded && n.uses(path) { n.load() } }
    }

    func reloadImages() {
        withoutAnimation { for n in nodes.values where n.isLoaded { n.load() } }
    }

    func unload() {
        live = false
        withoutAnimation { nodes.values.forEach { $0.unload() } }
    }

    // MARK: Találat

    func hit(_ p: CGPoint) -> Hit? {
        let c = CGPoint(x: p.x + offset, y: p.y)
        let pg = Int(floor(c.x / metrics.page.width))
        guard pages.indices.contains(pg) else { return nil }
        for (i, item) in pages[pg].enumerated() {
            guard let n = nodes[item.key], n.layer.frame.contains(c) || editing && n.layer.frame.insetBy(dx: -8, dy: -8).contains(c) else { continue }
            let q = CGPoint(x: c.x - n.layer.frame.minX, y: c.y - n.layer.frame.minY)
            if n.isOnBadge(q) { return Hit(key: item.key, page: pg, index: i, onBadge: true) }
            if n.contains(q) { return Hit(key: item.key, page: pg, index: i, onBadge: false) }
        }
        return nil
    }

    /// Az ikon kerete a rács saját (görgetett) koordinátáiban.
    func iconFrame(_ key: String) -> CGRect? {
        guard let n = nodes[key] else { return nil }
        return n.iconFrame.offsetBy(dx: n.layer.frame.minX - offset, dy: n.layer.frame.minY)
    }

    // MARK: Kijelölés

    func select(_ key: String?) {
        guard key != selected else { return }
        withoutAnimation {
            if let s = selected { nodes[s]?.selected = false }
            selected = key
            if let k = key { nodes[k]?.selected = true }
        }
    }

    enum Direction { case left, right, up, down }

    /// Nyilakkal lépkedés; az oldal szélén átlép a szomszéd oldalra. Visszaadja, melyik oldalra kell lapozni.
    func moveSelection(_ d: Direction) -> Int? {
        guard let s = selected, let (p, i) = find(s) else {
            guard let first = pages[page].first else { return nil }
            select(first.key)
            return page
        }
        let cols = metrics.columns, n = pages[p].count
        var target: (Int, Int)?
        switch d {
        case .right: target = i + 1 < n ? (p, i + 1) : (p + 1 < pages.count && !pages[p + 1].isEmpty ? (p + 1, 0) : nil)
        case .left: target = i > 0 ? (p, i - 1) : (p > 0 && !pages[p - 1].isEmpty ? (p - 1, pages[p - 1].count - 1) : nil)
        case .up: target = i >= cols ? (p, i - cols) : nil
        case .down: target = i + cols < n ? (p, i + cols) : (i / cols < (n - 1) / cols ? (p, n - 1) : nil)
        }
        guard let (tp, ti) = target else { return nil }
        select(pages[tp][ti].key)
        return tp
    }

    private func find(_ key: String) -> (Int, Int)? {
        for (p, items) in pages.enumerated() { if let i = items.firstIndex(where: { $0.key == key }) { return (p, i) } }
        return nil
    }

    // MARK: Szerkesztés (rezgő ikonok)

    func setEditing(_ on: Bool) {
        guard on != editing else { return }
        editing = on
        withoutAnimation { for n in nodes.values { n.setEditing(on, deletable: source?.canDelete(n.item) ?? false) } }
    }

    // MARK: Lapozás
    //
    // A rendszer minden képfrissítéskor lezárja a következő képkockát. Ha a lap új helyét épp ekkor küldenénk el, versenyt futnánk vele, és
    // minden második kép lemaradna (mérve: 60 helyett 30 kép másodpercenként). Ezért az ujj követésekor képkockánként egyszer, két lezárás
    // között küldünk, a becsúszást pedig egyben átadjuk a rendszernek, amely minden képhez maga számolja ki a pontos helyet.
    // Az itteni időpontok a megjelenés idejei: ami most történik, leghamarabb egy képkocka múlva látszik.

    /// Kritikusan csillapított rugó: átveszi az ujj sebességét, és visszalendülés nélkül áll be.
    private struct Spring {
        static let stiffness: CGFloat = 12
        var from: CGFloat, target: CGFloat, velocity: CGFloat, start: CFTimeInterval

        func at(_ time: CFTimeInterval) -> (x: CGFloat, v: CGFloat) {
            let t = CGFloat(max(0, time - start)), w = Self.stiffness
            let a = from - target, b = velocity + w * a, e = exp(-w * t)
            return (target + (a + b * t) * e, (b - w * (a + b * t)) * e)
        }

        /// Ennyi idő alatt ér a céljához.
        var duration: CFTimeInterval {
            var t = 0.1
            while t < 2, case let (x, v) = at(start + t), abs(x - target) > 0.3 || abs(v) > 8 { t += 0.02 }
            return t
        }

        /// Ugyanez a mozgás a rendszer animációjaként.
        var animation: CASpringAnimation {
            let a = CASpringAnimation(keyPath: "position.x")
            a.mass = 1
            a.stiffness = Self.stiffness * Self.stiffness
            a.damping = 2 * Self.stiffness
            a.initialVelocity = velocity / (target - from)
            a.fromValue = -from
            a.toValue = -target
            a.beginTime = start
            a.fillMode = .backwards
            a.duration = duration
            return a
        }
    }

    /// Egy képkocka ideje a mostani képernyőn, és hogy ezen belül mikor küldjük az ujj helyét: mindkét lezárástól távol.
    static var frame: CFTimeInterval = 1 / 60
    static let sendPoint = 0.6

    private static let slide = "becsúszás"
    private var spring: Spring?
    private var rest: CGFloat = 0                               // a lap helye, amikor nem csúszik
    private var raw: CGFloat = 0                                // az ujj útja, a szélek ellenállása nélkül
    private var trail: [(t: TimeInterval, x: CGFloat)] = []     // az ujj utolsó helyei
    private var grabbed: CGFloat = 0                            // hol volt a lap, és melyik oldalra tartott, amikor megfogtad
    private var trackStart = 0
    private(set) var isTracking = false
    var isAnimating: Bool { spring != nil }
    private var maxOffset: CGFloat { CGFloat(pages.count - 1) * metrics.page.width }

    /// A lap helye, ahogy az adott pillanatban – alapesetben most – a képernyőn látszik.
    func offset(at time: CFTimeInterval) -> CGFloat { spring?.at(time).x ?? rest }
    var offset: CGFloat { offset(at: CACurrentMediaTime()) }

    /// `from`: mikor indult a mozdulat, ha a hívásnál korábban.
    func beginTracking(now: TimeInterval = CACurrentMediaTime(), from: TimeInterval? = nil) {
        // A csúszó lapot ott fogjuk meg, ahol a következő képkockán lenne.
        place(offset(at: now + Self.frame))
        raw = rest
        trail = [(from ?? now, raw)]
        grabbed = raw
        trackStart = page
        isTracking = true
        loadVisible()
    }

    func track(_ dx: CGFloat, at t: TimeInterval = CACurrentMediaTime()) {
        raw += dx
        trail.append((t, raw))
        if trail.count > 10 { trail.removeFirst() }
    }

    /// Képkockánként egyszer hívjuk: oda teszi a lapot, ahol az ujj most jár.
    func follow(_ now: TimeInterval = CACurrentMediaTime()) {
        guard isTracking else { return }
        let x = resisted(finger(at: now).x)
        if x != rest { place(x) }
    }

    /// Hol jár az ujj az adott pillanatban, és milyen gyorsan. Az események üteme nem egyezik a képfrissítésével (hol kettő, hol három jut egy
    /// képre), és az időbélyegük is ingadozik. Ezért az utolsó pár eseményre egyenest illesztünk, és arról olvassuk le a helyet: így egyenletes
    /// mozdulatnál minden kép egyforma lépést tesz.
    private func finger(at t: TimeInterval) -> (x: CGFloat, v: CGFloat) {
        guard let last = trail.last else { return (rest, 0) }
        // Rövid szakasz kell, hogy a gyorsuló ujjat se késve kövesse (kimérve: 22 ms a legjobb), de legalább két esemény.
        let few = trail.filter { last.t - $0.t < 0.022 }
        let recent = (few.count > 1 ? few : trail.suffix(2)).map { (t: CGFloat($0.t - last.t), x: $0.x - last.x) }
        let n = CGFloat(recent.count), mt = recent.reduce(0) { $0 + $1.t } / n, mx = recent.reduce(0) { $0 + $1.x } / n
        let spread = recent.reduce(0) { $0 + ($1.t - mt) * ($1.t - mt) }
        guard spread > 1e-5 else { return (last.x, 0) }
        let speed = recent.reduce(0) { $0 + ($1.t - mt) * ($1.x - mx) } / spread, age = max(CGFloat(t - last.t), -0.036)
        let moving = min(1, max(0, (0.045 - age) / 0.02))       // ha megállt az ujj, a lap is megáll alatta
        return (last.x + moving * (mx + speed * (min(age, 0.017) - mt)), moving * speed)
    }

    /// Az első és az utolsó oldalon túl egyre nehezebben húzható.
    private func resisted(_ x: CGFloat) -> CGFloat {
        let w = metrics.page.width
        func rubber(_ d: CGFloat) -> CGFloat { (1 - 1 / (d * 0.55 / w + 1)) * w }
        return x < 0 ? -rubber(-x) : x > maxOffset ? maxOffset + rubber(x - maxOffset) : x
    }

    /// `velocity`: pont/másodperc. Gyors, rövid mozdulat is lapoz, akkor is, ha az előző csúszás még tart; lassú húzásnál az oldal ötöde elég.
    func endTracking(velocity: CGFloat, at now: TimeInterval = CACurrentMediaTime()) {
        guard isTracking else { return }
        let w = metrics.page.width, here = resisted(raw) / w, pulled = here - grabbed / w
        var target = trackStart
        if abs(velocity) > 250 {
            // Ha előbb az ellenkező irányba húztad, a pöccintés csak visszateszi a lapot.
            if velocity * pulled > 0 { target += velocity > 0 ? 1 : -1 }
        } else if abs(pulled) > 0.05 {
            target = Int(pulled > 0 ? (here - 0.2).rounded(.up) : (here + 0.2).rounded(.down))
            target = min(max(target, trackStart - 1), trackStart + 1)
        }
        // A következő képen ott és olyan gyorsan megy tovább, ahol és ahogy az ujjat követve menne.
        let f = finger(at: now - Self.frame * (1 - Self.sendPoint)), x = resisted(f.x)
        isTracking = false
        go(to: target, from: x, velocity: (resisted(f.x + f.v / 100) - x) * 100, now: now)
    }

    func scroll(to p: Int, animate: Bool = true, now: TimeInterval = CACurrentMediaTime()) {
        // Ha épp csúszik, a mostani lendületét viszi tovább.
        let state = spring?.at(now + Self.frame) ?? (x: rest, v: 0)
        isTracking = false
        go(to: p, from: state.x, velocity: state.v, now: now, animate: animate)
    }

    private func go(to p: Int, from x: CGFloat, velocity: CGFloat, now: TimeInterval, animate: Bool = true) {
        let t = min(max(p, 0), pages.count - 1), goal = CGFloat(t) * metrics.page.width
        let moved = t != page
        page = t
        if animate && !reduceMotion && abs(x - goal) > 0.5 {
            slide(Spring(from: x, target: goal, velocity: velocity, start: now + Self.frame), now)
        } else {
            place(goal)
        }
        loadVisible()
        if moved { onPageChange?() }
    }

    private func slide(_ s: Spring, _ now: TimeInterval) {
        spring = s
        rest = s.target
        withoutAnimation {
            content.position = CGPoint(x: -s.target, y: 0)
            content.add(s.animation, forKey: Self.slide)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (s.start - now) + s.duration) { [weak self] in
            if self?.spring?.start == s.start { self?.settle() }
        }
    }

    /// Megérkezett az oldalra.
    func settle() {
        guard spring != nil else { return }
        place(rest)
        loadVisible()
    }

    private func place(_ x: CGFloat) {
        spring = nil
        rest = x
        withoutAnimation {
            content.removeAnimation(forKey: Self.slide)
            content.position = CGPoint(x: -(x * metrics.scale).rounded() / metrics.scale, y: 0)
        }
    }
}

private extension ItemNode {
    func fadeIn() {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0
        a.toValue = 1
        a.duration = 0.25
        layer.add(a, forKey: "fadeIn")
    }
}

/// Lapozópontok a képernyő alján.
final class PageDots {
    let layer = CALayer()
    private var dots: [CALayer] = []
    static let size: CGFloat = 8, spacing: CGFloat = 19

    func update(count: Int, current: Int, center: CGPoint) {
        withoutAnimation {
            let n = count > 1 ? count : 0
            while dots.count > n { dots.removeLast().removeFromSuperlayer() }
            while dots.count < n {
                let d = CALayer()
                d.bounds = CGRect(x: 0, y: 0, width: Self.size, height: Self.size)
                d.cornerRadius = Self.size / 2
                layer.addSublayer(d)
                dots.append(d)
            }
            let left = center.x - CGFloat(n - 1) / 2 * Self.spacing
            for (i, d) in dots.enumerated() {
                d.position = CGPoint(x: left + CGFloat(i) * Self.spacing, y: center.y)
                d.backgroundColor = CGColor(gray: 1, alpha: i == current ? 0.95 : 0.35)
            }
        }
    }

    func hit(_ p: CGPoint) -> Int? {
        dots.firstIndex { abs($0.position.x - p.x) <= Self.spacing / 2 && abs($0.position.y - p.y) <= 13 }
    }
}
