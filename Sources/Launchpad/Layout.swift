import Foundation

/// Egy telepített alkalmazás, ahogy a lemezen találtuk.
struct AppEntry: Hashable {
    var path: String
    var bundleID: String?
    var name: String          // honosított név ("Számológép")
    var fileName: String      // a csomag neve ("Calculator")
    var modified: Date

    var ref: AppRef { AppRef(path: path, bundleID: bundleID) }
    var isSystem: Bool { path.hasPrefix("/System/") || (bundleID == "com.apple.Safari") }
    var isApple: Bool { path.hasPrefix("/System/") || (bundleID?.hasPrefix("com.apple.") ?? false) }
    var isUtility: Bool { path.contains("/Utilities/") }
}

struct AppRef: Codable, Hashable {
    var path: String
    var bundleID: String?
}

struct AppFolder: Codable, Hashable {
    var id: String
    var name: String
    var apps: [AppRef]
}

enum Item: Codable, Hashable {
    case app(AppRef)
    case folder(AppFolder)

    var key: String {
        switch self {
        case .app(let a): return a.path
        case .folder(let f): return "folder:" + f.id
        }
    }
    var isFolder: Bool { if case .folder = self { return true }; return false }
    var folder: AppFolder? { if case .folder(let f) = self { return f }; return nil }
    var apps: [AppRef] {
        switch self {
        case .app(let a): return [a]
        case .folder(let f): return f.apps
        }
    }
}

/// Az oldalak tartalma. Csak értékműveletek vannak benne, így önmagában tesztelhető.
struct Layout: Codable, Equatable {
    /// Egy eltűnt app utolsó helye.
    struct Ghost: Codable, Equatable {
        var app: AppRef
        var page: Int
        var index: Int
        var folder: String?
        var since: Date
    }

    var pages: [[Item]] = []
    var hidden: [AppRef] = []
    var ghosts: [Ghost] = []
    /// Frissen telepített, innen még el nem indított appok (kék pont a nevük előtt).
    var fresh: [String] = []

    init(pages: [[Item]] = [], hidden: [AppRef] = []) {
        self.pages = pages
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pages = try c.decode([[Item]].self, forKey: .pages)
        hidden = try c.decodeIfPresent([AppRef].self, forKey: .hidden) ?? []
        ghosts = try c.decodeIfPresent([Ghost].self, forKey: .ghosts) ?? []
        fresh = try c.decodeIfPresent([String].self, forKey: .fresh) ?? []
    }

    var allApps: [AppRef] { pages.flatMap { $0 }.flatMap { $0.apps } }

    func position(of key: String) -> (page: Int, index: Int)? {
        for (p, items) in pages.enumerated() {
            if let i = items.firstIndex(where: { $0.key == key }) { return (p, i) }
        }
        return nil
    }

    func item(_ key: String) -> Item? {
        guard let pos = position(of: key) else { return nil }
        return pages[pos.page][pos.index]
    }

    func folder(_ id: String) -> AppFolder? { item("folder:" + id)?.folder }

    /// Megjelenítéshez: a túltelt oldalakról a maradék a következő oldal elejére kerül, az üres oldalak eltűnnek.
    func normalized(capacity: Int, keepEmptyPages: Bool = false) -> Layout {
        var out = self
        var result: [[Item]] = []
        var carry: [Item] = []
        for page in pages {
            let all = carry + page
            if all.isEmpty && !keepEmptyPages { continue }
            result.append(Array(all.prefix(capacity)))
            carry = Array(all.dropFirst(capacity))
        }
        while !carry.isEmpty {
            result.append(Array(carry.prefix(capacity)))
            carry = Array(carry.dropFirst(capacity))
        }
        if result.isEmpty { result = [[]] }
        out.pages = result
        return out
    }

    /// Az üres mappák törlése, az egyelemű mappák helyett maga az app (ahogy a régi Launchpad csinálta).
    mutating func dissolveSmallFolders() {
        for p in pages.indices {
            pages[p] = pages[p].compactMap { item in
                guard case .folder(let f) = item else { return item }
                if f.apps.isEmpty { return nil }
                if f.apps.count == 1 { return .app(f.apps[0]) }
                return item
            }
        }
    }

