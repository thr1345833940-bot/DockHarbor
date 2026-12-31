import AppKit
import QuartzCore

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
    var onScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        if locksScrolling { return }
        super.scrollWheel(with: event)
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        onScroll?()
    }
}

@MainActor
private final class LauncherSegmentButton: NSButton {
    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 22, height: 24)
    }
}

/// Neutral macOS HIG frosted segmented control (no harsh system-blue fill).
/// Preserves the minimal `NSSegmentedControl` surface used by controller and tests.
@MainActor
final class LauncherSegmentedControl: NSView {
    weak var target: AnyObject?
    var action: Selector?

    private var labels: [String]
    private var buttons: [LauncherSegmentButton] = []
    private let stack = NSStackView()

    var segmentCount: Int {
        get { labels.count }
        set {
            let count = max(0, newValue)
            if count > labels.count {
                labels.append(contentsOf: repeatElement("", count: count - labels.count))
            } else if count < labels.count {
                labels.removeLast(labels.count - count)
            }
            if selectedSegment >= count { selectedSegment = max(0, count - 1) }
            rebuildButtons()
        }
    }

    var preferredWidth: CGFloat {
        buttons.reduce(5) { $0 + $1.intrinsicContentSize.width }
            + stack.spacing * CGFloat(max(0, buttons.count - 1))
    }

    var selectedSegment: Int = 0 {
        didSet {
            let clamped = labels.isEmpty ? 0 : max(0, min(labels.count - 1, selectedSegment))
            if clamped != selectedSegment { selectedSegment = clamped }
            if selectedSegment != oldValue { updateButtonStyles() }
        }
    }

    init(labels: [String]) {
        self.labels = labels
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2.5),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2.5),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2.5),
        ])
        rebuildButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func setLabel(_ label: String, forSegment segment: Int) {
        guard labels.indices.contains(segment) else { return }
        labels[segment] = label
        updateButtonStyles()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateButtonStyles()
    }

    private func rebuildButtons() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        buttons = labels.indices.map { index in
            let button = LauncherSegmentButton()
            button.isBordered = false
            button.alignment = .center
            button.setButtonType(.onOff)
            button.cell?.lineBreakMode = .byTruncatingTail
            button.wantsLayer = true
            button.layer?.cornerRadius = 6.5
            button.refusesFirstResponder = true
            button.tag = index
            button.target = self
            button.action = #selector(segmentClicked(_:))
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
            stack.addArrangedSubview(button)
            return button
        }
        updateButtonStyles()
    }

    @objc private func segmentClicked(_ sender: NSButton) {
        guard labels.indices.contains(sender.tag) else { return }
        if selectedSegment == sender.tag { updateButtonStyles() }
        else { selectedSegment = sender.tag }
        if let action { NSApp.sendAction(action, to: target, from: self) }
    }

    private func updateButtonStyles() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (isDark
                ? NSColor.black.withAlphaComponent(0.24)
                : NSColor.black.withAlphaComponent(0.06)).cgColor
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            for (index, button) in buttons.enumerated() {
                let active = index == selectedSegment
                button.state = active ? .on : .off
                let textColor: NSColor = active
                    ? NSColor.labelColor.withAlphaComponent(0.95)
                    : NSColor.labelColor.withAlphaComponent(0.46)
                button.attributedTitle = NSAttributedString(
                    string: labels[index],
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                        .foregroundColor: textColor,
                        .paragraphStyle: paragraph,
                    ])
                button.invalidateIntrinsicContentSize()
                button.layer?.backgroundColor = active
                    ? (isDark ? NSColor.white.withAlphaComponent(0.17) : NSColor.white.withAlphaComponent(0.82)).cgColor
                    : NSColor.clear.cgColor
                button.layer?.borderWidth = active ? 0.5 : 0
                button.layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.08)).cgColor
            }
        }
    }
}

/// Pure-text Level-2 scope filter with subtle bottom indicator (decoupled from Level-1 segments).
@MainActor
final class LauncherFilterPill: NSButton {
    var isSelectedPill = false {
        didSet {
            guard isSelectedPill != oldValue else { return }
            needsDisplay = true
            updateAppearance()
        }
    }

