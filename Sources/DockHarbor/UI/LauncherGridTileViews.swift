import AppKit
import UniformTypeIdentifiers

extension LauncherGridView {
    private func image(_ app: LauncherApplication, entry: CatalogEntry? = nil, size: CGFloat = 48) -> NSImage {
        let resolved = entry ?? app.resolve(in: catalogIndex)
        guard let url = resolved?.url else {
            return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: app.name) ?? NSImage()
        }
        return IconService.shared.icon(for: url, key: resolved?.bundleID.map { "app:\($0)" },
                                      pointSize: size, scale: window?.backingScaleFactor ?? 2)
    }

    func appTile(_ app: LauncherApplication, frame: NSRect) -> LauncherGridButton {
        let entry = app.resolve(in: catalogIndex)
        let button = makeButton(id: app.id, name: app.name, frame: frame,
                                icon: image(app, entry: entry), action: { [weak self] in self?.onOpen?(app) })
        if entry == nil { button.alphaValue = 0.48 }
        return button
    }

    private func makeButton(id: UUID, name: String, frame: NSRect, icon: NSImage?,
                            action: @escaping () -> Void) -> LauncherGridButton {
        let button = LauncherGridButton(frame: frame)
        button.title = name
        button.image = icon
        button.imagePosition = .imageAbove
        button.imageScaling = .scaleProportionallyDown
        button.font = .systemFont(ofSize: 11)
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
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 13
        tile.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor

        // Tier 1: Small 1×1 — standard icon footprint with 2×2 mini-preview + bottom title.
        if folder.style == .small1x1 || frame.width < pitch * 1.5 {
            let button = makeButton(id: folder.id, name: folder.title, frame: tile.bounds,
                                    icon: preview(folder.apps), action: { [weak self] in self?.onOpenFolder?(folder) })
            button.autoresizingMask = [.width, .height]
            tile.addSubview(button)
            return tile
        }
        if folder.apps.isEmpty {
            let button = makeButton(id: folder.id, name: folder.title, frame: tile.bounds,
                                    icon: emptyFolderIcon(size: 48), action: { [weak self] in self?.onOpenFolder?(folder) })
            button.imageScaling = .scaleNone
            button.autoresizingMask = [.width, .height]
            tile.addSubview(button)
            return tile
        }

        let titleHeight: CGFloat = 20

        // Tier 2: Medium 2×1 — 3 horizontal direct-launch icon-only slots + 20pt bottom title
        // with lightweight `+N` overflow indicator when more than 3 apps live inside.
        if folder.style == .medium2x1 {
            let padX: CGFloat = 8
            let padTop: CGFloat = 6
            let padBottom: CGFloat = 4
            let contentWidth = max(1, frame.width - padX * 2)
            let contentHeight = max(1, frame.height - titleHeight - padTop - padBottom)
            let slotWidth = contentWidth / 3
            let iconSize = min(40, max(32, floor(min(slotWidth - 4, contentHeight - 2))))
            let visible = Array(folder.apps.prefix(3))
            for (index, app) in visible.enumerated() {
                let slotFrame = NSRect(
                    x: padX + CGFloat(index) * slotWidth,
                    y: titleHeight + padBottom,
                    width: slotWidth,
                    height: contentHeight)
                let button = makeIconOnlyButton(
                    dragID: folder.id,
                    tooltip: app.name,
                    frame: slotFrame,
                    icon: image(app, size: iconSize),
                    action: { [weak self] in self?.onOpen?(app) },
                    menuID: app.id)
                tile.addSubview(button)
            }
            let overflowCount = folder.apps.count - 3
            let titleText = overflowCount > 0 ? "\(folder.title) · +\(overflowCount)" : folder.title
            let title = makeButton(
                id: folder.id,
                name: titleText,
                frame: NSRect(x: 6, y: 0, width: frame.width - 12, height: titleHeight),
                icon: nil,
                action: { [weak self] in self?.onOpenFolder?(folder) })
            title.imagePosition = .noImage
            title.font = .systemFont(ofSize: 11, weight: .medium)
            title.toolTip = folder.title
            tile.addSubview(title)
            return tile
        }

        // Tier 3: Large 2×2 — ColorOS-style 3×3 high-density direct-launch icon grid.
        // Up to 9 apps are all direct launch buttons; >9 apps show 8 direct icons plus a 2×2
        // mini-preview of the remaining apps in slot 8 (bottom-right) to open the folder.
        let pad: CGFloat = 8
        let padBottom: CGFloat = 4
        let gridWidth = max(1, frame.width - pad * 2)
        let gridHeight = max(1, frame.height - titleHeight - pad - padBottom)
        let cellWidth = gridWidth / 3
        let cellHeight = gridHeight / 3
        let iconSize = min(38, max(28, floor(min(cellWidth, cellHeight) - 6)))
        let hasOverflow = folder.apps.count > 9
        let directCount = hasOverflow ? 8 : min(folder.apps.count, 9)
        let visible = Array(folder.apps.prefix(directCount))

        // Native NSView coordinates are bottom-up: row 0 sits at the top.
        for index in 0..<9 {
            let col = index % 3
            let row = index / 3
            let x = pad + CGFloat(col) * cellWidth
            let y = titleHeight + padBottom + CGFloat(2 - row) * cellHeight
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
                tile.addSubview(button)
            } else if index == 8 && hasOverflow {
                let rest = Array(folder.apps.dropFirst(8))
                let button = makeIconOnlyButton(
                    dragID: folder.id,
                    tooltip: String(localized: "Open Folder"),
                    frame: slotFrame,
                    icon: preview(rest, side: iconSize),
                    action: { [weak self] in self?.onOpenFolder?(folder) },
                    menuID: folder.id)
                tile.addSubview(button)
            }
        }
        let title = makeButton(
            id: folder.id,
            name: folder.title,
            frame: NSRect(x: 6, y: 0, width: frame.width - 12, height: titleHeight),
            icon: nil,
            action: { [weak self] in self?.onOpenFolder?(folder) })
        title.imagePosition = .noImage
        title.font = .systemFont(ofSize: 11, weight: .medium)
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
            return image(app, size: 52)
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
final class LauncherGridButton: NSButton {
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
    override func accessibilityPerformPress() -> Bool { onActivate?(); return true }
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
    override func scrollWheel(with event: NSEvent) {
        guard hasVerticalScroller else { return }
        super.scrollWheel(with: event)
    }
}
