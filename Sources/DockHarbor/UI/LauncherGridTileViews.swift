import AppKit
import UniformTypeIdentifiers

extension LauncherGridView {
    private func image(_ app: LauncherApplication, entry: CatalogEntry? = nil, size: CGFloat = 48) -> NSImage {
        let resolved = entry ?? app.resolve(in: catalogIndex)
        guard let url = resolved?.url else {
            return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: app.name)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .regular)) ?? NSImage()
        }
        let rasterSize = size <= LauncherGridDensity.iconRasterSize
            ? LauncherGridDensity.iconRasterSize : max(160, size)
        let source = IconService.shared.icon(for: url, key: resolved?.bundleID.map { "app:\($0)" },
                                             pointSize: rasterSize, scale: window?.backingScaleFactor ?? 2)
        guard source.size.width != size || source.size.height != size else { return source }
        // Change display dimensions on a copy without modifying the cached representation.
        guard let resized = source.copy() as? NSImage else { return source }
        resized.size = NSSize(width: size, height: size)
        return resized
    }

    func appTile(_ app: LauncherApplication, frame: NSRect) -> NSView {
        let entry = app.resolve(in: catalogIndex)
        let isLarge = app.isLarge == true && frame.width >= rootGridMetrics.cell * 1.5
        if isLarge {
            let titleHeight: CGFloat = 20
            let idealSide = floor(density.iconSize * 2.78)
            let maxSide = max(64, floor(min(frame.width - 14, frame.height - titleHeight - 10)))
            let iconSide = min(idealSide, maxSide)
            let tile = LauncherLargeAppTile(frame: frame)
            tile.onActivate = { [weak self] in self?.onOpen?(app) }
            tile.onDown = { [weak self] event in self?.start(app.id, event: event) }
            tile.onDrag = { [weak self] event in self?.drag(app.id, event: event) }
            tile.onUp = { [weak self] event in self?.finish(app.id, event: event) ?? false }
            tile.onMenu = { [weak self, weak tile] event in
                if let tile { self?.onMenu?(app.id, tile, event) }
            }
            tile.onHoverChange = { [weak self, weak tile] hovered in
                if let tile { self?.handleTileHoverChange(tile, hovered: hovered) }
            }
            tile.toolTip = app.name
            tile.setAccessibilityLabel(app.name)
            if entry == nil { tile.alphaValue = 0.48 }

            let iconView = NSImageView(frame: NSRect(
                x: floor((frame.width - iconSide) / 2),
                y: titleHeight + floor((frame.height - titleHeight - iconSide) / 2) + 2,
                width: iconSide,
                height: iconSide))
            iconView.image = image(app, entry: entry, size: iconSide)
            iconView.imageScaling = .scaleProportionallyUpOrDown
            iconView.wantsLayer = true
            iconView.layer?.shadowColor = NSColor.black.cgColor
            iconView.layer?.shadowOpacity = 0.28
            iconView.layer?.shadowRadius = 8
            iconView.layer?.shadowOffset = CGSize(width: 0, height: -3)
            tile.addSubview(iconView)

            let label = NSTextField(labelWithString: app.name)
            label.frame = NSRect(x: 6, y: 2, width: frame.width - 12, height: titleHeight - 2)
            label.alignment = .center
            label.font = .systemFont(ofSize: density.labelFontSize, weight: .regular)
            label.textColor = NSColor.labelColor.withAlphaComponent(0.86)
            label.lineBreakMode = .byTruncatingTail
            tile.addSubview(label)
            return tile
        }
        let button = makeButton(id: app.id, name: app.name, frame: frame,
                                icon: image(app, entry: entry, size: density.iconSize),
                                action: { [weak self] in self?.onOpen?(app) })
        if entry == nil { button.alphaValue = 0.48 }
        return button
    }

    /// Single-cell tiles keep their event handlers and tracking view across density changes.
    func updateSingleCellTile(_ view: NSView, item: LauncherItem) -> Bool {
        switch item {
        case .app(let app):
            guard let button = view as? LauncherGridButton else { return false }
            button.font = .systemFont(ofSize: density.labelFontSize)
            button.image = image(app, size: density.iconSize)
        case .folder(let folder):
            guard let button = view.subviews.first as? LauncherGridButton else { return false }
            button.font = .systemFont(ofSize: density.labelFontSize)
            button.image = preview(folder.apps, side: density.iconSize)
        }
        return true
    }

    private func makeButton(id: UUID, name: String, frame: NSRect, icon: NSImage?,
                            action: @escaping () -> Void) -> LauncherGridButton {
        let button = LauncherGridButton(frame: frame)
        button.title = name
        button.image = icon
        button.imagePosition = .imageAbove
        button.imageScaling = .scaleProportionallyDown
        button.font = .systemFont(ofSize: density.labelFontSize)
        button.contentTintColor = NSColor.labelColor.withAlphaComponent(0.86)
        button.cell?.lineBreakMode = .byTruncatingTail
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = name
        button.setAccessibilityLabel(name)
        button.onActivate = action
        button.onDown = { [weak self] event in self?.start(id, event: event) }
        button.onDrag = { [weak self] event in self?.drag(id, event: event) }
        button.onUp = { [weak self] event in self?.finish(id, event: event) ?? false }
        button.onMenu = { [weak self, weak button] event in
            if let button { self?.onMenu?(id, button, event) }
        }
        button.onHoverChange = { [weak self, weak button] hovered in
            if let button { self?.handleTileHoverChange(button, hovered: hovered) }
        }
        return button
    }

    private func makeIconOnlyButton(
        dragID: UUID,
        tooltip: String,
        frame: NSRect,
        icon: NSImage?,
        action: @escaping () -> Void,
        menuID: UUID
    ) -> LauncherGridButton {
        let button = LauncherGridButton(frame: frame)
        button.title = ""
        button.image = icon
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        button.onActivate = action
        button.onDown = { [weak self] event in self?.start(dragID, event: event) }
        button.onDrag = { [weak self] event in self?.drag(dragID, event: event) }
        button.onUp = { [weak self] event in self?.finish(dragID, event: event) ?? false }
        button.onMenu = { [weak self, weak button] event in
            if let button { self?.onMenu?(menuID, button, event) }
        }
        button.onHoverChange = { [weak self, weak button] hovered in
            if let button { self?.handleTileHoverChange(button, hovered: hovered) }
        }
        return button
    }

    func folderTile(_ folder: LauncherFolder, frame: NSRect) -> NSView {
        let tile = LauncherFolderTile(frame: frame)
        tile.onActivate = { [weak self] in self?.onOpenFolder?(folder) }
        tile.onDown = { [weak self] event in self?.start(folder.id, event: event) }
        tile.onDrag = { [weak self] event in self?.drag(folder.id, event: event) }
        tile.onUp = { [weak self] event in self?.finish(folder.id, event: event) ?? false }
        tile.onMenu = { [weak self, weak tile] event in
            if let tile { self?.onMenu?(folder.id, tile, event) }
        }

        // Tier 1: Small 1×1 — standard icon footprint with 2×2 mini-preview + bottom title.
        if folder.style == .small1x1 || frame.width < rootGridMetrics.cell * 1.5 {
            let button = makeButton(id: folder.id, name: folder.title, frame: tile.bounds,
                                    icon: preview(folder.apps, side: density.iconSize),
                                    action: { [weak self] in self?.onOpenFolder?(folder) })
            button.autoresizingMask = [.width, .height]
            tile.addSubview(button)
            return tile
        }

        // Frosted glass card occupies the upper portion; the folder title sits outside at the
        // bottom so its baseline aligns with neighboring 1×1 app titles.
        let titleHeight: CGFloat = 20
        let cardGap: CGFloat = 5
        let cardFrame = NSRect(
            x: 3,
            y: titleHeight + cardGap,
            width: max(1, frame.width - 6),
            height: max(1, frame.height - titleHeight - cardGap - 2))
        let card = LauncherFolderCardView(frame: cardFrame)
        tile.addSubview(card)

        if folder.apps.isEmpty {
            let iconSide = min(density.iconSize, max(28, floor(min(cardFrame.width, cardFrame.height) - 16)))
            let button = makeIconOnlyButton(
                dragID: folder.id,
                tooltip: folder.title,
                frame: card.bounds,
                icon: emptyFolderIcon(size: iconSide),
                action: { [weak self] in self?.onOpenFolder?(folder) },
                menuID: folder.id)
            card.addSubview(button)
        } else if folder.style == .medium2x1 {
            // Tier 2: Medium 2×1 — 3 horizontal direct-launch icon-only slots.
            let padX: CGFloat = 8
            let padY: CGFloat = 6
            let contentWidth = max(1, cardFrame.width - padX * 2)
            let contentHeight = max(1, cardFrame.height - padY * 2)
            let slotWidth = contentWidth / 3
            let iconSize = min(density.miniIcon2x2, max(28, floor(min(slotWidth - 4, contentHeight - 2))))
            let visible = Array(folder.apps.prefix(3))
            for (index, app) in visible.enumerated() {
                let slotFrame = NSRect(
                    x: padX + CGFloat(index) * slotWidth,
                    y: padY,
                    width: slotWidth,
                    height: contentHeight)
                let button = makeIconOnlyButton(
                    dragID: folder.id,
                    tooltip: app.name,
                    frame: slotFrame,
                    icon: image(app, size: iconSize),
                    action: { [weak self] in self?.onOpen?(app) },
                    menuID: app.id)
                card.addSubview(button)
            }
        } else if folder.apps.count <= 4 {
            // Tier 3 (≤4 apps): Large 2×2 — centered 2×2 thumbnails inside the frosted glass card.
            let pad: CGFloat = 14
            let gridWidth = max(1, cardFrame.width - pad * 2)
            let gridHeight = max(1, cardFrame.height - pad * 2)
            let cellWidth = gridWidth / 2
            let cellHeight = gridHeight / 2
            let iconSize = min(density.miniIcon2x2, max(32, floor(min(cellWidth, cellHeight) - 6)))
            for (index, app) in folder.apps.enumerated() {
                let col = index % 2
                let row = index / 2
                let x = pad + CGFloat(col) * cellWidth
                let y = pad + CGFloat(1 - row) * cellHeight
                let slotFrame = NSRect(x: x, y: y, width: cellWidth, height: cellHeight)
                let button = makeIconOnlyButton(
                    dragID: folder.id,
                    tooltip: app.name,
                    frame: slotFrame,
                    icon: image(app, size: iconSize),
                    action: { [weak self] in self?.onOpen?(app) },
                    menuID: app.id)
                card.addSubview(button)
            }
        } else {
            // Tier 3 (>4 apps): Large 2×2 — 3×3 high-density direct-launch icon grid.
            // Up to 9 apps are all direct launch buttons; >9 apps show 8 direct icons plus a 2×2
            // mini-preview of the remaining apps in slot 8 (bottom-right) to open the folder.
            let pad: CGFloat = 10
            let gridWidth = max(1, cardFrame.width - pad * 2)
            let gridHeight = max(1, cardFrame.height - pad * 2)
            let cellWidth = gridWidth / 3
            let cellHeight = gridHeight / 3
            let iconSize = min(density.miniIcon3x3, max(24, floor(min(cellWidth, cellHeight) - 5)))
            let hasOverflow = folder.apps.count > 9
            let directCount = hasOverflow ? 8 : min(folder.apps.count, 9)
            let visible = Array(folder.apps.prefix(directCount))

            for index in 0..<9 {
                let col = index % 3
                let row = index / 3
                let x = pad + CGFloat(col) * cellWidth
                let y = pad + CGFloat(2 - row) * cellHeight
                let slotFrame = NSRect(x: x, y: y, width: cellWidth, height: cellHeight)
                if index < visible.count {
                    let app = visible[index]
                    let button = makeIconOnlyButton(
                        dragID: folder.id,
                        tooltip: app.name,
                        frame: slotFrame,
                        icon: image(app, size: iconSize),
                        action: { [weak self] in self?.onOpen?(app) },
                        menuID: app.id)
                    card.addSubview(button)
                } else if index == 8 && hasOverflow {
                    let rest = Array(folder.apps.dropFirst(8))
                    let button = makeIconOnlyButton(
                        dragID: folder.id,
                        tooltip: String(localized: "Open Folder"),
                        frame: slotFrame,
                        icon: preview(rest, side: iconSize),
                        action: { [weak self] in self?.onOpenFolder?(folder) },
                        menuID: folder.id)
                    card.addSubview(button)
                }
            }
        }

        let overflowCount = folder.style == .medium2x1 ? max(0, folder.apps.count - 3) : 0
        let titleText = overflowCount > 0 ? "\(folder.title) · +\(overflowCount)" : folder.title
        let title = makeButton(
            id: folder.id,
            name: titleText,
            frame: NSRect(x: 6, y: 0, width: frame.width - 12, height: titleHeight),
            icon: nil,
            action: { [weak self] in self?.onOpenFolder?(folder) })
        title.imagePosition = .noImage
        title.font = .systemFont(ofSize: density.labelFontSize, weight: .regular)
        title.toolTip = folder.title
        tile.addSubview(title)
        return tile
    }

    func preview(_ apps: [LauncherApplication], side: CGFloat = 46) -> NSImage {
        let size = NSSize(width: side, height: side)
        let inset = max(3, (side * 0.065).rounded())
        let gap = max(2, (side * 0.045).rounded())
        let tile = ((side - inset * 2 - gap) / 2).rounded(.down)
        let icons = apps.prefix(4).map { image($0, size: tile) }
        let emptySide = (side * 0.70).rounded()
        let emptyIcon = apps.isEmpty ? emptyFolderIcon(size: emptySide) : nil
        return NSImage(size: size, flipped: false) { rect in
            NSColor.labelColor.withAlphaComponent(0.12).setFill()
            NSBezierPath(roundedRect: rect, xRadius: max(9, side * 0.2), yRadius: max(9, side * 0.2)).fill()
            for (i, icon) in icons.enumerated() {
                let col = CGFloat(i % 2)
                let row = CGFloat(i / 2)
                let x = inset + col * (tile + gap)
                let y = side - inset - tile - row * (tile + gap)
                icon.draw(in: NSRect(x: x, y: y, width: tile, height: tile))
            }
            if let emptyIcon {
                let origin = (side - emptySide) / 2
                emptyIcon.draw(in: NSRect(x: origin, y: origin, width: emptySide, height: emptySide))
            }
            return true
        }
    }

    func dragGhostImage(for id: UUID) -> NSImage {
        if case .folder(let folder)? = items.first(where: { $0.id == id }) {
            return preview(folder.apps, side: 56)
        }
        if let app = items.flatMap(\.applications).first(where: { $0.id == id }) {
            return image(app, size: app.isLarge == true ? 84 : 52)
        }
        return emptyFolderIcon(size: 52)
    }

    func emptyFolderIcon(size: CGFloat) -> NSImage {
        let icon = NSWorkspace.shared.icon(for: .folder).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: size, height: size)
        return icon
    }
}