    private let pillTitle: String
    private let showsStatusDot: Bool
    private let indicator = CALayer()

    init(title: String, symbolName: String = "", showsStatusDot: Bool = false) {
        self.pillTitle = title
        self.showsStatusDot = showsStatusDot
        _ = symbolName
        super.init(frame: .zero)
        isBordered = false
        alignment = .center
        wantsLayer = true
        refusesFirstResponder = true
        imagePosition = showsStatusDot ? .imageLeading : .noImage
        imageHugsTitle = true
        font = .systemFont(ofSize: 11.5, weight: .medium)
        indicator.cornerRadius = 0.75
        layer?.addSublayer(indicator)
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: ceil(base.width) + 4, height: 24)
    }

    override func layout() {
        super.layout()
        // NSButton uses flipped coordinates (y = 0 at top), so the bottom underline sits near bounds.height.
        indicator.frame = NSRect(x: 2, y: max(0, bounds.height - 2.5), width: max(0, bounds.width - 4), height: 1.5)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let textColor: NSColor = isSelectedPill
                ? NSColor.labelColor.withAlphaComponent(0.94)
                : NSColor.labelColor.withAlphaComponent(0.44)
            attributedTitle = NSAttributedString(
                string: pillTitle,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: textColor,
                ])
            if showsStatusDot {
                let dotColor = NSColor.systemGreen.withAlphaComponent(isSelectedPill ? 0.95 : 0.65)
                image = Self.makeStatusDotImage(color: dotColor)
            } else {
                image = nil
            }
            layer?.backgroundColor = NSColor.clear.cgColor
            indicator.backgroundColor = isSelectedPill
                ? NSColor.labelColor.withAlphaComponent(0.72).cgColor
                : NSColor.clear.cgColor
        }
    }

    private static func makeStatusDotImage(color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 10, height: 8), flipped: false) { _ in
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 1, width: 6, height: 6)).fill()
            return true
        }
    }
}

/// Non-interactive 22pt bottom fade mask placed over the scrollable grid/list.
@MainActor
final class LauncherScrollFadeView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(gradient)
        updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let base = isDark ? NSColor(white: 0.08, alpha: 0.72) : NSColor(white: 0.94, alpha: 0.65)
            gradient.colors = [base.cgColor, base.withAlphaComponent(0).cgColor]
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
        }
    }
}

/// Floating bottom toast with optional 4-second Undo action (used for desktop auto-arrange).
@MainActor
final class LauncherUndoToastView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let undoButton = NSButton()
    private var dismissWork: DispatchWorkItem?
    private var undoHandler: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.masksToBounds = true
        isHidden = true

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.lineBreakMode = .byTruncatingTail

        undoButton.title = String(localized: "Undo")
        undoButton.isBordered = false
        undoButton.font = .systemFont(ofSize: 12, weight: .semibold)
        undoButton.contentTintColor = NSColor.systemBlue
        undoButton.refusesFirstResponder = true
        undoButton.target = self
        undoButton.action = #selector(handleUndo)

        let stack = NSStackView(views: [label, undoButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.86).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        }
    }

    func show(message: String, onUndo: (() -> Void)? = nil) {
        dismissWork?.cancel()
        label.stringValue = message
        undoHandler = onUndo
        undoButton.isHidden = onUndo == nil
        isHidden = false
        let work = DispatchWorkItem { [weak self] in
            self?.dismiss()
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (onUndo == nil ? 2.0 : 4.2), execute: work)
    }

    func dismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        undoHandler = nil
        isHidden = true
    }

    @objc private func handleUndo() {
        let handler = undoHandler
        dismiss()
        handler?()
    }
}

/// Subtle appearance-aware 1pt divider that avoids the harsh etched groove of `NSBox(.separator)`
/// across mixed-DPI and non-Retina external displays.
@MainActor
final class LauncherHairlineView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 1)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.07)).cgColor
        }
    }
}

/// Non-interactive outer rim overlay placed inside the panel so `NSVisualEffectView`'s own
/// backing layer does not carry a `borderWidth` (which can trigger WindowServer backdrop
/// compositing artifacts on external/mixed-DPI displays).
@MainActor
final class LauncherPanelBorderView: NSView {
    init(cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.borderWidth = 1
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }
}
