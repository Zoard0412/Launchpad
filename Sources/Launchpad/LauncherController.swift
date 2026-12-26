import AppKit

/// Szegély nélküli, teljes képernyős ablak. Úgy kap billentyűzetet, hogy közben nem veszi el az előtérben lévő app aktív állapotát.
final class LauncherPanel: NSPanel {
    var onFlags: ((NSEvent) -> Void)?
    var takesKeys = true

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }

    override func sendEvent(_ e: NSEvent) {
        if e.type == .flagsChanged { onFlags?(e) }
        super.sendEvent(e)
    }
}

/// Háttér: az elmosott háttérkép, vagy ha az nem olvasható (illetve a beállítás szerint), a mögötte lévő tartalom élő elmosása.
final class BackdropView: NSView {
    private var effect: NSVisualEffectView?
    private let shade = NSView()
    var onClick: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .linear
        shade.wantsLayer = true
        addSubview(shade)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `part`: a képernyő mekkora felső része látszik ebben a nézetben (a menüsort takaró csíknál).
    func show(_ image: CGImage?, part: CGFloat = 1) {
        withoutAnimation {
            layer?.contents = image
            layer?.contentsRect = CGRect(x: 0, y: 1 - part, width: 1, height: part)
            shade.layer?.backgroundColor = CGColor(gray: 0, alpha: image == nil ? 0.28 : 0.24)
        }
        if image == nil && effect == nil {
            let e = NSVisualEffectView(frame: bounds)
            e.material = .fullScreenUI
            e.blendingMode = .behindWindow
            e.state = .active
            e.autoresizingMask = [.width, .height]
            addSubview(e, positioned: .below, relativeTo: shade)
            effect = e
        } else if image != nil {
            effect?.removeFromSuperview()
            effect = nil
        }
    }