@MainActor
protocol LauncherHoverableTile: AnyObject {
    var isHovered: Bool { get }
    func clearHover()
}

@MainActor
final class LauncherGridButton: NSButton, LauncherHoverableTile {
    var onActivate: (() -> Void)?
    var onDown: ((NSEvent) -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    var onUp: ((NSEvent) -> Bool)?
    var onMenu: ((NSEvent) -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    private(set) var isHovered = false
    private var hoverArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        syncHoverWithCurrentMouseLocation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clearHover() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isHovered { applyHoverAppearance() }
    }

    override func mouseEntered(with event: NSEvent) {
        guard imagePosition != .noImage else { return }
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        let wasHovered = isHovered
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
        if wasHovered { onHoverChange?(false) }
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered else { clearHover(); return }
        guard !isHovered else { return }
        isHovered = true
        applyHoverAppearance()
        onHoverChange?(true)
    }

    private func applyHoverAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        }
    }

    private func syncHoverWithCurrentMouseLocation() {
        guard isHovered else { return }
        guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else {
            clearHover()
            return
        }
        let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !bounds.contains(localPoint) || !visibleRect.contains(localPoint) {
            clearHover()
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearHover()
        onDown?(event)
    }
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    override func mouseUp(with event: NSEvent) {
        if onUp?(event) != true, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onActivate?()
        }
    }
    override func rightMouseDown(with event: NSEvent) {
        clearHover()
        onMenu?(event)
    }
    override func accessibilityPerformPress() -> Bool { onActivate?(); return true }
}

