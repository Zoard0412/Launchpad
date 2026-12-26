import AppKit
import CoreServices
import SQLite3

/// Az alkalmazásmappák bejárása.
enum AppScanner {
    static let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]

    static func scan(roots: [String] = roots) -> [AppEntry] {
        var out: [AppEntry] = []
        var seen = Set<String>()
        for r in roots { walk(URL(fileURLWithPath: r, isDirectory: true), depth: 0, &out, &seen) }
        return out
    }

    private static func walk(_ dir: URL, depth: Int, _ out: inout [AppEntry], _ seen: inout Set<String>) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys,
                                                                       options: [.skipsHiddenFiles]) else { return }
        for url in items {
            if url.pathExtension.lowercased() == "app" {
                // Szimbolikus link célja és az app maga ne szerepeljen kétszer.
                let real = url.resolvingSymlinksInPath().path
                guard seen.insert(real).inserted, let e = entry(url) else { continue }
                out.append(e)
            } else if depth < 2, url.pathExtension.isEmpty || url.pathExtension == "localized",
                      (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                walk(url, depth: depth + 1, &out, &seen)
            }
        }
    }

    static func entry(_ url: URL) -> AppEntry? {
        let path = url.path
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        // Info.plist nélkül vagy még másolás alatt áll, vagy iPhone/iPad-app (azoknál a Wrapper mappában van a lényeg).
        if info == nil && !FileManager.default.fileExists(atPath: path + "/Wrapper") { return nil }
        let id = info?["CFBundleIdentifier"] as? String ?? Bundle(url: url)?.bundleIdentifier
        if id == ownBundleID { return nil }
        let file = url.deletingPathExtension().lastPathComponent
        var name = FileManager.default.displayName(atPath: path)
        if name.lowercased().hasSuffix(".app") { name = String(name.dropLast(4)) }
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return AppEntry(path: path, bundleID: id, name: name.isEmpty ? file : name, fileName: file, modified: mod)
    }
}

let ownBundleID = "hu.szotyi.launchpad"

/// A macOS régi (a 26-os rendszerrel megszűnt) Launchpadjének adatbázisa. Csak olvassuk, sosem írjuk.
enum OldLaunchpad {
    static var databasePath: String? {
        var buf = [CChar](repeating: 0, count: 1024)
        guard confstr(_CS_DARWIN_USER_DIR, &buf, buf.count) > 0 else { return nil }
        let p = String(cString: buf) + "com.apple.dock.launchpad/db/db"
        return FileManager.default.isReadableFile(atPath: p) ? p : nil
    }

    static func load(path: String, installed: [AppEntry], capacity: Int) -> Layout? {
        var db: OpaquePointer?
        let uri = "file:" + (path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path) + "?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db); return nil
        }
        defer { sqlite3_close(db) }

        struct Row { var id: Int; var type: Int; var parent: Int; var uuid: String; var title: String?; var bundle: String? }
        var rows: [Row] = []
        var st: OpaquePointer?
        let sql = """
            SELECT i.rowid, i.type, i.parent_id, i.uuid, g.title, a.bundleid FROM items i
            LEFT JOIN groups g ON g.item_id = i.rowid LEFT JOIN apps a ON a.item_id = i.rowid
            ORDER BY i.parent_id, i.ordering
            """
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(st) }
        func text(_ c: Int32) -> String? { sqlite3_column_text(st, c).map { String(cString: $0) } }
        while sqlite3_step(st) == SQLITE_ROW {
            rows.append(Row(id: Int(sqlite3_column_int64(st, 0)), type: Int(sqlite3_column_int(st, 1)),
                            parent: Int(sqlite3_column_int64(st, 2)), uuid: text(3) ?? "", title: text(4), bundle: text(5)))
        }
        // Típusok: 1 gyökér, 2 mappa, 3 oldal, 4 app.
        guard let root = rows.first(where: { $0.type == 1 && $0.uuid == "ROOTPAGE" }) else { return nil }
        let children = Dictionary(grouping: rows, by: \.parent)
        var byID: [String: [AppEntry]] = [:]
        for e in installed { if let id = e.bundleID { byID[id, default: []].append(e) } }
        func take(_ r: Row) -> AppRef? {
            guard let id = r.bundle, var list = byID[id], !list.isEmpty else { return nil }
            let e = list.removeFirst()
            byID[id] = list
            return e.ref
        }
        var layout = Layout()
        for page in children[root.id] ?? [] where page.type == 3 && !page.uuid.hasPrefix("HOLDINGPAGE") {
            var items: [Item] = []
            for r in children[page.id] ?? [] {
                if r.type == 4 {
                    if let a = take(r) { items.append(.app(a)) }
                } else if r.type == 2 {
                    let apps = (children[r.id] ?? []).filter { $0.type == 3 }.flatMap { children[$0.id] ?? [] }.compactMap(take)
                    if apps.count == 1 { items.append(.app(apps[0])) }
                    if apps.count > 1 { items.append(.folder(AppFolder(id: r.uuid, name: r.title ?? L("Mappa"), apps: apps))) }
                }
            }
            if !items.isEmpty { layout.pages.append(items) }
        }
        guard !layout.pages.isEmpty else { return nil }
        layout.reconcile(installed: installed, capacity: capacity)
        return layout
    }
}