    mutating func remove(_ key: String) {
        for p in pages.indices { pages[p].removeAll { $0.key == key } }
    }

    mutating func insert(_ item: Item, page: Int, index: Int) {
        while pages.count <= page { pages.append([]) }
        pages[page].insert(item, at: min(max(0, index), pages[page].count))
    }

    mutating func removeApp(_ path: String, fromFolder id: String) {
        update(folder: id) { $0.apps.removeAll { $0.path == path } }
    }

    mutating func addApp(_ app: AppRef, toFolder id: String, index: Int? = nil) {
        update(folder: id) { f in
            f.apps.removeAll { $0.path == app.path }
            f.apps.insert(app, at: min(index ?? f.apps.count, f.apps.count))
        }
    }

    mutating func rename(folder id: String, to name: String) {
        update(folder: id) { $0.name = name }
    }

    /// `dragged` appot a `target` appra ejtve új mappa keletkezik a cél helyén.
    mutating func makeFolder(target: String, dragged: AppRef, name: String, id: String = UUID().uuidString) {
        remove(dragged.path)
        guard let pos = position(of: target), case .app(let base) = pages[pos.page][pos.index] else { return }
        pages[pos.page][pos.index] = .folder(AppFolder(id: id, name: name, apps: [base, dragged]))
    }

    private mutating func update(folder id: String, _ body: (inout AppFolder) -> Void) {
        for p in pages.indices {
            for i in pages[p].indices {
                if case .folder(var f) = pages[p][i], f.id == id {
                    body(&f)
                    pages[p][i] = .folder(f)
                    return
                }
            }
        }
    }

