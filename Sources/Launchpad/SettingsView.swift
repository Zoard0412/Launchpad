import Carbon.HIToolbox
import SwiftUI

struct SettingsView: View {
    @ObservedObject var prefs = Prefs.shared
    let library: AppLibrary
    @State private var language = Language.chosen
    @State private var loginItem = LoginItem.isOn
    @State private var loginError: String?
    @State private var hidden: [AppEntry] = []
    @State private var preset: AppLibrary.Preset?

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { language }, set: { language = $0; Language.choose($0) })) {
                    Text("A rendszer nyelve").tag("")
                    Divider()
                    ForEach(Language.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                } label: {
                    Text("Nyelv")
                    Text("Váltáskor a Launchpad egy pillanatra újraindul.")
                }
            }
            Section("Megjelenés") {
                Stepper("Oszlopok: \(prefs.columns)", value: $prefs.columns, in: 4...12)
                Stepper("Sorok: \(prefs.rows)", value: $prefs.rows, in: 3...9)
                Slider(value: $prefs.iconScale, in: 0.6...1.3) { Text("Ikonméret") } minimumValueLabel: {
                    Image(systemName: "app").imageScale(.small)
                } maximumValueLabel: {
                    Image(systemName: "app").imageScale(.large)
                }
                Picker("Háttér", selection: $prefs.background) {
                    Text("Elmosott háttérkép").tag(BackgroundStyle.wallpaper)
                    Text("Elmosott képernyőtartalom").tag(BackgroundStyle.live)
                }
                Toggle("Menüsor elrejtése, amíg nyitva van", isOn: $prefs.hideMenuBar)
            }
            Section("Megnyitás") {
                LabeledContent("Gyorsbillentyű") { HotKeyField(key: $prefs.hotKey) }
                Picker("Aktív sarok", selection: $prefs.corner) {
                    ForEach(HotCorner.allCases) { Text($0.title).tag($0) }
                }
                Toggle(isOn: $prefs.pinch) {
                    Text("Összecsippentés hüvelykujjal és három ujjal")
                    Text("Előtte kapcsold ki a macOS saját mozdulatát, különben mindkettő megnyílik: Trackpad › További mozdulatok.")
                }
                if prefs.pinch {
                    Button("Trackpad beállításainak megnyitása…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!)
                    }
                }
                Toggle(isOn: Binding(get: { loginItem }, set: setLoginItem)) {
                    Text("Indítás bejelentkezéskor")
                    Text(loginError ?? L("Így a gyorsbillentyű újraindítás után is rögtön működik."))
                        .foregroundStyle(loginError == nil ? Color.secondary : Color.red)
                }
            }
            Section {
                HStack {
                    if OldLaunchpad.databasePath != nil { Button("Régi Launchpad szerint…") { preset = .old } }
                    Button("Gyári sorrend…") { preset = .standard }
                    Button("Betűrend…") { preset = .alphabetical }
                }
            } header: {
                Text("Elrendezés visszaállítása")
            } footer: {
                Text("A mostani oldalak és mappák helyére az új elrendezés kerül.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !hidden.isEmpty {
                Section("Rejtett alkalmazások") {
                    ForEach(hidden, id: \.path) { e in
                        LabeledContent(e.name) {
                            Button("Megjelenítés") {
                                library.setHidden(e.path, false)
                                reload()
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 420, idealHeight: 650)
        .onAppear(perform: reload)
        .alert("Lecseréled a mostani elrendezést?", isPresented: Binding(get: { preset != nil }, set: { if !$0 { preset = nil } })) {
            Button("Lecserélem", role: .destructive) { if let p = preset { library.reset(to: p) }; preset = nil }
            Button("Mégsem", role: .cancel) { preset = nil }
        } message: {
            Text("A saját mappáid és az ikonok mostani sorrendje elvész.")
        }
    }

    private func reload() {
        hidden = library.layout.hidden.compactMap { library.entries[$0.path] }.sorted(by: AppEntry.byName)
        loginItem = LoginItem.isOn
    }

    private func setLoginItem(_ on: Bool) {
        loginError = LoginItem.set(on)
        loginItem = LoginItem.isOn
    }
}

/// Kattintás után a következő lenyomott billentyűt jegyzi meg.
struct HotKeyField: View {
    @Binding var key: HotKey?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(recording ? L("Nyomd le a billentyűt…") : (key.map(HotKeyCenter.describe) ?? L("Nincs"))) {
                recording ? stop() : start()
            }
            if key != nil && !recording {
                Button { key = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Gyorsbillentyű törlése")
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        NotificationCenter.default.post(name: .hotKeyRecording, object: true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let code = Int(e.keyCode)
            if code == kVK_Escape { stop(); return nil }
            var m: UInt32 = 0
            if e.modifierFlags.contains(.command) { m |= UInt32(cmdKey) }
            if e.modifierFlags.contains(.option) { m |= UInt32(optionKey) }
            if e.modifierFlags.contains(.control) { m |= UInt32(controlKey) }
            if e.modifierFlags.contains(.shift) { m |= UInt32(shiftKey) }
            // Sima betű magában nem lehet gyorsbillentyű, mert akkor gépelni sem lehetne vele.
            guard HotKeyCenter.functionKeys[code] != nil || m & ~UInt32(shiftKey) != 0 else { NSSound.beep(); return nil }
            key = HotKey(keyCode: UInt32(code), modifiers: m)
            stop()
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard recording else { return }
        recording = false
        NotificationCenter.default.post(name: .hotKeyRecording, object: false)
    }
}

extension Notification.Name { static let hotKeyRecording = Notification.Name("LaunchpadHotKeyRecording") }
