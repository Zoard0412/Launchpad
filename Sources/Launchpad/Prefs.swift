import AppKit
import Carbon.HIToolbox

struct HotKey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon-módosítók
    /// ⌃⌥⌘L. Magában álló F-billentyű azért nem alapértelmezett, mert azt minden más app (REAPER, grandMA3, VS Code…) elől elvennénk.
    static let standard = HotKey(keyCode: UInt32(kVK_ANSI_L), modifiers: UInt32(controlKey | optionKey | cmdKey))
}

enum BackgroundStyle: String, CaseIterable, Identifiable {
    case wallpaper, live
    var id: String { rawValue }
}

enum HotCorner: String, CaseIterable, Identifiable {
    case none, topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return L("Kikapcsolva")
        case .topLeft: return L("Bal felső")
        case .topRight: return L("Jobb felső")
        case .bottomLeft: return L("Bal alsó")
        case .bottomRight: return L("Jobb alsó")
        }
    }
}

final class Prefs: ObservableObject {
    // Tesztfutásnál (LAUNCHPAD_DATA) csak a memóriában él, hogy a saját beállításaid érintetlenek maradjanak.
    static let shared = Prefs(store: ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] != nil ? nil : .standard)
    static let changed = Notification.Name("LaunchpadPrefsChanged")
    private let store: UserDefaults?

    @Published var columns: Int { didSet { put("columns", columns) } }
    @Published var rows: Int { didSet { put("rows", rows) } }
    @Published var iconScale: Double { didSet { put("iconScale", iconScale) } }
    @Published var background: BackgroundStyle { didSet { put("background", background.rawValue) } }
    @Published var hideMenuBar: Bool { didSet { put("hideMenuBar", hideMenuBar) } }
    @Published var pinch: Bool { didSet { put("pinch", pinch) } }
    @Published var corner: HotCorner { didSet { put("corner", corner.rawValue) } }
    @Published var hotKey: HotKey? { didSet { put("hotKey", hotKey.flatMap { try? JSONEncoder().encode($0) } ?? Data()) } }

    init(store: UserDefaults?) {
        self.store = store
        func read(_ k: String) -> Any? { store?.object(forKey: k) }
        columns = min(max(read("columns") as? Int ?? 7, 4), 12)
        rows = min(max(read("rows") as? Int ?? 5, 3), 9)
        iconScale = min(max(read("iconScale") as? Double ?? 1, 0.6), 1.3)
        background = (read("background") as? String).flatMap(BackgroundStyle.init) ?? .wallpaper
        hideMenuBar = read("hideMenuBar") as? Bool ?? true
        pinch = read("pinch") as? Bool ?? false
        corner = (read("corner") as? String).flatMap(HotCorner.init) ?? .none
        // Üres adat = kikapcsolva. Közvetlenül a tárolóba kerül, mert ez a mező lehet üres (nil), és a sima értékadás itt már
        // módosításnak számítana: minden induláskor visszaírná magát a beállításfájlba.
        let saved = read("hotKey") as? Data
        _hotKey = Published(initialValue: saved.map { try? JSONDecoder().decode(HotKey.self, from: $0) } ?? .standard)
    }

    private func put(_ key: String, _ value: Any) {
        store?.set(value, forKey: key)
        NotificationCenter.default.post(name: Self.changed, object: key)
    }
}