    /// Összeveti a mentett elrendezést a telepített appokkal. Az eltűnt app helyét megjegyezzük, így egy frissítés
    /// vagy újratelepítés után (azonos útvonal vagy bundle ID) ugyanoda kerül vissza; a tényleg újak a végére.
    mutating func reconcile(installed: [AppEntry], capacity: Int, markNew: Bool = false, now: Date = Date()) {
        let byPath = Dictionary(installed.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let known = Set((allApps + hidden).map(\.path))
        // Csak olyan app vehet át egy eltűnt helyet, ami még nincs az elrendezésben.
        var newByID: [String: [AppEntry]] = [:]
        for e in installed where !known.contains(e.path) {
            if let id = e.bundleID { newByID[id, default: []].append(e) }
        }
        var seen = Set<String>()
        func resolve(_ ref: AppRef) -> AppRef? {
            if let e = byPath[ref.path] {
                return seen.insert(e.path).inserted ? e.ref : nil
            }
            if let id = ref.bundleID, let e = newByID[id]?.first(where: { !seen.contains($0.path) }) {
                seen.insert(e.path)
                return e.ref
            }
            return nil
        }
        var lost: [Ghost] = []
        hidden = hidden.compactMap(resolve)
        for p in pages.indices {
            var kept: [Item] = []
            for (i, item) in pages[p].enumerated() {
                switch item {
                case .app(let a):
                    if let r = resolve(a) { kept.append(.app(r)) }
                    else if byPath[a.path] == nil { lost.append(Ghost(app: a, page: p, index: i, folder: nil, since: now)) }
                case .folder(var f):
                    var apps: [AppRef] = []
                    for (j, a) in f.apps.enumerated() {
                        if let r = resolve(a) { apps.append(r) }
                        else if byPath[a.path] == nil { lost.append(Ghost(app: a, page: p, index: j, folder: f.id, since: now)) }
                    }
                    f.apps = apps
                    if !apps.isEmpty { kept.append(.folder(f)) }
                }
            }
            pages[p] = kept
        }
        var waiting = ghosts.filter { now.timeIntervalSince($0.since) < 60 * 86400 }
        // Régebbi helyek visszaadása, index szerint növekvő sorrendben.
        for g in waiting.sorted(by: { ($0.page, $0.index) < ($1.page, $1.index) }) {
            guard let r = resolve(g.app) else { continue }
            waiting.removeAll { $0 == g }
            if let id = g.folder, folder(id) != nil {
                addApp(r, toFolder: id, index: g.index)
            } else {
                insert(.app(r), page: min(g.page, pages.count), index: g.folder == nil ? g.index : Int.max)
            }
        }
        ghosts = waiting.filter { g in !lost.contains { $0.app.path == g.app.path } } + lost
        pages.removeAll { $0.isEmpty }
        let added = installed.filter { !seen.contains($0.path) }.sorted(by: AppEntry.byName)
        fresh = fresh.filter { byPath[$0] != nil }
        if markNew { fresh += added.map(\.path) }
        for e in added {
            if pages.isEmpty || pages[pages.count - 1].count >= capacity { pages.append([]) }
            pages[pages.count - 1].append(.app(e.ref))
        }
        if pages.isEmpty { pages = [[]] }
    }

    /// A gyári elrendezés: Apple-appok elöl, a segédprogramok az „Egyéb” mappában, utána a többi.
    static func standard(installed: [AppEntry], capacity: Int) -> Layout {
        let utilities = installed.filter { $0.isApple && $0.isUtility }.sorted(by: AppEntry.byName)
        let apple = installed.filter { $0.isApple && !$0.isUtility }.sorted(by: AppEntry.byName)
        let others = installed.filter { !$0.isApple }.sorted(by: AppEntry.byName)
        let order = ["com.apple.AppStore", "com.apple.Safari", "com.apple.mail", "com.apple.AddressBook", "com.apple.iCal",
                     "com.apple.reminders", "com.apple.Notes", "com.apple.FaceTime", "com.apple.MobileSMS", "com.apple.Maps",
                     "com.apple.findmy", "com.apple.PhotoBooth", "com.apple.Photos", "com.apple.Music", "com.apple.podcasts",
                     "com.apple.TV", "com.apple.VoiceMemos", "com.apple.weather", "com.apple.stocks", "com.apple.iBooksX",
                     "com.apple.clock", "com.apple.calculator", "com.apple.freeform", "com.apple.Home", "com.apple.systempreferences"]
        var first: [Item] = order.compactMap { id in apple.first { $0.bundleID == id } }.map { .app($0.ref) }
        first += apple.filter { !order.contains($0.bundleID ?? "") }.map { .app($0.ref) }
        if utilities.count > 1 {
            first.append(.folder(AppFolder(id: "egyeb", name: L("Egyéb"), apps: utilities.map(\.ref))))
        } else {
            first += utilities.map { .app($0.ref) }
        }
        var layout = Layout(pages: [first])
        if !others.isEmpty { layout.pages.append(others.map { .app($0.ref) }) }
        return layout.normalized(capacity: capacity)
    }

    static func alphabetical(installed: [AppEntry], capacity: Int) -> Layout {
        Layout(pages: [installed.sorted(by: AppEntry.byName).map { .app($0.ref) }]).normalized(capacity: capacity)
    }
}

extension AppEntry {
    static func byName(_ a: AppEntry, _ b: AppEntry) -> Bool {
        let r = a.name.localizedStandardCompare(b.name)
        return r == .orderedSame ? a.path < b.path : r == .orderedAscending
    }
}

/// Keresés: ékezet- és kisbetű-független; a szó eleji találat előrébb kerül.
enum Search {
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "hu_HU"))
    }

    static func score(_ query: String, _ entry: AppEntry) -> Int? {
        let q = fold(query).trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return nil }
        var best: Int?
        func consider(_ v: Int) { best = min(best ?? v, v) }
        for (penalty, raw) in [(0, entry.name), (1, entry.fileName)] {
            let n = fold(raw)
            if n == q { consider(0 + penalty) }
            if n.hasPrefix(q) { consider(2 + penalty) }
            let words = n.split { !$0.isLetter && !$0.isNumber }
            if words.contains(where: { $0.hasPrefix(q) }) { consider(4 + penalty) }
            if q.count > 1, String(words.compactMap(\.first)).hasPrefix(q) { consider(6 + penalty) }
            if n.contains(q) { consider(8 + penalty) }
            if q.count > 1, n.replacingOccurrences(of: " ", with: "").contains(q.replacingOccurrences(of: " ", with: "")) {
                consider(10 + penalty)
            }
        }
        return best
    }

    static func run(_ query: String, in entries: [AppEntry]) -> [AppEntry] {
        entries.compactMap { e in score(query, e).map { (e, $0) } }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : AppEntry.byName($0.0, $1.0) }
            .map(\.0)
    }
}
