import AppKit

/// Compact frosted icon-grid drawer for hidden running applications, anchored above (or beside)
/// the trailing 2×2 overflow tile on the Dock bar.
@MainActor
final class HiddenAppsPanelController: NSObject, NSWindowDelegate {
    private static let outerPadding: CGFloat = 8
    private static let headerHeight: CGFloat = 24
    private static let headerBottomSpacing: CGFloat = 4
    private static let tileSize = NSSize(width: 76, height: 74)
    private static let tileSpacing: CGFloat = 4
    private static let maxColumns = 3
    private static let maxVisibleRows = 3
    private static let gap: CGFloat = 8
    private static let screenMargin: CGFloat = 8
    private static let reopenGuard: TimeInterval = 0.22

    var onActivate: ((DockItem) -> Void)?
    var onShowAll: (() -> Void)?
    var onQuit: ((DockItem) -> Void)?
    var onForceQuit: ((DockItem) -> Void)?

    private let panel = HiddenAppsPanel()
    private let effectView = NSVisualEffectView()
    private let scrimView = HiddenAppsScrimView()
    private let borderOverlay = HiddenAppsBorderView(cornerRadius: 16)
    private let titleLabel = NSTextField(labelWithString: "")
    private let showAllButton = HiddenAppsHeaderActionButton()
    private let scrollView = NSScrollView()
    private let gridContainer = FlippedContentView()
    private var tileViews: [HiddenAppTileView] = []

    private var items: [DockItem] = []
    private var anchor = NSRect.zero
    private var barFrame = NSRect.zero
    private var edge = BarEdge.bottom
    private var anchorScreen: NSScreen?
    private var onDismiss: (() -> Void)?
    private var lastClose = Date.distantPast
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isContextMenuOpen = false

    var isVisible: Bool { panel.isVisible }

    override init() {
        super.init()
        buildPanel()
    }

    /// Toggles the hidden apps drawer anchored to `anchor`.
    /// - Returns: `true` if opened, `false` if this click dismissed an open drawer.
    @discardableResult
    func toggle(
        items: [DockItem],
        anchor: NSRect,
        edge: BarEdge,
        screen: NSScreen?,
        barFrame: NSRect? = nil,
        appearance: NSAppearance? = nil,
        onDismiss: @escaping () -> Void
    ) -> Bool {
        guard !panel.isVisible, Date().timeIntervalSince(lastClose) > Self.reopenGuard else {
            close()
            return false
        }
        guard !items.isEmpty else { return false }
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let safe = LauncherPanelGeometry.safeArea(visible: visible, bar: barFrame ?? anchor,
                                                  edge: edge, margin: Self.screenMargin, gap: Self.gap)
        guard safe.width >= Self.tileSize.width + 2 * Self.outerPadding,
              safe.height >= Self.headerHeight + Self.headerBottomSpacing + 2 * Self.outerPadding + 24 else { return false }

        self.items = items
        self.anchor = anchor
        self.barFrame = barFrame ?? anchor
        self.edge = edge
        self.anchorScreen = screen
        self.onDismiss = onDismiss
        panel.appearance = appearance

        rebuildContent()
        layoutPanel(resetScroll: true)
        installEventMonitors()

        panel.orderFrontRegardless()
        panel.makeKey()
        return true
    }

    /// Refreshes the open drawer when hidden apps change (e.g. quitting one app or unhiding elsewhere).
    func update(items: [DockItem], appearance: NSAppearance? = nil) {
        panel.appearance = appearance
        guard panel.isVisible else { return }
        if items.isEmpty {
            close()
            return
        }
        guard items != self.items else { return }
        self.items = items
        guard !isContextMenuOpen else { return }
        if rebuildContent() { layoutPanel() }
    }

    func close() {
        guard panel.isVisible else { return }
        removeEventMonitors()
        panel.orderOut(nil)
        lastClose = Date()
        let dismiss = onDismiss
        onDismiss = nil
        dismiss?()
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isContextMenuOpen else { return }
        close()
    }

    // MARK: - Construction