/// No-card 2×2 proportional large app tile with hover-only subtle highlight.
@MainActor
final class LauncherLargeAppTile: NSView, LauncherHoverableTile {
    var onActivate: (() -> Void)?
    var onDown: ((NSEvent) -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    var onUp: ((NSEvent) -> Bool)?
    var onMenu: ((NSEvent) -> Void)?
    var onHoverChange: ((Bool) -> Void)?
    private(set) var isHovered = false
    private var hoverArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 18
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
        syncHoverWithCurrentMouseLocation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { clearHover() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isHovered { applyHoverAppearance() }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
    }

    override func mouseExited(with event: NSEvent) {
        clearHover()
    }

    func clearHover() {
        let wasHovered = isHovered
        isHovered = false
        layer?.backgroundColor = NSColor.clear.cgColor
        if wasHovered { onHoverChange?(false) }
    }

    private func setHovered(_ hovered: Bool) {
        guard hovered else { clearHover(); return }
        guard !isHovered else { return }
        isHovered = true
        applyHoverAppearance()
        onHoverChange?(true)
    }

    private func applyHoverAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        }
    }

    private func syncHoverWithCurrentMouseLocation() {
        guard isHovered else { return }
        guard let window, window.isKeyWindow, !isHiddenOrHasHiddenAncestor else {
            clearHover()
            return
        }
        let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !bounds.contains(localPoint) || !visibleRect.contains(localPoint) {
            clearHover()
        }
    }

    override func mouseDown(with event: NSEvent) {
        clearHover()
        onDown?(event)
    }
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    override func mouseUp(with event: NSEvent) {
        if onUp?(event) != true, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onActivate?()
        }
    }
    override func rightMouseDown(with event: NSEvent) {
        clearHover()
        onMenu?(event)
    }
    override func accessibilityPerformPress() -> Bool { onActivate?(); return true }
}

