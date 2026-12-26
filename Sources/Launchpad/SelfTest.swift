import AppKit

/// Önteszt: ideiglenes mappában dolgozik, a valódi elrendezést és beállításokat nem érinti, ablakot nem nyit.
enum SelfTest {
    private static var failed = 0, passed = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failed += 1; print("  ✗ \(name) \(detail())") }
    }

    private static func section(_ s: String) { print("• \(s)") }

    private final class Spy: LauncherDelegate {
        var closed = 0, opened: [String] = [], answer = NSApplication.ModalResponse.alertSecondButtonReturn
        func launcherWantsClose() { closed += 1 }
        func launcherOpen(_ entry: AppEntry) { opened.append(entry.path) }
        func launcherShowSettings() {}
        func launcherQuit() {}
        func launcherAlert(_ alert: NSAlert) -> NSApplication.ModalResponse { answer }
    }

    private static func fake(_ name: String, id: String? = nil, dir: String = "/Applications") -> AppEntry {
        AppEntry(path: "\(dir)/\(name).app", bundleID: id ?? "test.\(name)", name: name, fileName: name, modified: Date(timeIntervalSince1970: 1))
    }

    private static func names(_ l: Layout) -> [[String]] {
        l.pages.map { $0.map { i in
            switch i {
            case .app(let a): return URL(fileURLWithPath: a.path).deletingPathExtension().lastPathComponent
            case .folder(let f): return "[" + f.apps.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }.joined(separator: "+") + "]"
            }
        } }
    }

    private static func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if done() { return true }; RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return done()
    }

    /// `part` nélkül minden lefut; részenként külön folyamatban, egyszerre is indíthatók.
    static func run(_ part: String?) -> Bool {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("launchpad-teszt-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        setenv("LAUNCHPAD_DATA", tmp.path, 1)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let parts: [(String, () -> Void)] = [
            ("elrendezes", layoutTests), ("appok", importTests), ("kereses", searchTests), ("figyeles", { watcherTests(tmp) }),
            ("trackpad", pinchTests), ("beallitasok", prefsTests), ("nyelvek", languageTests), ("felulet", { viewTests(tmp) }), ("kepek", graphicsTests),
        ]
        guard part == nil || parts.contains(where: { $0.0 == part }) else {
            print("Ismeretlen rész. Választható: " + parts.map(\.0).joined(separator: ", "))
            return false
        }
        for (name, body) in parts where part == nil || name == part { body() }
        print(failed == 0 ? "✓ Mind a \(passed) ellenőrzés sikerült." : "✗ \(failed) hiba, \(passed) sikeres.")
        return failed == 0
    }

    // MARK: Elrendezés

    private static func layoutTests() {
        section("Elrendezés")
        let e = "ABCDEFGHIJ".map { fake(String($0)) }
        let l = Layout(pages: [e.prefix(7).map { .app($0.ref) }, e.dropFirst(7).map { .app($0.ref) }])
        let n = l.normalized(capacity: 4)
        check("túlcsorduló oldalak", names(n) == [["A", "B", "C", "D"], ["E", "F", "G", "H"], ["I", "J"]], "\(names(n))")
        check("kisebb rács nem veszít el semmit", n.allApps.count == 10)
        check("üres elrendezés is egy oldal", Layout().normalized(capacity: 4).pages.count == 1)

        var r = Layout(pages: [e.prefix(4).map { .app($0.ref) }])
        r.reconcile(installed: e.prefix(4).filter { $0.name != "B" }, capacity: 4)
        check("törölt app eltűnik", names(r) == [["A", "C", "D"]], "\(names(r))")
        r.reconcile(installed: Array(e.prefix(4)), capacity: 4, markNew: true)
        check("újratelepítve a régi helyére kerül", names(r) == [["A", "B", "C", "D"]], "\(names(r))")
        check("visszatérő app nem számít újnak", r.fresh.isEmpty)
        r.reconcile(installed: Array(e.prefix(5)), capacity: 4, markNew: true)
        check("új app az utolsó oldal végére, új oldalra ha tele van", names(r) == [["A", "B", "C", "D"], ["E"]], "\(names(r))")
        check("új app megjelölve", r.fresh == [e[4].path])
        var moved = Array(e.prefix(5))
        moved[1] = AppEntry(path: "/Applications/Mappa/B2.app", bundleID: "test.B", name: "B2", fileName: "B2", modified: Date())
        r.reconcile(installed: moved, capacity: 4)
        check("áthelyezett app a helyén marad", names(r) == [["A", "B2", "C", "D"], ["E"]], "\(names(r))")

        var f = Layout(pages: [e.prefix(4).map { .app($0.ref) }])
        f.makeFolder(target: e[1].path, dragged: e[3].ref, name: "Teszt", id: "x")
        check("mappa létrehozása", names(f) == [["A", "[B+D]", "C"]], "\(names(f))")
        f.reconcile(installed: e.prefix(3).map { $0 }, capacity: 4)
        check("mappából törölt app", names(f) == [["A", "[B]", "C"]], "\(names(f))")
        f.reconcile(installed: Array(e.prefix(4)), capacity: 4)
        check("mappába tér vissza", names(f) == [["A", "[B+D]", "C"]], "\(names(f))")
        f.removeApp(e[3].path, fromFolder: "x")
        f.dissolveSmallFolders()
        check("egyelemű mappa megszűnik", names(f) == [["A", "B", "C"]], "\(names(f))")

        // Két azonos bundle ID-jú példány külön marad.
        let twin = [fake("X1", id: "same"), fake("X2", id: "same")]
        var t = Layout()
        t.reconcile(installed: twin, capacity: 4)
        check("azonos azonosítójú appok külön látszanak", t.allApps.count == 2)

        let data = try? JSONEncoder().encode(r)
        check("mentés és visszatöltés", data.flatMap { try? JSONDecoder().decode(Layout.self, from: $0) } == r)
        let old = #"{"pages":[[{"app":{"_0":{"path":"/a.app"}}}]]}"#.data(using: .utf8)!
        check("hiányos (régebbi) mentés is olvasható", (try? JSONDecoder().decode(Layout.self, from: old))?.pages.count == 1)
    }

    private static func importTests() {
        section("Telepített appok és a régi Launchpad")
        let found = AppScanner.scan()
        check("talál alkalmazásokat", found.count > 30, "\(found.count)")
        check("nincs ismétlődés", Set(found.map(\.path)).count == found.count)
        check("a nevekben nincs .app", !found.contains { $0.name.hasSuffix(".app") })
        check("saját magát nem listázza", !found.contains { $0.bundleID == ownBundleID })
        let s = Layout.standard(installed: found, capacity: 35)
        check("gyári elrendezés minden appot tartalmaz", Set(s.allApps.map(\.path)) == Set(found.map(\.path)))
        let a = Layout.alphabetical(installed: found, capacity: 35)
        check("betűrend minden appot tartalmaz", a.allApps.count == found.count)
        guard let db = OldLaunchpad.databasePath else { print("  (nincs régi adatbázis, kihagyva)"); return }
        let before = try? FileManager.default.attributesOfItem(atPath: db)[.modificationDate] as? Date
        let l = OldLaunchpad.load(path: db, installed: found, capacity: 35)
        check("régi elrendezés beolvasható", l != nil)
        if let l {
            check("minden telepített app szerepel benne pontosan egyszer",
                  l.allApps.count == found.count && Set(l.allApps.map(\.path)).count == found.count, "\(l.allApps.count)/\(found.count)")
            print("  régi mappák: " + l.pages.flatMap { $0 }.compactMap(\.folder).map { "\($0.name) (\($0.apps.count))" }.joined(separator: ", "))
        }
        let after = try? FileManager.default.attributesOfItem(atPath: db)[.modificationDate] as? Date
        check("a régi adatbázis érintetlen", before == after)
    }

    private static func searchTests() {
        section("Keresés")
        let e = [AppEntry(path: "/1.app", bundleID: nil, name: "Számológép", fileName: "Calculator", modified: Date()),
                 AppEntry(path: "/2.app", bundleID: nil, name: "Visual Studio Code", fileName: "Visual Studio Code", modified: Date()),
                 AppEntry(path: "/3.app", bundleID: nil, name: "Xcode", fileName: "Xcode", modified: Date()),
                 AppEntry(path: "/4.app", bundleID: nil, name: "Képernyőfotó", fileName: "Screenshot", modified: Date())]
        func q(_ s: String) -> [String] { Search.run(s, in: e).map(\.name) }
        check("ékezet nélkül", q("szamolo") == ["Számológép"])
        check("angol néven", q("calc") == ["Számológép"])
        check("ékezettel", q("képernyő") == ["Képernyőfotó"])
        check("szó eleje előrébb a szó közepénél", q("code") == ["Visual Studio Code", "Xcode"], "\(q("code"))")
        check("kezdőbetűk", q("vsc") == ["Visual Studio Code"])
        check("nincs találat", q("zzz").isEmpty)
        check("csak szóköz", q("  ").isEmpty)
    }

    // MARK: Új appok figyelése

    private static func makeApp(_ dir: URL, _ name: String, id: String) {
        let c = dir.appendingPathComponent("\(name).app/Contents")
        try? FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"]
        info.write(to: c.appendingPathComponent("Info.plist"), atomically: true)
    }

    private static func watcherTests(_ tmp: URL) {
        section("Új appok figyelése")
        check("új app a mappában érdekes", AppLibrary.relevance("/Applications/").scan)
        check("Info.plist mappája érdekes", AppLibrary.relevance("/Applications/A.app/Contents/") == (true, "/Applications/A.app"))
        check("csomag mélye nem érdekes", !AppLibrary.relevance("/Applications/A.app/Contents/Frameworks/x/").scan)
        let apps = tmp.appendingPathComponent("Applications").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        makeApp(apps, "Elso", id: "test.elso")
        let lib = AppLibrary(directory: tmp.appendingPathComponent("figyelo"), roots: [apps.path])
        try? FileManager.default.createDirectory(at: apps.appendingPathComponent("Felkesz.app"), withIntermediateDirectories: true)
        lib.loadNow()
        check("félkész (másolás alatti) csomag kimarad", lib.entries.count == 1, "\(lib.entries.keys)")
        var changes = 0
        lib.onChange = { changes += 1 }
        lib.startWatching()
        _ = wait(1.2) { false }
        let t = Date()
        makeApp(apps, "Masodik", id: "test.masodik")
        let ok = wait(8) { lib.entries.count == 2 }
        check("új app magától megjelenik", ok, "\(lib.entries.keys)")
        if ok { print(String(format: "  felismerve %.1f mp alatt", Date().timeIntervalSince(t))) }
        check("újként megjelölve", lib.layout.fresh.count == 1)
        lib.markOpened(lib.layout.fresh)
        check("megnyitás után nem új", lib.layout.fresh.isEmpty)
        try? FileManager.default.createDirectory(at: apps.appendingPathComponent("Alma"), withIntermediateDirectories: true)
        makeApp(apps.appendingPathComponent("Alma"), "Harmadik", id: "test.harmadik")
        check("almappában lévő app is", wait(8) { lib.entries.count == 3 })
        try? FileManager.default.removeItem(at: apps.appendingPathComponent("Elso.app"))
        check("törölt app eltűnik", wait(8) { lib.entries.count == 2 })
        _ = wait(1.5) { false }
        changes = 0
        let deep = apps.appendingPathComponent("Masodik.app/Contents/Resources/mely")
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        _ = wait(3) { false }
        changes = 0
        for i in 0..<20 { try? "x".write(to: deep.appendingPathComponent("\(i)"), atomically: false, encoding: .utf8) }
        _ = wait(3.5) { false }
        check("csomagon belüli írás nem okoz munkát", changes == 0, "\(changes)")
    }

    // MARK: Trackpad

    /// Beállítástár csak a memóriában.
    private final class MemoryDefaults: UserDefaults {
        var values: [String: Any] = [:]
        override func object(forKey k: String) -> Any? { values[k] }
        override func set(_ v: Any?, forKey k: String) { values[k] = v }
    }

    private static func prefsTests() {
        section("Beállítások")
        let d = MemoryDefaults()
        let p = Prefs(store: d)
        check("az indulás semmit sem ír a beállításokba", d.values.isEmpty, "\(d.values.keys.sorted())")
        check("alapértékek", p.hotKey == .standard && p.columns == 7 && p.rows == 5 && !p.pinch && p.corner == .none)
        let f6 = HotKey(keyCode: 97, modifiers: 0)
        p.hotKey = f6
        p.columns = 9
        check("a módosítás megmarad a következő indulásra", Prefs(store: d).hotKey == f6 && Prefs(store: d).columns == 9)
        check("csak a módosított beállítás mentődik", d.values.keys.sorted() == ["columns", "hotKey"], "\(d.values.keys.sorted())")
        p.hotKey = nil
        check("a törölt gyorsbillentyű törölve marad", Prefs(store: d).hotKey == nil)
    }

    private static func languageTests() {
        section("Nyelvek")
        func table(_ code: String) -> [String: String] {
            Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: code)
                .flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
        }
        let base = table("hu")
        check("a magyar táblában a kulcs maga a szöveg", base.count > 80 && base.allSatisfy { $0.key == $0.value }, "\(base.count)")
        for l in Language.all where l.code != "hu" {
            let t = table(l.code)
            let missing = Set(base.keys).symmetricDifference(t.keys)
            check("\(l.name): minden felirat megvan", missing.isEmpty, "\(missing.sorted())")
            let bad = t.filter { k, v in v.isEmpty || ["%@", "%lld"].contains { k.contains($0) != v.contains($0) } }
            check("\(l.name): a behelyettesítések épek", bad.isEmpty, "\(bad.keys.sorted())")
        }
        check("az app minden nyelve be van jegyezve", Set(Bundle.main.localizations).isSuperset(of: Language.all.map(\.code)), "\(Bundle.main.localizations)")
        check("a rendszer nyelvét felismeri", Language.match(["hu-HU", "en-US"]) == "hu" && Language.match(["de-AT"]) == "de")
        check("ismeretlen nyelvnél a következő jön, végül az angol", Language.match(["ja-JP", "fr-FR"]) == "fr" && Language.match(["ja-JP"]) == "en")
    }

    private static func pinchTests() {
        section("Trackpad-mozdulat")
        func hand(_ r: Double, _ cx: Double = 0.5, n: Int = 4) -> [(x: Double, y: Double)] {
            (0..<n).map { i in
                let a = Double(i) / Double(n) * 2 * .pi
                return (cx + cos(a) * r / 1.55, 0.5 + sin(a) * r)
            }
        }
        func play(_ frames: [[(x: Double, y: Double)]], dt: Double = 0.01) -> [PinchRecognizer.Gesture] {
            var r = PinchRecognizer(), t = 0.0, out: [PinchRecognizer.Gesture] = []
            for f in frames { t += dt; if let g = r.feed(f, time: t) { out.append(g) } }
            return out
        }
        let close = (0..<30).map { hand(0.32 - Double($0) * 0.006) }
        check("összecsippentés", play(close) == [.pinch])
        check("öt ujjal is", play((0..<30).map { hand(0.32 - Double($0) * 0.006, n: 5) }) == [.pinch])
        check("szétnyitás", play(close.reversed()) == [.spread])
        check("négyujjas oldalra húzás nem csippentés", play((0..<30).map { hand(0.25, 0.3 + Double($0) * 0.012) }).isEmpty)
        check("három ujj nem csippentés", play((0..<30).map { hand(0.32 - Double($0) * 0.006, n: 3) }).isEmpty)
        check("egy mozdulat egyszer szól", play(close + close.reversed()) == [.pinch])
        check("felemelés után újra", play(close + [[]] + close) == [.pinch, .pinch])
        check("pihenő kéz lassú mozgása nem csippentés", play((0..<30).map { hand(0.32 - Double($0) * 0.004) }, dt: 0.4).isEmpty)
    }

    // MARK: Felület

    private static func viewTests(_ tmp: URL) {
        section("Felület: lapozás, húzás, mappák, billentyűzet")
        let apps = tmp.appendingPathComponent("Felulet").resolvingSymlinksInPath()
        for i in 0..<50 { makeApp(apps, String(format: "App%02d", i), id: "test.app\(i)") }
        let lib = AppLibrary(directory: tmp.appendingPathComponent("felulet-adat"), roots: [apps.path])
        let spy = Spy()
        let v = LauncherView(library: lib)
        v.delegate = spy
        lib.loadNow()
        lib.reset(to: .alphabetical)
        lib.onChange = { if v.drag == nil { v.refresh(animate: false) } }
        v.configure(size: CGSize(width: 1440, height: 900), insets: NSEdgeInsets(top: 37, left: 0, bottom: 70, right: 0), scale: 2)
        v.prepareToShow()
        let g = v.rootGrid, m = g.metrics
        func name(_ p: Int, _ i: Int) -> String {
            let pages = lib.layout.normalized(capacity: 35).pages
            guard pages.indices.contains(p), pages[p].indices.contains(i) else { return "-" }
            return v.title(of: pages[p][i])
        }
        check("35 app az első oldalon, a többi a másodikon", g.pages.map(\.count) == [35, 15], "\(g.pages.map(\.count))")
        check("az ikonok a rácson belül férnek el", m.icon + m.labelHeight < m.cell.height && m.icon < m.cell.width)
        check("az alsó sor a Dock fölött van", m.origin.y + m.cell.height * 5 < 900 - 70)
        for i in [0, 6, 17, 34] { check("találat a(z) \(i). helyen", g.hit(m.iconCenter(i))?.index == i) }
        check("a rácson kívül nincs találat", g.hit(CGPoint(x: 5, y: 450)) == nil)

        // Lapozás
        func pull(_ dx: CGFloat, velocity: CGFloat) {
            let t = CACurrentMediaTime()
            g.beginTracking(now: t - 0.2); g.track(dx, at: t - 0.1); g.follow(t); g.endTracking(velocity: velocity, at: t)
        }
        pull(300, velocity: 900)
        check("gyors mozdulat lapoz", g.page == 1)
        let t0 = CACurrentMediaTime(), way = (0..<120).map { g.offset(at: t0 + Double($0) / 60) }
        check("a lap visszalendülés nélkül az oldalra csúszik", zip(way, way.dropFirst()).allSatisfy { $0 <= $1 } && abs(way[119] - 1440) < 0.1, "\(way[119])")
        g.settle()
        check("és pontosan ott áll meg", !g.isAnimating && g.offset == 1440, "\(g.offset)")
        g.beginTracking(now: t0); g.track(500, at: t0 + 0.1); g.follow(t0 + 0.2)
        check("a szélen túl ellenáll", g.offset > 1440 && g.offset < 1440 + 300, "\(g.offset)")
        g.endTracking(velocity: 0)
        g.scroll(to: 0, animate: false)
        pull(100, velocity: 0)
        check("apró mozdulat visszaugrik", g.page == 0)
        g.scroll(to: 0, animate: false)
        pull(400, velocity: 0)
        check("lassú, de határozott húzás is lapoz", g.page == 1)
        g.scroll(to: 0, animate: false)
        pull(400, velocity: -900)
        check("visszafelé pöccintve marad az oldal", g.page == 0)
        g.scroll(to: 0, animate: false)

        // Egyenletesen mozgó ujj, 125 esemény másodpercenként egész képpontokkal; 60 képfrissítés, a képkocka hatodtizedénél küldve.
        let f = PagedGrid.frame
        var shown: [CGFloat] = [], sent = 0, whole = 0.0
        g.beginTracking(now: t0)
        for k in 1...12 {
            let send = t0 + (Double(k) + PagedGrid.sendPoint) * f
            while t0 + Double(sent + 1) * 0.008 + 0.002 < send {      // 2 ms, mire egy esemény ideér
                sent += 1
                let x = (Double(sent) * 0.008 * 2000).rounded()
                g.track(x - whole, at: t0 + Double(sent) * 0.008)
                whole = x
            }
            g.follow(send)
            shown.append(g.offset)
        }
        let even = zip(shown.dropFirst(), shown).map { $0 - $1 }
        check("egyenletes ujjmozgásra egyenletes lépések", even.allSatisfy { abs($0 - 2000 * f) < 1.5 }, "\(even)")
        // Elengedés két képkocka-küldés között: a következő kép ugyanakkorát lép, aztán gyorsul – nem áll meg és nem ugrik.
        let up = t0 + (12 + PagedGrid.sendPoint + 0.5) * f
        g.endTracking(velocity: 2000, at: up)
        let glide = (0..<5).map { g.offset(at: t0 + Double(15 + $0) * f) }, steps = zip(glide, [shown[11]] + glide).map { $0 - $1 }
        check("elengedéskor nem áll meg és nem ugrik", steps[0] > 1990 * f && steps[0] < 3400 * f && zip(steps, steps.dropFirst()).allSatisfy { $1 > $0 - 1 && $1 < $0 * 1.8 }, "\(steps)")
        // Csúszó lap megfogása és átirányítása: folytonos marad.
        let grab = up + 0.1, there = g.offset(at: grab + f)
        g.scroll(to: 0, now: grab)
        check("menet közben visszafordítva sem ugrik", abs(g.offset(at: grab + f) - there) < 0.5 && g.offset(at: grab + 1.5) < 0.1 && g.page == 0)
        g.scroll(to: 1, now: grab + 0.1)
        let held = g.offset(at: grab + 0.2 + f)
        g.beginTracking(now: grab + 0.2)
        check("csúszó lapot megfogva ott marad", abs(g.offset - held) < 0.5 && !g.isAnimating, "\(g.offset) \(held)")
        g.scroll(to: 0, animate: false)
        // Két gyors pöccintés: a második akkor érkezik, amikor a lap még csak félúton jár.
        let three = PagedGrid()
        three.update(g.pages[0].prefix(3).map { [$0] }, metrics: m, animate: false)
        func flick(_ dx: CGFloat, at t: TimeInterval) {
            three.beginTracking(now: t)
            for i in 1...8 { three.track(dx / 8, at: t + Double(i) * 0.008) }
            three.endTracking(velocity: dx / 0.064, at: t + 0.066)
        }
        flick(150, at: t0)
        flick(150, at: t0 + 0.2)
        check("két gyors pöccintés két oldalt lapoz", three.page == 2 && three.offset(at: t0 + 0.2 + f) < 1300, "\(three.page) \(three.offset(at: t0 + 0.2 + f))")
        flick(-150, at: t0 + 0.4)
        check("menet közben visszapöccintve visszafordul", three.page == 1)
        three.scroll(to: 0, animate: false)
        three.scroll(to: 1, now: t0)
        three.beginTracking(now: t0 + 0.15)
        let caught = three.offset / 1440
        three.endTracking(velocity: 0, at: t0 + 0.5)
        check("csúszás közben megfogva és elengedve odaér, ahová tartott", three.page == 1 && caught > 0.3 && caught < 0.75, "\(three.page) \(caught)")

        // Áthelyezés egy oldalon belül
        func drag(_ from: Int, _ path: [(CGPoint, Double)], drop: CGPoint) {
            let h = PagedGrid.Hit(key: g.pages[g.page][from].key, page: g.page, index: from, onBadge: false)
            v.beginDrag(h, in: g)
            var now = 100.0
            for (p, hold) in path { v.dragMoved(to: p, now: now); now += hold; v.dragMoved(to: p, now: now) }
            v.dragDropped(at: drop)
        }
        let rightOf5 = CGPoint(x: m.center(5).x + m.cell.width * 0.4, y: m.iconCenter(5).y)
        drag(2, [(rightOf5, 0.3)], drop: rightOf5)
        check("ikon áthelyezése jobbra", name(0, 5) == "App02" && name(0, 2) == "App03", "\(name(0, 2)) \(name(0, 5))")
        let leftOf0 = CGPoint(x: m.center(0).x - m.cell.width * 0.4, y: m.iconCenter(0).y)
        drag(5, [(leftOf0, 0.3)], drop: leftOf0)
        check("ikon áthelyezése az elejére", name(0, 0) == "App02" && name(0, 1) == "App00")
        check("semmi sem veszett el", lib.layout.allApps.count == 50)

        // Mappa készítése ráhúzással
        let on10 = m.iconCenter(10)
        let target = name(0, 10), dragged = name(0, 20)
        drag(20, [(on10, 0.5)], drop: on10)
        let made = lib.layout.pages[0].compactMap(\.folder).first
        check("ráhúzásra mappa lesz", made?.apps.count == 2 && made.map { v.title(of: .app($0.apps[0])) } == target
              && made.map { v.title(of: .app($0.apps[1])) } == dragged)
        check("az új mappa megnyílik", v.folder?.id == made?.id)
        v.click(at: CGPoint(x: 4, y: 450))
        check("melléje kattintva a mappa bezárul, a Launchpad nem", v.folder == nil && spy.closed == 0)
        let fi = lib.layout.normalized(capacity: 35).position(of: "folder:" + (made?.id ?? ""))!.index
        drag(0, [(m.iconCenter(fi), 0.02)], drop: m.iconCenter(fi))
        check("mappára ejtve bekerül", lib.layout.folder(made!.id)?.apps.count == 3)

        // Kihúzás a mappából
        v.click(at: m.iconCenter(lib.layout.position(of: "folder:" + made!.id)!.index))
        check("mappa megnyitása kattintásra", v.folder != nil)
        if let f = v.folder {
            let hit = PagedGrid.Hit(key: f.grid.pages[0][1].key, page: 0, index: 1, onBadge: false)
            v.beginDrag(hit, in: f.grid)
            let far = CGPoint(x: m.center(30).x - m.cell.width * 0.4, y: m.iconCenter(30).y)
            v.dragMoved(to: far, now: 10); v.dragMoved(to: far, now: 10.4)
            check("a mappán kívülre húzva a mappa bezárul", v.folder == nil)
            v.dragMoved(to: far, now: 10.5); v.dragMoved(to: far, now: 10.8)
            v.dragDropped(at: far)
            check("a kihúzott app a főoldalra kerül", lib.layout.position(of: hit.key)?.page == 0 && lib.layout.folder(made!.id)?.apps.count == 2)
        }
        check("még mindig megvan mind az 50", lib.layout.allApps.count == 50 && Set(lib.layout.allApps).count == 50)

        // Megszakítás
        let before = lib.layout
        v.beginDrag(.init(key: g.pages[0][3].key, page: 0, index: 3, onBadge: false), in: g)
        v.dragMoved(to: m.center(12), now: 1); v.dragMoved(to: m.center(12), now: 2)
        v.dragCancelled()
        check("megszakítva minden a helyén marad", lib.layout == before && g.pages == before.normalized(capacity: 35).pages)

        // Átvitel a szélen át új oldalra
        let pagesBefore = g.pages.count
        let key = g.pages[0][0].key
        v.beginDrag(.init(key: key, page: 0, index: 0, onBadge: false), in: g)
        let edge = CGPoint(x: 1435, y: 450)
        var now = 50.0
        for _ in 0..<pagesBefore { v.dragMoved(to: edge, now: now); now += 1; v.dragMoved(to: edge, now: now); now += 0.01 }
        v.dragDropped(at: edge)
        check("a szélen át új oldal nyílik", lib.layout.pages.count == pagesBefore + 1 && lib.layout.pages.last?.map(\.key) == [key],
              "\(lib.layout.pages.map(\.count))")

        // Billentyűzet
        g.scroll(to: 0, animate: false)
        g.select(nil)
        _ = v.command(#selector(NSResponder.moveRight(_:)))
        check("nyíl kijelöl", g.selected == g.pages[0][0].key)
        _ = v.command(#selector(NSResponder.moveDown(_:)))
        check("le nyíl egy sorral lejjebb", g.selected == g.pages[0][7].key)
        g.select(g.pages[0].last?.key)
        _ = v.command(#selector(NSResponder.moveRight(_:)))
        check("az oldal végén továbblapoz", g.page == 1 && g.selected == g.pages[1][0].key)
        v.setQuery("app4")
        check("keresési találatok", v.resultGrid.items.count == 10, "\(v.resultGrid.items.count)")
        _ = v.command(#selector(NSResponder.insertNewline(_:)))
        check("Enter az első találatot indítja", spy.opened.last?.hasSuffix("App40.app") == true, "\(spy.opened)")
        _ = v.command(#selector(NSResponder.cancelOperation(_:)))
        check("Esc törli a keresést", v.query.isEmpty && spy.closed == 0)
        _ = v.command(#selector(NSResponder.cancelOperation(_:)))
        check("második Esc bezár", spy.closed == 1)

        // Szerkesztő mód: törlés csak jóváhagyással
        g.scroll(to: 0, animate: false)
        v.setEditing(true, sticky: true)
        let i0 = g.pages[0].firstIndex { !$0.isFolder }!
        let frame = g.iconFrame(g.pages[0][i0].key)!
        let inset = (m.icon - ItemNode.plateSide(m.icon)) / 2 + 2
        let badge = CGPoint(x: frame.minX + inset, y: frame.minY + inset)
        check("X a sarokban", g.hit(badge)?.onBadge == true)
        v.click(at: badge)
        check("Mégsem esetén a fájl megmarad", FileManager.default.fileExists(atPath: g.pages[0][i0].key))
        v.click(at: CGPoint(x: 4, y: 450))
        check("üres helyre kattintva vége a szerkesztésnek", !v.editing)

        // Elrejtés
        let h = g.pages[0][i0].key
        lib.setHidden(h, true)
        check("elrejtett app nem látszik és nem kereshető", lib.layout.position(of: h) == nil && !lib.visibleEntries.contains { $0.path == h })
        lib.setHidden(h, false)
        check("visszahozható", lib.layout.position(of: h) != nil)

        // Rácsméret oda-vissza
        let saved = lib.layout
        Prefs.shared.columns = 5
        v.configure(size: v.bounds.size, insets: NSEdgeInsets(top: 37, left: 0, bottom: 70, right: 0), scale: 2)
        check("kisebb rácson több oldal", v.rootGrid.pages.count > saved.pages.count - 1 && v.rootGrid.items.flatMap(\.apps).count == 50)
        Prefs.shared.columns = 7
        v.configure(size: v.bounds.size, insets: NSEdgeInsets(top: 37, left: 0, bottom: 70, right: 0), scale: 2)
        check("visszaállítva ugyanaz az elrendezés", lib.layout == saved)
        for (w, hgt) in [(1280.0, 720.0), (1920.0, 1243.0), (3440.0, 1440.0), (1080.0, 1920.0)] {
            v.configure(size: CGSize(width: w, height: hgt), insets: NSEdgeInsets(top: 25, left: 0, bottom: 80, right: 0), scale: 2)
            let k = v.rootGrid.metrics
            check("elfér \(Int(w))×\(Int(hgt)) kijelzőn", k.icon >= 40 && k.icon + k.labelHeight <= k.cell.height
                  && k.origin.y + k.cell.height * CGFloat(k.rows) <= hgt - 80, "\(k)")
        }
    }

    private static func graphicsTests() {
        section("Ikontár és háttér")
        let some = Array(AppScanner.scan().prefix(8))
        let c = IconCache.shared
        c.setEntries(some)
        check("az ikonok elkészülnek", wait(10) { some.allSatisfy { c.image($0.path) != nil } })
        check("a kért méretben", c.image(some[0].path)?.width == c.pixels)
        c.purge()
        let t = CACurrentMediaTime()
        check("elengedés után azonnal visszatölthetők", some.allSatisfy { c.image($0.path) != nil })
        print(String(format: "  8 ikon újratöltése: %.2f ms", (CACurrentMediaTime() - t) * 1000))
        let l = LabelRenderer.label("Egy nagyon hosszú alkalmazásnév, ami nem fér ki", maxWidth: 120, fontSize: 13, scale: 2, dot: true)
        check("hosszú név levágva", l != nil && l!.size.width <= 121, "\(String(describing: l?.size))")
        if let s = NSScreen.main {
            let t0 = CACurrentMediaTime()
            check("elmosott háttérkép", Wallpaper.source(for: s) == nil || Wallpaper.blurred(for: s, dark: true) != nil)
            print(String(format: "  háttér: %@, %.1f ms", Wallpaper.source(for: s)?.lastPathComponent ?? "élő elmosás", (CACurrentMediaTime() - t0) * 1000))
        }
        check("gyorsbillentyű neve", HotKeyCenter.describe(.standard) == "⌃⌥⌘L"
              && HotKeyCenter.describe(HotKey(keyCode: 49, modifiers: 0x0800)) == "⌥" + L("Szóköz"), HotKeyCenter.describe(HotKey(keyCode: 49, modifiers: 0x0800)))
    }
}
