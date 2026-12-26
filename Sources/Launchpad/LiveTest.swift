import AppKit
import Carbon.HIToolbox

/// Élő próba: valódi ablakot nyit a képernyőn, és az app saját eseménysorába küld billentyűt, kattintást, görgetést.
/// Ideiglenes adatmappával fut, más alkalmazásnak nem küld semmit; a végén a Számológépet nyitja meg, majd bezárja, ha ő indította.
@MainActor
final class LiveTest {
    private let c: LauncherController
    private let delegate: AppDelegate
    private var failed = 0, passed = 0
    private let debugging = ProcessInfo.processInfo.environment["LAUNCHPAD_DEBUG"] != nil
    private var v: LauncherView { c.view }
    private var panel: NSWindow { c.view.window! }

    init(_ delegate: AppDelegate) {
        self.delegate = delegate
        c = delegate.controller
    }

    private func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1; print("  ✓ \(name)") } else { failed += 1; print("  ✗ \(name) \(detail())") }
    }

    private func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    private func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async {
        for t in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: (NSApp.keyWindow ?? panel).windowNumber, context: nil, characters: chars,
                                        charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
        }
        await pause(0.04)
    }

    private func type(_ s: String) async { for ch in s { await key(String(ch), 0) } }

    private func mouse(_ t: NSEvent.EventType, _ p: CGPoint) {
        let w = v.convert(p, to: nil)
        if let e = NSEvent.mouseEvent(with: t, location: w, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            NSApp.postEvent(e, atStart: false)
        }
    }

    private func click(_ p: CGPoint) async {
        mouse(.leftMouseDown, p)
        mouse(.leftMouseUp, p)
        await pause(0.05)
    }

    private func swipe(_ total: CGFloat, steps: Int = 12) async {
        func send(_ dx: CGFloat, _ phase: NSEvent.Phase) {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(dx), wheel3: 0) else { return }
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue == NSEvent.Phase.began.rawValue ? 1 : phase == .changed ? 2 : 4))
            e.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1e9)
            if let n = NSEvent(cgEvent: e) { v.scrollWheel(with: n) }
        }
        send(0, .began)
        for _ in 0..<steps { send(total / CGFloat(steps), .changed); await pause(0.008) }
        send(0, .ended)
    }

    /// Ugyanaz az esemény, amit a rendszer küld, amikor lenyomod a gyorsbillentyűt.
    private func pressHotKey() {
        var e: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), EventAttributes(kEventAttributeUserEvent), &e)
        guard let e else { return }
        var id = EventHotKeyID(signature: OSType(0x4C50_4144), id: 1)
        SetEventParameter(e, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        SendEventToEventTarget(e, GetApplicationEventTarget())
        ReleaseEvent(e)
    }

    private func front() -> String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?" }

    /// Hány „Automatikus kitöltés” segédfolyamat fut (a rendszer indítaná a keresőmezőnk mellé).
    private func autofillHelpers() -> Int {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.apple.SafariPlatformSupport.Helper" }.count
    }

    /// Az „elmosott képernyőtartalom” háttér megmutatása két másodpercre.
    func showLiveBackdrop() async {
        Prefs.shared.background = .live
        await pause(0.8)
        c.show()
        await pause(2)
        c.hide()
        await pause(0.4)
    }

    // MARK: Lapozás mérése

    /// Képfrissítésenként feljegyzi, hol látszik a lap, és hogy a rendszer addig hány képkockát rajzolt ki ténylegesen.
    private final class FrameLog: NSObject {
        struct Frame { var time: Double; var x: CGFloat; var held: Bool; var drawn: UInt64 }
        private(set) var frames: [Frame] = []
        private let grid: PagedGrid
        private var link: CADisplayLink?

        /// A rendszer saját számlálója. Ha egyszer eltűnik, a mérés ezt a részt kihagyja.
        static let drawn: (() -> UInt64)? = {
            typealias Connection = @convention(c) () -> Int32
            typealias Count = @convention(c) (Int32, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<Double>) -> Int32
            guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
                  let c = dlsym(lib, "SLSMainConnectionID"), let f = dlsym(lib, "SLSGetPerformanceTotalUpdateCount") else { return nil }
            let id = unsafeBitCast(c, to: Connection.self)(), count = unsafeBitCast(f, to: Count.self)
            return { var n: UInt64 = 0, t = 0.0; return count(id, &n, &t) == 0 ? n : 0 }
        }()

        init(_ grid: PagedGrid) { self.grid = grid }
        @MainActor func start(_ v: NSView) {
            link = v.displayLink(target: self, selector: #selector(frame))
            link?.add(to: .main, forMode: .common)
        }
        func stop() { link?.invalidate() }
        @objc private func frame(_ l: CADisplayLink) {
            frames.append(Frame(time: l.timestamp, x: grid.offset(at: l.targetTimestamp), held: grid.isTracking, drawn: Self.drawn?() ?? 0))
        }
    }

    /// Valósághű kétujjas mozdulat külön szálról: másodpercenként 125 esemény, egész képpontos lépésekkel, kissé ingadozó ütemben. Minden
    /// esemény azt jelenti, ahol az ujj a saját időbélyege szerint járt. `lift`: a csúcssebesség mekkora részével engeded el (0 = előbb megállsz).
    private func gesture(_ distance: Double, _ duration: Double, lift: Double) async {
        let v = self.v, n = Int(duration * 125), end = .pi - asin(lift)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let t = Thread {
                var tb = mach_timebase_info_data_t(), sent = 0.0
                mach_timebase_info(&tb)
                let start = mach_absolute_time(), zero = CACurrentMediaTime()
                for i in 0...(n + 1) {
                    let ms = Double(i) * 8 + Double.random(in: 0...0.8)
                    mach_wait_until(start + UInt64(ms * 1e6 * Double(tb.denom) / Double(tb.numer)))
                    let now = CACurrentMediaTime(), part = min((now - zero) / duration, 1)
                    let step = i <= n ? (distance * (1 - cos(end * part)) / (1 - cos(end)) - sent).rounded() : 0
                    sent += step
                    guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(step), wheel3: 0)
                    else { continue }
                    e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    e.setIntegerValueField(.scrollWheelEventScrollPhase, value: i == 0 ? 1 : i <= n ? 2 : 4)
                    e.timestamp = CGEventTimestamp(now * 1e9)
                    DispatchQueue.main.async { if let ns = NSEvent(cgEvent: e) { v.scrollWheel(with: ns) } }
                }
                DispatchQueue.main.async { done.resume() }
            }
            t.qualityOfService = .userInteractive
            t.start()
        }
    }

    /// Oda-vissza lapozgat, és megnézi, hogy mozgás közben minden képfrissítésnél új kép került-e a képernyőre, és egyformák-e a lépések.
    func measurePaging(rounds: Int = 2) async -> Bool {
        if !c.visible { c.show(); await pause(1.2) }
        let grid = v.rootGrid, log = FrameLog(grid)
        guard grid.pages.count > 1 else { return true }
        grid.scroll(to: 0, animate: false)
        log.start(v)
        await pause(0.2)
        var starts: [(name: String, time: Double)] = []
        func move(_ name: String, _ body: () async -> Void) async {
            starts.append((name, CACurrentMediaTime()))
            await body()
            await pause(1.05)
        }
        for _ in 0..<rounds {
            for d in [-260.0, 260] { await move("pöccintés") { await gesture(d, 0.16, lift: 0.7) } }
        }
        for d in [-1100.0, 1100] where rounds > 1 { await move("lassú húzás") { await gesture(d, 0.8, lift: 0) } }
        for p in [1, 0] { await move("ugrás a pöttyre") { v.turnPage(grid, to: p) } }
        log.stop()

        var need = 0, drawn = 0, rough: CGFloat = 0
        for (i, s) in starts.enumerated() {
            let f = log.frames.filter { $0.time >= s.time && $0.time < (i + 1 < starts.count ? starts[i + 1].time : .infinity) }
            let steps = zip(f.dropFirst(), f).map { $0.x - $1.x }
            guard let a = steps.firstIndex(where: { abs($0) > 3 }), let b = steps.lastIndex(where: { abs($0) > 3 }) else { continue }
            let n = b - a + 1, d = Int(f[b + 1].drawn - f[a].drawn)
            // Egyenletesség az ujj követése közben: mennyivel tér el egy lépés a két szomszédja átlagától.
            let held = (a...b).filter { $0 > a && $0 < b && f[$0 + 2].held }
            let worst = held.map { abs(steps[$0] - (steps[$0 - 1] + steps[$0 + 1]) / 2) }.max() ?? 0
            need += n; drawn += min(d, n); rough = max(rough, worst)
            print("  \(s.name): \(n) képfrissítés, \(d) kirajzolt kép" + (held.isEmpty ? "" : String(format: ", egyenetlenség %.1f pont", worst)))
            if debugging { print("    lépések: " + steps[a...b].map { String(format: "%.0f", $0) }.joined(separator: " ")) }
        }
        if debugging { for s in starts { print(String(format: "g,%.5f", s.time)) } }
        if FrameLog.drawn != nil { check("lapozáskor minden képkocka kikerül a képernyőre", drawn * 100 >= need * 95, "\(drawn)/\(need)") }
        check("az ujjad követve egyenletesek a lépések", rough < 6, "\(rough)")
        return failed == 0
    }

    func run() async -> Bool {
        await pause(0.8)
        let before = front(), helpers = autofillHelpers()
        print("• Megnyitás és fókusz")
        c.show()
        await pause(0.6)
        check("az ablak látszik és ő kapja a billentyűket", panel.isVisible && panel.isKeyWindow)
        check("teljesen átúszott", panel.alphaValue == 1, "\(panel.alphaValue)")
        check("a kurzor a keresőmezőben van", v.searchBox.field.currentEditor() != nil)
        check("az előtérben lévő app ott marad", front() == before, "előtte: \(before), most: \(front())")
        let heir = LauncherController.heir(of: .current)
        check("saját magunkat sosem tekintjük előző appnak", heir != nil && heir != .current, heir?.bundleIdentifier ?? "nincs")

        print("• Gépelés")
        await type("szamo")
        await pause(0.15)
        check("a gépelés a keresőbe kerül", v.query == "szamo", v.query)
        check("nem indult „Automatikus kitöltés” folyamat", autofillHelpers() <= helpers, "\(helpers) → \(autofillHelpers())")
        check("első találat a Számológép", v.resultGrid.selected?.hasSuffix("Calculator.app") == true, "\(v.resultGrid.selected ?? "-")")
        await key("\u{1b}", 53)
        await pause(0.1)
        check("Esc törli a keresést, nyitva marad", v.query.isEmpty && c.visible)
        await key("\u{F703}", 124, .function)
        await key("\u{F703}", 124, .function)
        await key("\u{F701}", 125, .function)
        await pause(0.1)
        let first = v.rootGrid.pages[0]
        check("nyilakkal lépkedés", v.rootGrid.selected == first[min(8, first.count - 1)].key, v.rootGrid.selected ?? "-")

        print("• Lapozás")
        if v.rootGrid.pages.count > 1 {
            await swipe(-160, steps: 8)      // rövid pöccintés
            await pause(1.1)
            check("két ujjas balra húzás a következő oldalra visz", v.rootGrid.page == 1 && !v.rootGrid.isAnimating && v.rootGrid.offset == v.bounds.width,
                  "\(v.rootGrid.page) \(v.rootGrid.offset)")
            await swipe(160, steps: 8)
            await pause(1.1)
            check("vissza", v.rootGrid.page == 0 && v.rootGrid.offset == 0, "\(v.rootGrid.page) \(v.rootGrid.offset)")
            _ = await measurePaging(rounds: 1)
        }

        print("• Mappa")
        if let f = v.rootGrid.pages[0].first(where: \.isFolder), let r = v.rootGrid.iconFrame(f.key) {
            await click(CGPoint(x: r.midX, y: r.midY))
            await pause(0.45)
            check("kattintásra kinyílik", v.folder != nil && v.titleField.stringValue == f.folder?.name)
            await click(CGPoint(x: 30, y: v.bounds.midY))
            await pause(0.4)
            check("mellékattintva bezárul, a Launchpad marad", v.folder == nil && c.visible && v.rootGrid.layer.opacity == 1)
        }

        print("• Szerkesztés és húzás")
        for (flags, on) in [(NSEvent.ModifierFlags.option, true), ([], false)] {
            if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                        isARepeat: false, keyCode: 58) { NSApp.postEvent(e, atStart: false) }
            await pause(0.15)
            check(on ? "Option nyomva: rezegnek az ikonok" : "Option elengedve: vége", v.editing == on)
        }
        let apps = c.library.layout.allApps.count
        if let item = v.rootGrid.pages[0].last(where: { !$0.isFolder }), let r = v.rootGrid.iconFrame(item.key) {
            let p = CGPoint(x: r.midX, y: r.midY)
            mouse(.leftMouseDown, p)
            for i in 1...4 { mouse(.leftMouseDragged, CGPoint(x: p.x - CGFloat(i) * 12, y: p.y)) }
            await pause(0.1)
            mouse(.leftMouseUp, CGPoint(x: p.x - 48, y: p.y))
            await pause(0.8)
            // A valódi egérgomb nincs lenyomva, ezért a rendszer rögtön lezárja a húzást: utána rendezett állapotnak kell maradnia.
            check("húzás után nem marad beragadt ikon", v.drag == nil && v.rootGrid.node(item.key)?.lifted == false)
            check("minden app megmaradt", c.library.layout.allApps.count == apps)
        }

        print("• Dock-ikon és beállítások")
        if !c.visible { c.show(); await pause(0.8) }
        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        await pause(0.5)
        check("Dock-kattintásra bezárul", !c.visible && !panel.isVisible)
        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        await pause(0.5)
        check("újabb kattintásra megnyílik", c.visible && panel.isKeyWindow)
        await pause(0.5)       // ez már ne számítson dupla kattintásnak
        _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
        await pause(0.6)
        check("harmadikra megint bezárul", !c.visible)
        for _ in 0..<2 { _ = delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false); await pause(0.2) }
        await pause(0.4)
        check("dupla kattintásra nyitva marad", c.visible && panel.isKeyWindow)
        await key(",", 43, .command)
        await pause(0.9)
        check("⌘, megnyitja a beállításokat", delegate.settings?.isVisible == true && !c.visible)
        await key("w", 13, .command)
        await pause(0.4)
        check("⌘W bezárja", delegate.settings == nil)

        print("• Indítás")
        let calc = "com.apple.calculator"
        func running() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: calc).first }
        func closeCalc() async {
            running()?.terminate()
            for _ in 0..<30 where running() != nil { await pause(0.1) }
            await pause(0.3)
        }
        let had = running() != nil
        c.show()
        await pause(0.4)
        await type("szamologep")
        await key("\r", 36)
        for _ in 0..<40 where front() != calc { await pause(0.1) }
        check("Enterre elindul és előtérbe kerül az app", front() == calc, front())
        await pause(0.4)   // az elhalványulás vége
        check("a Launchpad bezárult", !c.visible && !panel.isVisible)
        if !had {
            await closeCalc()
            let home = front()
            c.show()
            await pause(0.5)
            c.hide()
            await pause(0.5)
            check("bezárás után az előző app van elöl", front() == home, "\(home) → \(front())")
            // Olyan, mintha nyitott Launchpad mellett a Dockban kattintanál egy másik appra.
            c.show()
            await pause(0.4)
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Calculator.app"),
                                                              configuration: NSWorkspace.OpenConfiguration())
            for _ in 0..<40 where front() != calc { await pause(0.1) }
            await pause(0.9)
            check("másik appra váltva bezárul, és az új app marad elöl", !c.visible && front() == calc, "\(c.visible) \(front())")
            await closeCalc()
        }
        if c.visible { c.hide(); await pause(0.4) }
        check("a gyorsbillentyű lefoglalható", delegate.hotKeyRegistered)
        pressHotKey()
        await pause(0.5)
        check("a gyorsbillentyűre megnyílik", c.visible && panel.isKeyWindow)
        pressHotKey()
        await pause(0.5)
        check("újra lenyomva bezárul", !c.visible && !panel.isVisible)
        print(failed == 0 ? "✓ Mind a \(passed) élő ellenőrzés sikerült." : "✗ \(failed) hiba, \(passed) sikeres.")
        return failed == 0
    }
}
