import AppKit
import UniformTypeIdentifiers

/// A scrollable AppKit grid with ordinary app buttons and multi-cell folders. Coordinates stay
/// local to the panel, including the folder view, so dragging never creates another window.
@MainActor
final class LauncherGridView: NSView {
    struct Target {
        let id: UUID
        let frame: NSRect
    }

    struct Drop {
        let target: UUID?
        let merge: Bool
        let after: Bool
        let outsideFolder: Bool
    }

    var onOpen: ((LauncherApplication) -> Void)?
    var onOpenFolder: ((LauncherFolder) -> Void)?
    var onCloseFolder: (() -> Void)?
    var onMenu: ((UUID, NSView, NSEvent) -> Void)?
    var onDrop: ((UUID, Drop) -> Void)?
    var onDragging: ((Bool) -> Void)?
    private var items: [LauncherItem] = []
    private var catalog: [CatalogEntry] = []
    private var folderID: UUID?
    private var targets: [Target] = []
    private var rootTargets: [Target] = []
    private var folderArea = NSRect.zero
    private var draggedID: UUID?
    private var dragStart = NSPoint.zero
    private var hoverID: UUID?
    private var hoverSince = Date.distantPast
    private var ghost: NSImageView?
    private var indicator: NSView?
    private var rootBackground: NSView?
    private var folderForeground: NSView?
    private var outsideWork: DispatchWorkItem?
    private var mergeWork: DispatchWorkItem?
    private var outsideArmed = false
    private var mergeArmed = false
    private let pitch: CGFloat = 94
    private let spacing: CGFloat = 6
    override var isFlipped: Bool { true }
    var isDragging: Bool { draggedID != nil }

    func configure(items: [LauncherItem], catalog: [CatalogEntry], folderID: UUID?, width: CGFloat, height: CGFloat) {
        guard !isDragging else { return }
        self.items = items
        self.catalog = catalog
        self.folderID = folderID
        rebuild(width: width, minimumHeight: height)
    }

