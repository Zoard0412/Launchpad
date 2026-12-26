import AppKit
import Carbon.HIToolbox
import IOKit

/// Globális gyorsbillentyű. Nem kell hozzá engedély, és várakozás közben nem fogyaszt semmit.
final class HotKeyCenter {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var action: (() -> Void)?

    @discardableResult
    func register(_ key: HotKey?) -> Bool {
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        guard let key else { return true }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
                Unmanaged<HotKeyCenter>.fromOpaque(ctx!).takeUnretainedValue().action?()
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x4C50_4144), id: 1)   // 'LPAD'
        return RegisterEventHotKey(key.keyCode, key.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr
    }

    static func describe(_ k: HotKey) -> String {
        var s = ""
        if k.modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if k.modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if k.modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if k.modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + name(Int(k.keyCode))
    }

    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9",
        kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19",
    ]

    private static func name(_ code: Int) -> String {
        let special: [Int: String] = [
            kVK_Space: L("Szóköz"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
            kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        ]
        if let s = functionKeys[code] ?? special[code] { return s }
        guard let src = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var dead: UInt32 = 0, len = 0, chars = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes { b in
            _ = UCKeyTranslate(b.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                               UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
        }
        let s = String(utf16CodeUnits: chars, count: len).uppercased()
        return s.isEmpty ? "#\(code)" : s
    }
}

/// Hüvelykujj + három ujj összecsippentése (megnyitás) vagy szétnyitása (bezárás).
struct PinchRecognizer {
    enum Gesture { case pinch, spread }
    private var count = 0
    private var low: Double = 0, high: Double = 0, start: Double = 0
    private var fired = false

    /// `points`: az érintések helye a trackpaden (0…1), `aspect`: a trackpad szélesség/magasság aránya.
    mutating func feed(_ points: [(x: Double, y: Double)], time: Double, aspect: Double = 1.55) -> Gesture? {
        let n = points.count
        if n < 4 {
            count = n
            if n < 2 { fired = false }
            return nil
        }
        let cx = points.reduce(0) { $0 + $1.x } / Double(n), cy = points.reduce(0) { $0 + $1.y } / Double(n)
        let r = points.reduce(0) { $0 + (pow(($1.x - cx) * aspect, 2) + pow($1.y - cy, 2)).squareRoot() } / Double(n)
        if n != count || time - start > 1.2 {   // új ujj került rá, vagy túl lassú: innen mérünk újra
            count = n
            low = r; high = r; start = time
            return nil
        }
        low = min(low, r)
        high = max(high, r)
        guard !fired else { return nil }
        if r < high * 0.74 && high - r > 0.05 { fired = true; return .pinch }
        if r > low * 1.35 && r - low > 0.05 { fired = true; return .spread }
        return nil
    }
}

/// A trackpad nyers érintései. A rendszer MultitouchSupport keretrendszerét futásidőben töltjük be:
/// ha egy későbbi macOS-ből hiányozna, csak ez a mozdulat nem működik, az app igen.
final class TrackpadMonitor {
    static let shared = TrackpadMonitor()
    private typealias Callback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias Register = @convention(c) (UnsafeMutableRawPointer, Callback) -> Void
    private typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    private typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Int32

    private let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY)
    private var devices: CFArray?
    private var recognizer = PinchRecognizer()
    private let lock = NSLock()
    private var port: IONotificationPortRef?
    private var iterator: io_iterator_t = 0
    private var wake: NSObjectProtocol?
    private var restart: DispatchWorkItem?
    var onGesture: ((PinchRecognizer.Gesture) -> Void)?
    /// Csak a `--touch-probe` méréshez.
    private(set) var frames = 0
    private(set) var maxTouches = 0

    private func symbol<T>(_ name: String, _: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: T.self) } }
    var isAvailable: Bool { lib != nil && dlsym(lib, "MTDeviceCreateList") != nil }
    var isRunning: Bool { devices != nil }
    var deviceCount: Int { devices.map { CFArrayGetCount($0) } ?? 0 }

    // Az érintés-rekord mérete és mezői (bájt): 20 állapot, 32 x, 36 y; összesen 96.
    private static let callback: Callback = { _, data, n, time, _ in
        // Három vagy kevesebb ujjnál (azaz szinte mindig) azonnal visszatérünk.
        let m = TrackpadMonitor.shared
        guard n >= 4 || m.recognizerBusy || m.probing else { return 0 }
        m.frame(data, Int(n), time)
        return 0
    }
    private var recognizerBusy = false
    var probing = false

    private func frame(_ data: UnsafeMutableRawPointer?, _ n: Int, _ time: Double) {
        var pts: [(x: Double, y: Double)] = []
        if let data {
            for i in 0..<n {
                let t = data + i * 96
                let state = t.load(fromByteOffset: 20, as: Int32.self)
                guard state == 3 || state == 4 else { continue }
                pts.append((Double(t.load(fromByteOffset: 32, as: Float.self)), Double(t.load(fromByteOffset: 36, as: Float.self))))
            }
        }
        lock.lock()
        frames += 1
        maxTouches = max(maxTouches, pts.count)
        recognizerBusy = n >= 2
        let g = recognizer.feed(pts, time: time)
        lock.unlock()
        if let g { DispatchQueue.main.async { self.onGesture?(g) } }
    }

    func start() {
        guard devices == nil, let create = symbol("MTDeviceCreateList", CreateList.self),
              let register = symbol("MTRegisterContactFrameCallback", Register.self), let begin = symbol("MTDeviceStart", Start.self),
              let list = create()?.takeRetainedValue() else { return }
        devices = list
        for i in 0..<CFArrayGetCount(list) {
            guard let d = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: d)
            register(dev, Self.callback)
            _ = begin(dev, 0)
        }
        watchDevices()
    }

    func stop() {
        stopDevices()
        restart?.cancel()
        if let w = wake { NSWorkspace.shared.notificationCenter.removeObserver(w); wake = nil }
        if iterator != 0 { IOObjectRelease(iterator); iterator = 0 }
        if let p = port { IONotificationPortDestroy(p); port = nil }
    }

    private func stopDevices() {
        guard let list = devices else { return }
        let unregister = symbol("MTUnregisterContactFrameCallback", Register.self), end = symbol("MTDeviceStop", Stop.self)
        for i in 0..<CFArrayGetCount(list) {
            guard let d = CFArrayGetValueAtIndex(list, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: d)
            unregister?(dev, Self.callback)
            _ = end?(dev)
        }
        devices = nil
    }

    /// Alvás után, illetve új (pl. Bluetoothos) trackpad csatlakozásakor újra fel kell iratkozni.
    private func watchDevices() {
        if wake == nil {
            wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in self?.scheduleRestart()
            }
        }
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        IONotificationPortSetDispatchQueue(p, .main)
        let cb: IOServiceMatchingCallback = { ctx, it in
            while case let s = IOIteratorNext(it), s != 0 { IOObjectRelease(s) }
            Unmanaged<TrackpadMonitor>.fromOpaque(ctx!).takeUnretainedValue().scheduleRestart()
        }
        IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, IOServiceMatching("AppleMultitouchDevice"), cb,
                                         Unmanaged.passUnretained(self).toOpaque(), &iterator)
        while case let s = IOIteratorNext(iterator), s != 0 { IOObjectRelease(s) }   // a már meglévők nem számítanak
    }

    private func scheduleRestart() {
        restart?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.devices != nil else { return }
            self.stopDevices()
            self.start()
        }
        restart = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }
}