/// Az új mappa neve: ha mindkét app ugyanabba a kategóriába esik, azé, különben „Névtelen mappa”.
enum FolderNaming {
    static let categories: [String: String] = [
        "business": "Üzlet", "developer-tools": "Fejlesztői eszközök", "education": "Oktatás", "entertainment": "Szórakozás",
        "finance": "Pénzügyek", "games": "Játékok", "graphics-design": "Grafika és dizájn", "healthcare-fitness": "Egészség és fitnesz",
        "lifestyle": "Életmód", "medical": "Orvosi", "music": "Zene", "news": "Hírek", "photography": "Fotózás",
        "productivity": "Hatékonyság", "reference": "Referencia", "social-networking": "Közösségi hálók", "sports": "Sport",
        "travel": "Utazás", "utilities": "Segédprogramok", "video": "Videó", "weather": "Időjárás",
    ]

    static func category(_ path: String) -> String? {
        let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist")
        guard let raw = info?["LSApplicationCategoryType"] as? String else { return nil }
        let id = raw.replacingOccurrences(of: "public.app-category.", with: "")
        return (categories[id] ?? (id.hasSuffix("-games") ? "Játékok" : nil)).map { L($0) }
    }

    static func name(target: String, dragged: String) -> String {
        category(target) ?? category(dragged) ?? L("Névtelen mappa")
    }
}

/// Az appok listája és az elrendezés együtt; ez ír a lemezre.
final class AppLibrary {
    private(set) var entries: [String: AppEntry] = [:]
    private(set) var layout = Layout()
    var onChange: (() -> Void)?
    private let file: URL
    private var stream: FSEventStreamRef?
    private var lastScan = Date.distantPast
    private var touched = Set<String>()
    private var settle: DispatchWorkItem?
    private var firstEvent: Date?
    private(set) var loaded = false

    var capacity: Int { Prefs.shared.columns * Prefs.shared.rows }
    var sortedEntries: [AppEntry] { entries.values.sorted(by: AppEntry.byName) }
    var visibleEntries: [AppEntry] {
        let hidden = Set(layout.hidden.map(\.path))
        return entries.values.filter { !hidden.contains($0.path) }
    }

    private let roots: [String]

    init(directory: URL, roots: [String] = AppScanner.roots) {
        self.roots = roots
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        file = directory.appendingPathComponent("layout.json")
    }

    static var defaultDirectory: URL {
        if let p = ProcessInfo.processInfo.environment["LAUNCHPAD_DATA"] { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Launchpad")
    }

    func loadNow() {
        lastScan = Date()
        apply(AppScanner.scan(roots: roots), changed: [])
    }

    /// Háttérszálas újraolvasás. `changed`: a módosult app-csomagok, ezek ikonját is újra kell rajzolni.
    func rescan(changed: Set<String> = [], qos: DispatchQoS.QoSClass = .utility) {
        lastScan = Date()
        DispatchQueue.global(qos: qos).async { [weak self, roots] in
            let found = AppScanner.scan(roots: roots)
            DispatchQueue.main.async { self?.apply(found, changed: changed) }
        }
    }

    /// Biztonsági háló megnyitáskor: ha rég néztünk rá a mappákra, a háttérben ellenőrizzük.
    func rescanIfStale() {
        if Date().timeIntervalSince(lastScan) > 300 { rescan(qos: .userInitiated) }
    }

    func apply(_ found: [AppEntry], changed: Set<String> = []) {
        let map = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        if loaded && map == entries && changed.isEmpty { return }
        entries = map
        IconCache.shared.setEntries(found, changed: changed)
        var next: Layout
        if loaded {
            next = layout
            next.reconcile(installed: found, capacity: capacity, markNew: true)
        } else if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Layout.self, from: data) {
            next = saved
            next.reconcile(installed: found, capacity: capacity, markNew: true)
        } else {
            // Olvashatatlan mentést nem írunk felül nyom nélkül.
            if FileManager.default.fileExists(atPath: file.path) {
                let bad = file.deletingLastPathComponent().appendingPathComponent("layout-hibas.json")
                try? FileManager.default.removeItem(at: bad)
                try? FileManager.default.moveItem(at: file, to: bad)
            }
            next = OldLaunchpad.databasePath.flatMap { OldLaunchpad.load(path: $0, installed: found, capacity: capacity) }
                ?? Layout.standard(installed: found, capacity: capacity)
        }
        let first = !loaded
        loaded = true
        if first || next != layout { set(next) } else { onChange?() }
    }