    private func buildPanel() {
        panel.delegate = self
        panel.onCancel = { [weak self] in
            self?.close()
        }

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 16
        effectView.layer?.masksToBounds = true
        effectView.autoresizingMask = [.width, .height]
        panel.contentView = effectView

        scrimView.autoresizingMask = [.width, .height]
        effectView.addSubview(scrimView)

        titleLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        effectView.addSubview(titleLabel)

        let showAllImage = NSImage(
            systemSymbolName: "arrow.up.left.and.arrow.down.right",
            accessibilityDescription: String(localized: "Show All"))?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .medium))
        showAllButton.image = showAllImage
        showAllButton.toolTip = String(localized: "Show All")
        showAllButton.setAccessibilityLabel(String(localized: "Show All"))
        showAllButton.target = self
        showAllButton.action = #selector(handleShowAll)
        effectView.addSubview(showAllButton)

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = gridContainer
        effectView.addSubview(scrollView)

        borderOverlay.autoresizingMask = [.width, .height]
        effectView.addSubview(borderOverlay)
    }

    @discardableResult
    private func rebuildContent() -> Bool {
        titleLabel.stringValue = "\(String(localized: "Hidden Apps")) · \(items.count)"
        showAllButton.isHidden = items.isEmpty

        let previous = tileViews
        var reusable = Dictionary(uniqueKeysWithValues: previous.map { ($0.item.id, $0) })
        var next: [HiddenAppTileView] = []

        let scale = anchorScreen?.backingScaleFactor ?? panel.backingScaleFactor
        let columns = columnCount(for: items.count)
        let rows = max(1, (items.count + columns - 1) / columns)

        let contentWidth = CGFloat(columns) * Self.tileSize.width
            + CGFloat(max(0, columns - 1)) * Self.tileSpacing
        let contentHeight = CGFloat(rows) * Self.tileSize.height
            + CGFloat(max(0, rows - 1)) * Self.tileSpacing
        gridContainer.frame = NSRect(x: 0, y: 0, width: contentWidth, height: contentHeight)

        for (index, item) in items.enumerated() {
            let col = index % columns
            let row = index / columns
            let x = CGFloat(col) * (Self.tileSize.width + Self.tileSpacing)
            let y = CGFloat(row) * (Self.tileSize.height + Self.tileSpacing)

            let frame = NSRect(origin: NSPoint(x: x, y: y), size: Self.tileSize)
            if let tile = reusable[item.id], tile.canReuse(for: item) {
                reusable.removeValue(forKey: item.id)
                tile.item = item
                tile.frame = frame
                next.append(tile)
                continue
            }
            let icon = item.url.map {
                IconService.shared.icon(for: $0, key: item.iconOverrideKey, pointSize: 36, scale: scale)
            }
            let tile = HiddenAppTileView(
                frame: frame,
                item: item,
                icon: icon)
            tile.onActivate = { [weak self] chosen in
                self?.close()
                self?.onActivate?(chosen)
            }
            tile.onQuit = { [weak self] chosen in
                self?.onQuit?(chosen)
            }
            tile.onContextMenu = { [weak self] chosen, sourceView, event in
                self?.presentContextMenu(for: chosen, from: sourceView, event: event)
            }
            gridContainer.addSubview(tile)
            next.append(tile)
        }
        for tile in reusable.values { tile.removeFromSuperview() }
        tileViews = next
        updateHeaderAppearance()
        return previous.count != next.count
            || zip(previous, next).contains { $0 !== $1 }
    }

    private func updateHeaderAppearance() {
        let appearance = effectView.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            effectView.material = isDark ? .hudWindow : .popover
            titleLabel.textColor = isDark
                ? NSColor.white.withAlphaComponent(0.56)
                : NSColor.black.withAlphaComponent(0.52)
        }
        scrimView.needsDisplay = true
        borderOverlay.needsDisplay = true
    }

    private func columnCount(for count: Int) -> Int {
        let desired = count == 4 ? 2 : min(Self.maxColumns, max(1, count))
        let available = safeArea.width - 2 * Self.outerPadding
        let fitting = max(1, Int((available + Self.tileSpacing) / (Self.tileSize.width + Self.tileSpacing)))
        return min(desired, fitting)
    }

    private var safeArea: NSRect {
        LauncherPanelGeometry.safeArea(visible: (anchorScreen ?? panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero,
            bar: barFrame, edge: edge, margin: Self.screenMargin, gap: Self.gap)
    }

    private func layoutPanel(resetScroll: Bool = false) {
        let previousOffset = scrollView.contentView.bounds.origin
        let columns = columnCount(for: items.count)
        let totalRows = max(1, (items.count + columns - 1) / columns)
        let visibleRows = min(totalRows, Self.maxVisibleRows)

        let gridWidth = CGFloat(columns) * Self.tileSize.width
            + CGFloat(max(0, columns - 1)) * Self.tileSpacing
        let gridHeight = CGFloat(visibleRows) * Self.tileSize.height
            + CGFloat(max(0, visibleRows - 1)) * Self.tileSpacing

        let panelWidth = max(148, gridWidth + Self.outerPadding * 2)
        let panelHeight = Self.outerPadding
            + Self.headerHeight
            + Self.headerBottomSpacing
            + gridHeight
            + Self.outerPadding

        let frame = Self.drawerFrame(safe: safeArea, anchor: anchor, edge: edge,
                                     preferred: NSSize(width: panelWidth, height: panelHeight))
        panel.setFrame(frame, display: panel.isVisible)

        let bounds = NSRect(origin: .zero, size: frame.size)
        effectView.frame = bounds
        scrimView.frame = bounds
        borderOverlay.frame = bounds

        let headerY = bounds.height - Self.outerPadding - Self.headerHeight
        let buttonSize: CGFloat = 22
        showAllButton.frame = NSRect(
            x: bounds.width - Self.outerPadding - buttonSize - 2,
            y: headerY + round((Self.headerHeight - buttonSize) / 2),
            width: buttonSize,
            height: buttonSize)
        titleLabel.frame = NSRect(
            x: Self.outerPadding + 6,
            y: headerY + round((Self.headerHeight - 15) / 2),
            width: max(40, showAllButton.frame.minX - (Self.outerPadding + 10)),
            height: 15)

        let scrollX = round((bounds.width - gridWidth) / 2)
        scrollView.frame = NSRect(
            x: scrollX,
            y: Self.outerPadding,
            width: gridWidth,
            height: max(0, min(gridHeight, bounds.height - 2 * Self.outerPadding - Self.headerHeight - Self.headerBottomSpacing)))
        scrollView.hasVerticalScroller = gridContainer.frame.height > scrollView.frame.height
        let offset = resetScroll ? 0 : min(max(0, previousOffset.y), max(0, gridContainer.frame.height - scrollView.contentSize.height))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    static func drawerFrame(safe: NSRect, anchor: NSRect, edge: BarEdge, preferred: NSSize) -> NSRect {
        // Translate the drawer alignment to the shared geometry solver's anchor convention.
        var aligned = anchor
        if edge == .bottom {
            aligned.origin.x = anchor.maxX - min(preferred.width, safe.width)
        } else {
            aligned.origin.y = anchor.midY - aligned.height + min(preferred.height, safe.height) / 2
        }
        return LauncherPanelGeometry.frame(safe: safe, anchor: aligned, edge: edge,
                                            preferred: preferred, centered: false)
    }

    // MARK: - Actions & Context Menu

    @objc private func handleShowAll() {
        close()
        onShowAll?()
    }

    private func presentContextMenu(for item: DockItem, from sourceView: NSView, event: NSEvent) {
        let menu = NSMenu()
        menu.autoenablesItems = false

        let show = LauncherCommandItem(title: String(localized: "Show")) { [weak self] in
            self?.close()
            self?.onActivate?(item)
        }
        menu.addItem(show)
        menu.addItem(.separator())

        let quit = LauncherCommandItem(title: String(localized: "Quit")) { [weak self] in
            self?.onQuit?(item)
        }
        menu.addItem(quit)

        let forceQuit = LauncherCommandItem(title: String(localized: "Force Quit")) { [weak self] in
            self?.onForceQuit?(item)
        }
        forceQuit.keyEquivalentModifierMask = .option
        forceQuit.isAlternate = true
        menu.addItem(forceQuit)

        isContextMenuOpen = true
        NSMenu.popUpContextMenu(menu, with: event, for: sourceView)
        isContextMenuOpen = false
        if panel.isVisible, rebuildContent() { layoutPanel() }
    }

    // MARK: - Event Monitors

    private func installEventMonitors() {
        removeEventMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, !self.isContextMenuOpen else { return }
                let mouse = NSEvent.mouseLocation
                if !self.panel.frame.contains(mouse) {
                    self.close()
                }
            }
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible, !self.isContextMenuOpen else { return }
                if event.window !== self.panel {
                    self.close()
                }
            }
            return event
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                MainActor.assumeIsolated { self?.close() }
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let monitor = globalClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor) }
        globalClickMonitor = nil
        localClickMonitor = nil
        localKeyMonitor = nil
    }
}

