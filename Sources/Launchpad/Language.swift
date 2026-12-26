import AppKit

/// Honosított felirat. A kulcs maga a magyar szöveg, a többi nyelv a Resources/<nyelv>.lproj/Localizable.strings fájlokban van.
func L(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: nil, table: nil) }
func L(_ key: String, _ value: String) -> String { L(key).replacingOccurrences(of: "%@", with: value) }

/// Az app nyelve. Alapból a rendszeré; a saját választás a macOS szokásos, alkalmazásonkénti nyelvbeállításába kerül
/// (ugyanoda, ahová a Rendszerbeállítások › Nyelv és régió is írja), és újraindítás után érvényes.
enum Language {
    /// Új nyelvhez egy új .lproj mappa és egy sor itt kell (meg az Info.plist nyelvlistája).
    static let all: [(code: String, name: String)] = [
        ("hu", "Magyar"), ("en", "English"), ("de", "Deutsch"), ("fr", "Français"), ("es", "Español"),
    ]

    /// Üres, ha a rendszer nyelvét követi.
    static var chosen: String {
        let own = UserDefaults.standard.persistentDomain(forName: ownBundleID)?["AppleLanguages"] as? [String]
        return own.map(match) ?? ""
    }

    /// A kért nyelvek közül az első, amit tudunk; ha egyiket sem, akkor angol.
    static func match(_ wanted: [String]) -> String {
        for w in wanted {
            let base = w.split(separator: "-").first.map { $0.lowercased() } ?? ""
            if all.contains(where: { $0.code == base }) { return base }
        }
        return "en"
    }

    static func choose(_ code: String) {
        guard code != chosen, ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] == nil else { return }
        if code.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([code], forKey: "AppleLanguages") }
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        relaunch()
    }

    /// Az új példány megvárja, amíg ez kilép, majd visszanyitja a beállításokat.
    private static func relaunch() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        c.arguments = ["--after", String(getpid()), "--open-settings"]
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, error in
            DispatchQueue.main.async {
                if let error { NSAlert(error: error).runModal() } else { NSApp.terminate(nil) }
            }
        }
    }

    static func waitForExit(of pid: pid_t) {
        let end = Date().addingTimeInterval(5)
        while kill(pid, 0) == 0 && Date() < end { usleep(20_000) }
    }
}