    /// Elindításkor lekerül a kék „új” pont.
    func markOpened(_ paths: [String]) {
        guard layout.fresh.contains(where: paths.contains) else { return }
        var l = layout
        l.fresh.removeAll(where: paths.contains)
        set(l)
    }

    func set(_ new: Layout) {
        layout = new
        save()
        onChange?()
    }

    private func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try enc.encode(layout).write(to: file, options: .atomic) }
        catch { NSLog("Az elrendezés mentése nem sikerült: \(error)") }
    }

    func setHidden(_ path: String, _ hide: Bool) {
        guard let e = entries[path] else { return }
        var l = layout
        if hide {
            l.remove(path)
            for f in l.pages.flatMap({ $0 }).compactMap(\.folder) { l.removeApp(path, fromFolder: f.id) }
            l.dissolveSmallFolders()
            l.hidden.append(e.ref)
        } else {
            l.hidden.removeAll { $0.path == path }
            l.reconcile(installed: Array(entries.values), capacity: capacity)
        }
        set(l)
    }

    enum Preset { case old, standard, alphabetical }
    func reset(to preset: Preset) {
        let all = visibleEntries
        var l: Layout?
        switch preset {
        case .old: l = OldLaunchpad.databasePath.flatMap { OldLaunchpad.load(path: $0, installed: all, capacity: capacity) }
        case .standard: l = .standard(installed: all, capacity: capacity)
        case .alphabetical: l = .alphabetical(installed: all, capacity: capacity)
        }
        guard var new = l else { return }
        new.hidden = layout.hidden
        set(new)
    }

    // MARK: Mappafigyelés

    /// Nem kérdezgetjük a lemezt: a rendszer (FSEvents) szól, ha valamelyik Alkalmazások mappa változik.
    /// A /System/Applications írásvédett rendszerkötet, az csak újraindítással járó frissítéskor változhat.
    func startWatching() {
        let folders = roots.filter { !$0.hasPrefix("/System/") }
        guard stream == nil, !folders.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            var all: [(String, Bool)] = []
            for i in 0..<count where i < list.count {
                all.append((list[i], flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0))
            }
            Unmanaged<AppLibrary>.fromOpaque(info!).takeUnretainedValue().filesChanged(all)
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    /// Mi számít: új/eltűnt app a mappában, vagy egy csomag Info.plist-je és ikonja. A csomagok mélyén zajló írás nem érdekes.
    static func relevance(_ path: String) -> (scan: Bool, app: String?) {
        guard let r = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) else {
            return (true, nil)
        }
        let app = String(path[..<r.lowerBound]) + ".app"
        let rest = String(path[r.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return ["", "Contents", "Contents/Resources"].contains(rest) ? (true, app) : (false, nil)
    }

    private func filesChanged(_ events: [(path: String, deep: Bool)]) {
        var relevant = false
        for e in events {
            let r = Self.relevance(e.path)
            if r.scan || e.deep { relevant = true }
            if let a = r.app { touched.insert(a) }
        }
        guard relevant else { return }
        // Másolás közben sorra jönnek az értesítések: megvárjuk, míg elcsendesedik, de legfeljebb 5 másodpercig.
        let start = firstEvent ?? Date()
        firstEvent = start
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let t = self.touched
            self.touched = []
            self.firstEvent = nil
            self.rescan(changed: t)
        }
        settle = work
        let wait = Date().timeIntervalSince(start) > 5 ? 0 : 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    deinit {
        if let s = stream { FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }
}