// MARK: - Supporting Views

@MainActor
private final class HiddenAppsPanel: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

@MainActor
private final class FlippedContentView: NSView {
    override var isFlipped: Bool { true }
}

/// Stabilizes glass contrast over pure-white windows so white labels never wash out.
@MainActor
private final class HiddenAppsScrimView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = isDark
            ? NSColor(white: 0.11, alpha: 0.72)
            : NSColor(white: 0.97, alpha: 0.84)
        fill.setFill()
        bounds.fill()
    }
}

@MainActor
private final class HiddenAppsBorderView: NSView {
    private let radius: CGFloat

    init(cornerRadius: CGFloat) {
        self.radius = cornerRadius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stroke = isDark
            ? NSColor.white.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(0.10)
        stroke.setStroke()
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
            xRadius: radius - 0.5,
            yRadius: radius - 0.5)
        path.lineWidth = 0.75
        path.stroke()
    }
}

@MainActor
private final class HiddenAppsHeaderActionButton: NSButton {
    private var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 6
        refusesFirstResponder = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            contentTintColor = isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.96 : 0.62)
                : NSColor.black.withAlphaComponent(isHovered ? 0.92 : 0.54)
            layer?.backgroundColor = isHovered
                ? (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.08)).cgColor
                : NSColor.clear.cgColor
        }
    }
}

