import AppKit

@MainActor
final class LauncherCommandItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }
    @objc private func invoke() {
        let handler = handler
        DispatchQueue.main.async { handler() }
    }
}

@MainActor
final class LauncherCatalogTable: NSTableView {
    var contextMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        return row >= 0 ? contextMenu?(row) : nil
    }
}

@MainActor
final class LauncherDesktopScrollView: NSScrollView {
    var locksScrolling = false

    override func scrollWheel(with event: NSEvent) {
        if locksScrolling { return }
        super.scrollWheel(with: event)
    }
}

final class LauncherFilterPill: NSButton {
    var isSelectedPill = false {
        didSet {
            guard isSelectedPill != oldValue else { return }
            needsDisplay = true
            updateAppearance()
        }
    }

    private let pillTitle: String
    private let symbolName: String

    init(title: String, symbolName: String) {
        self.pillTitle = title
        self.symbolName = symbolName
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        refusesFirstResponder = true
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12, weight: .medium)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 20, height: 24)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        let textColor: NSColor = isSelectedPill ? .white : .secondaryLabelColor
        attributedTitle = NSAttributedString(
            string: pillTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: textColor,
            ])
        image = NSImage(systemSymbolName: symbolName, accessibilityDescription: pillTitle)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        contentTintColor = textColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isSelectedPill
                ? NSColor.controlAccentColor
                : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
        }
    }
}
