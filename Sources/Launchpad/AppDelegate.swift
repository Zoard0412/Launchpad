import AppKit
import SwiftUI

/// Külső vezérlés (parancssor, Parancsok app): a futó példánynak szóló üzenet.
enum Remote {
    static var channel: Notification.Name {
        let test = ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] != nil
        return Notification.Name(ownBundleID + (test ? ".test" : "") + ".command")
    }
    static func send(_ command: String) {
        DistributedNotificationCenter.default().postNotificationName(channel, object: command, userInfo: nil, deliverImmediately: true)
    }
}

/// Hibakereső napló. Alapból ki van kapcsolva; bekapcsol, ha az adatmappában van egy naplo.txt fájl, vagy LAUNCHPAD_DEBUG van beállítva.
private let debugFile: FileHandle? = {
    let f = AppLibrary.defaultDirectory.appendingPathComponent("naplo.txt")
    if FileManager.default.fileExists(atPath: f.path), let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); return h }
    return ProcessInfo.processInfo.environment["LAUNCHPAD_DEBUG"] != nil ? .standardError : nil
}()

func debugLog(_ s: @autoclosure () -> String) {
    guard let debugFile else { return }
    debugFile.write((String(format: "%.3f [%d] ", CACurrentMediaTime(), getpid()) + s() + "\n").data(using: .utf8)!)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let library = AppLibrary(directory: AppLibrary.defaultDirectory)
    private(set) lazy var controller = LauncherController(library: library)
    private let hotKeys = HotKeyCenter()
    private let corners = HotCornerMonitor()
    private(set) var settings: NSWindow?
    private(set) var hotKeyRegistered = false
    var afterLaunch: (() -> Void)?

    func applicationWillFinishLaunching(_ n: Notification) { NSApp.mainMenu = makeMenu() }

    func applicationDidBecomeActive(_ n: Notification) { debugLog("aktív lett az app") }
    func applicationDidResignActive(_ n: Notification) { debugLog("már nem aktív az app") }

    func applicationDidFinishLaunching(_ n: Notification) {
        debugLog("indulás: \(CommandLine.arguments.dropFirst()), bejelentkezési elemként: \(launchedAtLogin)")
        // Bejelentkezéskor csak bejelentkezési elemként indulhatunk (csendben), „újranyitott” appként nem: akkor felugranánk.
        NSApp.disableRelaunchOnLogin()
        let reopenSettings = CommandLine.arguments.contains("--open-settings")   // nyelvváltás után
        let quiet = launchedAtLogin || CommandLine.arguments.contains("--background") || reopenSettings || afterLaunch != nil
        if let s = NSScreen.main ?? NSScreen.screens.first { controller.prepare(for: s) }
        library.loadNow()
        library.startWatching()
        controller.showSettings = { [weak self] in self?.openSettings() }
        controller.settingsVisible = { [weak self] in self?.settings?.isVisible ?? false }

        hotKeys.action = { [weak self] in self?.controller.toggle() }
        corners.action = { [weak self] in self?.controller.toggle() }
        TrackpadMonitor.shared.onGesture = { [weak self] g in
            guard let c = self?.controller else { return }
            switch g {
            case .pinch: if !c.visible { c.show() }
            case .spread: if c.visible { c.hide() }
            }
        }
        applyTriggers()
        let nc = NotificationCenter.default
        nc.addObserver(forName: Prefs.changed, object: nil, queue: .main) { [weak self] n in
            if ["hotKey", "corner", "pinch"].contains(n.object as? String) { self?.applyTriggers() }
        }
        nc.addObserver(forName: .hotKeyRecording, object: nil, queue: .main) { [weak self] n in
            self?.hotKeys.register(n.object as? Bool == true ? nil : Prefs.shared.hotKey)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(remote), name: Remote.channel, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        if quiet { controller.warmUp() } else { controller.show() }
        debugLog("kész, \(library.entries.count) alkalmazás")
        if reopenSettings { openSettings() }
        afterLaunch?()
    }

    private func applyTriggers() {
        hotKeyRegistered = hotKeys.register(Prefs.shared.hotKey)
        if !hotKeyRegistered { NSLog("A gyorsbillentyűt már másik alkalmazás használja.") }
        corners.set(Prefs.shared.corner)
        if Prefs.shared.pinch { TrackpadMonitor.shared.start() } else { TrackpadMonitor.shared.stop() }
    }

    /// Bejelentkezéskor csendben indulunk, kézi indításkor rögtön megnyílik.
    private var launchedAtLogin: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication) else { return false }
        return e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        debugLog("kattintás az ikonra")
        controller.iconClicked()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }

    func applicationDockMenu(_ a: NSApplication) -> NSMenu? {
        let m = NSMenu()
        m.addItem(ActionItem(L("Beállítások…")) { [weak self] in self?.openSettings() })
        return m
    }

    @objc private func remote(_ n: Notification) {
        switch n.object as? String {
        case "toggle": controller.toggle()
        case "show": controller.show(); debugLog(String(format: "megnyitás: %.1f ms", controller.lastShowMilliseconds))
        case "hide": controller.hide()
        case "settings": openSettings()
        case "release": controller.releaseNow()
        case "quit": NSApp.terminate(nil)
        case let s? where s.hasPrefix("language:"): Language.choose(String(s.dropFirst(9)))
        default: break
        }
    }

    // MARK: Beállítások

    @objc func openSettings() {
        controller.dismiss()
        if settings == nil {
            let host = NSHostingController(rootView: SettingsView(library: library))
            let w = NSWindow(contentViewController: host)
            w.title = L("Launchpad beállításai")
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.collectionBehavior = .moveToActiveSpace
            w.delegate = self
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    /// Bezáráskor a teljes beállításablakot elengedjük, ne foglaljon memóriát a háttérben.
    func windowWillClose(_ n: Notification) {
        guard n.object as? NSWindow === settings else { return }
        DispatchQueue.main.async { [weak self] in
            self?.settings?.contentViewController = nil
            self?.settings = nil
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    @objc private func closeCurrent() {
        if let s = settings, s.isKeyWindow { s.performClose(nil) } else { controller.hide() }
    }

    /// A menü nem látszik (háttéralkalmazás), de ettől működnek a ⌘C, ⌘V, ⌘, és társaik.
    private func makeMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(), sub = NSMenu(title: L(title))
            items.forEach(sub.addItem)
            top.submenu = sub
            bar.addItem(top)
        }
        func item(_ t: String, _ s: Selector, _ k: String, _ m: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: L(t), action: s, keyEquivalent: k)
            i.keyEquivalentModifierMask = m
            return i
        }
        let prefs = item("Beállítások…", #selector(openSettings), ",")
        prefs.target = self
        let close = item("Bezárás", #selector(closeCurrent), "w")
        close.target = self
        add("Launchpad", [prefs, close, .separator(), item("Kilépés a Launchpadből", #selector(NSApplication.terminate(_:)), "q")])
        add("Szerkesztés", [
            item("Visszavonás", Selector(("undo:")), "z"), item("Újra", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Kivágás", #selector(NSText.cut(_:)), "x"), item("Másolás", #selector(NSText.copy(_:)), "c"),
            item("Beillesztés", #selector(NSText.paste(_:)), "v"), item("Összes kijelölése", #selector(NSText.selectAll(_:)), "a"),
        ])
        return bar
    }
}
