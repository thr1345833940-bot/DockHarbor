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
    private var catalogIndex = LauncherCatalogIndex([])
    private var folderID: UUID?
    private var targets: [Target] = []
    private var rootTargets: [Target] = []
    private var folderArea = NSRect.zero
    private var draggedID: UUID?
    private var dragStart = NSPoint.zero
    private var lastDragPoint = NSPoint.zero
    private var hoverID: UUID?
    private var hoverSince = Date.distantPast
    private var ghost: NSImageView?
    private var indicator: NSView?
    private var rootBackground: LauncherGridBackground?
    private var folderForeground: LauncherGridContainer?
    private var rootTileViews: [UUID: NSView] = [:]
    private var rootTileSignatures: [UUID: RootTileSignature] = [:]
    private var cachedRootLayout: (items: [LauncherItem], columns: Int, placements: [LauncherGridPlacement])?
    private var cachedCatalog: [CatalogEntry] = []
    private var cachedFolderOverlay: (id: UUID, folder: LauncherFolder, width: CGFloat, visibleOriginY: CGFloat)?
    private var outsideWork: DispatchWorkItem?
    private var mergeWork: DispatchWorkItem?
    private var outsideArmed = false
    private var mergeArmed = false
    private let pitch: CGFloat = 94
    private let spacing: CGFloat = 6
    override var isFlipped: Bool { true }
    var isDragging: Bool { draggedID != nil }

    private struct RootTileSignature: Equatable {
        var item: LauncherItem
        var resolvedPaths: [String?]
        var compactMode: Bool
        var largeColumns: Int
        var folderSize: NSSize?
        var scale: CGFloat
    }

    func configure(
        items: [LauncherItem],
        catalog: [CatalogEntry],
        folderID: UUID?,
        width: CGFloat,
        height: CGFloat,
        visibleOriginY: CGFloat = 0
    ) {
        guard !isDragging else { return }
        let catalogChanged = catalog != cachedCatalog
        if catalogChanged {
            cachedCatalog = catalog
            catalogIndex = LauncherCatalogIndex(catalog)
        }
        self.items = items
        self.folderID = folderID
        syncViews(width: width, minimumHeight: height, visibleOriginY: visibleOriginY, catalogChanged: catalogChanged)
    }

    private func syncViews(
        width: CGFloat,
        minimumHeight: CGFloat,
        visibleOriginY: CGFloat,
        catalogChanged: Bool
    ) {
        let width = max(1, width)
        let columns = max(1, Int((width - 24) / pitch))
        let cell = min(pitch, max(60, (width - 24) / CGFloat(columns)))
        let left = max(8, (width - CGFloat(columns) * cell) / 2)

        let rootLayout: [LauncherGridPlacement]
        if let cached = cachedRootLayout, cached.columns == columns, cached.items == items {
            rootLayout = cached.placements
        } else {
            let computed = LauncherGridLayout.place(items, columns: columns)
            cachedRootLayout = (items, columns, computed)
            rootLayout = computed
        }

        func rect(_ placement: LauncherGridPlacement, origin: NSPoint, pitch: CGFloat) -> NSRect {
            NSRect(x: origin.x + CGFloat(placement.column) * pitch,
                   y: origin.y + CGFloat(placement.row) * pitch,
                   width: CGFloat(placement.width) * pitch - spacing,
                   height: CGFloat(placement.height) * pitch - spacing)
        }

        rootTargets = rootLayout.map { Target(id: $0.id, frame: rect($0, origin: NSPoint(x: left, y: 12), pitch: cell)) }
        let rootHeight = CGFloat(rootLayout.map { $0.row + $0.height }.max() ?? 1) * cell + 24

        let openedFolder: LauncherFolder? = folderID.flatMap { id in
            guard case .folder(let folder)? = items.first(where: { $0.id == id }) else { return nil }
            return folder
        }

        let rootHost: NSView
        if openedFolder != nil {
            let bg = rootBackground ?? LauncherGridBackground(frame: NSRect(x: 0, y: 0, width: width, height: rootHeight))
            bg.frame = NSRect(x: 0, y: 0, width: width, height: rootHeight)
            bg.alphaValue = 0.14
            if bg.superview !== self { addSubview(bg) }
            rootBackground = bg
            rootHost = bg
        } else {
            rootHost = self
        }

        let scale = window?.backingScaleFactor ?? 2
        let liveIDs = Set(items.map(\.id))
        for staleID in Array(rootTileViews.keys) where !liveIDs.contains(staleID) {
            rootTileViews.removeValue(forKey: staleID)?.removeFromSuperview()
            rootTileSignatures.removeValue(forKey: staleID)
        }

        for (item, target) in zip(items, rootTargets) {
            let sig = tileSignature(for: item, frame: target.frame, scale: scale)
            let tileView: NSView
            if let existing = rootTileViews[item.id], rootTileSignatures[item.id] == sig {
                tileView = existing
            } else {
                rootTileViews[item.id]?.removeFromSuperview()
                switch item {
                case .app(let app): tileView = appTile(app, frame: target.frame)
                case .folder(let folder): tileView = folderTile(folder, frame: target.frame)
                }
                rootTileViews[item.id] = tileView
                rootTileSignatures[item.id] = sig
            }
            if tileView.frame != target.frame { tileView.frame = target.frame }
            if tileView.superview !== rootHost { rootHost.addSubview(tileView) }
        }

        if let folder = openedFolder {
            let folderWidth = min(width - 24, max(180, width * 0.82))
            let folderColumns = max(1, Int((folderWidth - 20) / pitch))
            let folderPitch = min(pitch, (folderWidth - 20) / CGFloat(folderColumns))
            let placements = LauncherGridLayout.place(folder.apps.map(LauncherItem.app), columns: folderColumns)
            let folderHeight = max(160, CGFloat(placements.map { $0.row + $0.height }.max() ?? 1) * folderPitch + 24)
            let anchorY = max(14, visibleOriginY + 14)
            folderArea = NSRect(x: (width - folderWidth) / 2, y: anchorY, width: folderWidth, height: folderHeight)
            let totalHeight = max(minimumHeight, rootHeight, folderArea.maxY + 14)

            let reuseFolder = !catalogChanged
                && cachedFolderOverlay?.id == folder.id
                && cachedFolderOverlay?.folder == folder
                && abs((cachedFolderOverlay?.width ?? -1) - width) < 0.5
                && abs((cachedFolderOverlay?.visibleOriginY ?? -1) - visibleOriginY) < 0.5
                && folderForeground?.superview === self

            if !reuseFolder {
                folderForeground?.removeFromSuperview()
                targets = []
                let foreground = LauncherGridContainer(frame: NSRect(x: 0, y: 0, width: width, height: totalHeight))
                if let bg = rootBackground {
                    addSubview(foreground, positioned: .above, relativeTo: bg)
                } else {
                    addSubview(foreground)
                }
                folderForeground = foreground
                let backdrop = NSView(frame: folderArea)
                backdrop.wantsLayer = true
                backdrop.layer?.cornerRadius = 16
                backdrop.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.90).cgColor
                foreground.addSubview(backdrop)
                let origin = NSPoint(
                    x: folderArea.minX + (folderWidth - CGFloat(folderColumns) * folderPitch) / 2,
                    y: folderArea.minY + 12)
                for placement in placements {
                    guard let app = folder.apps.first(where: { $0.id == placement.id }) else { continue }
                    let frame = rect(placement, origin: origin, pitch: folderPitch)
                    targets.append(Target(id: app.id, frame: frame))
                    foreground.addSubview(appTile(app, frame: frame))
                }
                cachedFolderOverlay = (folder.id, folder, width, visibleOriginY)
            } else {
                folderForeground?.frame = NSRect(x: 0, y: 0, width: width, height: totalHeight)
            }
            let targetSize = NSSize(width: width, height: totalHeight)
            if frame.size != targetSize { setFrameSize(targetSize) }
        } else {
            folderForeground?.removeFromSuperview()
            folderForeground = nil
            cachedFolderOverlay = nil
            rootBackground?.removeFromSuperview()
            rootBackground = nil
            folderArea = .zero
            targets = rootTargets
            let targetSize = NSSize(width: width, height: max(minimumHeight, rootHeight))
            if frame.size != targetSize { setFrameSize(targetSize) }
        }
    }

    private func tileSignature(for item: LauncherItem, frame: NSRect, scale: CGFloat) -> RootTileSignature {
        switch item {
        case .app(let app):
            return RootTileSignature(
                item: item,
                resolvedPaths: [app.resolve(in: catalogIndex)?.url?.standardizedFileURL.path],
                compactMode: false,
                largeColumns: 1,
                folderSize: nil,
                scale: scale)
        case .folder(let folder):
            let compact = folder.style == .compact1x1 || frame.width < pitch * 1.5
            let largeCols = compact ? 1 : min(folder.style.columns, max(2, Int(round(frame.width / pitch))))
            let paths = folder.apps.map { $0.resolve(in: catalogIndex)?.url?.standardizedFileURL.path }
            let size = compact ? nil : NSSize(width: frame.width.rounded(), height: frame.height.rounded())
            return RootTileSignature(
                item: item,
                resolvedPaths: paths,
                compactMode: compact,
                largeColumns: largeCols,
                folderSize: size,
                scale: scale)
        }
    }

    private func image(_ app: LauncherApplication, entry: CatalogEntry? = nil, size: CGFloat = 48) -> NSImage {
        let resolved = entry ?? app.resolve(in: catalogIndex)
        guard let url = resolved?.url else {
            return NSImage(systemSymbolName: "questionmark.app", accessibilityDescription: app.name) ?? NSImage()
        }
        return IconService.shared.icon(for: url, key: resolved?.bundleID.map { "app:\($0)" },
                                      pointSize: size, scale: window?.backingScaleFactor ?? 2)
    }

    private func appTile(_ app: LauncherApplication, frame: NSRect) -> LauncherGridButton {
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

    private func preview(_ apps: [LauncherApplication], side: CGFloat = 46) -> NSImage {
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

    private func isRootApp(_ id: UUID) -> Bool {
        items.contains {
            if case .app(let app) = $0 { return app.id == id }
            return false
        }
    }

    /// Resolves a drag point to a target slot, bridging the `spacing` gaps between tiles and
    /// snapping row margins / trailing space so drops never fail merely from landing in a gap.
    /// Returns `nil` when pointing directly at the dragged item's own slot (no-op).
    static func resolveDropTarget(
        at point: NSPoint,
        in choices: [Target],
        excluding draggedID: UUID,
        spacing: CGFloat
    ) -> (target: Target, after: Bool, directHit: Bool)? {
        let pad = spacing / 2 + 1
        // Direct hit on any tile including half the surrounding gap.
        if let hit = choices.first(where: { $0.frame.insetBy(dx: -pad, dy: -pad).contains(point) }) {
            guard hit.id != draggedID else { return nil }
            return (hit, point.x > hit.frame.midX, hit.frame.contains(point))
        }
        let others = choices.filter { $0.id != draggedID }
        guard !others.isEmpty else { return nil }
        // Prefer tiles on the same visual row band as `point`.
        let sameRow = others.filter { point.y >= $0.frame.minY - pad && point.y <= $0.frame.maxY + pad }
        if !sameRow.isEmpty {
            if let nearest = sameRow.min(by: { abs($0.frame.midX - point.x) < abs($1.frame.midX - point.x) }) {
                return (nearest, point.x > nearest.frame.midX, false)
            }
        }
        // Below the last row: append after the final tile. Above the first row: prepend before first.
        if let maxY = others.map(\.frame.maxY).max(), point.y > maxY, let last = others.last {
            return (last, true, false)
        }
        if let minY = others.map(\.frame.minY).min(), point.y < minY, let first = others.first {
            return (first, false, false)
        }
        if let nearest = others.min(by: {
            hypot($0.frame.midX - point.x, $0.frame.midY - point.y)
                < hypot($1.frame.midX - point.x, $1.frame.midY - point.y)
        }) {
            return (nearest, point.x > nearest.frame.midX, false)
        }
        return nil
    }

    private func drag(_ id: UUID, event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if draggedID == nil {
            guard hypot(point.x - dragStart.x, point.y - dragStart.y) > 6 else { return }
            draggedID = id
            onDragging?(true)
            let ghostSide: CGFloat = 56
            let ghost = NSImageView(frame: NSRect(
                x: point.x - ghostSide / 2,
                y: point.y - ghostSide / 2,
                width: ghostSide,
                height: ghostSide))
            ghost.image = dragGhostImage(for: id)
            ghost.imageScaling = .scaleProportionallyUpOrDown
            ghost.alphaValue = 0.85
            addSubview(ghost)
            self.ghost = ghost
            let indicator = NSView()
            indicator.wantsLayer = true
            addSubview(indicator, positioned: .below, relativeTo: ghost)
            self.indicator = indicator
        }
        lastDragPoint = point
        if let ghost {
            ghost.frame.origin = NSPoint(x: point.x - ghost.frame.width / 2, y: point.y - ghost.frame.height / 2)
        }
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed && outsideWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isDragging, self.draggedID == id else { return }
                self.outsideArmed = true
                self.rootBackground?.alphaValue = 1
                self.folderForeground?.alphaValue = 0.08
                self.outsideWork = nil
                self.updateDragTarget(id: id, point: self.lastDragPoint)
            }
            outsideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        } else if !rawOutside {
            outsideWork?.cancel()
            outsideWork = nil
            outsideArmed = false
            rootBackground?.alphaValue = 0.14
            folderForeground?.alphaValue = 1
        }
        updateDragTarget(id: id, point: point)
        autoscroll(with: event)
    }

    /// Evaluates whether a drag point outside an open folder is actually armed for drop-out.
    nonisolated static func shouldDropOutsideFolder(
        folderOpen: Bool, pointInsideFolder: Bool, outsideArmed: Bool
    ) -> Bool {
        folderOpen && !pointInsideFolder && outsideArmed
    }

    private func updateDragTarget(id: UUID, point: NSPoint) {
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed {
            // Waiting for the 280ms arming delay before committing to a desktop drop-out: keep the
            // visual indicator hidden so preview and drop behaviour never disagree.
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = nil
            indicator?.isHidden = true
            return
        }
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        let choices = outside ? rootTargets : targets
        let resolved = Self.resolveDropTarget(at: point, in: choices, excluding: id, spacing: spacing)
        let canMerge = !outside && folderID == nil && isRootApp(id)
        let centralTarget: UUID? = if canMerge, let resolved, resolved.directHit,
            resolved.target.frame.insetBy(
                dx: resolved.target.frame.width * 0.24,
                dy: resolved.target.frame.height * 0.24
            ).contains(point) {
            resolved.target.id
        } else {
            nil
        }
        if centralTarget != hoverID {
            mergeWork?.cancel()
            mergeArmed = false
            hoverID = centralTarget
            hoverSince = Date()
            if centralTarget != nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isDragging, self.hoverID == centralTarget else { return }
                    self.mergeArmed = true
                    self.updateIndicator(for: resolved, merge: true)
                }
                mergeWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            }
        }
        updateIndicator(for: resolved, merge: mergeArmed && centralTarget != nil)
    }

    private func updateIndicator(
        for resolved: (target: Target, after: Bool, directHit: Bool)?,
        merge: Bool
    ) {
        guard let indicator else { return }
        guard let resolved else {
            indicator.isHidden = true
            return
        }
        indicator.isHidden = false
        if merge {
            indicator.frame = resolved.target.frame
            indicator.layer?.cornerRadius = 11
            indicator.layer?.borderWidth = 2
            indicator.layer?.borderColor = NSColor.controlAccentColor.cgColor
            indicator.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.20).cgColor
        } else {
            let barWidth: CGFloat = 3
            let x = resolved.after
                ? resolved.target.frame.maxX + (spacing - barWidth) / 2
                : resolved.target.frame.minX - (spacing + barWidth) / 2
            let insetY: CGFloat = 6
            indicator.frame = NSRect(
                x: x,
                y: resolved.target.frame.minY + insetY,
                width: barWidth,
                height: max(12, resolved.target.frame.height - insetY * 2))
            indicator.layer?.cornerRadius = barWidth / 2
            indicator.layer?.borderWidth = 0
            indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        }
    }

    private func finish(_ id: UUID, event: NSEvent) -> Bool {
        guard draggedID == id else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point) else {
            cancelDrag()
            return true
        }
        let rawOutside = folderID != nil && !folderArea.contains(point)
        if rawOutside && !outsideArmed {
            cancelDrag()
            return true
        }
        let outside = Self.shouldDropOutsideFolder(
            folderOpen: folderID != nil,
            pointInsideFolder: folderArea.contains(point),
            outsideArmed: outsideArmed)
        let choices = outside ? rootTargets : targets
        let resolved = Self.resolveDropTarget(at: point, in: choices, excluding: id, spacing: spacing)
        guard resolved != nil || outside else {
            cancelDrag()
            return true
        }
        let canMerge = !outside && folderID == nil && isRootApp(id)
        let merge = canMerge && (resolved.map {
            $0.directHit && $0.target.frame.insetBy(
                dx: $0.target.frame.width * 0.24,
                dy: $0.target.frame.height * 0.24
            ).contains(point) && hoverID == $0.target.id && Date().timeIntervalSince(hoverSince) >= 0.35
        } ?? false)
        cancelDrag()
        onDrop?(id, Drop(target: resolved?.target.id, merge: merge, after: resolved?.after ?? false, outsideFolder: outside))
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