/// Frosted glass container for medium (2×1) and large (2×2) folders.
@MainActor
final class LauncherFolderCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.masksToBounds = true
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
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.08)
                : NSColor.black.withAlphaComponent(0.06)).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.14)
                : NSColor.black.withAlphaComponent(0.08)).cgColor
        }
    }
}

@MainActor
final class LauncherFolderTile: NSView {
    var onActivate: (() -> Void)?
    var onDown: ((NSEvent) -> Void)?
    var onDrag: ((NSEvent) -> Void)?
    var onUp: ((NSEvent) -> Bool)?
    var onMenu: ((NSEvent) -> Void)?
    override func mouseDown(with event: NSEvent) { onDown?(event) }
    override func mouseDragged(with event: NSEvent) { onDrag?(event) }
    override func mouseUp(with event: NSEvent) {
        if onUp?(event) != true, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onActivate?()
        }
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
}

/// Root items remain visible beneath an open folder, but only the foreground is interactive.
@MainActor
final class LauncherGridBackground: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class LauncherGridContainer: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

@MainActor
final class LauncherDragGhost: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class LauncherFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class LauncherActionButton: NSButton {
    var onPress: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        target = self
        action = #selector(handlePress)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func handlePress() {
        onPress?()
    }
}

/// Vertical-only scroll view inside an expanded folder pop-up. Absorbs scroll wheel events so
/// overscrolling never leaks to the outer desktop scroll view.
@MainActor
final class LauncherFolderScrollView: NSScrollView {
    var onScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        guard hasVerticalScroller else { return }
        super.scrollWheel(with: event)
    }

    override func reflectScrolledClipView(_ cView: NSClipView) {
        super.reflectScrolledClipView(cView)
        onScroll?()
    }
}