    private func rebuild(width: CGFloat, minimumHeight: CGFloat) {
        subviews.forEach { $0.removeFromSuperview() }
        targets = []
        let width = max(1, width)
        rootBackground = nil
        folderForeground = nil
        let columns = max(1, Int((width - 24) / pitch))
        let cell = min(pitch, max(60, (width - 24) / CGFloat(columns)))
        let left = max(8, (width - CGFloat(columns) * cell) / 2)
        let rootLayout = LauncherGridLayout.place(items, columns: columns)
        func rect(_ placement: LauncherGridPlacement, origin: NSPoint, pitch: CGFloat) -> NSRect {
            NSRect(x: origin.x + CGFloat(placement.column) * pitch,
                   y: origin.y + CGFloat(placement.row) * pitch,
                   width: CGFloat(placement.width) * pitch - spacing,
                   height: CGFloat(placement.height) * pitch - spacing)
        }
        rootTargets = rootLayout.map { Target(id: $0.id, frame: rect($0, origin: NSPoint(x: left, y: 12), pitch: cell)) }
        let rootHeight = CGFloat(rootLayout.map { $0.row + $0.height }.max() ?? 1) * cell + 24
        if let folderID, case .folder(let folder)? = items.first(where: { $0.id == folderID }) {
            // The folder lives in the same scroll area. The margins are a drop-out zone.
            let folderWidth = min(width - 24, max(180, width * 0.82))
            let folderColumns = max(1, Int((folderWidth - 20) / pitch))
            let folderPitch = min(pitch, (folderWidth - 20) / CGFloat(folderColumns))
            let placements = LauncherGridLayout.place(folder.apps.map(LauncherItem.app), columns: folderColumns)
            let folderHeight = max(160, CGFloat(placements.map { $0.row + $0.height }.max() ?? 1) * folderPitch + 24)
            folderArea = NSRect(x: (width - folderWidth) / 2, y: 14, width: folderWidth, height: folderHeight)
            let root = LauncherGridBackground(frame: NSRect(x: 0, y: 0, width: width, height: rootHeight))
            for (item, target) in zip(items, rootTargets) {
                switch item {
                case .app(let app): root.addSubview(appTile(app, frame: target.frame))
                case .folder(let folder): root.addSubview(folderTile(folder, frame: target.frame))
                }
            }
            root.alphaValue = 0.14
            addSubview(root)
            rootBackground = root
            let foreground = LauncherGridContainer(frame: NSRect(x: 0, y: 0, width: width, height: folderArea.maxY + 14))
            addSubview(foreground)
            folderForeground = foreground
            let backdrop = NSView(frame: folderArea)
            backdrop.wantsLayer = true
            backdrop.layer?.cornerRadius = 16
            backdrop.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.90).cgColor
            foreground.addSubview(backdrop)
            let origin = NSPoint(x: folderArea.minX + (folderWidth - CGFloat(folderColumns) * folderPitch) / 2, y: 26)
            for placement in placements {
                guard let app = folder.apps.first(where: { $0.id == placement.id }) else { continue }
                let frame = rect(placement, origin: origin, pitch: folderPitch)
                targets.append(Target(id: app.id, frame: frame))
                foreground.addSubview(appTile(app, frame: frame))
            }
            setFrameSize(NSSize(width: width, height: max(minimumHeight, rootHeight, folderArea.maxY + 14)))
        } else {
            folderArea = .zero
            targets = rootTargets
            for (item, target) in zip(items, rootTargets) {
                switch item {
                case .app(let app): addSubview(appTile(app, frame: target.frame))
                case .folder(let folder): addSubview(folderTile(folder, frame: target.frame))
                }
            }
            setFrameSize(NSSize(width: width, height: max(minimumHeight, rootHeight)))
        }
    }

    private func image(_ app: LauncherApplication, size: CGFloat = 48) -> NSImage {
        guard let entry = app.resolve(in: catalog), let url = entry.url,
              FileManager.default.fileExists(atPath: url.path) else {
            return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: app.name) ?? NSImage()
        }
        return IconService.shared.icon(for: url, key: entry.bundleID.map { "app:\($0)" },
                                      pointSize: size, scale: window?.backingScaleFactor ?? 2)
    }

    private func appTile(_ app: LauncherApplication, frame: NSRect) -> LauncherGridButton {
        let button = makeButton(id: app.id, name: app.name, frame: frame,
                                icon: image(app), action: { [weak self] in self?.onOpen?(app) })
        if app.resolve(in: catalog) == nil { button.alphaValue = 0.48 }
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

    private func folderTile(_ folder: LauncherFolder, frame: NSRect) -> NSView {
        let tile = LauncherFolderTile(frame: frame)
        tile.onMenu = { [weak self, weak tile] event in
            if let tile { self?.onMenu?(folder.id, tile, event) }
        }
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 13
        tile.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
        // A compact folder is an ordinary button with a miniature preview.
        if folder.style == .compact1x1 || frame.width < pitch * 1.5 {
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
        let columns = min(folder.style.columns, max(2, Int(round(frame.width / pitch))))
        let rows = folder.style.rows
        let titleHeight: CGFloat = 23
        let cellWidth = frame.width / CGFloat(columns)
        let cellHeight = (frame.height - titleHeight) / CGFloat(rows)
        let capacity = columns * rows - 1
        let visible = Array(folder.apps.prefix(capacity))
        // Native NSView coordinates are bottom-up. Place the direct launch slots from the top.
        for index in 0...capacity {
            let x = CGFloat(index % columns) * cellWidth
            let y = frame.height - CGFloat(index / columns + 1) * cellHeight
            let buttonFrame = NSRect(x: x + 3, y: y + 2, width: cellWidth - 6, height: cellHeight - 4)
            if index < visible.count {
                let app = visible[index]
                let button = makeButton(id: folder.id, name: app.name, frame: buttonFrame,
                                        icon: image(app, size: 40), action: { [weak self] in self?.onOpen?(app) })
                // Right click on a direct launch slot manages that application; the title and
                // preview manage the folder itself.
                button.onMenu = { [weak self, weak button] event in
                    if let button { self?.onMenu?(app.id, button, event) }
                }
                tile.addSubview(button)
            } else if index == capacity && folder.apps.count > capacity {
                let rest = Array(folder.apps.dropFirst(capacity))
                let button = makeButton(id: folder.id, name: String(localized: "Open Folder"),
                                        frame: buttonFrame, icon: preview(rest),
                                        action: { [weak self] in self?.onOpenFolder?(folder) })
                tile.addSubview(button)
            }
        }
        let title = makeButton(id: folder.id, name: folder.title,
                               frame: NSRect(x: 3, y: 0, width: frame.width - 6, height: titleHeight),
                               icon: nil, action: { [weak self] in self?.onOpenFolder?(folder) })
        title.imagePosition = .noImage
        title.font = .systemFont(ofSize: 11, weight: .medium)
        tile.addSubview(title)
        return tile
    }

    private func preview(_ apps: [LauncherApplication]) -> NSImage {
        let size = NSSize(width: 46, height: 46)
        let result = NSImage(size: size)
        result.lockFocus()
        NSColor.labelColor.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: NSRect(origin: .zero, size: size), xRadius: 9, yRadius: 9).fill()
        for (i, app) in apps.prefix(4).enumerated() {
            let rect = NSRect(x: 3 + CGFloat(i % 2) * 21, y: 24 - CGFloat(i / 2) * 21, width: 19, height: 19)
            image(app, size: 19).draw(in: rect)
        }
        if apps.isEmpty {
            emptyFolderIcon(size: 32).draw(in: NSRect(x: 7, y: 7, width: 32, height: 32))
        }
        result.unlockFocus()
        return result
    }

    private func emptyFolderIcon(size: CGFloat) -> NSImage {
        let icon = NSWorkspace.shared.icon(for: .folder).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: size, height: size)
        return icon
    }

    private func start(_ id: UUID, event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        hoverID = nil
        mergeArmed = false
        outsideArmed = false
    }

    override func mouseDown(with event: NSEvent) {
        if folderID != nil && !folderArea.contains(convert(event.locationInWindow, from: nil)) {
            onCloseFolder?()
        }
    }

    private func drag(_ id: UUID, event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if draggedID == nil {
            guard hypot(point.x - dragStart.x, point.y - dragStart.y) > 6 else { return }
            draggedID = id
            onDragging?(true)
            let icon = items.flatMap(\.applications).first { $0.id == id }.map { image($0) }
                ?? NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            let ghost = NSImageView(frame: NSRect(x: point.x - 23, y: point.y - 23, width: 46, height: 46))
            ghost.image = icon
            ghost.alphaValue = 0.72
            addSubview(ghost)
            self.ghost = ghost
            let indicator = NSView()
            indicator.wantsLayer = true
            indicator.layer?.cornerRadius = 9
            indicator.layer?.borderWidth = 2
            indicator.layer?.borderColor = NSColor.controlAccentColor.cgColor
            addSubview(indicator, positioned: .below, relativeTo: ghost)
            self.indicator = indicator
        }
        ghost?.frame.origin = NSPoint(x: point.x - 23, y: point.y - 23)
        let outside = folderID != nil && !folderArea.contains(point)
        if outside && !outsideArmed && outsideWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isDragging else { return }
                self.outsideArmed = true
                self.rootBackground?.alphaValue = 1
                self.folderForeground?.alphaValue = 0.08
                self.outsideWork = nil
            }
            outsideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else if !outside {
            outsideWork?.cancel()
            outsideWork = nil
            outsideArmed = false
            rootBackground?.alphaValue = 0.14
            folderForeground?.alphaValue = 1
        }
        let choices = outside ? rootTargets : targets
        let target = choices.first { $0.id != id && $0.frame.contains(point) }
        let centralTarget = folderID == nil && target.map {
            $0.frame.insetBy(dx: $0.frame.width * 0.16, dy: $0.frame.height * 0.16).contains(point)
        } == true ? target?.id : nil
        if centralTarget != hoverID {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = centralTarget
            hoverSince = Date()
            if centralTarget != nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isDragging, self.hoverID == centralTarget else { return }
                    self.mergeArmed = true
                    self.indicator?.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
                }
                mergeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
            }
        }
        if let target {
            indicator?.frame = target.frame
            indicator?.isHidden = false
        } else { indicator?.isHidden = true }
        if !mergeArmed { indicator?.layer?.backgroundColor = NSColor.clear.cgColor }
        autoscroll(with: event)
    }

    private func finish(_ id: UUID, event: NSEvent) -> Bool {
        guard draggedID == id else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let outside = folderID != nil && !folderArea.contains(point)
        if folderID == nil && !visibleRect.contains(point) {
            cancelDrag()
            return true
        }
        let choices = outside ? rootTargets : targets
        let target = choices.first { $0.id != id && $0.frame.contains(point) }
        let merge = !outside && folderID == nil && target.map {
            $0.frame.insetBy(dx: $0.frame.width * 0.16, dy: $0.frame.height * 0.16).contains(point)
        } == true && hoverID == target?.id && Date().timeIntervalSince(hoverSince) >= 0.30
        let after = target.map { point.x > $0.frame.midX } ?? false
        cancelDrag()
        onDrop?(id, Drop(target: target?.id, merge: merge, after: after, outsideFolder: outside))
        return true
    }

    func cancelDrag() {
        let wasDragging = draggedID != nil
        outsideWork?.cancel()
        outsideWork = nil
        mergeWork?.cancel()
        mergeWork = nil
        outsideArmed = false
        mergeArmed = false
        rootBackground?.alphaValue = 0.14
        folderForeground?.alphaValue = 1
        draggedID = nil
        ghost?.removeFromSuperview()
        indicator?.removeFromSuperview()
        ghost = nil
        indicator = nil
        if wasDragging { onDragging?(false) }
    }
}

@MainActor
private final class LauncherGridButton: NSButton {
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
private final class LauncherFolderTile: NSView {
    var onMenu: ((NSEvent) -> Void)?
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
}

/// Root items remain visible beneath an open folder, but only the foreground is interactive.
@MainActor
private final class LauncherGridBackground: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class LauncherGridContainer: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