@MainActor
final class HiddenAppTileView: NSView {
    var item: DockItem

    func canReuse(for next: DockItem) -> Bool {
        item.id == next.id && item.pid == next.pid && item.url == next.url && item.displayName == next.displayName
    }
    private let iconImageView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let quitButton = HiddenAppQuitButton()

    var onActivate: ((DockItem) -> Void)?
    var onQuit: ((DockItem) -> Void)?
    var onContextMenu: ((DockItem, NSView, NSEvent) -> Void)?

    private var isHovered = false
    private var isPressed = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect, item: DockItem, icon: NSImage?) {
        self.item = item
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        toolTip = item.displayName

        iconImageView.image = icon
        iconImageView.imageScaling = .scaleProportionallyUpOrDown
        iconImageView.frame = NSRect(x: round((frameRect.width - 36) / 2), y: 10, width: 36, height: 36)
        addSubview(iconImageView)

        nameLabel.stringValue = item.displayName
        nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.frame = NSRect(x: 4, y: 52, width: frameRect.width - 8, height: 15)
        addSubview(nameLabel)

        quitButton.frame = NSRect(x: frameRect.width - 20, y: 3, width: 17, height: 17)
        quitButton.isHidden = true
        quitButton.toolTip = String(localized: "Quit")
        quitButton.target = self
        quitButton.action = #selector(handleQuit)
        addSubview(quitButton)

        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
        syncHoverWithCurrentMouseLocation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clearHover() }
    }

    func clearHover() {
        guard isHovered || isPressed || !quitButton.isHidden else { return }
        isHovered = false
        isPressed = false
        quitButton.isHidden = true
        updateAppearance()
    }

    private func syncHoverWithCurrentMouseLocation() {
        guard isHovered else { return }
        guard let window, !isHiddenOrHasHiddenAncestor else {
            clearHover()
            return
        }
        let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !bounds.contains(localPoint) || !visibleRect.contains(localPoint) {
            clearHover()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        quitButton.isHidden = false
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateAppearance()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        updateAppearance()
        if inside {
            onActivate?(item)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(item, self, event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    @objc private func handleQuit() {
        onQuit?(item)
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            nameLabel.textColor = isDark
                ? NSColor.white.withAlphaComponent(0.92)
                : NSColor.black.withAlphaComponent(0.88)
            let alpha: CGFloat = isPressed ? 0.18 : (isHovered ? 0.12 : 0)
            let lightAlpha: CGFloat = isPressed ? 0.11 : (isHovered ? 0.07 : 0)
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(alpha)
                : NSColor.black.withAlphaComponent(lightAlpha)).cgColor
        }
    }
}

@MainActor
private final class HiddenAppQuitButton: NSButton {
    private var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        imagePosition = .imageOnly
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Quit"))?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .bold))
        wantsLayer = true
        layer?.cornerRadius = 8.5
        refusesFirstResponder = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isHovered {
                layer?.backgroundColor = NSColor.systemRed.cgColor
                contentTintColor = .white
            } else {
                layer?.backgroundColor = (isDark
                    ? NSColor(white: 0.06, alpha: 0.72)
                    : NSColor.black.withAlphaComponent(0.12)).cgColor
                contentTintColor = isDark
                    ? NSColor.white.withAlphaComponent(0.78)
                    : NSColor.black.withAlphaComponent(0.68)
            }
        }
    }
}