    override func layout() {
        super.layout()
        shade.frame = bounds
        effect?.frame = bounds
    }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class LauncherController: NSObject, NSWindowDelegate, LauncherDelegate {
    let library: AppLibrary
    let view: LauncherView
    private let panel = LauncherPanel()
    private let strip = LauncherPanel()     // a menüsort takarja, ahogy a régi Launchpadnél is eltűnt
    private let backdrop = BackdropView()
    private let stripBackdrop = BackdropView()
    private(set) var visible = false
    private var holdOpen = false            // párbeszédablak idejére
    private var openedAt: TimeInterval = 0
    private var closedAt: TimeInterval = 0
    private var previousApp: NSRunningApplication?
    private var release: DispatchWorkItem?
    var showSettings: (() -> Void)?
    var settingsVisible: (() -> Bool)?
    /// Mérésekhez: mennyi idő telt el a kéréstől az első képkockáig.
    private(set) var lastShowMilliseconds: Double = 0

    init(library: AppLibrary) {
        self.library = library
        view = LauncherView(library: library)
        super.init()
        view.delegate = self
        // A Dock (20) alatt, minden más ablak fölött: a Dock látszik és használható marad.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
        panel.delegate = self
        panel.title = "Launchpad"
        panel.onFlags = { [weak self] e in
            let f = e.modifierFlags.intersection([.option, .command, .control, .shift])
            self?.view.optionKey(f == .option)
        }
        let root = NSView()
        root.wantsLayer = true
        for v in [backdrop, view] { root.addSubview(v) }
        panel.contentView = root
        strip.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        strip.takesKeys = false
        strip.contentView = stripBackdrop
        stripBackdrop.onClick = { [weak self] in self?.hide() }

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            debugLog("előtérbe került: \(app.bundleIdentifier ?? "?")")
            self?.previousApp = app
            // Ha máshonnan (Dock, Finder, Spotlight) indította el először, az „új” jelzés akkor is lekerül.
            if let p = app.bundleURL?.path { self?.library.markOpened([p]) }
        }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
            [weak self] _ in
            debugLog("másik íróasztal")
            self?.dismiss()
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in
            debugLog("változott a képernyő beállítása")
            self?.dismiss()
        }
        library.onChange = { [weak self] in
            guard let self, self.view.drag == nil else { return }
            self.view.refresh(animate: self.visible)
            if !self.visible { self.scheduleRelease() }
        }
        previousApp = NSWorkspace.shared.frontmostApplication
    }

    // MARK: Megjelenítés

    private func currentScreen() -> NSScreen? {
        let p = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func menuBarHeight(_ s: NSScreen) -> CGFloat { max(s.frame.maxY - s.visibleFrame.maxY, s.safeAreaInsets.top) }

    /// Méretezés az adott képernyőre. Induláskor is lefut, hogy az ikonok rögtön a jó méretben készüljenek el.
    func prepare(for s: NSScreen) {
        let f = s.frame, v = s.visibleFrame, bar = menuBarHeight(s)
        if panel.frame != f { panel.setFrame(f, display: false) }
        backdrop.frame = NSRect(origin: .zero, size: f.size)
        view.setFrameOrigin(.zero)
        let insets = NSEdgeInsets(top: bar, left: v.minX - f.minX, bottom: v.minY - f.minY, right: f.maxX - v.maxX)
        view.configure(size: f.size, insets: insets, scale: s.backingScaleFactor)
        PagedGrid.frame = 1 / Double(max(s.maximumFramesPerSecond, 30))
        let sf = NSRect(x: f.minX, y: f.maxY - bar, width: f.width, height: bar)
        if strip.frame != sf { strip.setFrame(sf, display: false) }
    }

    private var isDark: Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    func warmUp() {
        if Prefs.shared.background == .wallpaper, let s = currentScreen() { Wallpaper.prepare(for: s, dark: isDark) }
    }

    func toggle() {
        debugLog("toggle, látszik: \(visible), bezárás óta: \(String(format: "%.2f", CACurrentMediaTime() - closedAt)) mp")
        if visible { hide(); return }
        // Ha a Dock-ikonra kattintás miatt épp most csukódott be, ne nyíljon rögtön újra.
        if CACurrentMediaTime() - closedAt < 0.35 { return }
        show()
    }

    /// Az ikonunkra kattintottak (Dock, Finder). Dupla kattintásnál, vagy ha indulás közben több kattintás gyűlt össze,
    /// a második ne csukja be azonnal, amit az első megnyitott.
    func iconClicked() {
        if visible, CACurrentMediaTime() - openedAt < NSEvent.doubleClickInterval { return }
        toggle()
    }

    func show() {
        guard !visible, let s = currentScreen() else { return }
        debugLog("megnyitás, aktívak vagyunk: \(NSApp.isActive)")
        let begin = CACurrentMediaTime()
        visible = true
        release?.cancel()
        library.rescanIfStale()
        let restyled = IconCache.shared.refreshStyle()
        prepare(for: s)
        view.prepareToShow()
        if restyled { view.rootGrid.reloadImages() }

        let image = Prefs.shared.background == .wallpaper ? Wallpaper.blurred(for: s, dark: isDark) : nil
        backdrop.show(image)
        let covers = Prefs.shared.hideMenuBar && strip.frame.height > 0
        if covers { stripBackdrop.show(image, part: strip.frame.height / s.frame.height) }

        panel.alphaValue = 0
        strip.alphaValue = 0
        if covers { strip.orderFrontRegardless() }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view.searchBox.field)
        CATransaction.flush()      // a képek feltöltése még az animáció előtt történjen meg
        openedAt = CACurrentMediaTime()
        lastShowMilliseconds = (openedAt - begin) * 1000
        let d = reduceMotion ? 0.1 : 0.24
        view.zoom(from: 1.12, to: 1, duration: d + 0.08)
        fade(to: 1, d)
    }

    func hide() { close(launching: nil, restoreFocus: true) }
    func dismiss() { close(launching: nil, restoreFocus: false) }

    /// `restoreFocus`: csak ha mi magunk zárunk be (Esc, üres hely, Dock-ikon). Ha azért záródunk, mert másik appra váltottál,
    /// akkor az előtér már azé – nem szabad visszahozni az előzőt.
    private func close(launching e: AppEntry?, restoreFocus: Bool) {
        guard visible, !holdOpen else { return }
        debugLog("bezárás, előtér vissza: \(restoreFocus), aktívak vagyunk: \(NSApp.isActive)")
        visible = false
        closedAt = CACurrentMediaTime()
        let d = reduceMotion ? 0.08 : (e == nil ? 0.18 : 0.24)
        if e == nil { view.zoom(from: 1, to: 1.08, duration: d) }
        fade(to: 0, d) { [weak self] in
            guard let self, !self.visible else { return }
            self.panel.orderOut(nil)
            self.strip.orderOut(nil)
            self.view.didHide()
            self.scheduleRelease()
        }
        // A Dockról nyitva mi vagyunk az aktív app; bezáráskor visszaadjuk a helyet annak, amelyik előttünk volt.
        if restoreFocus, NSApp.isActive, settingsVisible?() != true, let p = Self.heir(of: previousApp) {
            NSApp.yieldActivation(to: p)
            let ok = p.activate()
            debugLog("előtér vissza neki: \(p.bundleIdentifier ?? "?"), elfogadva: \(ok)")
        }
    }

    /// Kié legyen az előtér utánunk. Ha az ikonunkra kattintva indultunk el, addigra már mi vagyunk elöl, így „előző appként” magunkat
    /// látjuk; ilyenkor, és ha az előző app közben kilépett, a menüsor gazdája a jó válasz, mert az továbbra is az előző app.
    static func heir(of previous: NSRunningApplication?) -> NSRunningApplication? {
        [previous, NSWorkspace.shared.menuBarOwningApplication].compactMap { $0 }.first { $0 != .current && !$0.isTerminated }
    }

    private func fade(to a: CGFloat, _ d: TimeInterval, _ done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = d
            c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = a
            strip.animator().alphaValue = a
        }, completionHandler: done)
    }

    /// Bezárás után fél perccel minden képet elengedünk, hogy a háttérben a lehető legkevesebb memóriát foglaljuk.
    private func scheduleRelease() {
        release?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.visible else { return }
            self.releaseNow()
        }
        release = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: w)
    }

    func releaseNow() {
        view.releaseImages()
        CATransaction.flush()
        malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: Ablakesemények

    func windowDidBecomeKey(_ n: Notification) { debugLog("nálunk a billentyűzet, aktívak vagyunk: \(NSApp.isActive)") }

    func windowDidResignKey(_ n: Notification) {
        debugLog("a billentyűzet máshová került, látszik: \(visible), aktívak vagyunk: \(NSApp.isActive)")
        guard visible, !holdOpen, view.drag == nil else { return }
        // Egy ütemmel később, hogy a Dock-kattintás és a saját párbeszédablak megkülönböztethető legyen.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.visible, !self.holdOpen, !self.panel.isKeyWindow else { return }
            self.dismiss()
        }
    }

    // MARK: LauncherDelegate

    func launcherWantsClose() { hide() }

    func launcherOpen(_ e: AppEntry) {
        close(launching: e, restoreFocus: false)
        library.markOpened([e.path])
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: e.path), configuration: c) { _, error in
            guard let error else { return }
            DispatchQueue.main.async {
                let a = NSAlert()
                a.messageText = L("Nem sikerült megnyitni: „%@”", e.name)
                a.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                a.runModal()
            }
        }
    }

    func launcherShowSettings() {
        dismiss()
        showSettings?()
    }

    func launcherQuit() { NSApp.terminate(nil) }

    func launcherAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        holdOpen = true
        defer { holdOpen = false }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = NSWindow.Level(rawValue: panel.level.rawValue + 10)
        alert.window.appearance = NSAppearance(named: .darkAqua)
        let r = alert.runModal()
        if visible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view.searchBox.field)
        }
        return r
    }
}
