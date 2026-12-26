import AppKit

/// A felső keresőmező: áttetsző, lekerekített, mint a régi Launchpadben.
final class SearchBox: NSView {
    let field = NSTextField()
    private let glass = NSImageView()
    private let clear = NSButton()
    var onClear: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = CGColor(gray: 1, alpha: 0.13)
        layer?.borderColor = CGColor(gray: 1, alpha: 0.28)
        layer?.borderWidth = 1

        glass.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        glass.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        addSubview(glass)

        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.textColor = .white
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.placeholderAttributedString = NSAttributedString(string: L("Keresés"), attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.55), .font: NSFont.systemFont(ofSize: 14),
        ])
        field.setAccessibilityLabel(L("Alkalmazás keresése"))
        addSubview(field)

        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("Keresés törlése"))
        clear.isBordered = false
        clear.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        clear.target = self
        clear.action = #selector(clearPressed)
        clear.isHidden = true
        clear.refusesFirstResponder = true
        addSubview(clear)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func clearPressed() { onClear?() }
    func updateClear() { clear.isHidden = field.stringValue.isEmpty }

    override func layout() {
        super.layout()
        let h = bounds.height
        glass.frame = NSRect(x: 8, y: (h - 16) / 2, width: 18, height: 16)
        field.frame = NSRect(x: 30, y: (h - 18) / 2, width: bounds.width - 30 - 28, height: 18)
        clear.frame = NSRect(x: bounds.width - 25, y: (h - 16) / 2, width: 18, height: 16)
    }
}

/// A megnyitott mappa neve – kattintásra átírható.
final class TitleField: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = true
        isSelectable = true
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        alignment = .center
        font = .systemFont(ofSize: 28, weight: .medium)
        textColor = .white
        cell?.usesSingleLineMode = true
        cell?.lineBreakMode = .byTruncatingTail
        wantsLayer = true
        let sh = NSShadow()
        sh.shadowColor = NSColor.black.withAlphaComponent(0.4)
        sh.shadowBlurRadius = 6
        sh.shadowOffset = .zero
        shadow = sh
        setAccessibilityLabel(L("Mappa neve"))
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Menüpont közvetlenül megadott művelettel.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { run() }
}

/// Akadálymentesítés (VoiceOver): minden látható ikon egy gomb.
final class IconElement: NSAccessibilityElement {
    var press: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
        press?()
        return press != nil
    }
}
