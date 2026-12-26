import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

// A keresőmezőnk nem űrlap: enélkül a macOS minden megnyitáskor „Automatikus kitöltés” segédfolyamatot indít, ami végig futva marad.
UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

switch args.first {
case "--help":
    print("""
    Launchpad – kapcsolók:
      (semmi)                    indítás; ha már fut, megnyitja
      --background               indítás a háttérben
      --toggle | --show | --hide | --settings | --release | --quit    a futó példány vezérlése
      --login be | ki | allapot  induljon-e bejelentkezéskor (csendben, a háttérben)
      --language hu | en | de | fr | es | rendszer   a futó példány nyelve
      --scan                     a talált alkalmazások listája és a beolvasás ideje
      --selftest [rész]          önteszt (ideiglenes mappában, a saját elrendezésedhez nem nyúl)
      --live-test [hatter|lapozas]  élő próba valódi ablakkal (kb. 15 másodperc, közben ne gépelj)
      --render-preview <mappa>   képek a felületről képernyőfelvétel nélkül
      --touch-probe <mp>         érkezik-e adat a trackpadről
    """)
    exit(0)
case "--toggle", "--show", "--hide", "--settings", "--release", "--quit":
    Remote.send(String(args[0].dropFirst(2)))
    exit(0)
case "--language":
    let code = value(after: "--language") ?? ""
    guard code == "rendszer" || Language.all.contains(where: { $0.code == code }) else { print("ismeretlen nyelv: \(code)"); exit(1) }
    Remote.send("language:" + (code == "rendszer" ? "" : code))
    exit(0)
case "--login":
    var problem: String?
    switch value(after: "--login") {
    case "be": problem = LoginItem.set(true)
    case "ki": problem = LoginItem.set(false)
    default: break
    }
    if let problem { print(problem) }
    print("Indulás bejelentkezéskor: \(LoginItem.stateDescription)")
    exit(problem == nil ? 0 : 1)
case "--scan":
    let t = CACurrentMediaTime()
    let found = AppScanner.scan().sorted(by: AppEntry.byName)
    let ms = (CACurrentMediaTime() - t) * 1000
    for e in found { print("\(e.name)\t\(e.bundleID ?? "-")\t\(e.path)") }
    print(String(format: "%d alkalmazás, %.1f ms", found.count, ms))
    exit(0)
case "--selftest":
    exit(SelfTest.run(value(after: "--selftest")) ? 0 : 1)
case "--render-preview":
    Preview.render(to: URL(fileURLWithPath: value(after: "--render-preview") ?? "."))
    exit(0)
case "--touch-probe":
    let m = TrackpadMonitor.shared
    m.probing = true
    m.onGesture = { print("mozdulat: \($0 == .pinch ? "összecsippentés" : "szétnyitás")") }
    m.start()
    RunLoop.main.run(until: Date().addingTimeInterval(Double(value(after: "--touch-probe") ?? "") ?? 5))
    print("elérhető: \(m.isAvailable), eszköz: \(m.deviceCount), képkocka: \(m.frames), legtöbb ujj: \(m.maxTouches)")
    m.stop()
    exit(0)
case "--live-test":
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("launchpad-elo-\(getpid())")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    setenv("LAUNCHPAD_DATA", tmp.path, 1)
    let d = AppDelegate()
    d.afterLaunch = {
        Task { @MainActor in
            let t = LiveTest(d)
            var ok = true
            switch value(after: "--live-test") {
            case "hatter": await t.showLiveBackdrop()
            case "lapozas": ok = await t.measurePaging()
            default: ok = await t.run()
            }
            try? FileManager.default.removeItem(at: tmp)
            exit(ok ? 0 : 1)
        }
    }
    app.delegate = d
    app.run()
default: break
}

// Nyelvváltáskor a régi példányt megvárjuk; a rendszer listájában a kilépése után is ott maradhat egy pillanatig, ezért alább nem számít.
let previous = value(after: "--after").flatMap { pid_t($0) }
if let previous { Language.waitForExit(of: previous) }

// Egyszerre egy példány fusson: a második csak megnyittatja az elsőt.
if ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] == nil, let id = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { ![getpid(), previous].contains($0.processIdentifier) }) {
    Remote.send("show")
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