/// Aktív sarok. Nem az egér minden mozdulatát figyeljük, hanem egy 2×2 pontos láthatatlan ablakot teszünk a sarokba:
/// az app csak akkor ébred fel, ha a mutató tényleg odaér.
final class HotCornerMonitor {
    private final class Sensor: NSView {
        var fire: (() -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }
        override func mouseEntered(with e: NSEvent) { if NSEvent.pressedMouseButtons == 0 { fire?() } }
    }

    private var panels: [NSPanel] = []
    private var observer: NSObjectProtocol?
    private var corner = HotCorner.none
    var action: (() -> Void)?

    func set(_ c: HotCorner) {
        corner = c
        if observer == nil && c != .none {
            observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
                [weak self] _ in self?.rebuild()
            }
        }
        rebuild()
    }

    private func rebuild() {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        guard corner != .none else { return }
        for s in NSScreen.screens {
            let f = s.frame, k: CGFloat = 2
            let x = corner == .topLeft || corner == .bottomLeft ? f.minX : f.maxX - k
            let y = corner == .bottomLeft || corner == .bottomRight ? f.minY : f.maxY - k
            let p = NSPanel(contentRect: NSRect(x: x, y: y, width: k, height: k), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isReleasedWhenClosed = false
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false
            p.hasShadow = false
            p.hidesOnDeactivate = false
            p.backgroundColor = NSColor.black.withAlphaComponent(0.01)
            let v = Sensor(frame: NSRect(x: 0, y: 0, width: k, height: k))
            v.fire = { [weak self] in self?.action?() }
            p.contentView = v
            p.orderFrontRegardless()
            panels.append(p)
        }
    }
}
